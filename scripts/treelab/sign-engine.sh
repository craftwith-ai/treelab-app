#!/usr/bin/env bash
# Signs the Treelab engine by its signing plan, inside out, and delivers a notarized copy of the commit it builds.
#
# Usage:
#   scripts/treelab/sign-engine.sh <app> -
#     Signs <app> in place, ad hoc, by its signing plan, the one --plan writes and --apply applies (one source): what
#     needs a provisioning profile removed first, as upstream does (the Cloud system extension, Sparkle's XPC
#     services), then each code target, the deepest first and never with --deep: nested apps, frameworks, plugins and
#     loose Mach-O files, then the app. Hardened runtime everywhere. Entitlements: the app gets
#     scripts/treelab/treelab-adhoc.entitlements (treelab.entitlements plus what an ad hoc app needs to load the
#     libraries it embeds), everything else none. Then checks the result: codesign --verify --deep --strict, the
#     removed paths gone, and on every Mach-O the same team, the hardened runtime and the expected entitlements.
#     Ad hoc only: --deposit alone signs with an identity.
#   scripts/treelab/sign-engine.sh --check <app>
#     Checks a signed app without touching it, as the signature above does: the ad hoc entitlements on an ad hoc app,
#     treelab.entitlements on one signed by a team.
#   scripts/treelab/sign-engine.sh --plan <app> <dir> <base>
#     Writes the signing plan of <app> without touching it: <dir>/<base>.sign.tsv and the entitlement list it names,
#     <base>.entitlements-app.plist (a byte for byte copy of treelab.entitlements). One line per path, tab-separated,
#     "." being the app: "<path> remove", then "<path> sign -" or "<path> sign <list> <sha256>", the deepest code
#     first, the app last; "#" lines comment it. Never overwrites.
#     Prints SIGN_PLAN=<plan> and SIGN_PLAN_SHA256=<its sha256>.
#   scripts/treelab/sign-engine.sh --apply <plan> <app> -
#     Checks the plan against <app> before any change: every line well formed; every path "." or relative, inside
#     the app without a link above it, present and listed once; every list a plain .plist name next to the plan, with the sha256 its line
#     gives and no entitlement that needs a provisioning profile; every code target of the app (outside the removed
#     paths) signed exactly once, after the code it holds. Then removes, signs line by line, ad hoc, and checks the
#     result as the ordinary signature does, the expected entitlements being the plan's.
#   scripts/treelab/sign-engine.sh --deposit <identity> --notary-profile <profile> [--dest <dir>]
#     Builds the clean commit itself (package.sh, in private folders: nothing already built or deposited is read), signs
#     the app by its signing plan with treelab.entitlements and an Apple timestamp, checks it as above, notarizes it
#     (notarytool submit --wait with the keychain profile, then its log: Accepted, no issue), staples the ticket, has
#     Gatekeeper judge a quarantined copy of the final archive (accepted, source=Notarized Developer ID), then deposits
#     in <dir> (default ~/LAB/echanges/moteur) <Name>-<version>-<build>-<commit12>-developer-id.zip, .zip.sha256, .txt
#     (its sheet) and .notary.json (Apple's log), and verifies them with package.sh --verify. Never overwrites;
#     nothing is left on a failure.
#     <identity>: a "Developer ID Application: <name> (<team>)" name listed by
#     `security find-identity -v -p codesigning`, or "-" (ad hoc, for tests).
# Exit: 0 done, 1 a check failed (nothing deposited), 2 refused before any change (usage, no app, an identity given
# without --deposit, missing from the keychain or not a Developer ID Application one, a changed tree, an entitlement
# that needs a provisioning profile, a deposit or a plan already there, a plan that does not match the app).
# Env: TREELAB_APP_ENTITLEMENTS replaces the app's entitlement file (ad hoc only; --check ignores it);
# TREELAB_SIGN_TIMESTAMP=none signs without a timestamp (tests); TREELAB_NOTARYTOOL, TREELAB_STAPLER and
# TREELAB_SPCTL replace xcrun notarytool, xcrun stapler and spctl. With an identity, --deposit ignores the stand-ins
# package.sh takes for the build, its check and the signer.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
TEAM_LIST="$HERE/treelab.entitlements"
ADHOC_LIST="$HERE/treelab-adhoc.entitlements"
APP_ENTITLEMENTS="${TREELAB_APP_ENTITLEMENTS:-$TEAM_LIST}"
ADHOC_ENTITLEMENTS="${TREELAB_APP_ENTITLEMENTS:-$ADHOC_LIST}"
PACKAGE="$HERE/package.sh"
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
DEST=""
ARGS=()
# set_mode <mode>: one mode per run.
set_mode() { [[ "$MODE" == sign ]] || refuse "one mode at a time: --$MODE and --$1 (see --help)"; MODE="$1"; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --deposit) set_mode deposit; shift ;;
    --plan) set_mode plan; shift ;;
    --apply) set_mode apply; shift ;;
    --check) set_mode check; shift ;;
    --dest) [[ $# -ge 2 && -n "$2" ]] || refuse "--dest needs a folder"; DEST="$2"; shift 2 ;;
    --notary-profile) [[ $# -ge 2 && -n "$2" ]] || refuse "--notary-profile needs a keychain profile"; PROFILE="$2"; shift 2 ;;
    -h | --help) usage; exit 0 ;;
    -) ARGS+=("$1"); shift ;;
    -*) refuse "unknown option $1 (see --help)" ;;
    *) ARGS+=("$1"); shift ;;
  esac
done
case "$MODE" in
  sign) ((${#ARGS[@]} == 2)) || refuse "expected <app> - (see --help)" ;;
  check) ((${#ARGS[@]} == 1)) || refuse "expected --check <app> (see --help)" ;;
  deposit) ((${#ARGS[@]} == 1)) || refuse "expected --deposit <identity> --notary-profile <profile> [--dest <dir>] (see --help)" ;;
  plan) ((${#ARGS[@]} == 3)) || refuse "expected --plan <app> <dir> <base> (see --help)" ;;
  apply) ((${#ARGS[@]} == 3)) || refuse "expected --apply <plan> <app> - (see --help)" ;;
esac
if [[ "$MODE" == deposit && -z "$PROFILE" ]]; then refuse "--deposit needs --notary-profile <profile>"; fi
if [[ "$MODE" != deposit && -n "$PROFILE" ]]; then refuse "--notary-profile only goes with --deposit"; fi
if [[ "$MODE" != deposit && -n "$DEST" ]]; then refuse "--dest only goes with --deposit"; fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/treelab-sign.XXXXXX")"
TMP="$(cd "$TMP" && pwd -P)"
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

# check_identity <identity>: refuses one that cannot sign for notarization; an ad hoc signature carries no timestamp.
check_identity() {
  if [[ "$1" == - ]]; then TIMESTAMP=(--timestamp=none); return 0; fi
  # Only a Developer ID Application certificate can be notarized; an Apple Development one never is.
  [[ "$1" == "Developer ID Application: "* ]] ||
    refuse "signing identity '$1' is not a 'Developer ID Application: <name> (<team>)' name, nor - (ad hoc)"
  local list
  list="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  grep -qF "\"$1\"" <<< "$list" ||
    refuse "signing identity '$1' is not a valid identity of this keychain (security find-identity -v -p codesigning)"
}

# adhoc_only <identity>: an app or a plan given to this script is signed ad hoc only; an identity signs what this very
# run built.
adhoc_only() {
  [[ "$1" == - ]] || refuse "'$1' only signs an app built by the same run: use --deposit, or - (ad hoc) to try"
  TIMESTAMP=(--timestamp=none)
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

# check_entitlements <file…>: refuses an entitlement file that is missing, or that cannot be signed with.
check_entitlements() {
  local file keys
  for file in "$@"; do
    [[ -f "$file" ]] || refuse "entitlements not found: $file"
    keys="$(forbidden_keys "$file" 2>"$TMP/plist.err")" || refuse "cannot read entitlements $file: $(tail -1 "$TMP/plist.err")"
    [[ -z "$keys" ]] || refuse "$file asks for $(paste -sd ' ' - <<< "$keys"): these need a provisioning profile or block notarization"
  done
}

# --- signing ---------------------------------------------------------------------------------------

# macho_files <dir>: every Mach-O file under <dir>, links not followed, one per line (one file run per batch of paths;
# the extra "(for architecture …)" lines of a universal binary carry no separator and are skipped).
macho_files() {
  find "$1" -type f -print0 | xargs -0 /usr/bin/file -N -0 -- | tr '\0' '\001' |
    awk -F '\001' 'NF == 2 { d = $2; sub(/^: */, "", d); if (d ~ /^Mach-O/) print $1 }'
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

# relative_to <app>: the paths read on stdin made relative to <app> ("." for the app itself); others dropped.
relative_to() {
  APP="$1" awk '{ a = ENVIRON["APP"]; if ($0 == a) print "."; else if (index($0, a "/") == 1) print substr($0, length(a) + 2) }'
}

# removals <app>: what signing without a provisioning profile takes away, as upstream does, relative to <app>: the
# Cloud system extension, then Sparkle's XPC services (links first, then folders).
removals() {
  local app="$1" fw="$1/Contents/Frameworks/Sparkle.framework"
  if [[ -e "$app/Contents/Library/SystemExtensions" || -L "$app/Contents/Library/SystemExtensions" ]]; then
    echo Contents/Library/SystemExtensions
  fi
  [[ -d "$fw" ]] || return 0
  {
    find "$fw" -path '*/XPCServices' -type l | LC_ALL=C sort
    find "$fw" -path '*/XPCServices' -type d -prune | LC_ALL=C sort
  } | relative_to "$app"
}

# code_targets <app> <removals file>: the code to sign, relative to <app>, nothing under a removed path: the code
# target of each Mach-O (a folder without code is left to the seal of the code that holds it), the deepest first,
# then in C order, the app "." last.
code_targets() {
  local app="$1" f
  macho_files "$app" | while IFS= read -r f; do code_target "$f"; done | relative_to "$app" |
    GONE="$(cat "$2")" awk 'BEGIN { n = split(ENVIRON["GONE"], gone, "\n") }
      $0 == "." { next }
      { for (i = 1; i <= n; i++) if (gone[i] != "" && ($0 == gone[i] || index($0, gone[i] "/") == 1)) next; print }' |
    LC_ALL=C sort -u | awk -F/ '{ print NF "\t" $0 }' | LC_ALL=C sort -t "$(printf '\t')" -k1,1nr -k2 | cut -f2-
  echo .
}

# plan_header <base>: the plan's comment lines, in French, for whoever applies it without this script.
plan_header() {
  cat <<HEADER
# Plan de signature du moteur $1, écrit par scripts/treelab/sign-engine.sh --plan ; l'app n'y est pas encore signée.
# Format : une ligne par chemin, champs séparés par une tabulation ; « . » est l'app, les autres chemins lui sont relatifs.
#   <chemin> remove                  : à retirer avant toute signature (rm -rf) ;
#   <chemin> sign -                  : à signer sans droits ;
#   <chemin> sign <liste> <sha256>   : à signer avec la liste de droits posée à côté de ce plan, d'empreinte <sha256>.
# Ordre : tous les retraits, puis les signatures dans l'ordre des lignes, du code le plus profond à l'app, en dernier.
# Chaque signature : codesign --force --options runtime --timestamp [--entitlements <liste>] --sign <identité> <chemin>,
#   jamais --deep (sans horodatage pour l'identité ad hoc « - »).
# Choix : l'extension système du tunnel Cloud et les services XPC de Sparkle demandent un profil de provisionnement,
#   donc retirés ; liste « app » sur l'app ; aucun droit ailleurs.
# Essayer, ad hoc : scripts/treelab/sign-engine.sh --apply <plan> <app> - (contrôle tout avant de toucher l'app).
HEADER
}

# write_plan <app> <dir> <base>: writes <dir>/<base>.sign.tsv and the app's entitlement list, the plan last; never
# overwrites, nothing left on a failure. The written plan in WRITTEN_PLAN.
write_plan() {
  local app="$1" dir="$2" base="$3" plan f rel list
  [[ "$base" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || refuse "the plan's base '$base' is not a plain name"
  [[ -d "$dir" && -w "$dir" ]] || refuse "cannot write to $dir"
  dir="$(cd "$dir" && pwd -P)"
  [[ "$dir" != "$app" && "$dir" != "$app"/* ]] || refuse "the plan of $app cannot be written inside it"
  plan="$dir/$base.sign.tsv"
  list="$dir/$base.entitlements-app.plist"
  for f in "$plan" "$list"; do
    [[ ! -e "$f" && ! -L "$f" ]] || refuse "already written, never overwritten: $f"
  done
  [[ -z "$(find "$app" \( -name $'*\n*' -o -name $'*\t*' \) -print -quit)" ]] ||
    refuse "a path of $app holds a tab or a line break: a plan cannot name it"
  removals "$app" > "$TMP/plan.removals"
  code_targets "$app" "$TMP/plan.removals" > "$TMP/plan.targets"
  plan_header "$base" > "$TMP/plan.tsv"
  while IFS= read -r rel; do printf '%s\tremove\n' "$rel"; done < "$TMP/plan.removals" >> "$TMP/plan.tsv"
  while IFS= read -r rel; do
    if [[ "$rel" != . ]]; then printf '%s\tsign\t-\n' "$rel"; continue; fi
    printf '.\tsign\t%s\t%s\n' "$(basename "$list")" "$(sha256_of "$APP_ENTITLEMENTS")"
  done < "$TMP/plan.targets" >> "$TMP/plan.tsv"
  # The list first, the plan last; noclobber opens each new file exclusively, and only a file this run created is
  # removed on a failure (another run's file is never touched).
  (set -C; cat "$APP_ENTITLEMENTS" > "$list") 2>/dev/null || refuse "already written meanwhile, never overwritten: $list"
  PENDING+=("$list")
  cmp -s "$APP_ENTITLEMENTS" "$list" || die "the copy of $APP_ENTITLEMENTS does not match it (nothing written)"
  (set -C; cat "$TMP/plan.tsv" > "$plan") 2>/dev/null || refuse "already written meanwhile, never overwritten: $plan"
  PENDING=()
  WRITTEN_PLAN="$plan"
}

# plan_refuse <plan> <line> <message>: a plan that cannot be applied, refused before any change.
plan_refuse() { refuse "signing plan $1, line $2: $3"; }

# read_plan <plan> <app>: checks every line of the plan against <app> without changing anything; REMOVES,
# SIGN_PATHS and SIGN_LISTS (the list's path, or "-") hold what to apply.
read_plan() {
  local plan="$1" app dir n action path list sha keys phys done_lists="" i missing extra
  [[ -f "$plan" ]] || refuse "no signing plan at $plan"
  app="$(cd "$2" && pwd -P)"
  dir="$(cd "$(dirname "$plan")" && pwd -P)"
  REMOVES=(); SIGN_PATHS=(); SIGN_LISTS=()
  # One record per line that is not a comment: its number, its action, path, list and sha256 ("-" when none); a
  # malformed line ends the records with "bad". No field is empty, so read splits on tabs safely.
  awk -F '\t' -v OFS='\t' '/^#/ { next }
    { ok = NF >= 2; for (i = 1; i <= NF; i++) if ($i == "") ok = 0 }
    ok && NF == 2 && $2 == "remove" { print FNR, "remove", $1, "-", "-"; next }
    ok && NF == 3 && $2 == "sign" && $3 == "-" { print FNR, "sign", $1, "-", "-"; next }
    ok && NF == 4 && $2 == "sign" && $3 != "-" { print FNR, "sign", $1, $3, $4; next }
    { print FNR, "bad", "-", "-", "-"; exit }' "$plan" > "$TMP/plan.rows"
  while IFS=$'\t' read -r n action path list sha; do
    [[ "$action" != bad ]] ||
      plan_refuse "$plan" "$n" "expected '<path> remove', '<path> sign -' or '<path> sign <list> <sha256>', tab-separated"
    if [[ "$path" == . ]]; then
      [[ "$action" == sign ]] || plan_refuse "$plan" "$n" "the app itself cannot be removed"
    else
      [[ "/$path/" != *//* && "/$path/" != */./* && "/$path/" != */../* ]] ||
        plan_refuse "$plan" "$n" "$path leaves the app: a path is \".\" or relative, without an empty, \".\" or \"..\" part"
      phys="$(cd "$app/$(dirname "$path")" 2>/dev/null && pwd -P)" ||
        plan_refuse "$plan" "$n" "$path does not exist in $app"
      # No link above the path: a remove or a signature through a link would reach another path than the one checked.
      [[ "$phys" == "$app/$(dirname "$path")" || ("$phys" == "$app" && "$(dirname "$path")" == .) ]] ||
        plan_refuse "$plan" "$n" "$path goes through a link (to $phys): a plan names each path without a link above it"
      [[ -e "$app/$path" || -L "$app/$path" ]] || plan_refuse "$plan" "$n" "$path does not exist in $app"
    fi
    for i in ${REMOVES[@]+"${REMOVES[@]}"} ${SIGN_PATHS[@]+"${SIGN_PATHS[@]}"}; do
      [[ "$i" != "$path" ]] || plan_refuse "$plan" "$n" "$path is listed twice"
    done
    if [[ "$action" == remove ]]; then REMOVES+=("$path"); continue; fi
    if [[ "$list" != - ]]; then
      [[ "$list" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*\.plist$ ]] ||
        plan_refuse "$plan" "$n" "the list '$list' is not a plain .plist name next to the plan"
      [[ -f "$dir/$list" ]] || plan_refuse "$plan" "$n" "the list $list is missing next to the plan"
      [[ "$(sha256_of "$dir/$list")" == "$sha" ]] ||
        plan_refuse "$plan" "$n" "the sha256 of $list is $(sha256_of "$dir/$list"), the plan says $sha"
      if [[ "$done_lists" != *"/$list/"* ]]; then
        keys="$(forbidden_keys "$dir/$list" 2>"$TMP/plist.err")" ||
          plan_refuse "$plan" "$n" "cannot read the list $list: $(tail -1 "$TMP/plist.err")"
        [[ -z "$keys" ]] || plan_refuse "$plan" "$n" \
          "the list $list asks for $(paste -sd ' ' - <<< "$keys"): these need a provisioning profile or block notarization"
        done_lists+="/$list/"
      fi
      list="$dir/$list"
    fi
    for i in ${SIGN_PATHS[@]+"${SIGN_PATHS[@]}"}; do
      if [[ "$i" == . || "$path" == "$i"/* ]]; then
        plan_refuse "$plan" "$n" "$path is signed after $i, which holds it: nested code is signed first"
      fi
    done
    SIGN_PATHS+=("$path"); SIGN_LISTS+=("$list")
  done < "$TMP/plan.rows"
  # Every code target outside the removed paths is signed, and nothing else.
  printf '%s\n' ${REMOVES[@]+"${REMOVES[@]}"} > "$TMP/plan.removed"
  code_targets "$app" "$TMP/plan.removed" | LC_ALL=C sort > "$TMP/plan.code"
  printf '%s\n' ${SIGN_PATHS[@]+"${SIGN_PATHS[@]}"} | sed '/^$/d' | LC_ALL=C sort > "$TMP/plan.signed"
  missing="$(LC_ALL=C comm -23 "$TMP/plan.code" "$TMP/plan.signed" | paste -sd ';' -)"
  extra="$(LC_ALL=C comm -13 "$TMP/plan.code" "$TMP/plan.signed" | paste -sd ';' -)"
  [[ -z "$missing" ]] || refuse "signing plan $plan: code of the app not in the plan: ${missing//;/; }"
  [[ -z "$extra" ]] || refuse "signing plan $plan: signed by the plan but not code (or under a removed path): ${extra//;/; }"
}

# apply_plan <app> <identity>: removes, then signs each target of the plan read by read_plan, in its order.
apply_plan() {
  local app="$1" identity="$2" i target args
  for i in ${REMOVES[@]+"${REMOVES[@]}"}; do
    echo "==> removing $i"
    rm -rf "${app:?}/$i"
  done
  for ((i = 0; i < ${#SIGN_PATHS[@]}; i++)); do
    target="$app"
    if [[ "${SIGN_PATHS[i]}" != . ]]; then target="$app/${SIGN_PATHS[i]}"; fi
    args=(--force --options runtime "${TIMESTAMP[@]}" --sign "$identity")
    if [[ "${SIGN_LISTS[i]}" != - ]]; then args+=(--entitlements "${SIGN_LISTS[i]}"); fi
    /usr/bin/codesign "${args[@]}" "$target" 2>"$TMP/codesign.err" ||
      die "codesign failed on ${SIGN_PATHS[i]}: $(grep -v 'replacing existing signature' "$TMP/codesign.err" | head -2 | tr '\n' ' ')"
  done
  echo "==> signed ${#SIGN_PATHS[@]} code targets with ${identity}"
}

# expected_list <path>: the entitlement file of a code target in SIGN_PATHS and SIGN_LISTS, or "-" (none).
expected_list() {
  local i
  for ((i = 0; i < ${#SIGN_PATHS[@]}; i++)); do
    if [[ "${SIGN_PATHS[i]}" == "$1" ]]; then echo "${SIGN_LISTS[i]}"; return; fi
  done
  echo -
}

# wrong_rights <rows>: "<path>: entitlements …" for each "<path><TAB><entitlements read><TAB><list expected, or ->"
# line whose entitlements are not exactly the expected ones; an empty file holds none.
wrong_rights() {
  /usr/bin/python3 -I - "$1" <<'PY'
import plistlib, sys

def rights(path):
    if path == "-":
        return {}
    with open(path, "rb") as handle:
        data = handle.read()
    return plistlib.loads(data) if data.strip() else {}

with open(sys.argv[1], encoding="utf-8", errors="surrogateescape") as rows:
    for row in rows:
        path, read, expected = row.rstrip("\n").split("\t")
        have, want = rights(read), rights(expected)
        words = [f"{word} {key}" for word, keys in (
            ("unexpected", have.keys() - want.keys()), ("missing", want.keys() - have.keys()),
            ("changed", {key for key in have.keys() & want.keys() if have[key] != want[key]})) for key in sorted(keys)]
        if words:
            print(f"{path}: entitlements {', '.join(words)}")
PY
}

# verify_app <app> <identity> <label>: strict verification, then team, runtime, timestamp and entitlements (those of
# SIGN_LISTS) on every Mach-O, and the paths of REMOVES gone; the app printed as <label>=. An empty identity accepts
# the team that signed the app.
verify_app() {
  local app="$1" identity="$2" label="$3" team want f rel target info line bad=() count=0 main=0
  mkdir "$TMP/rights"; : > "$TMP/rights/rows"
  macho_files "$app" > "$TMP/rights/code" || die "cannot list the code of $app"
  /usr/bin/codesign --verify --deep --strict "$app" 2>"$TMP/verify.err" ||
    die "codesign --verify --deep --strict fails: $(head -3 "$TMP/verify.err" | tr '\n' ' ')"
  info="$(/usr/bin/codesign -dv --verbose=2 "$app" 2>&1)"
  team="$(sed -n 's/^TeamIdentifier=//p' <<< "$info")"
  want="$team"
  if [[ "$identity" == - ]]; then want="not set"
  elif [[ "$identity" =~ \(([A-Z0-9]{10})\)$ ]]; then want="${BASH_REMATCH[1]}"; fi
  [[ -n "$team" && "$team" == "$want" ]] || die "the app's team is '$team', the identity's is '$want'"
  if [[ "$identity" != - && "$team" == "not set" ]]; then die "the app carries no team"; fi
  if [[ -n "$identity" && "$identity" != - ]] && ! grep -qxF "Authority=$identity" <<< "$info"; then
    die "the app is not signed by '$identity': $(grep -m 1 '^Authority=' <<< "$info" || echo 'no Authority')"
  fi
  while IFS= read -r f; do
    rel="${f#"$app"/}"
    count=$((count + 1))
    info="$(/usr/bin/codesign -dv --verbose=2 "$f" 2>&1)" || { bad+=("$rel: not signed"); continue; }
    grep -qxF "TeamIdentifier=$team" <<< "$info" || bad+=("$rel: team")
    grep -q '^CodeDirectory.*flags=.*runtime' <<< "$info" || bad+=("$rel: hardened runtime")
    if [[ "${TIMESTAMP[0]}" == --timestamp ]] && ! grep -q '^Timestamp=' <<< "$info"; then bad+=("$rel: timestamp"); fi
    if ! /usr/bin/codesign -d --entitlements - --xml "$f" > "$TMP/rights/$count.plist" 2>/dev/null; then
      bad+=("$rel: entitlements unreadable"); continue
    fi
    target="$(code_target "$f" | relative_to "$app")"
    if [[ "$target" == . ]]; then main=1; fi
    printf '%s\t%s\t%s\n' "$rel" "$TMP/rights/$count.plist" "$(expected_list "$target")" >> "$TMP/rights/rows"
  done < "$TMP/rights/code"
  [[ "$main" -eq 1 ]] ||
    bad+=("Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Contents/Info.plist" 2>/dev/null || true): not code that could be checked")
  wrong_rights "$TMP/rights/rows" > "$TMP/rights/wrong" 2>"$TMP/rights/err" ||
    die "cannot compare the entitlements of $app: $(tail -1 "$TMP/rights/err")"
  while IFS= read -r line; do bad+=("$line"); done < "$TMP/rights/wrong"
  for rel in ${REMOVES[@]+"${REMOVES[@]}"}; do
    [[ ! -e "$app/$rel" && ! -L "$app/$rel" ]] || bad+=("$rel still there")
  done
  ((${#bad[@]} == 0)) || die "signature check failed: $(printf '%s; ' "${bad[@]}")"
  echo "$label=$app"
  echo "MACHO=$count"
  echo "TEAM_ID=$team"
  VERIFIED_TEAM="$team"
  VERIFIED_MACHO="$count"
}

sign_mode() {
  local app="${ARGS[0]}" identity="${ARGS[1]}"
  adhoc_only "$identity"
  [[ -d "$app" && -f "$app/Contents/Info.plist" ]] || refuse "no app bundle at $app"
  [[ -w "$app" ]] || refuse "cannot write to $app"
  check_entitlements "$APP_ENTITLEMENTS" "$ADHOC_ENTITLEMENTS"
  app="$(cd "$app" && pwd -P)"
  mkdir "$TMP/own-plan"
  write_plan "$app" "$TMP/own-plan" engine
  read_plan "$WRITTEN_PLAN" "$app"
  # The plan is the team's; the app, its last line, gets the ad hoc entitlements.
  SIGN_LISTS[${#SIGN_LISTS[@]} - 1]="$ADHOC_ENTITLEMENTS"
  apply_plan "$app" "$identity"
  verify_app "$app" "$identity" SIGNED
}

check_mode() {
  local app="${ARGS[0]}" identity=- list="$ADHOC_LIST" info rel
  [[ -d "$app" && -f "$app/Contents/Info.plist" ]] || refuse "no app bundle at $app"
  app="$(cd "$app" && pwd -P)"
  info="$(/usr/bin/codesign -dv "$app" 2>&1 || true)"
  if grep -qE '^TeamIdentifier=[A-Z0-9]{10}$' <<< "$info"; then identity=""; list="$TEAM_LIST"; fi
  check_entitlements "$list"
  REMOVES=(); SIGN_PATHS=(.); SIGN_LISTS=("$list")
  removals "$app" > "$TMP/check.removals"
  while IFS= read -r rel; do REMOVES+=("$rel"); done < "$TMP/check.removals"
  TIMESTAMP=(--timestamp=none)
  verify_app "$app" "$identity" CHECKED
}

plan_mode() {
  local app="${ARGS[0]}" dir="${ARGS[1]}" base="${ARGS[2]}"
  [[ -d "$app" && -f "$app/Contents/Info.plist" ]] || refuse "no app bundle at $app"
  check_entitlements "$APP_ENTITLEMENTS"
  app="$(cd "$app" && pwd -P)"
  write_plan "$app" "$dir" "$base"
  echo "SIGN_PLAN=$WRITTEN_PLAN"
  echo "SIGN_PLAN_SHA256=$(sha256_of "$WRITTEN_PLAN")"
}

apply_mode() {
  local plan="${ARGS[0]}" app="${ARGS[1]}" identity="${ARGS[2]}"
  adhoc_only "$identity"
  [[ -d "$app" && -f "$app/Contents/Info.plist" ]] || refuse "no app bundle at $app"
  [[ -w "$app" ]] || refuse "cannot write to $app"
  app="$(cd "$app" && pwd -P)"
  read_plan "$plan" "$app"
  apply_plan "$app" "$identity"
  verify_app "$app" "$identity" SIGNED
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
  local identity="${ARGS[0]}" dir="${DEST:-$HOME/LAB/echanges/moteur}" commit base out f rc=0 stand_ins=()
  check_identity "$identity"
  if [[ "$identity" != - ]]; then
    [[ -z "${TREELAB_APP_ENTITLEMENTS:-}" ]] ||
      refuse "TREELAB_APP_ENTITLEMENTS replaces the app's entitlements: never with a signing identity"
    stand_ins=(-u TREELAB_BUILD_SCRIPT -u TREELAB_CHECK_IDENTITY -u TREELAB_SIGN_ENGINE)
  fi
  check_entitlements "$APP_ENTITLEMENTS"
  commit="$(git -C "$ROOT" rev-parse --verify HEAD 2>/dev/null)" || refuse "no commit in $ROOT"
  mkdir -p "$dir" || refuse "cannot create $dir"
  dir="$(cd "$dir" && pwd -P)"
  [[ -w "$dir" ]] || refuse "cannot write to $dir"
  f="$(find "$dir" -maxdepth 1 -name "[!.]*-${commit:0:12}-developer-id.*" | head -1)"
  [[ -z "$f" ]] || refuse "already deposited, never overwritten: $f"

  # What gets signed is built here and now, then archived, in folders only this run knows; package.sh refuses a changed
  # tree (rc 2) and verifies its own deposit. Its output goes to the error stream: this run's KEY=value lines are its own.
  echo "==> Building commit ${commit:0:12}: package.sh"
  env ${stand_ins[@]+"${stand_ins[@]}"} "$PACKAGE" --work "$TMP/build" --dest "$TMP/source" >&2 || rc=$?
  [[ "$rc" -ne 2 ]] || refuse "package.sh refused to build commit ${commit:0:12} (nothing deposited)"
  [[ "$rc" -eq 0 ]] || die "package.sh could not build commit ${commit:0:12} (rc $rc, nothing deposited)"
  local sheets=("$TMP/source"/*.txt) sheet archive app_name app
  sheet="${sheets[0]}"
  [[ ${#sheets[@]} -eq 1 && -f "$sheet" ]] || die "package.sh left no sheet (nothing deposited)"
  [[ "$(sheet_value "$sheet" COMMIT)" == "$commit" ]] || die "the commit changed before the build (nothing deposited)"
  archive="$(sheet_value "$sheet" ARCHIVE)"
  base="${archive%.zip}"
  out="$dir/$base-developer-id"
  app_name="$(sheet_value "$sheet" APP)"
  mkdir "$TMP/src"
  ditto -x -k "$TMP/source/$archive" "$TMP/src" || die "ditto cannot unpack $archive (nothing deposited)"
  app="$TMP/src/$app_name"
  [[ -d "$app" ]] || die "$archive holds no $app_name (nothing deposited)"

  echo "==> Signing $app_name with $identity"
  read_plan "$TMP/source/$(sheet_value "$sheet" SIGN_PLAN)" "$app"
  apply_plan "$app" "$identity"
  verify_app "$app" "$identity" SIGNED

  echo "==> Notarization: notarytool submit --keychain-profile $PROFILE --wait"
  ditto -c -k --keepParent "$app" "$TMP/submit.zip" || die "ditto cannot archive the signed app (nothing deposited)"
  local id status issues
  rc=0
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
    echo "# Moteur $(sheet_value "$sheet" NAME) fabriqué, signé Developer ID et notarisé par la même exécution."
    echo "# Vérifier : scripts/treelab/package.sh --verify <cette fiche> ; sans le script, depuis ce dossier :"
    echo "#   shasum -a 256 -c $base-developer-id.zip.sha256 ; puis sur l'app dépaquetée : spctl -a -vv -t exec $app_name"
    echo "ARCHIVE=$base-developer-id.zip"
    echo "ARCHIVE_PATH=$out.zip"
    echo "SHA256=$sha"
    echo "SIZE=$size"
    for f in COMMIT REPOSITORY BUILDER CHECKER BUILT_AT XCODE; do echo "$f=$(sheet_value "$sheet" "$f")"; done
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
  check) check_mode ;;
  plan) plan_mode ;;
  apply) apply_mode ;;
  deposit) deposit_mode ;;
esac
