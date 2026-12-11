#!/usr/bin/env bash
# Tests scripts/treelab/sign-engine.sh without a Developer ID: a fake engine shaped like the real one is
# compiled with xcrun clang and signed ad hoc ("-", no timestamp); notarytool, stapler and spctl are stand-ins.
#   A. signing, ad hoc: rc 0, codesign --verify --deep --strict rc 0, the hardened runtime on every Mach-O, the app's
#      rights those of treelab-adhoc.entitlements (treelab.entitlements plus what an ad hoc app needs to load its own
#      libraries) and none elsewhere; the signed app runs, loads its embedded library and ignores
#      DYLD_INSERT_LIBRARIES; the Cloud system extension and Sparkle's XPC services removed, a script helper left to
#      the bundle seal;
#   B. refused rc 2 and the app untouched: no app, a signing identity given with an app or with a plan (only
#      --deposit signs with one), an entitlement that needs a provisioning profile; --deposit refused rc 2 before any
#      build: an identity missing from the keychain or not a Developer ID Application one, a replaced entitlement
#      file; with a signing identity, a replaced build script is never run;
#   C. --deposit: the app built by this very run from the clean commit, signed by its plan, notarized, stapled and
#      validated, judged by Gatekeeper on a quarantined copy (the stand-in spctl refuses a copy without the flag);
#      archive, .sha256, sheet and notary log deposited, package.sh --verify rc 0 on the sheet, what the folder
#      already holds for that commit neither read nor changed; a second run and a changed tree refused rc 2;
#   D. --deposit rc 1 and nothing deposited: build failed, status not Accepted, issues in the notary log, Gatekeeper
#      refusal, a stapler validation failure; rc 2 when another run deposited meanwhile, its file left as it was;
#   E. usage: --deposit without --notary-profile or with a sheet, --dest without --deposit, an unknown option, --plan
#      and --apply with missing arguments, two modes at once;
#   F. --plan: the signing plan and its entitlement list written in the deposit format (removals, then every code
#      target deepest first, the app last, with the only list), the list identical to the repository's file and named
#      with its sha256, the app untouched, never overwritten (rc 2), a base that is not a plain name refused,
#      a folder named like an app without code not a target, a file of the plan written meanwhile by another run
#      left as it was (rc 2, nothing of this run left);
#   G. --apply: the plan applied ad hoc passes codesign --verify --deep --strict, every target carries the
#      entitlements its line names, and the ordinary signature gives the same CDHash on every target but the app,
#      whose rights are the ad hoc ones (one source);
#      refused rc 2 and the app untouched: code missing from the plan, a path that does not exist, a wrong or
#      changed list fingerprint, a malformed line, a path leaving the app, a container signed before its content,
#      a path that is not code, a path listed twice, a list asking for an entitlement that needs a profile, a path
#      through a link inside the app;
#   H. --check: rc 0 on the app the ordinary signature leaves, untouched; rc 1, naming the path, for an app or a helper
#      without the hardened runtime, a right too many or too few on the app, a right on a helper, an executable that is not code; rc 2 without an app.
# Usage: scripts/treelab/test-sign-engine.sh   (exit 0 = all pass)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${SIGN_SCRIPT:-$HERE/sign-engine.sh}"
PACKAGE="$HERE/package.sh"
TEAM_LIST="$HERE/treelab.entitlements"
ADHOC_LIST="$HERE/treelab-adhoc.entitlements"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/treelab-sign-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
WORK="$(cd "$WORK" && pwd -P)"

failures=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
check() { local label="$1"; shift; if "$@"; then pass "$label"; else fail "$label"; fi; }

export TREELAB_SIGN_TIMESTAMP=none

# --- fixtures -----------------------------------------------------------------------------------
plist() { # plist <file> <id> <executable> <type>
  local entry
  for entry in "CFBundleIdentifier string $2" "CFBundleExecutable string $3" "CFBundlePackageType string $4" \
    "CFBundleName string $3" "CFBundleShortVersionString string 0.65.2" "CFBundleVersion string 111"; do
    /usr/libexec/PlistBuddy -c "Add :$entry" "$1" >/dev/null
  done
}
exe() { mkdir -p "$(dirname "$1")"; printf 'int main(void) { return 0; }\n' | xcrun clang -x c -o "$1" -; }
app_bundle() { # app_bundle <dir.app> <id> <executable>
  exe "$1/Contents/MacOS/$3"
  plist "$1/Contents/Info.plist" "$2" "$3" APPL
}

FAKE="$WORK/fake/Treelab.app"
C="$FAKE/Contents"
app_bundle "$FAKE" sh.treelab.app Treelab
mkdir -p "$C/Resources/bin" "$C/Frameworks" "$C/PlugIns/Dock.plugin/Contents/MacOS"
printf 'hello\n' > "$C/Resources/note.txt"
exe "$C/Resources/bin/helper"
printf '#!/bin/sh\necho tool\n' > "$C/Resources/bin/tool.sh"
chmod +x "$C/Resources/bin/tool.sh"
printf 'int fake_lib(void) { return 1; }\n' |
  xcrun clang -x c -dynamiclib -install_name @rpath/libfake.dylib -o "$C/Frameworks/libfake.dylib" -
# The app's executable needs its embedded library to start, as the engine needs Sparkle.
printf 'int fake_lib(void);\nint main(void) { return fake_lib() == 1 ? 0 : 9; }\n' > "$WORK/main.c"
xcrun clang -o "$C/MacOS/Treelab" "$WORK/main.c" "$C/Frameworks/libfake.dylib" -Wl,-rpath,@executable_path/../Frameworks
# A library another program would slip into the app: it leaves a mark where INJECT_MARK says.
printf '#include <stdio.h>\n#include <stdlib.h>\n__attribute__((constructor)) static void mark(void) { FILE *f = fopen(getenv("INJECT_MARK"), "w"); if (f) fclose(f); }\n' |
  xcrun clang -x c -dynamiclib -o "$WORK/inject.dylib" -
# A versioned framework shaped like Sparkle: binary, a nested app, a loose executable, XPC services.
FW="$C/Frameworks/Sparkle.framework"
mkdir -p "$FW/Versions/A/Resources"
printf 'int sparkle(void) { return 2; }\n' |
  xcrun clang -x c -dynamiclib -install_name @rpath/Sparkle.framework/Versions/A/Sparkle -o "$FW/Versions/A/Sparkle" -
plist "$FW/Versions/A/Resources/Info.plist" org.example.sparkle Sparkle FMWK
app_bundle "$FW/Versions/A/Updater.app" org.example.updater Updater
exe "$FW/Versions/A/Autoupdate"
app_bundle "$FW/Versions/A/XPCServices/Downloader.xpc" org.example.downloader Downloader
/usr/libexec/PlistBuddy -c "Set :CFBundlePackageType XPC!" "$FW/Versions/A/XPCServices/Downloader.xpc/Contents/Info.plist"
ln -s A "$FW/Versions/Current"
ln -s Versions/Current/Sparkle "$FW/Sparkle"
ln -s Versions/Current/Resources "$FW/Resources"
ln -s Versions/Current/XPCServices "$FW/XPCServices"
printf 'int dock(void) { return 3; }\n' | xcrun clang -x c -bundle -o "$C/PlugIns/Dock.plugin/Contents/MacOS/Dock" -
plist "$C/PlugIns/Dock.plugin/Contents/Info.plist" org.example.dock Dock BNDL
app_bundle "$C/Library/Helper Use.app" org.example.cua cua
app_bundle "$C/Library/SystemExtensions/tunnel.systemextension" org.example.tunnel tunnel
/usr/libexec/PlistBuddy -c "Set :CFBundlePackageType SYSX" "$C/Library/SystemExtensions/tunnel.systemextension/Contents/Info.plist"
# A resource folder named like an app, without code: left to the app's seal, never a code target.
mkdir -p "$C/Resources/Samples/Demo.app/Contents"
plist "$C/Resources/Samples/Demo.app/Contents/Info.plist" org.example.demo Demo APPL
# Ad hoc, as build.sh leaves it.
/usr/bin/codesign --force --deep --sign - --timestamp=none "$FAKE" 2>/dev/null

macho_files() { find "$1" -type f -print0 | while IFS= read -r -d '' f; do
  if grep -q '^Mach-O' <<< "$(/usr/bin/file -b "$f")"; then printf '%s\n' "$f"; fi; done; }
entitlement_keys() { /usr/bin/codesign -d --entitlements - --xml "$1" 2>/dev/null |
  plutil -convert xml1 -o - - 2>/dev/null | sed -n 's/.*<key>\(.*\)<\/key>.*/\1/p' | LC_ALL=C sort | paste -sd ' ' -; }
file_keys() { plutil -convert xml1 -o - "$1" | sed -n 's/.*<key>\(.*\)<\/key>.*/\1/p' | LC_ALL=C sort | paste -sd ' ' -; }
fresh_app() { # fresh_app [<dir>]: an ad hoc copy of the fake engine in <dir> (default $WORK/app)
  local dir="${1:-$WORK/app}"
  rm -rf "$dir"; mkdir -p "$dir"; ditto "$FAKE" "$dir/Treelab.app"; echo "$dir/Treelab.app"
}
# tree_sum <dir>: one fingerprint of every file's content, every link and every path under <dir>.
tree_sum() {
  (cd "$1" && find . -print | LC_ALL=C sort && find . -type l -print0 | xargs -0 readlink &&
    find . -type f -print0 | xargs -0 shasum -a 256 | LC_ALL=C sort) | shasum -a 256 | cut -c1-64
}
cdhash() { /usr/bin/codesign -dv --verbose=4 "$1" 2>&1 | sed -n 's/^CDHash=//p' | head -1; }

# --- A. signing ----------------------------------------------------------------------------------
echo "== A. signing"
APP="$(fresh_app)"
rc=0; "$SCRIPT" "$APP" - > "$WORK/a.out" 2> "$WORK/a.err" || rc=$?
check "A1 sign rc 0 (got $rc: $(tail -1 "$WORK/a.err"))" test "$rc" -eq 0
check "A2 output names the app and its Mach-O count" grep -q "^SIGNED=$APP$" "$WORK/a.out"
check "A3 codesign --verify --deep --strict rc 0" /usr/bin/codesign --verify --deep --strict "$APP"
no_runtime=""
while IFS= read -r f; do
  # Read the whole output first: grep -q quitting early under pipefail fails the pipe (codesign gets SIGPIPE, 141).
  info="$(/usr/bin/codesign -dv --verbose=2 "$f" 2>&1 || true)"
  grep -q '^CodeDirectory.*flags=.*runtime' <<< "$info" || no_runtime+=" ${f#"$APP"/}"
done < <(macho_files "$APP")
check "A4 hardened runtime on every Mach-O (missing:${no_runtime:- none})" test -z "$no_runtime"
APP_KEYS="$(file_keys "$ADHOC_LIST" 2>/dev/null || true)"
check "A5 app entitlements = treelab-adhoc.entitlements" test -n "$APP_KEYS" -a "$(entitlement_keys "$APP")" == "$APP_KEYS"
check "A6 a bin helper carries none" test -z "$(entitlement_keys "$APP/Contents/Resources/bin/helper")"
check "A7 a Library app carries none" test -z "$(entitlement_keys "$APP/Contents/Library/Helper Use.app")"
check "A8 framework, its nested app and the dylib carry none" test -z \
  "$(entitlement_keys "$APP/Contents/Frameworks/Sparkle.framework")$(entitlement_keys "$APP/Contents/Frameworks/Sparkle.framework/Versions/A/Updater.app")$(entitlement_keys "$APP/Contents/Frameworks/libfake.dylib")"
check "A9 Cloud system extension removed" test ! -e "$APP/Contents/Library/SystemExtensions"
check "A10 Sparkle XPC services removed" test -z "$(find "$APP/Contents/Frameworks" -name XPCServices)"
check "A11 script helper left to the bundle seal" test -z "$(xattr "$APP/Contents/Resources/bin/tool.sh" | grep com.apple.cs || true)"
check "A12 the app's main executable keeps its bundle id" \
  grep -q '^Identifier=sh.treelab.app$' <(/usr/bin/codesign -dv "$APP" 2>&1)

check "A13 the team's rights: JIT, microphone, camera, location, nothing else" test "$(file_keys "$TEAM_LIST")" == \
  "com.apple.security.cs.allow-jit com.apple.security.device.audio-input com.apple.security.device.camera com.apple.security.personal-information.location"
# shellcheck disable=SC2046  # one key per word
check "A13 ...the ad hoc ones add library validation off, nothing else" test "$APP_KEYS" == \
  "$(printf '%s\n' $(file_keys "$TEAM_LIST") com.apple.security.cs.disable-library-validation | LC_ALL=C sort | paste -sd ' ' -)"
rc=0; "$APP/Contents/MacOS/Treelab" > /dev/null 2>&1 || rc=$?
check "A14 the signed app starts and loads its embedded library (got $rc)" test "$rc" -eq 0
# injected <app>: a library slipped in by its environment ran inside it.
injected() { rm -f "$WORK/mark"; INJECT_MARK="$WORK/mark" DYLD_INSERT_LIBRARIES="$WORK/inject.dylib" "$1/Contents/MacOS/Treelab" > /dev/null 2>&1 || true; test -e "$WORK/mark"; }
check "A15 (the library does get into the app as Xcode leaves it)" injected "$FAKE"
not_injected() { ! injected "$1"; }
check "A15 the signed app ignores DYLD_INSERT_LIBRARIES" not_injected "$APP"

# --- B. refusals ---------------------------------------------------------------------------------
echo "== B. refusals"
rc=0; "$SCRIPT" "$WORK/none.app" - > /dev/null 2>&1 || rc=$?
check "B1 no app: rc 2 (got $rc)" test "$rc" -eq 2
APP="$(fresh_app)"
DEVELOPER_ID="Developer ID Application: Nobody Test (ABCDEFGHIJ)"
rc=0; "$SCRIPT" "$APP" "$DEVELOPER_ID" > /dev/null 2> "$WORK/b2.err" || rc=$?
check "B2 a signing identity given with an app: rc 2 (got $rc)" test "$rc" -eq 2
check "B2 the refusal names --deposit" grep -q -e "--deposit" "$WORK/b2.err"
check "B2 app untouched (system extension still there)" test -d "$APP/Contents/Library/SystemExtensions"
cp "$TEAM_LIST" "$WORK/bad.entitlements"
plutil -insert keychain-access-groups -json '["G7Z5T23RVC.sh.treelab.app"]' "$WORK/bad.entitlements"
rc=0; TREELAB_APP_ENTITLEMENTS="$WORK/bad.entitlements" "$SCRIPT" "$APP" - > /dev/null 2> "$WORK/b3.err" || rc=$?
check "B3 entitlement needing a profile: rc 2 (got $rc)" test "$rc" -eq 2
check "B3 the refusal names the entitlement" grep -q keychain-access-groups "$WORK/b3.err"
check "B3 app untouched" test -d "$APP/Contents/Library/SystemExtensions"
mkdir -p "$WORK/b4"; "$SCRIPT" --plan "$APP" "$WORK/b4" engine > /dev/null
rc=0; "$SCRIPT" --apply "$WORK/b4/engine.sign.tsv" "$APP" "$DEVELOPER_ID" > /dev/null 2> "$WORK/b4.err" || rc=$?
check "B4 a signing identity given with a plan: rc 2 (got $rc)" test "$rc" -eq 2
check "B4 the refusal names --deposit" grep -q -e "--deposit" "$WORK/b4.err"
check "B4 app untouched" test -d "$APP/Contents/Library/SystemExtensions"

# A clean repository with the scripts under test at their usual place: what --deposit builds from.
REPO="$WORK/repo"
mkdir -p "$REPO/scripts/treelab"
cp "$SCRIPT" "$REPO/scripts/treelab/sign-engine.sh"
cp "$PACKAGE" "$TEAM_LIST" "$REPO/scripts/treelab/"
if [[ -f "$ADHOC_LIST" ]]; then cp "$ADHOC_LIST" "$REPO/scripts/treelab/"; fi
printf 'build/\n' > "$REPO/.gitignore"
git -C "$REPO" init -q
git -C "$REPO" add .
git -C "$REPO" -c user.name=test -c user.email=test@example.invalid commit -q -m init
COMMIT="$(git -C "$REPO" rev-parse HEAD)"
BASE="Treelab-0.65.2-111-${COMMIT:0:12}"
DEPOSIT=(bash "$REPO/scripts/treelab/sign-engine.sh" --deposit)
cat > "$WORK/stub-build.sh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
while [[ $# -gt 0 ]]; do case "$1" in --output) out="$2"; shift 2 ;; *) shift ;; esac; done
echo "build $out" >> "$STUB_LOG"
echo "mode $(stat -f %Lp "$(dirname "$out")")" >> "$STUB_LOG"
[[ "${FAKE_BUILD_RC:-0}" == 0 ]] || exit 1
mkdir -p "$out"; ditto "$FAKE_APP" "$out/Treelab.app"
STUB
printf '#!/usr/bin/env bash\nexit 0\n' > "$WORK/stub-check.sh"
# A keychain that holds the Developer ID identity.
mkdir -p "$WORK/keychain-bin"
printf '#!/usr/bin/env bash\necho "  1) 0123 \\"%s\\""\n' "$DEVELOPER_ID" > "$WORK/keychain-bin/security"
chmod +x "$WORK/stub-build.sh" "$WORK/stub-check.sh" "$WORK/keychain-bin/security"
export STUB_LOG="$WORK/stub.log" FAKE_APP="$FAKE" TREELAB_BUILD_SCRIPT="$WORK/stub-build.sh" \
  TREELAB_CHECK_IDENTITY="$WORK/stub-check.sh"
: > "$STUB_LOG"
builds() { grep -c '^build ' "$STUB_LOG" || true; }
b_case() { # b_case <label> <word of the refusal> <identity> [<env assignment…>]
  local label="$1" word="$2" identity="$3" rc=0; shift 3
  env "$@" "${DEPOSIT[@]}" "$identity" --notary-profile test-profile --dest "$WORK/b-dest" > /dev/null 2> "$WORK/b.err" || rc=$?
  check "$label: rc 2 (got $rc: $(tail -1 "$WORK/b.err"))" test "$rc" -eq 2
  check "$label: the refusal says '$word'" grep -qF -- "$word" "$WORK/b.err"
  check "$label: nothing built" test "$(builds)" -eq 0
}
b_case "B5 --deposit, identity missing from the keychain" "keychain" "$DEVELOPER_ID"
b_case "B6 --deposit, not a Developer ID Application identity" "Developer ID Application" "Apple Development: Nobody Test (ABCDEFGHIJ)"
b_case "B7 --deposit with an identity, another entitlement file" "TREELAB_APP_ENTITLEMENTS" "$DEVELOPER_ID" \
  "PATH=$WORK/keychain-bin:$PATH" "TREELAB_APP_ENTITLEMENTS=$TEAM_LIST"
# The repository of this test has no build script of its own: the run stops there instead of using the stand-in.
rc=0; PATH="$WORK/keychain-bin:$PATH" "${DEPOSIT[@]}" "$DEVELOPER_ID" --notary-profile test-profile --dest "$WORK/b-dest" \
  > /dev/null 2> "$WORK/b8.err" || rc=$?
check "B8 --deposit with an identity never runs a replaced build script: rc 1 (got $rc: $(tail -1 "$WORK/b8.err"))" test "$rc" -eq 1
check "B8 ...the stand-in build not run" test "$(builds)" -eq 0

# --- C. deposit ----------------------------------------------------------------------------------
echo "== C. deposit"
cat > "$WORK/notarytool" <<'STUB'
#!/usr/bin/env bash
echo "notarytool $*" >> "$STUB_LOG"
case "$1" in
  submit)
    [[ -f "$2" ]] || exit 1
    if [[ -n "${FAKE_PLANT:-}" ]]; then echo planted > "$FAKE_PLANT"; fi   # another run deposits meanwhile
    printf '{"id":"11111111-2222-3333-4444-555555555555","status":"%s","message":"done"}\n' "${FAKE_STATUS:-Accepted}" ;;
  log) printf '{"status":"%s","issues":%s}\n' "${FAKE_STATUS:-Accepted}" "${FAKE_ISSUES:-null}" > "${@: -1}" ;;
  *) exit 2 ;;
esac
STUB
cat > "$WORK/stapler" <<'STUB'
#!/usr/bin/env bash
echo "stapler $*" >> "$STUB_LOG"
[[ "$1" == validate ]] && exit "${FAKE_STAPLE_RC:-0}"
exit 0
STUB
cat > "$WORK/spctl" <<'STUB'
#!/usr/bin/env bash
echo "spctl $*" >> "$STUB_LOG"
# Gatekeeper is asked about a download: a copy without the quarantine flag is refused here.
if ! xattr -p com.apple.quarantine "${@: -1}" > /dev/null 2>&1; then echo "${@: -1}: not quarantined" >&2; exit 9; fi
echo "${@: -1}: ${FAKE_SPCTL_VERDICT:-accepted}" >&2
echo "source=${FAKE_SPCTL_SOURCE:-Notarized Developer ID}" >&2
exit "${FAKE_SPCTL_RC:-0}"
STUB
chmod +x "$WORK/notarytool" "$WORK/stapler" "$WORK/spctl"
export TREELAB_NOTARYTOOL="$WORK/notarytool" TREELAB_STAPLER="$WORK/stapler" \
  TREELAB_SPCTL="$WORK/spctl"
: > "$STUB_LOG"

DEST="$WORK/dest"
mkdir -p "$DEST"
# What another program left in the folder under that commit's name: neither read nor changed.
for f in "$BASE.zip" "$BASE.zip.sha256" "$BASE.txt"; do echo "foreign $f" > "$DEST/$f"; done
SRC_SUM="$(shasum -a 256 "$DEST/$BASE.zip" "$DEST/$BASE.txt" "$DEST/$BASE.zip.sha256")"
rc=0; "${DEPOSIT[@]}" - --notary-profile test-profile --dest "$DEST" > "$WORK/c.out" 2> "$WORK/c.err" || rc=$?
check "C1 deposit rc 0 (got $rc: $(tail -1 "$WORK/c.err"))" test "$rc" -eq 0
check "C1 built by this run, once" test "$(builds)" -eq 1
built="$(sed -n 's/^build //p' "$STUB_LOG" | head -1)"
check "C1 ...in a folder of its own, outside the checkout and closed to other accounts" \
  test -n "$built" -a "${built#"$REPO"/}" == "$built" -a "$(sed -n 's/^mode //p' "$STUB_LOG" | head -1)" == 700
check "C1 ...removed after" test ! -e "$built"
OUT="$DEST/$BASE-developer-id"
for f in "$OUT.zip" "$OUT.zip.sha256" "$OUT.txt" "$OUT.notary.json"; do
  check "C2 deposited ${f##*/}" test -f "$f"
done
check "C3 what the folder held for that commit untouched" test "$(shasum -a 256 "$DEST/$BASE.zip" "$DEST/$BASE.txt" "$DEST/$BASE.zip.sha256")" == "$SRC_SUM"
sheet() { sed -n "s/^$1=//p" "$OUT.txt" 2>/dev/null | head -1; }
check "C4 sheet: notarization Accepted and its submission id" \
  test "$(sheet NOTARIZATION) $(sheet NOTARY_SUBMISSION)" == "Accepted 11111111-2222-3333-4444-555555555555"
check "C5 sheet: the commit built, its build script and its time" test "$(sheet COMMIT)" == "$COMMIT" -a -n "$(sheet BUILDER)" -a -n "$(sheet BUILT_AT)"
check "C6 sheet: stapled, signer named" test "$(sheet STAPLED) $(sheet SIGNER)" == "yes scripts/treelab/sign-engine.sh"
check "C6 sheet: SIGNATURE is the app's signature (adhoc here)" test "$(sheet SIGNATURE)" == adhoc
check "C6 sheet: Gatekeeper's verdict without the scratch path" \
  test "$(sheet GATEKEEPER)" == "accepted source=Notarized Developer ID"
check "C7 .sha256 matches the signed archive" \
  test "$(cat "$OUT.zip.sha256" 2>/dev/null)" == "$(shasum -a 256 "$OUT.zip" 2>/dev/null | cut -c1-64)  $BASE-developer-id.zip"
check "C8 notarytool: submit --wait with the profile, then log" \
  grep -q -- "submit .*--keychain-profile test-profile.*--wait" "$STUB_LOG"
check "C8 notarytool log read" grep -q "^notarytool log 11111111-2222-3333-4444-555555555555" "$STUB_LOG"
check "C9 stapled" grep -q "^stapler staple" "$STUB_LOG"
check "C9 ticket validated" grep -q "^stapler validate" "$STUB_LOG"
check "C9 Gatekeeper asked on a quarantined copy" grep -q "^spctl -a -vv -t exec" "$STUB_LOG"
mkdir -p "$WORK/c-unpack"; ditto -x -k "$OUT.zip" "$WORK/c-unpack" 2>/dev/null || true
check "C10 the deposited app is the signed one (runtime flag)" \
  grep -q 'flags=.*runtime' <(/usr/bin/codesign -dv --verbose=2 "$WORK/c-unpack/Treelab.app" 2>&1)
check "C10 ...with the team's list" test "$(entitlement_keys "$WORK/c-unpack/Treelab.app")" == "$(file_keys "$TEAM_LIST")"
rc=0; "$PACKAGE" --verify "$OUT.txt" > "$WORK/c-verify.out" 2>&1 || rc=$?
check "C11 package.sh --verify on the sheet rc 0 (got $rc)" test "$rc" -eq 0
rc=0; "${DEPOSIT[@]}" - --notary-profile test-profile --dest "$DEST" > /dev/null 2>&1 || rc=$?
check "C12 a second deposit is refused rc 2 (got $rc)" test "$rc" -eq 2
check "C12 ...before building" test "$(builds)" -eq 1
echo changed > "$REPO/new-file"
rc=0; "${DEPOSIT[@]}" - --notary-profile test-profile --dest "$WORK/c-dirty" > /dev/null 2> "$WORK/c13.err" || rc=$?
rm "$REPO/new-file"
check "C13 a changed tree: rc 2 (got $rc: $(tail -1 "$WORK/c13.err"))" test "$rc" -eq 2
check "C13 ...nothing built" test "$(builds)" -eq 1

# --- D. nothing deposited on a failure -----------------------------------------------------------
echo "== D. failures"
nothing_left() { test -z "$(find "$1" -name "*developer-id*")"; }
d_case() { # d_case <label> <env assignment…>
  local label="$1" dir="$WORK/d-$RANDOM" rc=0; shift
  mkdir -p "$dir"
  env "$@" "${DEPOSIT[@]}" - --notary-profile test-profile --dest "$dir" > /dev/null 2> "$dir.err" || rc=$?
  check "$label: rc 1 (got $rc: $(tail -1 "$dir.err"))" test "$rc" -eq 1
  check "$label: nothing deposited" nothing_left "$dir"
}
d_case "D1 status Invalid" FAKE_STATUS=Invalid
d_case "D2 issues in the notary log" 'FAKE_ISSUES=[{"severity":"error","message":"not signed"}]'
d_case "D3 Gatekeeper refuses" FAKE_SPCTL_RC=3 FAKE_SPCTL_VERDICT=rejected
d_case "D4 Gatekeeper source not notarized" "FAKE_SPCTL_SOURCE=Unnotarized Developer ID"
d_case "D5 stapler validation fails" FAKE_STAPLE_RC=65
d_case "D6 the build fails" FAKE_BUILD_RC=1
dir="$WORK/d-plant"; mkdir -p "$dir"
rc=0; FAKE_PLANT="$dir/$BASE-developer-id.txt" "${DEPOSIT[@]}" - --notary-profile test-profile --dest "$dir" \
  > /dev/null 2>&1 || rc=$?
check "D7 another run deposited meanwhile: rc 2 (got $rc)" test "$rc" -eq 2
check "D7 its file left as it was" test "$(cat "$dir/$BASE-developer-id.txt" 2>/dev/null)" == planted
check "D7 nothing else deposited" test "$(find "$dir" -name '*developer-id*' | wc -l | tr -d ' ')" -eq 1

# --- E. usage ------------------------------------------------------------------------------------
echo "== E. usage"
rc=0; "${DEPOSIT[@]}" - --dest "$WORK/e-dest" > /dev/null 2>&1 || rc=$?
check "E1 --deposit without --notary-profile: rc 2 (got $rc)" test "$rc" -eq 2
rc=0; "$SCRIPT" --nope > /dev/null 2>&1 || rc=$?
check "E2 unknown option: rc 2 (got $rc)" test "$rc" -eq 2
rc=0; "$SCRIPT" --plan "$(fresh_app)" "$WORK" > /dev/null 2>&1 || rc=$?
check "E3 --plan without a base: rc 2 (got $rc)" test "$rc" -eq 2
rc=0; "$SCRIPT" --apply "$WORK/none.tsv" "$(fresh_app)" > /dev/null 2>&1 || rc=$?
check "E4 --apply without an identity: rc 2 (got $rc)" test "$rc" -eq 2
rc=0; "$SCRIPT" --plan --apply "$WORK/none.tsv" "$(fresh_app)" - > /dev/null 2>&1 || rc=$?
check "E5 two modes at once: rc 2 (got $rc)" test "$rc" -eq 2
rc=0; "${DEPOSIT[@]}" "$DEST/$BASE.txt" - --notary-profile test-profile > /dev/null 2>&1 || rc=$?
check "E6 --deposit with a sheet: rc 2 (got $rc)" test "$rc" -eq 2
rc=0; "$SCRIPT" "$(fresh_app)" - --dest "$WORK" > /dev/null 2>&1 || rc=$?
check "E7 --dest without --deposit: rc 2 (got $rc)" test "$rc" -eq 2

# --- F. the signing plan -------------------------------------------------------------------------
echo "== F. plan"
PBASE="Treelab-0.65.2-111-abcdefabcdef"
APP_LIST="$TEAM_LIST"
APP_SHA="$(shasum -a 256 "$APP_LIST" | cut -c1-64)"
APP="$(fresh_app)"
before="$(tree_sum "$APP")"
PDIR="$WORK/plan"
mkdir -p "$PDIR"
PLAN="$PDIR/$PBASE.sign.tsv"
rc=0; "$SCRIPT" --plan "$APP" "$PDIR" "$PBASE" > "$WORK/f.out" 2> "$WORK/f.err" || rc=$?
check "F1 --plan rc 0 (got $rc: $(tail -1 "$WORK/f.err"))" test "$rc" -eq 0
check "F1 the plan and its list, nothing else" \
  test "$(find "$PDIR" -mindepth 1 -exec basename {} \; | LC_ALL=C sort | paste -sd ' ' -)" == \
  "$PBASE.entitlements-app.plist $PBASE.sign.tsv"
check "F2 the app is left untouched" test "$(tree_sum "$APP")" == "$before"
T=$'\t'
FW="Contents/Frameworks/Sparkle.framework"
cat > "$WORK/f.expected" <<EOF
Contents/Library/SystemExtensions${T}remove
$FW/XPCServices${T}remove
$FW/Versions/A/XPCServices${T}remove
$FW/Versions/A/Autoupdate${T}sign${T}-
$FW/Versions/A/Updater.app${T}sign${T}-
Contents/Resources/bin/helper${T}sign${T}-
$FW${T}sign${T}-
Contents/Frameworks/libfake.dylib${T}sign${T}-
Contents/Library/Helper Use.app${T}sign${T}-
Contents/PlugIns/Dock.plugin${T}sign${T}-
.${T}sign${T}$PBASE.entitlements-app.plist${T}$APP_SHA
EOF
grep -v '^#' "$PLAN" > "$WORK/f.lines" 2>/dev/null || true
check "F3 removals, then every code target deepest first, the app last, each with its role" \
  diff -u "$WORK/f.expected" "$WORK/f.lines"
check "F4 app list = treelab.entitlements, byte for byte" cmp -s "$APP_LIST" "$PDIR/$PBASE.entitlements-app.plist"
check "F5 the comments say the format and the order" grep -q '^# .*tabulation' "$PLAN"
check "F5 ...and the command that applies it" grep -q '^# .*sign-engine.sh --apply' "$PLAN"
PLAN_SHA="$(shasum -a 256 "$PLAN" 2>/dev/null | cut -c1-64)"
check "F6 output gives the plan" grep -qxF "SIGN_PLAN=$PLAN" "$WORK/f.out"
check "F6 ...and its sha256" grep -qxF "SIGN_PLAN_SHA256=$PLAN_SHA" "$WORK/f.out"
plan_sum="$(tree_sum "$PDIR")"
rc=0; "$SCRIPT" --plan "$APP" "$PDIR" "$PBASE" > /dev/null 2> "$WORK/f7.err" || rc=$?
check "F7 a plan already there is never overwritten: rc 2 (got $rc)" test "$rc" -eq 2
check "F7 ...the deposited plan left as it was" test "$(tree_sum "$PDIR")" == "$plan_sum"
rc=0; "$SCRIPT" --plan "$WORK/none.app" "$WORK" "$PBASE" > /dev/null 2>&1 || rc=$?
check "F8 no app: rc 2 (got $rc)" test "$rc" -eq 2
mkdir -p "$WORK/plan-slash"
rc=0; "$SCRIPT" --plan "$APP" "$WORK/plan-slash" "../$PBASE" > /dev/null 2>&1 || rc=$?
check "F8 a base that is not a plain name: rc 2 (got $rc)" test "$rc" -eq 2
check "F8 ...nothing written" test -z "$(find "$WORK/plan-slash" "$WORK" -maxdepth 1 -name "*$PBASE*")"
check "F3 a folder named like an app without code is not a target" test -z "$(grep -F 'Samples/Demo.app' "$WORK/f.lines")"
# F9: another run writes a file of the plan after the check, before this run does (a stand-in shasum plants it):
# refused rc 2, that file left as it was, nothing of this run left.
mkdir -p "$WORK/race-bin"
cat > "$WORK/race-bin/shasum" <<'STUB'
#!/bin/bash
if [[ -n "${RACE_FILE:-}" && ! -e "$RACE_FILE" ]]; then echo planted > "$RACE_FILE"; fi
exec /usr/bin/shasum "$@"
STUB
chmod +x "$WORK/race-bin/shasum"
for raced in "$PBASE.sign.tsv" "$PBASE.entitlements-app.plist"; do
  rdir="$WORK/plan-race-$raced"; mkdir -p "$rdir"
  rc=0; PATH="$WORK/race-bin:$PATH" RACE_FILE="$rdir/$raced" "$SCRIPT" --plan "$APP" "$rdir" "$PBASE" > /dev/null 2>&1 || rc=$?
  check "F9 $raced written meanwhile by another run: rc 2 (got $rc)" test "$rc" -eq 2
  check "F9 ...$raced left as it was" test "$(cat "$rdir/$raced" 2>/dev/null)" == planted
  check "F9 ...nothing else left" test "$(find "$rdir" -mindepth 1 | wc -l | tr -d ' ')" -eq 1
done

# --- G. applying a plan --------------------------------------------------------------------------
echo "== G. apply"
APP="$(fresh_app)"
rc=0; "$SCRIPT" --apply "$PLAN" "$APP" - > "$WORK/g.out" 2> "$WORK/g.err" || rc=$?
check "G1 --apply rc 0 (got $rc: $(tail -1 "$WORK/g.err"))" test "$rc" -eq 0
check "G1 codesign --verify --deep --strict rc 0" /usr/bin/codesign --verify --deep --strict "$APP"
check "G1 the removed paths are gone" test ! -e "$APP/Contents/Library/SystemExtensions" -a ! -e "$APP/$FW/XPCServices" \
  -a ! -L "$APP/$FW/XPCServices" -a ! -e "$APP/$FW/Versions/A/XPCServices"
ORDINARY="$(fresh_app "$WORK/ordinary")"
rc=0; "$SCRIPT" "$ORDINARY" - > "$WORK/g-ordinary.out" 2> "$WORK/g-ordinary.err" || rc=$?
check "G2 the ordinary signature rc 0 (got $rc)" test "$rc" -eq 0
wrong=""; differs=""; rows=0
while IFS="$T" read -r path action list _; do
  [[ "$action" == sign ]] || continue
  rows=$((rows + 1))
  target="$APP"; other="$ORDINARY"
  if [[ "$path" != . ]]; then target="$APP/$path"; other="$ORDINARY/$path"; fi
  want=""
  if [[ "$list" != - ]]; then want="$(file_keys "$PDIR/$list")"; fi
  [[ "$(entitlement_keys "$target")" == "$want" ]] || wrong+=" $path"
  [[ -n "$(cdhash "$target")" && "$(cdhash "$target")" == "$(cdhash "$other")" ]] || differs+=" $path"
done < "$WORK/f.lines"
check "G2 every target carries the entitlements its line names (wrong:${wrong:- none})" test -z "$wrong"
check "G3 one source: the ordinary signature gives the same CDHash on each of the $rows targets but the app (differ:${differs:- none})" \
  test "$differs" == " ." -a "$rows" -eq 8
check "G3 ...and signs as many targets as the plan lists" grep -q "signed $rows code targets" "$WORK/g-ordinary.out"

# g_bad <label> <word of the refusal> <command editing $BAD, a copy of the plan in a copy of its folder>
g_bad() {
  local label="$1" word="$2" app sum rc=0
  shift 2
  rm -rf "$WORK/bad"; cp -R "$PDIR" "$WORK/bad"; BAD="$WORK/bad/$PBASE.sign.tsv"
  "$@"
  app="$(fresh_app)"; sum="$(tree_sum "$app")"
  "$SCRIPT" --apply "$BAD" "$app" - > /dev/null 2> "$WORK/bad.err" || rc=$?
  check "$label: rc 2 (got $rc: $(tail -1 "$WORK/bad.err"))" test "$rc" -eq 2
  check "$label: the refusal says '$word'" grep -qF -- "$word" "$WORK/bad.err"
  check "$label: app untouched" test "$(tree_sum "$app")" == "$sum"
}
edit_plan() { # edit_plan <awk program>: rewrites $BAD through awk (tab-separated)
  local tmp; tmp="$(mktemp "$WORK/plan.XXXXXX")"
  awk -F "$T" -v OFS="$T" "$1" "$BAD" > "$tmp" && mv "$tmp" "$BAD"
}
prepend() { local tmp; tmp="$(mktemp "$WORK/plan.XXXXXX")"; { printf '%s\n' "$1"; cat "$BAD"; } > "$tmp" && mv "$tmp" "$BAD"; }
# shellcheck disable=SC2016  # awk programs
g_bad "G4 code missing from the plan" "Contents/PlugIns/Dock.plugin" edit_plan '$1 != "Contents/PlugIns/Dock.plugin"'
g_bad "G5 a path that does not exist" "does not exist" prepend "Contents/Frameworks/Nope.framework${T}sign${T}-"
# shellcheck disable=SC2016  # awk programs
g_bad "G6 a wrong list fingerprint" "sha256" edit_plan '$1 == "." { $4 = "0000000000000000000000000000000000000000000000000000000000000000" } { print }'
# PlistBuddy, not plutil: plutil reads the dots of the key as a key path.
change_list() { /usr/libexec/PlistBuddy -c 'Add :com.apple.security.cs.debugger bool true' "$WORK/bad/$PBASE.entitlements-app.plist"; }
g_bad "G7 a list changed after the plan" "sha256" change_list
# shellcheck disable=SC2016  # awk programs
g_bad "G8 a malformed line" "line" edit_plan '$1 ~ /Autoupdate$/ { $2 = "sing" } { print }'
g_bad "G9 a path leaving the app" "leaves the app" prepend "../outside${T}remove"
app_first() { # moves the app's line to the top of the plan
  local tmp; tmp="$(mktemp "$WORK/plan.XXXXXX")"
  { grep "^\.$T" "$BAD"; grep -v "^\.$T" "$BAD"; } > "$tmp" && mv "$tmp" "$BAD"
}
g_bad "G10 the app signed before its content" "signed after" app_first
g_bad "G11 a path that is not code" "not code" prepend "Contents/Resources/note.txt${T}sign${T}-"
# shellcheck disable=SC2016  # awk programs
g_bad "G12 a path listed twice" "twice" edit_plan '{ print } $1 == "Contents/Frameworks/libfake.dylib" { print }'
forbid_list() {
  local list="$WORK/bad/$PBASE.entitlements-app.plist" sha
  plutil -insert keychain-access-groups -json '["G7Z5T23RVC.sh.treelab.app"]' "$list"
  sha="$(shasum -a 256 "$list" | cut -c1-64)"
  edit_plan "\$1 == \".\" { \$4 = \"$sha\" } { print }"
}
g_bad "G13 a list asking for an entitlement that needs a profile" "keychain-access-groups" forbid_list
link_remove() { # removes Sparkle's XPC services through the Versions/Current link, their code signed first
  edit_plan "\$1 == \"$FW/Versions/A/XPCServices\" { \$1 = \"$FW/Versions/Current/XPCServices\" } { print }"
  prepend "$FW/Versions/A/XPCServices/Downloader.xpc${T}sign${T}-"
}
g_bad "G14 a path through a link inside the app" "link" link_remove

# --- H. checking a signed app --------------------------------------------------------------------
echo "== H. check"
APP="$(fresh_app)"; "$SCRIPT" "$APP" - > /dev/null 2>&1 || true
sum="$(tree_sum "$APP")"
rc=0; "$SCRIPT" --check "$APP" > "$WORK/h.out" 2> "$WORK/h.err" || rc=$?
check "H1 the app the ordinary signature leaves: rc 0 (got $rc: $(tail -1 "$WORK/h.err"))" test "$rc" -eq 0
check "H1 ...left untouched" test "$(tree_sum "$APP")" == "$sum"
rights() { # rights <file> <plist to start from> <right to add>: writes an entitlement file with one more right
  if [[ -n "$2" ]]; then cp "$2" "$1"; else printf '<plist version="1.0"><dict/></plist>' > "$1"; fi
  /usr/libexec/PlistBuddy -c "Add :$3 bool true" "$1" > /dev/null
}
resign() { /usr/bin/codesign --force --sign - --timestamp=none "${@:2}" "$1" 2>/dev/null; }
seal() { resign "$APP" --options runtime --entitlements "$ADHOC_LIST"; }   # the app again, over changed content
h_bad() { # h_bad <label> <words of the failure> <command changing $APP>
  local label="$1" word="$2" rc=0; shift 2
  APP="$(fresh_app "$WORK/h-app")"; "$SCRIPT" "$APP" - > /dev/null 2>&1 || true
  "$@"
  "$SCRIPT" --check "$APP" > /dev/null 2> "$WORK/h.err" || rc=$?
  check "$label: rc 1 (got $rc: $(tail -1 "$WORK/h.err"))" test "$rc" -eq 1
  check "$label: the failure says '$word'" grep -qF -- "$word" "$WORK/h.err"
}
no_runtime_app() { resign "$APP" --entitlements "$ADHOC_LIST"; }
no_runtime_helper() { resign "$APP/Contents/Resources/bin/helper"; seal; }
more_app() { rights "$WORK/h.plist" "$ADHOC_LIST" com.apple.security.automation.apple-events; resign "$APP" --options runtime --entitlements "$WORK/h.plist"; }
fewer_app() { resign "$APP" --options runtime --entitlements "$TEAM_LIST"; }
more_helper() { rights "$WORK/h.plist" "" com.apple.security.cs.allow-jit; resign "$APP/Contents/Resources/bin/helper" --options runtime --entitlements "$WORK/h.plist"; seal; }
script_app() { printf '#!/bin/sh\nexit 0\n' > "$APP/Contents/MacOS/Treelab"; seal; }
left_by_xcode() { rm -rf "$APP"; ditto "$FAKE" "$APP"; }
h_bad "H2 the app without the hardened runtime" "Contents/MacOS/Treelab: hardened runtime" no_runtime_app
h_bad "H3 a helper without the hardened runtime" "Contents/Resources/bin/helper: hardened runtime" no_runtime_helper
h_bad "H4 a right too many on the app" "com.apple.security.automation.apple-events" more_app
h_bad "H5 a right too few on the app" "com.apple.security.cs.disable-library-validation" fewer_app
h_bad "H6 a right on a helper" "Contents/Resources/bin/helper: entitlements" more_helper
h_bad "H7 the app as Xcode leaves it" "hardened runtime" left_by_xcode
h_bad "H9 an app whose executable is a script" "Contents/MacOS/Treelab" script_app
rc=0; "$SCRIPT" --check "$WORK/none.app" > /dev/null 2>&1 || rc=$?
check "H8 no app: rc 2 (got $rc)" test "$rc" -eq 2

echo "failures=$failures"
((failures == 0))
