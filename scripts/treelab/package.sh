#!/usr/bin/env bash
# Packages the Treelab engine of a clean commit as a ditto archive with a sheet and a fingerprint,
# checks deposited sheets again, and compares two archives file by file.
#
# Usage:
#   scripts/treelab/package.sh [--dest <dir>] [--work <dir>]
#     Clean commit only (no changed or untracked file, no source file git ignores outside the build tools' folders).
#     Builds from scratch with scripts/treelab/build.sh --fresh (no cache of a former build)
#     into build/treelab-package/ (emptied first), or into <dir> of --work (created by this run, refused if it is
#     already there), checks the app with check-identity.sh, then deposits
#     in <dir> (default ~/LAB/echanges/moteur): <Name>-<version>-<build>-<commit12>.zip (ditto),
#     <…>.zip.sha256 (shasum format), the app's signing plan <…>.sign.tsv and the entitlement list it names
#     (<…>.entitlements-app.plist), both from sign-engine.sh --plan, then its
#     sheet <…>.txt last (KEY=value: commit, version, path, sha256, SIGN_PLAN, SIGN_PLAN_SHA256…), and verifies
#     the deposit. Never overwrites: a commit already deposited is refused before building.
#   scripts/treelab/package.sh --verify [<sheet>…] [--dest <dir>]
#     Checks each sheet (default: every <…>-<commit12>.txt and <…>-<commit12>-developer-id.txt in <dir>, and
#     an archive without its sheet fails): size and sha256 of its archive, the .sha256 file, then the unpacked
#     app: codesign --verify --deep --strict, bundle id, version and build. A sheet with SIGN_PLAN: the plan next to
#     it with SIGN_PLAN_SHA256, applied ad hoc on the unpacked copy by sign-engine.sh --apply (which checks its
#     paths, lists and coverage first). A sheet with TEAM_ID: the signature's
#     team. A -developer-id sheet names its own archive (<sheet name>.zip) and carries TEAM_ID. A notarized sheet
#     (NOTARIZATION=Accepted, required for a -developer-id one, from sign-engine.sh --deposit): stapler validate, and Gatekeeper (spctl -a -vv -t exec) accepts a quarantined copy with
#     source=Notarized Developer ID.
#   scripts/treelab/package.sh --compare <archive A> <archive B>
#     Unpacks both, counts the files identical, different and present on one side only (KEY=value),
#     then names each of those files.
# Exit: 0 done, 1 a check failed (nothing deposited when packaging), 2 refused (usage, changed tree,
# commit already deposited, no sheet).
# Tests replace the build and the identity check with TREELAB_BUILD_SCRIPT and TREELAB_CHECK_IDENTITY, the signer
# with TREELAB_SIGN_ENGINE, xcrun stapler and spctl with TREELAB_STAPLER and TREELAB_SPCTL; the sheet names the build
# script actually used.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BUILD_SCRIPT="${TREELAB_BUILD_SCRIPT:-$ROOT/scripts/treelab/build.sh}"
CHECK_IDENTITY="${TREELAB_CHECK_IDENTITY:-$ROOT/scripts/treelab/check-identity.sh}"
SIGNER="${TREELAB_SIGN_ENGINE:-$ROOT/scripts/treelab/sign-engine.sh}"
if [[ -n "${TREELAB_STAPLER:-}" ]]; then STAPLER=("$TREELAB_STAPLER"); else STAPLER=(xcrun stapler); fi
if [[ -n "${TREELAB_SPCTL:-}" ]]; then SPCTL=("$TREELAB_SPCTL"); else SPCTL=(/usr/sbin/spctl); fi
DEST="$HOME/LAB/echanges/moteur"
WORK_DIR=""
MODE=package
ARGS=()

usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; }
refuse() { echo "error: $*" >&2; exit 2; }
die() { echo "FAIL: $*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dest) [[ $# -ge 2 ]] || refuse "--dest needs a folder"; DEST="$2"; shift 2 ;;
    --work) [[ $# -ge 2 && -n "$2" ]] || refuse "--work needs a folder"; WORK_DIR="$2"; shift 2 ;;
    --verify) MODE=verify; shift ;;
    --compare) MODE=compare; shift ;;
    -h | --help) usage; exit 0 ;;
    -*) refuse "unknown option $1 (see --help)" ;;
    *) ARGS+=("$1"); shift ;;
  esac
done
if [[ "$MODE" == package ]] && ((${#ARGS[@]} > 0)); then refuse "unexpected argument ${ARGS[0]} (see --help)"; fi
if [[ "$MODE" != package && -n "$WORK_DIR" ]]; then refuse "--work only goes with packaging"; fi

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/treelab-package.XXXXXX")"
# Files of a deposit not finished yet: removed if the script stops before the sheet is in place.
PENDING=()
cleanup() {
  if ((${#PENDING[@]} > 0)); then rm -f "${PENDING[@]}" 2>/dev/null || true; fi
  rm -rf "$TMP_ROOT"
}
trap cleanup EXIT
# Deposited names end with the commit's 12 hex characters (<Name>-<version>-<build>-<commit12>), and
# sign-engine.sh --deposit adds -developer-id after them.
HEX12='[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]'

plist_value() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null || true; }
sheet_value() { sed -n "s/^$2=//p" "$1" | head -1; }
sha256_of() { shasum -a 256 "$1" | cut -c1-64; }

# --- verify ---------------------------------------------------------------------------------------

# signature_of <app>: "adhoc", the signing certificate (first Authority, printed only from --verbose=2 on), or "".
signature_of() {
  local info
  info="$(/usr/bin/codesign -dv --verbose=2 "$1" 2>&1 || true)"
  if grep -q '^Signature=adhoc$' <<< "$info"; then echo adhoc
  else sed -n 's/^Authority=//p' <<< "$info" | head -1; fi
}

# verify_sheet <sheet>: 0 when the archive next to it, its .sha256 file and the unpacked app match it.
verify_sheet() {
  local sheet="$1"
  bad() { echo "FAIL: $sheet: $*" >&2; }
  [[ -f "$sheet" ]] || { bad "sheet not found"; return 1; }
  local dir archive sha size commit version build bundle_id app_name
  dir="$(cd "$(dirname "$sheet")" && pwd -P)"
  archive="$(sheet_value "$sheet" ARCHIVE)"
  sha="$(sheet_value "$sheet" SHA256)"
  size="$(sheet_value "$sheet" SIZE)"
  commit="$(sheet_value "$sheet" COMMIT)"
  version="$(sheet_value "$sheet" VERSION)"
  build="$(sheet_value "$sheet" BUILD)"
  bundle_id="$(sheet_value "$sheet" BUNDLE_ID)"
  app_name="$(sheet_value "$sheet" APP)"
  # The archive is a plain name next to the sheet: no folder, no way out of it.
  [[ "$archive" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*\.zip$ ]] || { bad "ARCHIVE '$archive' is not a plain .zip name"; return 1; }
  [[ "$sha" =~ ^[0-9a-f]{64}$ ]] || { bad "SHA256 missing or malformed"; return 1; }
  [[ "$size" =~ ^[0-9]+$ ]] || { bad "SIZE missing or malformed"; return 1; }
  [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || { bad "COMMIT missing or malformed"; return 1; }
  [[ -n "$version" && -n "$build" && -n "$bundle_id" && -n "$app_name" ]] ||
    { bad "VERSION, BUILD, BUNDLE_ID or APP missing"; return 1; }

  local zip="$dir/$archive" actual
  [[ -f "$zip" ]] || { bad "archive $archive missing next to the sheet"; return 1; }
  actual="$(stat -f %z "$zip")"
  [[ "$actual" == "$size" ]] || { bad "size of $archive is $actual, the sheet says $size"; return 1; }
  actual="$(sha256_of "$zip")"
  [[ "$actual" == "$sha" ]] || { bad "sha256 of $archive is $actual, the sheet says $sha"; return 1; }
  [[ -f "$zip.sha256" ]] || { bad "$archive.sha256 missing"; return 1; }
  [[ "$(cat "$zip.sha256")" == "$sha  $archive" ]] || { bad "$archive.sha256 does not match the sheet's sha256"; return 1; }

  local out entries app
  out="$(mktemp -d "$TMP_ROOT/verify.XXXXXX")"
  ditto -x -k "$zip" "$out" 2>"$out.err" || { bad "ditto cannot unpack $archive: $(head -1 "$out.err")"; return 1; }
  entries="$(ls -A "$out")"
  [[ "$entries" == "$app_name" && -d "$out/$app_name" ]] ||
    { bad "the archive should hold $app_name alone, it holds: $(tr '\n' ' ' <<< "$entries")"; return 1; }
  app="$out/$app_name"
  /usr/bin/codesign --verify --deep --strict "$app" 2>"$out.err" ||
    { bad "codesign --verify --deep --strict fails on the unpacked app: $(head -2 "$out.err" | tr '\n' ' ')"; return 1; }
  actual="$(plist_value "$app" CFBundleIdentifier)"
  [[ "$actual" == "$bundle_id" ]] || { bad "bundle id is '$actual', the sheet says $bundle_id"; return 1; }
  actual="$(plist_value "$app" CFBundleShortVersionString)"
  [[ "$actual" == "$version" ]] || { bad "version is '$actual', the sheet says $version"; return 1; }
  actual="$(plist_value "$app" CFBundleVersion)"
  [[ "$actual" == "$build" ]] || { bad "build is '$actual', the sheet says $build"; return 1; }
  local signature
  signature="$(sheet_value "$sheet" SIGNATURE)"
  if [[ -n "$signature" ]]; then
    actual="$(signature_of "$app")"
    [[ "$actual" == "$signature" ]] ||
      { bad "SIGNATURE is '$signature', the unpacked app is signed by '${actual:-nobody}'"; return 1; }
  fi
  verify_notarized "$sheet" "$archive" "$app" "$out.err" || return 1
  verify_plan "$sheet" "$dir" "$app" "$out.err" || return 1
  rm -rf "$out" "$out.err"
  echo "VERIFIED=$sheet"
}

# verify_notarized <sheet> <archive> <unpacked app> <scratch file>: the team, the stapled ticket and Gatekeeper's
# verdict a Developer ID sheet promises; nothing to check for an ad hoc sheet.
verify_notarized() {
  local sheet="$1" archive="$2" app="$3" scratch="$4" team notarization actual said rc=0 name
  bad() { echo "FAIL: $sheet: $*" >&2; }
  team="$(sheet_value "$sheet" TEAM_ID)"
  notarization="$(sheet_value "$sheet" NOTARIZATION)"
  name="$(basename "$sheet")"
  # A Developer ID sheet, by its name or its archive's, names its own archive and promises the notarization.
  if [[ "$name" == *-developer-id.txt || "$archive" == *-developer-id.zip ]]; then
    [[ "$archive" == "${name%.txt}.zip" ]] ||
      { bad "a Developer ID sheet names its own archive: ARCHIVE is '$archive', expected ${name%.txt}.zip"; return 1; }
    [[ -n "$team" && "$notarization" == Accepted ]] ||
      { bad "a Developer ID sheet needs TEAM_ID and NOTARIZATION=Accepted"; return 1; }
  fi
  if [[ -n "$team" ]]; then
    actual="$(/usr/bin/codesign -dv "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
    [[ "$actual" == "$team" ]] || { bad "the signature's team is '$actual', the sheet says TEAM_ID=$team"; return 1; }
  fi
  [[ -n "$notarization" ]] || return 0
  [[ "$notarization" == Accepted ]] || { bad "NOTARIZATION is '$notarization', not Accepted"; return 1; }
  "${STAPLER[@]}" validate "$app" > "$scratch" 2>&1 ||
    { bad "the stapled ticket does not validate: $(tail -2 "$scratch" | tr '\n' ' ')"; return 1; }
  # Judged as a download: the copy and its content carry the quarantine flag.
  find "$app" \( -type f -o -type d \) -print0 |
    xargs -0 xattr -w com.apple.quarantine "0081;$(printf '%x' "$(date +%s)");package-verify;" ||
    { bad "cannot quarantine the unpacked copy for Gatekeeper"; return 1; }
  said="$("${SPCTL[@]}" -a -vv -t exec "$app" 2>&1)" || rc=$?
  if [[ "$rc" -ne 0 ]] || ! grep -q ': accepted$' <<< "$said" || ! grep -qx 'source=Notarized Developer ID' <<< "$said"; then
    bad "Gatekeeper does not accept the app as notarized (rc $rc): $(tr '\n' ' ' <<< "$said")"; return 1
  fi
}

# verify_plan <sheet> <dir> <unpacked app> <scratch file>: a sheet with SIGN_PLAN carries its plan next to it with
# the sha256 it gives, and the plan applies ad hoc on the unpacked copy (sign-engine.sh --apply checks every path,
# list and code target first); nothing to check for an older sheet without one.
verify_plan() {
  local sheet="$1" dir="$2" app="$3" scratch="$4" plan sha actual
  bad() { echo "FAIL: $sheet: $*" >&2; }
  plan="$(sheet_value "$sheet" SIGN_PLAN)"
  sha="$(sheet_value "$sheet" SIGN_PLAN_SHA256)"
  [[ -n "$plan" || -n "$sha" ]] || return 0
  [[ "$plan" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*\.sign\.tsv$ ]] ||
    { bad "signing plan: SIGN_PLAN '$plan' is not a plain .sign.tsv name"; return 1; }
  [[ "$sha" =~ ^[0-9a-f]{64}$ ]] || { bad "signing plan: SIGN_PLAN_SHA256 missing or malformed"; return 1; }
  [[ -f "$dir/$plan" ]] || { bad "signing plan: $plan missing next to the sheet"; return 1; }
  actual="$(sha256_of "$dir/$plan")"
  [[ "$actual" == "$sha" ]] || { bad "signing plan: sha256 of $plan is $actual, the sheet says $sha"; return 1; }
  "$SIGNER" --apply "$dir/$plan" "$app" - > "$scratch" 2>&1 ||
    { bad "signing plan $plan does not apply ad hoc on the unpacked app: $(grep -m 2 -e '^error:' -e '^FAIL:' "$scratch" | tr '\n' ' ')"; return 1; }
  echo "SIGN_PLAN_VERIFIED=$dir/$plan"
}

verify_mode() {
  local sheets=("${ARGS[@]+"${ARGS[@]}"}") orphans=() sheet zip failed=0
  if ((${#sheets[@]} == 0)) && [[ -d "$DEST" ]]; then
    # Every deposited sheet by its name (a broken one fails, it is never skipped), and every archive
    # whose sheet is missing.
    while IFS= read -r sheet; do sheets+=("$sheet"); done < <(find "$DEST" -maxdepth 1 -type f \
      \( -name "[!.]*-$HEX12.txt" -o -name "[!.]*-$HEX12-developer-id.txt" \) | LC_ALL=C sort)
    while IFS= read -r zip; do
      if [[ ! -f "${zip%.zip}.txt" ]]; then orphans+=("$zip"); fi
    done < <(find "$DEST" -maxdepth 1 -type f \
      \( -name "[!.]*-$HEX12.zip" -o -name "[!.]*-$HEX12-developer-id.zip" \) | LC_ALL=C sort)
  fi
  ((${#sheets[@]} + ${#orphans[@]} > 0)) || refuse "no sheet to verify in $DEST (pass a sheet or --dest)"
  for zip in "${orphans[@]+"${orphans[@]}"}"; do
    echo "FAIL: $zip: archive without its sheet" >&2
    failed=$((failed + 1))
  done
  for sheet in "${sheets[@]+"${sheets[@]}"}"; do verify_sheet "$sheet" || failed=$((failed + 1)); done
  echo "SHEETS=${#sheets[@]}"
  echo "FAILED=$failed"
  ((failed == 0)) || exit 1
}

# --- compare --------------------------------------------------------------------------------------

# manifest <dir>: "relative path<TAB>sha256" per file, "relative path<TAB>link:<target>" per link, sorted.
manifest() {
  (
    cd "$1"
    find . -type f -print0 | xargs -0 shasum -a 256 |
      awk '{ path = substr($0, 67); sub(/^\.\//, "", path); print path "\t" substr($0, 1, 64) }'
    find . -type l | while IFS= read -r link; do printf '%s\tlink:%s\n' "${link#./}" "$(readlink "$link")"; done
  ) | LC_ALL=C sort
}

compare_mode() {
  ((${#ARGS[@]} == 2)) || refuse "--compare needs two archives"
  local zip
  for zip in "${ARGS[@]}"; do [[ -f "$zip" ]] || refuse "no archive $zip"; done
  mkdir "$TMP_ROOT/a" "$TMP_ROOT/b"
  ditto -x -k "${ARGS[0]}" "$TMP_ROOT/a" || die "ditto cannot unpack ${ARGS[0]}"
  ditto -x -k "${ARGS[1]}" "$TMP_ROOT/b" || die "ditto cannot unpack ${ARGS[1]}"
  manifest "$TMP_ROOT/a" > "$TMP_ROOT/a.list"
  manifest "$TMP_ROOT/b" > "$TMP_ROOT/b.list"
  # S same, D different, A only in A, B only in B — one tagged line per path.
  awk -F '\t' 'NR == FNR { a[$1] = $2; next }
    { if ($1 in a) { print (a[$1] == $2 ? "S" : "D") "\t" $1; delete a[$1] } else print "B\t" $1 }
    END { for (path in a) print "A\t" path }' "$TMP_ROOT/a.list" "$TMP_ROOT/b.list" |
    LC_ALL=C sort -t "$(printf '\t')" -k 2 > "$TMP_ROOT/tagged"
  count() { grep -c "^$1	" "$TMP_ROOT/tagged" || true; }
  local path bytes=0 size kind
  echo "ARCHIVE_A=${ARGS[0]}"
  echo "ARCHIVE_B=${ARGS[1]}"
  echo "FILES_A=$(wc -l < "$TMP_ROOT/a.list" | tr -d ' ')"
  echo "FILES_B=$(wc -l < "$TMP_ROOT/b.list" | tr -d ' ')"
  echo "SAME=$(count S)"
  echo "DIFFERENT=$(count D)"
  echo "ONLY_A=$(count A)"
  echo "ONLY_B=$(count B)"
  while IFS= read -r path; do
    size="$(stat -f %z "$TMP_ROOT/b/$path")"
    bytes=$((bytes + size))
    kind=other
    # The whole answer first: grep -q quitting early would fail the pipe under pipefail.
    if grep -q '^Mach-O' <<< "$(file -b "$TMP_ROOT/b/$path")"; then kind=macho; fi
    echo "DIFFERENT_FILE=$path ($kind, $size bytes)"
  done < <(sed -n 's/^D	//p' "$TMP_ROOT/tagged")
  echo "DIFFERENT_BYTES=$bytes"
  sed -n 's/^A	/ONLY_A_FILE=/p; s/^B	/ONLY_B_FILE=/p' "$TMP_ROOT/tagged"
}

# --- package --------------------------------------------------------------------------------------

# tree_state: what makes the tree differ from its commit; a source file git ignores would be built unseen (the build
# tools' own folders, .build and target, aside).
tree_state() {
  git -C "$ROOT" status --porcelain --untracked-files=normal
  git -C "$ROOT" ls-files --others --ignored --exclude-standard -- \
    Sources CLI Packages Native TunnelExtension |
    awk '/\.(swift|c|cc|cpp|h|m|mm|metal|rs|s|S)$/ && !/(^|\/)\.build\// && !/^Native\/[^\/]+\/target\// { print "!! " $0 }'
}

package_mode() {
  local commit short state existing
  commit="$(git -C "$ROOT" rev-parse --verify HEAD 2>/dev/null)" || refuse "no commit in $ROOT"
  state="$(tree_state)"
  [[ -z "$state" ]] || refuse "working tree not clean (commit or remove first):"$'\n'"$(head -5 <<< "$state")"
  short="${commit:0:12}"
  mkdir -p "$DEST" || refuse "cannot create $DEST"
  DEST="$(cd "$DEST" && pwd -P)"
  [[ -w "$DEST" ]] || refuse "cannot write to $DEST"
  existing="$(find "$DEST" -maxdepth 1 \( -name "[!.]*-$short.zip" -o -name "[!.]*-$short.txt" \
    -o -name "[!.]*-$short.sign.tsv" -o -name "[!.]*-$short.entitlements-*.plist" \) | head -1)"
  [[ -z "$existing" ]] || refuse "commit $short already deposited, never overwritten: $existing"
  find "$DEST" -maxdepth 1 -name ".*-$short.*.partial" -delete

  local work="${WORK_DIR:-$ROOT/build/treelab-package}"
  if [[ -z "$WORK_DIR" ]]; then rm -rf "$work"
  else mkdir "$work" 2>/dev/null || refuse "the work folder is already there, or cannot be created: $work"
    work="$(cd "$work" && pwd -P)"; fi
  echo "==> Build from scratch: $BUILD_SCRIPT --fresh --output $work"
  "$BUILD_SCRIPT" --fresh --output "$work" || die "build failed (nothing deposited)"
  local apps=("$work"/*.app)
  [[ ${#apps[@]} -eq 1 && -d "${apps[0]}" ]] || die "expected one app in $work (nothing deposited)"
  local app="${apps[0]}"
  echo "==> Identity check: $CHECK_IDENTITY $app"
  "$CHECK_IDENTITY" "$app" || die "identity check failed (nothing deposited)"
  [[ "$(git -C "$ROOT" rev-parse HEAD)" == "$commit" ]] || die "HEAD moved during the build (nothing deposited)"
  state="$(tree_state)"
  [[ -z "$state" ]] || die "the build changed the working tree (nothing deposited):"$'\n'"$(head -5 <<< "$state")"

  local name version build bundle_id signature value
  name="$(plist_value "$app" CFBundleName)"
  version="$(plist_value "$app" CFBundleShortVersionString)"
  build="$(plist_value "$app" CFBundleVersion)"
  bundle_id="$(plist_value "$app" CFBundleIdentifier)"
  for value in "$name" "$version" "$build"; do
    [[ "$value" =~ ^[A-Za-z0-9][A-Za-z0-9.]*$ ]] || die "unexpected name, version or build '$value' in the app (nothing deposited)"
  done
  [[ -n "$bundle_id" ]] || die "the app has no CFBundleIdentifier (nothing deposited)"
  signature="$(signature_of "$app")"

  local base="$name-$version-$build-$short"
  local zip="$DEST/$base.zip" sheet="$DEST/$base.txt"
  # The signing plan comes from the signer itself (one source with its signature), the app left untouched.
  echo "==> Signing plan: $SIGNER --plan $app"
  mkdir "$TMP_ROOT/plan"
  "$SIGNER" --plan "$app" "$TMP_ROOT/plan" "$base" > "$TMP_ROOT/plan.out" 2>&1 ||
    die "the signing plan cannot be written (nothing deposited): $(grep -m 2 -e '^error:' -e '^FAIL:' "$TMP_ROOT/plan.out" | tr '\n' ' ')"
  local plan_sha plan_files=() f
  plan_sha="$(sed -n 's/^SIGN_PLAN_SHA256=//p' "$TMP_ROOT/plan.out")"
  [[ -f "$TMP_ROOT/plan/$base.sign.tsv" && "$(sha256_of "$TMP_ROOT/plan/$base.sign.tsv")" == "$plan_sha" ]] ||
    die "the signing plan written does not match the sha256 its signer gives (nothing deposited)"
  # The lists first, the plan last, as the signer writes them.
  while IFS= read -r f; do plan_files+=("$f"); done < <(cd "$TMP_ROOT/plan" && find . -maxdepth 1 -type f \
    -name "$base.entitlements-*.plist" | sed 's#^\./##' | LC_ALL=C sort)
  plan_files+=("$base.sign.tsv")
  local partial="$DEST/.$base.zip.partial" sheet_partial="$DEST/.$base.txt.partial"
  echo "==> Archive: ditto -c -k --keepParent -> $zip"
  PENDING=("$partial" "$sheet_partial")
  ditto -c -k --keepParent "$app" "$partial" || die "ditto failed (nothing deposited)"
  local sha size builder checker repository
  sha="$(sha256_of "$partial")"
  size="$(stat -f %z "$partial")"
  builder="${BUILD_SCRIPT#"$ROOT"/}"
  checker="${CHECK_IDENTITY#"$ROOT"/}"
  repository="$(git -C "$ROOT" remote get-url origin 2>/dev/null | sed -E 's#(://)[^/@]*@#\1#' || true)"
  {
    echo "# Moteur $name : archive ditto du commit $short et son empreinte."
    echo "# Vérifier : scripts/treelab/package.sh --verify <cette fiche> ; sans le script, depuis ce dossier :"
    echo "#   shasum -a 256 -c $base.zip.sha256"
    echo "# Essayer son plan de signature, ad hoc : scripts/treelab/sign-engine.sh --apply $base.sign.tsv <app dépaquetée> - (liste à côté)."
    echo "ARCHIVE=$base.zip"
    echo "ARCHIVE_PATH=$zip"
    echo "SHA256=$sha"
    echo "SIZE=$size"
    echo "COMMIT=$commit"
    echo "REPOSITORY=${repository:-none}"
    echo "APP=$(basename "$app")"
    echo "NAME=$name"
    echo "VERSION=$version"
    echo "BUILD=$build"
    echo "BUNDLE_ID=$bundle_id"
    echo "SIGNATURE=${signature:-unsigned}"
    echo "SIGN_PLAN=$base.sign.tsv"
    echo "SIGN_PLAN_SHA256=$plan_sha"
    echo "BUILDER=$builder"
    echo "CHECKER=$checker"
    echo "BUILT_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "XCODE=$(xcrun xcodebuild -version 2>/dev/null | paste -sd ' ' - || echo unknown)"
    echo "MACOS=$(sw_vers -productVersion) ($(sw_vers -buildVersion))"
  } > "$sheet_partial"
  # Archive and fingerprint first, the sheet last: a sheet never names a half-written archive, and an
  # archive never stays without its sheet (PENDING, removed on exit until the sheet is in place).
  mv "$partial" "$zip"
  PENDING+=("$zip" "$zip.sha256")
  printf '%s  %s\n' "$sha" "$base.zip" > "$zip.sha256"
  # noclobber opens each new file exclusively; only a file this run created is removed on a failure.
  for f in "${plan_files[@]}"; do
    (set -C; cat "$TMP_ROOT/plan/$f" > "$DEST/$f") 2>/dev/null || die "cannot deposit $f, or already there (nothing deposited)"
    PENDING+=("$DEST/$f")
  done
  mv "$sheet_partial" "$sheet"
  PENDING=()
  if ! verify_sheet "$sheet"; then
    rm -f "$zip" "$zip.sha256" "$sheet"
    for f in "${plan_files[@]}"; do rm -f "$DEST/$f"; done
    die "the deposit does not verify (removed)"
  fi
  echo "ARCHIVE=$zip"
  echo "SHEET=$sheet"
  echo "SHA256=$sha"
  echo "COMMIT=$commit"
}

case "$MODE" in
  package) package_mode ;;
  verify) verify_mode ;;
  compare) compare_mode ;;
esac
