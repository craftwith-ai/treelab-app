#!/usr/bin/env bash
# Signs the Treelab engine with a Developer ID, inside out, and delivers a notarized copy of a deposited archive.
#
# Usage:
#   scripts/treelab/sign-engine.sh <app> <identity>
#     Signs <app> in place, the deepest code first and never with --deep: each nested app, framework, plugin and
#     loose Mach-O, then the app. Hardened runtime and an Apple timestamp everywhere. Entitlements by role: the app
#     gets scripts/treelab/treelab.entitlements; the Mach-O helpers of Contents/Resources/bin (and libexec) and the
#     apps of Contents/Library get cmux-helper.entitlements; everything else none. Removes the Cloud system extension
#     and Sparkle's XPC services first, as upstream does without a provisioning profile. Then checks the result:
#     codesign --verify --deep --strict, and on every Mach-O the same team, the hardened runtime and a timestamp.
#     <identity>: a "Developer ID Application: <name> (<team>)" name listed by
#     `security find-identity -v -p codesigning`, or "-" (ad hoc, for tests).
#   scripts/treelab/sign-engine.sh --deposit <sheet> <identity> --notary-profile <profile>
#     Checks the deposited archive again (package.sh --verify <sheet>), signs its app as is (never a rebuild),
#     notarizes it (notarytool submit --wait with the keychain profile, then its log: Accepted, no issue), staples
#     the ticket, has Gatekeeper judge a quarantined copy of the final archive (accepted, source=Notarized Developer
#     ID), then deposits next to the sheet <base>-developer-id.zip, .zip.sha256, .txt (its sheet) and .notary.json
#     (Apple's log), and verifies them with package.sh --verify. Never overwrites; nothing is left on a failure.
# Exit: 0 done, 1 a check failed (nothing deposited), 2 refused before any change (usage, no app, an identity missing
# from the keychain or not a Developer ID Application one, an entitlement that needs a provisioning profile, a
# deposit already there).
# Env: TREELAB_APP_ENTITLEMENTS replaces the app's entitlement file; TREELAB_SIGN_TIMESTAMP=none signs without a timestamp (tests); TREELAB_NOTARYTOOL, TREELAB_STAPLER and
# TREELAB_SPCTL replace xcrun notarytool, xcrun stapler and spctl.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
APP_ENTITLEMENTS="${TREELAB_APP_ENTITLEMENTS:-$HERE/treelab.entitlements}"
HELPER_ENTITLEMENTS="$ROOT/cmux-helper.entitlements"
PACKAGE="$HERE/package.sh"
REMOVE_SPARKLE_XPC="$ROOT/scripts/remove-sparkle-sandbox-xpc-services.sh"
SIGNER="$HERE/$(basename "${BASH_SOURCE[0]}")"
SIGNER="${SIGNER#"$ROOT"/}"
if [[ -n "${TREELAB_NOTARYTOOL:-}" ]]; then NOTARYTOOL=("$TREELAB_NOTARYTOOL"); else NOTARYTOOL=(xcrun notarytool); fi
if [[ -n "${TREELAB_STAPLER:-}" ]]; then STAPLER=("$TREELAB_STAPLER"); else STAPLER=(xcrun stapler); fi
if [[ -n "${TREELAB_SPCTL:-}" ]]; then SPCTL=("$TREELAB_SPCTL"); else SPCTL=(/usr/sbin/spctl); fi
TIMESTAMP=(--timestamp)
if [[ "${TREELAB_SIGN_TIMESTAMP:-}" == none ]]; then TIMESTAMP=(--timestamp=none); fi

usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; }
refuse() { echo "error: $*" >&2; exit 2; }
die() { echo "FAIL: $*" >&2; exit 1; }

MODE=sign
PROFILE=""
ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --deposit) MODE=deposit; shift ;;
    --notary-profile) [[ $# -ge 2 && -n "$2" ]] || refuse "--notary-profile needs a keychain profile"; PROFILE="$2"; shift 2 ;;
    -h | --help) usage; exit 0 ;;
    -) ARGS+=("$1"); shift ;;
    -*) refuse "unknown option $1 (see --help)" ;;
    *) ARGS+=("$1"); shift ;;
  esac
done
((${#ARGS[@]} == 2)) || refuse "expected <app> <identity>, or --deposit <sheet> <identity> --notary-profile <profile> (see --help)"
if [[ "$MODE" == deposit && -z "$PROFILE" ]]; then refuse "--deposit needs --notary-profile <profile>"; fi
if [[ "$MODE" == sign && -n "$PROFILE" ]]; then refuse "--notary-profile only goes with --deposit"; fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/treelab-sign.XXXXXX")"
# Files of a deposit not verified yet: removed if the script stops before the end.
PENDING=()
cleanup() {
  if ((${#PENDING[@]} > 0)); then rm -f "${PENDING[@]}" 2>/dev/null || true; fi
  rm -rf "$TMP"
}
trap cleanup EXIT

sheet_value() { sed -n "s/^$2=//p" "$1" | head -1; }
sha256_of() { shasum -a 256 "$1" | cut -c1-64; }

# --- refusals, before any change ------------------------------------------------------------------

check_identity() {
  [[ "$1" == - ]] && return 0
  # Only a Developer ID Application certificate can be notarized; an Apple Development one never is.
  [[ "$1" == "Developer ID Application: "* ]] ||
    refuse "signing identity '$1' is not a 'Developer ID Application: <name> (<team>)' name, nor - (ad hoc)"
  local list
  list="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  grep -qF "\"$1\"" <<< "$list" ||
    refuse "signing identity '$1' is not a valid identity of this keychain (security find-identity -v -p codesigning)"
}

# forbidden_keys <entitlements>: the keys that need a provisioning profile, or that notarization refuses.
forbidden_keys() {
  /usr/bin/python3 -I - "$1" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as handle:
    data = plistlib.load(handle)
if not isinstance(data, dict):
    sys.exit("not a dictionary")
needs_profile = {"com.apple.application-identifier", "application-identifier", "keychain-access-groups",
                 "com.apple.security.application-groups", "com.apple.security.get-task-allow"}
for key in sorted(data):
    if key in needs_profile or key.startswith("com.apple.developer."):
        print(key)
PY
}

check_entitlements() {
  local file keys
  for file in "$APP_ENTITLEMENTS" "$HELPER_ENTITLEMENTS"; do
    [[ -f "$file" ]] || refuse "entitlements not found: $file"
    keys="$(forbidden_keys "$file" 2>"$TMP/plist.err")" || refuse "cannot read entitlements $file: $(tail -1 "$TMP/plist.err")"
    [[ -z "$keys" ]] || refuse "$file asks for $(paste -sd ' ' - <<< "$keys"): these need a provisioning profile or block notarization"
  done
}

# --- signing ---------------------------------------------------------------------------------------

# macho_files <dir>: every Mach-O file under <dir>, links not followed, one per line.
macho_files() {
  find "$1" -type f -print0 | while IFS= read -r -d '' f; do
    case "$(/usr/bin/file -b "$f")" in Mach-O*) printf '%s\n' "$f" ;; esac
  done
}

# code_target <Mach-O>: the bundle whose main executable it is, or the file itself.
code_target() {
  local f="$1"
  if [[ "$f" =~ ^(.+\.(app|appex|bundle|plugin|xpc|systemextension))/Contents/MacOS/([^/]+)$ ]]; then
    local dir="${BASH_REMATCH[1]}" name="${BASH_REMATCH[3]}"
    if [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$dir/Contents/Info.plist" 2>/dev/null)" == "$name" ]]; then
      echo "$dir"; return
    fi
  elif [[ "$f" =~ ^(.+/([^/]+)\.framework)/Versions/[^/]+/([^/]+)$ || "$f" =~ ^(.+/([^/]+)\.framework)/([^/]+)$ ]]; then
    if [[ "${BASH_REMATCH[2]}" == "${BASH_REMATCH[3]}" ]]; then echo "${BASH_REMATCH[1]}"; return; fi
  fi
  echo "$f"
}

# entitlements_for <target> <app>: the entitlement file of its role, nothing for plain nested code.
entitlements_for() {
  local target="$1" app="$2" rest
  if [[ "$target" == "$app" ]]; then echo "$APP_ENTITLEMENTS"; return; fi
  for rest in "Contents/Resources/bin/" "Contents/Resources/libexec/" "Contents/Library/"; do
    if [[ "$target" == "$app/$rest"* && "${target#"$app/$rest"}" != */* ]]; then
      if [[ "$rest" != Contents/Library/ || "$target" == *.app ]]; then echo "$HELPER_ENTITLEMENTS"; fi
      return
    fi
  done
}

# sign_app <app> <identity>: removes what needs a profile, then signs every code target, deepest first.
sign_app() {
  local app="$1" identity="$2" target entitlements signed=0
  if [[ -d "$app/Contents/Library/SystemExtensions" ]]; then
    echo "==> removing Contents/Library/SystemExtensions (the Cloud tunnel needs a provisioning profile)"
    rm -rf "$app/Contents/Library/SystemExtensions"
  fi
  "$REMOVE_SPARKLE_XPC" "$app"
  macho_files "$app" > "$TMP/macho.list"
  [[ -s "$TMP/macho.list" ]] || die "no Mach-O in $app"
  # One target per bundle or loose Mach-O, the app last; deeper paths first so nested code is signed before
  # the code that seals it.
  while IFS= read -r target; do code_target "$target"; done < "$TMP/macho.list" |
    { grep -vxF "$app" || true; } | LC_ALL=C sort -u | awk -F/ '{ print NF "\t" $0 }' | LC_ALL=C sort -t "$(printf '\t')" -k1,1nr -k2 |
    cut -f2- > "$TMP/targets.list"
  echo "$app" >> "$TMP/targets.list"
  while IFS= read -r target; do
    entitlements="$(entitlements_for "$target" "$app")"
    local args=(--force --options runtime "${TIMESTAMP[@]}" --sign "$identity")
    if [[ -n "$entitlements" ]]; then args+=(--entitlements "$entitlements"); fi
    /usr/bin/codesign "${args[@]}" "$target" 2>"$TMP/codesign.err" ||
      die "codesign failed on ${target#"$app"/}: $(grep -v 'replacing existing signature' "$TMP/codesign.err" | head -2 | tr '\n' ' ')"
    signed=$((signed + 1))
  done < "$TMP/targets.list"
  echo "==> signed $signed code targets with ${identity}"
}

# verify_app <app> <identity>: strict verification, then team, runtime and timestamp on every Mach-O.
verify_app() {
  local app="$1" identity="$2" team want f rel info bad=() count=0
  /usr/bin/codesign --verify --deep --strict "$app" 2>"$TMP/verify.err" ||
    die "codesign --verify --deep --strict fails: $(head -3 "$TMP/verify.err" | tr '\n' ' ')"
  info="$(/usr/bin/codesign -dv --verbose=2 "$app" 2>&1)"
  team="$(sed -n 's/^TeamIdentifier=//p' <<< "$info")"
  want="$team"
  if [[ "$identity" == - ]]; then want="not set"
  elif [[ "$identity" =~ \(([A-Z0-9]{10})\)$ ]]; then want="${BASH_REMATCH[1]}"; fi
  [[ -n "$team" && "$team" == "$want" ]] || die "the app's team is '$team', the identity's is '$want'"
  if [[ "$identity" != - && "$team" == "not set" ]]; then die "the app carries no team"; fi
  if [[ "$identity" != - ]] && ! grep -qxF "Authority=$identity" <<< "$info"; then
    die "the app is not signed by '$identity': $(grep -m 1 '^Authority=' <<< "$info" || echo 'no Authority')"
  fi
  while IFS= read -r f; do
    rel="${f#"$app"/}"
    count=$((count + 1))
    info="$(/usr/bin/codesign -dv --verbose=2 "$f" 2>&1)" || { bad+=("$rel: not signed"); continue; }
    grep -qxF "TeamIdentifier=$team" <<< "$info" || bad+=("$rel: team")
    grep -q '^CodeDirectory.*flags=.*runtime' <<< "$info" || bad+=("$rel: hardened runtime")
    if [[ "${TIMESTAMP[0]}" == --timestamp ]] && ! grep -q '^Timestamp=' <<< "$info"; then bad+=("$rel: timestamp"); fi
  done < <(macho_files "$app")
  [[ ! -e "$app/Contents/Library/SystemExtensions" ]] || bad+=("Contents/Library/SystemExtensions still there")
  [[ -z "$(find "$app/Contents" -name XPCServices -path '*/Sparkle.framework/*' 2>/dev/null)" ]] || bad+=("Sparkle XPCServices still there")
  ((${#bad[@]} == 0)) || die "signature check failed: $(printf '%s; ' "${bad[@]}")"
  echo "SIGNED=$app"
  echo "MACHO=$count"
  echo "TEAM_ID=$team"
  VERIFIED_TEAM="$team"
  VERIFIED_MACHO="$count"
}

sign_mode() {
  local app="${ARGS[0]}" identity="${ARGS[1]}"
  [[ -d "$app" && -f "$app/Contents/Info.plist" ]] || refuse "no app bundle at $app"
  [[ -w "$app" ]] || refuse "cannot write to $app"
  check_identity "$identity"
  check_entitlements
  app="$(cd "$app" && pwd -P)"
  sign_app "$app" "$identity"
  verify_app "$app" "$identity"
}

# --- deposit ---------------------------------------------------------------------------------------

# json_field <file> <key>: the key of the JSON object in <file> (the last object line when there is other text);
# "" when absent or null, lists and objects as JSON.
json_field() {
  /usr/bin/python3 -I - "$1" "$2" <<'PY'
import json, sys
text = open(sys.argv[1], encoding="utf-8", errors="replace").read()
try:
    obj = json.loads(text)
except ValueError:
    obj = None
    for line in reversed(text.splitlines()):
        line = line.strip()
        if line.startswith("{"):
            try:
                obj = json.loads(line)
                break
            except ValueError:
                pass
value = obj.get(sys.argv[2]) if isinstance(obj, dict) else None
if value is None:
    print("")
elif isinstance(value, (list, dict)):
    print(json.dumps(value))
else:
    print(value)
PY
}

# gatekeeper <app>: 0 when spctl accepts it as notarized; its words in GATEKEEPER_SAID.
gatekeeper() {
  local out rc=0
  out="$("${SPCTL[@]}" -a -vv -t exec "$1" 2>&1)" || rc=$?
  # Its words without the scratch path it judged, on one line.
  GATEKEEPER_SAID="$(paste -sd ' ' - <<< "${out//"$1: "/}")"
  [[ "$rc" -eq 0 ]] && grep -q ': accepted$' <<< "$out" && grep -qx 'source=Notarized Developer ID' <<< "$out"
}

# quarantine <app>: marks the app and its content as downloaded, as a browser and Archive Utility do.
quarantine() {
  local value
  value="0081;$(printf '%x' "$(date +%s)");sign-engine;"
  find "$1" \( -type f -o -type d \) -print0 | xargs -0 xattr -w com.apple.quarantine "$value" ||
    die "cannot quarantine the copy of $(basename "$1") (nothing deposited)"
}

deposit_mode() {
  local sheet="${ARGS[0]}" identity="${ARGS[1]}"
  [[ -f "$sheet" ]] || refuse "no sheet at $sheet"
  local dir archive base out f
  dir="$(cd "$(dirname "$sheet")" && pwd -P)"
  sheet="$dir/$(basename "$sheet")"
  archive="$(sheet_value "$sheet" ARCHIVE)"
  [[ "$archive" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*\.zip$ ]] || refuse "ARCHIVE '$archive' of $sheet is not a plain .zip name"
  base="${archive%.zip}"
  [[ "$base" != *-developer-id ]] || refuse "$sheet is already a Developer ID deposit"
  out="$dir/$base-developer-id"
  for f in "$out.zip" "$out.zip.sha256" "$out.txt" "$out.notary.json"; do
    [[ ! -e "$f" ]] || refuse "already deposited, never overwritten: $f"
  done
  [[ -w "$dir" ]] || refuse "cannot write to $dir"
  check_identity "$identity"
  check_entitlements

  echo "==> Source deposit: package.sh --verify $sheet"
  "$PACKAGE" --verify "$sheet" > "$TMP/source.out" 2>&1 ||
    die "the source deposit does not verify (nothing deposited): $(grep -m 2 'FAIL' "$TMP/source.out" | tr '\n' ' ')"
  local app_name app source_sha
  source_sha="$(sheet_value "$sheet" SHA256)"
  app_name="$(sheet_value "$sheet" APP)"
  mkdir "$TMP/src"
  ditto -x -k "$dir/$archive" "$TMP/src" || die "ditto cannot unpack $archive (nothing deposited)"
  app="$TMP/src/$app_name"
  [[ -d "$app" ]] || die "$archive holds no $app_name (nothing deposited)"

  echo "==> Signing $app_name with $identity"
  sign_app "$app" "$identity"
  verify_app "$app" "$identity"

  echo "==> Notarization: notarytool submit --keychain-profile $PROFILE --wait"
  ditto -c -k --keepParent "$app" "$TMP/submit.zip" || die "ditto cannot archive the signed app (nothing deposited)"
  local rc=0 id status issues
  "${NOTARYTOOL[@]}" submit "$TMP/submit.zip" --keychain-profile "$PROFILE" --wait --output-format json \
    > "$TMP/submit.json" 2> "$TMP/submit.err" || rc=$?
  id="$(json_field "$TMP/submit.json" id)"
  status="$(json_field "$TMP/submit.json" status)"
  [[ "$id" =~ ^[0-9a-fA-F-]{36}$ ]] ||
    die "notarytool submit gave no submission id (rc $rc, nothing deposited): $(tail -3 "$TMP/submit.err" | tr '\n' ' ')"
  echo "NOTARY_SUBMISSION=$id"
  echo "NOTARY_STATUS=$status"
  "${NOTARYTOOL[@]}" log "$id" --keychain-profile "$PROFILE" "$TMP/notary.json" > /dev/null 2> "$TMP/log.err" ||
    die "notarytool log $id failed (nothing deposited): $(tail -2 "$TMP/log.err" | tr '\n' ' ')"
  issues="$(json_field "$TMP/notary.json" issues)"
  if [[ "$status" != Accepted ]]; then
    echo "Apple's log of $id:" >&2; cat "$TMP/notary.json" >&2
    die "notarization status is '$status', not Accepted (nothing deposited)"
  fi
  [[ "$(json_field "$TMP/notary.json" status)" == Accepted ]] || die "the notary log of $id does not say Accepted (nothing deposited)"
  [[ -z "$issues" || "$issues" == "[]" ]] || die "the notary log of $id lists issues (nothing deposited): $issues"

  echo "==> Stapling the ticket"
  "${STAPLER[@]}" staple "$app" > "$TMP/staple.out" 2>&1 || die "stapler staple failed (nothing deposited): $(tail -2 "$TMP/staple.out" | tr '\n' ' ')"
  "${STAPLER[@]}" validate "$app" > "$TMP/staple.out" 2>&1 ||
    die "the stapled ticket does not validate (nothing deposited): $(tail -2 "$TMP/staple.out" | tr '\n' ' ')"
  ditto -c -k --keepParent "$app" "$TMP/final.zip" || die "ditto cannot archive the stapled app (nothing deposited)"

  echo "==> Gatekeeper on a quarantined copy of the final archive"
  mkdir "$TMP/gatekeeper"
  ditto -x -k "$TMP/final.zip" "$TMP/gatekeeper" || die "ditto cannot unpack the final archive (nothing deposited)"
  quarantine "$TMP/gatekeeper/$app_name"
  gatekeeper "$TMP/gatekeeper/$app_name" || die "Gatekeeper refuses the notarized app (nothing deposited): $GATEKEEPER_SAID"
  echo "GATEKEEPER=$GATEKEEPER_SAID"

  local sha size authority
  sha="$(sha256_of "$TMP/final.zip")"
  size="$(stat -f %z "$TMP/final.zip")"
  # The first Authority is the signing certificate; codesign prints it only from --verbose=2 on.
  authority="$(/usr/bin/codesign -dv --verbose=2 "$app" 2>&1 || true)"
  authority="$(sed -n 's/^Authority=//p' <<< "$authority" | head -1)"
  [[ -n "$authority" ]] || authority=adhoc
  {
    echo "# Moteur $(sheet_value "$sheet" NAME) signé Developer ID et notarisé : l'app de $archive signée telle quelle."
    echo "# Vérifier : scripts/treelab/package.sh --verify <cette fiche> ; sans le script, depuis ce dossier :"
    echo "#   shasum -a 256 -c $base-developer-id.zip.sha256 ; puis sur l'app dépaquetée : spctl -a -vv -t exec $app_name"
    echo "ARCHIVE=$base-developer-id.zip"
    echo "ARCHIVE_PATH=$out.zip"
    echo "SHA256=$sha"
    echo "SIZE=$size"
    for f in COMMIT REPOSITORY; do echo "$f=$(sheet_value "$sheet" "$f")"; done
    echo "APP=$app_name"
    for f in NAME VERSION BUILD BUNDLE_ID; do echo "$f=$(sheet_value "$sheet" "$f")"; done
    echo "SIGNATURE=$authority"
    echo "TEAM_ID=$VERIFIED_TEAM"
    echo "IDENTITY=$identity"
    echo "SIGNER=$SIGNER"
    echo "ENTITLEMENTS=${APP_ENTITLEMENTS#"$ROOT"/}"
    echo "MACHO=$VERIFIED_MACHO"
    echo "NOTARIZATION=Accepted"
    echo "NOTARY_SUBMISSION=$id"
    echo "NOTARY_PROFILE=$PROFILE"
    echo "NOTARY_LOG=$base-developer-id.notary.json"
    echo "STAPLED=yes"
    echo "GATEKEEPER=$GATEKEEPER_SAID"
    echo "SOURCE_ARCHIVE=$archive"
    echo "SOURCE_SHA256=$source_sha"
    echo "SOURCE_SHEET=$(basename "$sheet")"
    echo "SIGNED_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "MACOS=$(sw_vers -productVersion) ($(sw_vers -buildVersion))"
  } > "$TMP/sheet.txt"

  # Archive, fingerprint and log first, the sheet last; everything removed until package.sh verifies it.
  for f in "$out.zip" "$out.zip.sha256" "$out.txt" "$out.notary.json"; do
    [[ ! -e "$f" ]] || refuse "already deposited meanwhile, never overwritten: $f"
  done
  local partial="$dir/.$base-developer-id.zip.partial"
  PENDING=("$partial" "$out.zip" "$out.zip.sha256" "$out.notary.json" "$out.txt")
  cp "$TMP/final.zip" "$partial"
  [[ "$(sha256_of "$partial")" == "$sha" ]] || die "the copied archive does not match (nothing deposited)"
  mv "$partial" "$out.zip"
  printf '%s  %s\n' "$sha" "$base-developer-id.zip" > "$out.zip.sha256"
  cp "$TMP/notary.json" "$out.notary.json"
  cp "$TMP/sheet.txt" "$out.txt"
  "$PACKAGE" --verify "$out.txt" > "$TMP/deposit.out" 2>&1 ||
    die "the deposit does not verify, removed: $(grep -m 2 'FAIL' "$TMP/deposit.out" | tr '\n' ' ')"
  PENDING=()
  echo "ARCHIVE=$out.zip"
  echo "SHEET=$out.txt"
  echo "SHA256=$sha"
}

case "$MODE" in
  sign) sign_mode ;;
  deposit) deposit_mode ;;
esac
