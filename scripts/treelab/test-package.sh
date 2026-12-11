#!/usr/bin/env bash
# Tests scripts/treelab/package.sh without a real build: a throwaway git repository holds a copy of the
# script, a fake build writes a tiny Treelab.app signed ad hoc, a fake identity check records its call,
# and HOME points inside the test folder (the real ~/LAB/echanges is never touched).
#   A. a clean commit is packaged (a leftover in the work folder is emptied first): archive, sheet and
#      .sha256 deposited, sheet fields right (build script and identity check named), no partial file; the
#      signing plan of sign-engine.sh --plan and its entitlement list deposited with it, the sheet naming them
#      (SIGN_PLAN=, SIGN_PLAN_SHA256=) and the deposit's own verification applying the plan;
#   B. --verify (every sheet, one named sheet) rc 0, the plan applied ad hoc on the unpacked copy, the
#      archive left as it was, and `shasum -a 256 -c` agrees without the script;
#   C. refused rc 2 before any build: the same commit already deposited, a plan or a list of the commit
#      already there, a changed tracked file, an untracked file;
#   D. rc 1 and nothing deposited when the build fails, leaves the tree changed or moves HEAD, when the plan
#      cannot be written or does not apply at the deposit's verification, and no archive left behind when the
#      deposit stops before its sheet; another run's plan written meanwhile left as it was, nothing of this run left;
#   E. --verify rc 1 for a changed byte, a missing archive, a sheet without SHA256, an archive name with
#      a "/", a wrong version, a wrong .sha256 file, an app whose content no longer matches its
#      signature (archive and fingerprints rebuilt around it), and, by default, a broken sheet or an
#      archive without its sheet next to a good one; for a changed plan or list, a missing plan, a SIGN_PLAN
#      that is not a plain name, a plan without SIGN_PLAN_SHA256, a plan that no longer signs the app (its
#      fingerprint updated in the sheet); rc 0 for an older sheet without a plan;
#   F. --compare: 0 difference for the same archive, the changed file named otherwise;
#   G. usage: --verify with no sheet in the default folder and an unknown option are refused rc 2;
#   H. a notarized sheet (<…>-developer-id, from sign-engine.sh --deposit) is found by default and checked
#      for its stapled ticket, Gatekeeper's verdict on a quarantined copy and its team (stand-in stapler and
#      spctl, which refuses a copy without the quarantine flag); rc 1 on each of those failures, for a notarized
#      archive without its sheet, and for a -developer-id sheet that names the ad hoc archive or lacks
#      NOTARIZATION.
# Usage: scripts/treelab/test-package.sh   (exit 0 = all pass)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${PACKAGE_SCRIPT:-$HERE/package.sh}"   # override: red check
T=$'\t'
WORK="$(mktemp -d "${TMPDIR:-/tmp}/treelab-package-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
WORK="$(cd "$WORK" && pwd -P)"   # physical path, as package.sh writes it in the sheet (/var is a link)

failures=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
check() { local label="$1"; shift; if "$@"; then pass "$label"; else fail "$label"; fi; }

# --- fixtures -----------------------------------------------------------------------------------
# A tiny app: real Mach-O, one sealed resource, ad hoc signature.
mkdir -p "$WORK/fake/Treelab.app/Contents/MacOS" "$WORK/fake/Treelab.app/Contents/Resources" "$WORK/home"
printf 'int main(void) { return 0; }\n' | xcrun clang -x c -o "$WORK/fake/Treelab.app/Contents/MacOS/Treelab" -
printf 'hello\n' > "$WORK/fake/Treelab.app/Contents/Resources/note.txt"
FAKE_PLIST="$WORK/fake/Treelab.app/Contents/Info.plist"
for entry in "CFBundleIdentifier string sh.treelab.app" "CFBundleName string Treelab" \
  "CFBundleExecutable string Treelab" "CFBundlePackageType string APPL" \
  "CFBundleShortVersionString string 0.65.2" "CFBundleVersion string 111"; do
  /usr/libexec/PlistBuddy -c "Add :$entry" "$FAKE_PLIST" >/dev/null
done
/usr/bin/codesign --force --sign - --timestamp=none "$WORK/fake/Treelab.app" 2>/dev/null

cat > "$WORK/stub-build.sh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
out=""
echo "options $*" >> "$STUB_LOG"
while [[ $# -gt 0 ]]; do case "$1" in --output) out="$2"; shift 2 ;; *) shift ;; esac; done
echo "build $out" >> "$STUB_LOG"
[[ "${STUB_BUILD_FAIL:-0}" == 1 ]] && { echo "stub build failed" >&2; exit 1; }
mkdir -p "$out/DerivedData"
ditto "$FAKE_APP" "$out/Treelab.app"
if [[ -n "${STUB_DIRTY:-}" ]]; then echo changed >> "$STUB_DIRTY"; fi
if [[ -n "${STUB_COMMIT_IN:-}" ]]; then
  git -C "$STUB_COMMIT_IN" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m moved
fi
echo "App path: $out/Treelab.app"
STUB
cat > "$WORK/stub-check.sh" <<'STUB'
#!/usr/bin/env bash
echo "check $1" >> "$STUB_LOG"
STUB
# The real signer, except the mode STUB_SIGNER_FAIL names (plan or apply), which fails.
cat > "$WORK/stub-signer.sh" <<'STUB'
#!/usr/bin/env bash
echo "signer $1" >> "$STUB_LOG"
if [[ "$1" == "--${STUB_SIGNER_FAIL:-none}" ]]; then echo "error: stub signer fails $1" >&2; exit 1; fi
exec bash "$REAL_SIGNER" "$@"
STUB
chmod +x "$WORK/stub-build.sh" "$WORK/stub-check.sh" "$WORK/stub-signer.sh"
: > "$WORK/stub.log"

# A clean repository with the script under test at its usual place.
REPO="$WORK/repo"
mkdir -p "$REPO/scripts/treelab"
if [[ -f "$SCRIPT" ]]; then cp "$SCRIPT" "$REPO/scripts/treelab/package.sh"; fi
# The signer the deposit asks for its plan, with the entitlement file it copies next to the plan.
cp "$HERE/sign-engine.sh" "$HERE/treelab.entitlements" "$HERE/treelab-adhoc.entitlements" "$REPO/scripts/treelab/"
printf 'build/\n' > "$REPO/.gitignore"
printf 'engine\n' > "$REPO/README"
git -C "$REPO" init -q
git -C "$REPO" add .gitignore README scripts
git -C "$REPO" -c user.name=test -c user.email=test@example.invalid commit -q -m init
HEAD_SHA="$(git -C "$REPO" rev-parse HEAD)"
SHORT="${HEAD_SHA:0:12}"
BASE="Treelab-0.65.2-111-$SHORT"

# run_pkg <args…>: runs the copied script with the fakes; RC, $WORK/out, $WORK/err. EXTRA=(VAR=value…) adds env.
EXTRA=()
run_pkg() {
  set +e
  env "${EXTRA[@]+"${EXTRA[@]}"}" HOME="$WORK/home" STUB_LOG="$WORK/stub.log" FAKE_APP="$WORK/fake/Treelab.app" \
    TREELAB_BUILD_SCRIPT="$WORK/stub-build.sh" TREELAB_CHECK_IDENTITY="$WORK/stub-check.sh" \
    bash "$REPO/scripts/treelab/package.sh" "$@" >"$WORK/out" 2>"$WORK/err"
  RC=$?
  set -e
  EXTRA=()
}
builds() { grep -c '^build ' "$WORK/stub.log" || true; }
value() { sed -n "s/^$1=//p" "$2" | head -1; }
err_has() { grep -q -i -- "$1" "$WORK/err"; }
out_has() { grep -q -- "$1" "$WORK/out"; }
empty_dir() { [[ -z "$(ls -A "$1" 2>/dev/null)" ]]; }

# --- A. packaging a clean commit ----------------------------------------------------------------
DEST="$WORK/dest"
mkdir -p "$REPO/build/treelab-package/Old.app"   # a leftover app: the work folder must be emptied first
run_pkg --dest "$DEST"
check "A: clean commit packaged rc 0 (got $RC)" test "$RC" -eq 0
check "A: leftover in the work folder removed" test ! -e "$REPO/build/treelab-package/Old.app"
[[ "$RC" -eq 0 ]] || sed 's/^/  err: /' "$WORK/err" >&2
SHEET="$DEST/$BASE.txt"
ZIP="$DEST/$BASE.zip"
check "A: archive $BASE.zip deposited" test -f "$ZIP"
check "A: sheet $BASE.txt deposited" test -f "$SHEET"
check "A: $BASE.zip.sha256 deposited" test -f "$ZIP.sha256"
check "A: no partial file left" test -z "$(find "$DEST" -name '*.partial' 2>/dev/null)"
if [[ -f "$SHEET" && -f "$ZIP" ]]; then
  check "A: sheet COMMIT = HEAD" test "$(value COMMIT "$SHEET")" = "$HEAD_SHA"
  check "A: sheet VERSION = 0.65.2" test "$(value VERSION "$SHEET")" = "0.65.2"
  check "A: sheet BUILD = 111" test "$(value BUILD "$SHEET")" = "111"
  check "A: sheet BUNDLE_ID = sh.treelab.app" test "$(value BUNDLE_ID "$SHEET")" = "sh.treelab.app"
  check "A: sheet SIGNATURE = adhoc" test "$(value SIGNATURE "$SHEET")" = "adhoc"
  check "A: sheet ARCHIVE_PATH = the deposited archive" test "$(value ARCHIVE_PATH "$SHEET")" = "$ZIP"
  check "A: sheet SHA256 = shasum of the archive" \
    test "$(value SHA256 "$SHEET")" = "$(shasum -a 256 "$ZIP" | cut -c1-64)"
  check "A: sheet SIZE = archive size" test "$(value SIZE "$SHEET")" = "$(stat -f %z "$ZIP")"
  check "A: sheet names the build script used" grep -q "^BUILDER=.*stub-build.sh$" "$SHEET"
  check "A: sheet names the identity check used" grep -q "^CHECKER=.*stub-check.sh$" "$SHEET"
fi
PLAN="$DEST/$BASE.sign.tsv"
APP_LIST="$DEST/$BASE.entitlements-app.plist"
check "A: signing plan $BASE.sign.tsv deposited" test -f "$PLAN"
check "A: its app list deposited, treelab.entitlements byte for byte" \
  cmp -s "$REPO/scripts/treelab/treelab.entitlements" "$APP_LIST"
check "A: ...and no other list" test "$(find "$DEST" -name "$BASE.entitlements-*" | wc -l | tr -d ' ')" -eq 1
check "A: sheet SIGN_PLAN = the plan's plain name" test "$(value SIGN_PLAN "$SHEET" 2>/dev/null)" = "$BASE.sign.tsv"
check "A: sheet SIGN_PLAN_SHA256 = shasum of the plan" \
  test "$(value SIGN_PLAN_SHA256 "$SHEET" 2>/dev/null)" = "$(shasum -a 256 "$PLAN" 2>/dev/null | cut -c1-64)"
check "A: the plan signs the app with its list and fingerprint" grep -qxF \
  ".${T}sign${T}$BASE.entitlements-app.plist${T}$(shasum -a 256 "$APP_LIST" 2>/dev/null | cut -c1-64)" "$PLAN"
check "A: the sheet says how to apply the plan" grep -q '^# .*sign-engine.sh --apply' "$SHEET"
check "A: the deposit's verification applied the plan" out_has "^SIGN_PLAN_VERIFIED=$PLAN$"
check "A: one build into build/treelab-package" grep -qx "build $REPO/build/treelab-package" "$WORK/stub.log"
check "A: ...with nothing kept from a former build" \
  grep -qx -- "options --fresh --output $REPO/build/treelab-package" "$WORK/stub.log"
check "A: identity check run on the built app" grep -qx "check $REPO/build/treelab-package/Treelab.app" "$WORK/stub.log"
check "A: stdout gives the sheet" out_has "^SHEET=$SHEET$"

DEST_WORK="$WORK/dest-work"
run_pkg --dest "$DEST_WORK" --work "$WORK/own-work"
check "A: --work, rc 0 (got $RC)" test "$RC" -eq 0
check "A: ...built there" grep -qx "build $WORK/own-work" "$WORK/stub.log"

# --- B. verification ----------------------------------------------------------------------------
run_pkg --verify --dest "$DEST"
check "B: --verify (every sheet of --dest) rc 0 (got $RC)" test "$RC" -eq 0
[[ "$RC" -eq 0 ]] || sed 's/^/  err: /' "$WORK/err" >&2
run_pkg --verify "$SHEET"
check "B: --verify <sheet> rc 0 (got $RC)" test "$RC" -eq 0
check "B: ...applied its signing plan ad hoc on the unpacked copy" out_has "^SIGN_PLAN_VERIFIED=$PLAN$"
check "B: ...and left the deposited archive as it was" \
  test "$(shasum -a 256 "$ZIP" | cut -c1-64)" = "$(value SHA256 "$SHEET")"
# shellcheck disable=SC2016
check "B: shasum -a 256 -c agrees without the script" \
  bash -c 'cd "$1" && shasum -a 256 -c "$2.zip.sha256" >/dev/null' _ "$DEST" "$BASE"

# --- C. refusals before any build ---------------------------------------------------------------
before="$(builds)"
mkdir -p "$WORK/taken"; printf 'kept\n' > "$WORK/taken/file"
run_pkg --dest "$WORK/dest-taken" --work "$WORK/taken"
check "C: a work folder already there refused rc 2 (got $RC)" test "$RC" -eq 2
check "C: ...left as it was" test "$(cat "$WORK/taken/file" 2>/dev/null)" = kept
check "C: ...without building" test "$(builds)" = "$before"
printf 'tmp/\n' >> "$REPO/.git/info/exclude"
mkdir -p "$REPO/Packages/P/Sources/tmp" "$REPO/Packages/P/.build/tmp"
printf 'let a = 1\n' > "$REPO/Packages/P/.build/tmp/made.swift"
printf 'let a = 1\n' > "$REPO/Packages/P/Sources/tmp/slipped.swift"
run_pkg --dest "$WORK/dest-ignored"
check "C: a source file git ignores refused rc 2 (got $RC)" test "$RC" -eq 2
check "C: ...the refusal names it" err_has "Sources/tmp/slipped.swift"
check "C: ...not one the build tools made" test -z "$(grep -F made.swift "$WORK/err")"
check "C: ...without building" test "$(builds)" = "$before"
rm "$REPO/Packages/P/Sources/tmp/slipped.swift"
run_pkg --dest "$DEST"
check "C: same commit already deposited refused rc 2 (got $RC)" test "$RC" -eq 2
check "C: ...without building" test "$(builds)" = "$before"
check "C: ...and says it is already there" err_has "already"
for f in "$BASE.sign.tsv" "$BASE.entitlements-app.plist"; do
  mkdir -p "$WORK/dest-$f"; printf 'other\n' > "$WORK/dest-$f/$f"
  run_pkg --dest "$WORK/dest-$f"
  check "C: $f already there refused rc 2 (got $RC)" test "$RC" -eq 2
  check "C: ...without building" test "$(builds)" = "$before"
  check "C: ...left as it was, nothing else deposited" \
    test "$(ls -A "$WORK/dest-$f")" = "$f" -a "$(cat "$WORK/dest-$f/$f")" = other
done

printf 'changed\n' >> "$REPO/README"
run_pkg --dest "$WORK/dest-dirty"
check "C: changed tracked file refused rc 2 (got $RC)" test "$RC" -eq 2
check "C: ...without building" test "$(builds)" = "$before"
check "C: ...nothing deposited" empty_dir "$WORK/dest-dirty"
printf 'engine\n' > "$REPO/README"

printf 'new\n' > "$REPO/untracked.txt"
run_pkg --dest "$WORK/dest-untracked"
check "C: untracked file refused rc 2 (got $RC)" test "$RC" -eq 2
check "C: ...without building" test "$(builds)" = "$before"
rm -f "$REPO/untracked.txt"

# --- D. failures during the build ---------------------------------------------------------------
EXTRA=(STUB_BUILD_FAIL=1)
run_pkg --dest "$WORK/dest-fail"
check "D: failed build rc 1 (got $RC)" test "$RC" -eq 1
check "D: ...nothing deposited" empty_dir "$WORK/dest-fail"

EXTRA=(STUB_DIRTY="$REPO/README")
run_pkg --dest "$WORK/dest-dirtied"
check "D: build that changes the tree rc 1 (got $RC)" test "$RC" -eq 1
check "D: ...nothing deposited" empty_dir "$WORK/dest-dirtied"
check "D: ...and says the tree changed" err_has "changed"
printf 'engine\n' > "$REPO/README"

# The .sha256 file cannot be written (a folder holds its name): the deposit stops before its sheet.
mkdir -p "$WORK/dest-stopped/$BASE.zip.sha256"
run_pkg --dest "$WORK/dest-stopped"
check "D: deposit stopped before its sheet fails (got $RC)" test "$RC" -ne 0
check "D: ...no archive left without its sheet" test ! -e "$WORK/dest-stopped/$BASE.zip"

# Another run deposits the plan of the same commit during the build: the deposit stops after writing its list,
# before its sheet; the other run's plan is left as it was and nothing of this run stays.
mkdir -p "$WORK/dest-race"
EXTRA=(STUB_DIRTY="$WORK/dest-race/$BASE.sign.tsv")
run_pkg --dest "$WORK/dest-race"
check "D: a plan written meanwhile by another run rc 1 (got $RC)" test "$RC" -eq 1
check "D: ...its plan left as it was" test "$(cat "$WORK/dest-race/$BASE.sign.tsv" 2>/dev/null)" == changed
check "D: ...no list, archive or sheet of this run left" \
  test "$(find "$WORK/dest-race" -mindepth 1 | wc -l | tr -d ' ')" -eq 1

EXTRA=(TREELAB_SIGN_ENGINE="$WORK/stub-signer.sh" REAL_SIGNER="$REPO/scripts/treelab/sign-engine.sh" STUB_SIGNER_FAIL=plan)
run_pkg --dest "$WORK/dest-noplan"
check "D: signing plan not written rc 1 (got $RC)" test "$RC" -eq 1
check "D: ...nothing deposited" empty_dir "$WORK/dest-noplan"
check "D: ...names the signing plan" err_has "signing plan"
EXTRA=(TREELAB_SIGN_ENGINE="$WORK/stub-signer.sh" REAL_SIGNER="$REPO/scripts/treelab/sign-engine.sh" STUB_SIGNER_FAIL=apply)
run_pkg --dest "$WORK/dest-noapply"
check "D: plan not applying at the deposit's verification rc 1 (got $RC)" test "$RC" -eq 1
check "D: ...nothing deposited, plan and list removed too" empty_dir "$WORK/dest-noapply"

# Last of the packaging runs: HEAD moves during the build (the repository keeps the new commit).
EXTRA=(STUB_COMMIT_IN="$REPO")
run_pkg --dest "$WORK/dest-moved"
check "D: HEAD moved during the build rc 1 (got $RC)" test "$RC" -eq 1
check "D: ...nothing deposited" empty_dir "$WORK/dest-moved"
check "D: ...and says HEAD moved" err_has "HEAD moved"

# --- E. verification failures -------------------------------------------------------------------
# variant <name>: a copy of the good deposit in $WORK/<name>, its sheet in VSHEET
variant() { rm -rf "${WORK:?}/${1:?}"; cp -R "$DEST" "$WORK/$1"; VDIR="$WORK/$1"; VSHEET="$VDIR/$BASE.txt"; }
set_value() { # set_value <key> <value> <sheet>
  local tmp; tmp="$(mktemp "$WORK/sheet.XXXXXX")"
  awk -v k="$1" -v v="$2" 'index($0, k "=") == 1 { print k "=" v; next } { print }' "$3" > "$tmp" && mv "$tmp" "$3"
}

variant byte
size="$(stat -f %z "$VDIR/$BASE.zip")"
printf 'X' | dd of="$VDIR/$BASE.zip" bs=1 seek=$((size / 2)) conv=notrunc 2>/dev/null
run_pkg --verify "$VSHEET"
check "E: one changed byte rc 1 (got $RC)" test "$RC" -eq 1
check "E: ...names the sha256" err_has "sha256"

variant missing
rm -f "$VDIR/$BASE.zip"
run_pkg --verify "$VSHEET"
check "E: missing archive rc 1 (got $RC)" test "$RC" -eq 1

variant nosha
sed -i '' '/^SHA256=/d' "$VSHEET"
run_pkg --verify "$VSHEET"
check "E: sheet without SHA256 rc 1 (got $RC)" test "$RC" -eq 1

variant slash
set_value ARCHIVE "../$BASE.zip" "$VSHEET"
run_pkg --verify "$VSHEET"
check "E: archive name with a / rc 1 (got $RC)" test "$RC" -eq 1
check "E: ...refused as not a plain name" err_has "plain"

variant version
set_value VERSION 9.9.9 "$VSHEET"
run_pkg --verify "$VSHEET"
check "E: wrong version rc 1 (got $RC)" test "$RC" -eq 1
check "E: ...names the version" err_has "version"

variant signer   # the sheet names a signer the unpacked app does not carry
set_value SIGNATURE "Developer ID Application: Nobody Test (ABCDEFGHIJ)" "$VSHEET"
run_pkg --verify "$VSHEET"
check "E: SIGNATURE not the app's signer rc 1 (got $RC)" test "$RC" -eq 1
check "E: ...names SIGNATURE" grep -q "SIGNATURE" "$WORK/err"

variant sidecar
printf '%064d  %s\n' 0 "$BASE.zip" > "$VDIR/$BASE.zip.sha256"
run_pkg --verify "$VSHEET"
check "E: wrong .sha256 file rc 1 (got $RC)" test "$RC" -eq 1

variant tampered
mkdir "$WORK/unpacked"
ditto -x -k "$VDIR/$BASE.zip" "$WORK/unpacked"
printf 'changed after signing\n' > "$WORK/unpacked/Treelab.app/Contents/Resources/note.txt"
rm -f "$VDIR/$BASE.zip"
ditto -c -k --keepParent "$WORK/unpacked/Treelab.app" "$VDIR/$BASE.zip"
new_sha="$(shasum -a 256 "$VDIR/$BASE.zip" | cut -c1-64)"
set_value SHA256 "$new_sha" "$VSHEET"
set_value SIZE "$(stat -f %z "$VDIR/$BASE.zip")" "$VSHEET"
printf '%s  %s\n' "$new_sha" "$BASE.zip" > "$VDIR/$BASE.zip.sha256"
run_pkg --verify "$VSHEET"
check "E: content no longer matching its signature rc 1 (got $RC)" test "$RC" -eq 1
check "E: ...names the signature" err_has "codesign"

variant broken   # default --verify: a second sheet without its ARCHIVE line is a failure, not skipped
grep -v '^ARCHIVE=' "$VSHEET" > "$VDIR/Treelab-0.65.2-111-aaaaaaaaaaaa.txt"
run_pkg --verify --dest "$VDIR"
check "E: default --verify with a broken sheet beside a good one rc 1 (got $RC)" test "$RC" -eq 1

variant orphan   # default --verify: an archive without its sheet is a failure
cp "$VDIR/$BASE.zip" "$VDIR/Treelab-0.65.2-111-bbbbbbbbbbbb.zip"
run_pkg --verify --dest "$VDIR"
check "E: default --verify with an archive without its sheet rc 1 (got $RC)" test "$RC" -eq 1
check "E: ...names the archive without sheet" err_has "bbbbbbbbbbbb.zip"

variant plan-byte   # the plan no longer matches the sheet's fingerprint
printf '\n' >> "$VDIR/$BASE.sign.tsv"
run_pkg --verify "$VSHEET"
check "E: changed plan rc 1 (got $RC)" test "$RC" -eq 1
check "E: ...names the signing plan" err_has "signing plan"

variant list-byte   # the plan still matches, its list no longer matches the plan
printf '\n' >> "$VDIR/$BASE.entitlements-app.plist"
run_pkg --verify "$VSHEET"
check "E: changed list rc 1 (got $RC)" test "$RC" -eq 1
check "E: ...the plan's application refuses its sha256" err_has "sha256"

variant plan-missing
rm -f "$VDIR/$BASE.sign.tsv"
run_pkg --verify "$VSHEET"
check "E: missing plan rc 1 (got $RC)" test "$RC" -eq 1

variant plan-slash
set_value SIGN_PLAN "../$BASE.sign.tsv" "$VSHEET"
run_pkg --verify "$VSHEET"
check "E: SIGN_PLAN with a / rc 1 (got $RC)" test "$RC" -eq 1
check "E: ...refused as not a plain name" err_has "plain"

variant plan-nosha
set_value SIGN_PLAN_SHA256 "" "$VSHEET"
run_pkg --verify "$VSHEET"
check "E: plan without SIGN_PLAN_SHA256 rc 1 (got $RC)" test "$RC" -eq 1

variant plan-cover   # the plan forgets the app, its new fingerprint written in the sheet
{ grep -v "^\.$T" "$VDIR/$BASE.sign.tsv" || true; } > "$WORK/plan.cut"
mv "$WORK/plan.cut" "$VDIR/$BASE.sign.tsv"
set_value SIGN_PLAN_SHA256 "$(shasum -a 256 "$VDIR/$BASE.sign.tsv" | cut -c1-64)" "$VSHEET"
run_pkg --verify "$VSHEET"
check "E: plan that no longer signs the app rc 1 (got $RC)" test "$RC" -eq 1
check "E: ...the plan's application names what it misses" err_has "not in the plan"

variant plan-none   # an older sheet, from before the plans
sed -i '' '/^SIGN_PLAN/d' "$VSHEET"
rm -f "$VDIR/$BASE.sign.tsv" "$VDIR/$BASE.entitlements-app.plist"
run_pkg --verify "$VSHEET"
check "E: an older sheet without a plan stays green rc 0 (got $RC)" test "$RC" -eq 0
check "E: ...no plan applied" test -z "$(grep '^SIGN_PLAN_VERIFIED=' "$WORK/out" || true)"

# --- F. comparison ------------------------------------------------------------------------------
run_pkg --compare "$ZIP" "$ZIP"
check "F: same archive compared rc 0 (got $RC)" test "$RC" -eq 0
check "F: ...DIFFERENT=0" out_has '^DIFFERENT=0$'
# shellcheck disable=SC2016
check "F: ...ONLY_A=0 and ONLY_B=0" bash -c 'grep -qx ONLY_A=0 "$1" && grep -qx ONLY_B=0 "$1"' _ "$WORK/out"
check "F: ...SAME = FILES_A" test "$(value SAME "$WORK/out")" = "$(value FILES_A "$WORK/out")"
check "F: ...FILES_A counts the files" test "$(value FILES_A "$WORK/out")" -ge 4

run_pkg --compare "$ZIP" "$WORK/tampered/$BASE.zip"
check "F: changed archive compared rc 0 (got $RC)" test "$RC" -eq 0
check "F: ...DIFFERENT=1" out_has '^DIFFERENT=1$'
check "F: ...names the changed file" out_has '^DIFFERENT_FILE=Treelab.app/Contents/Resources/note.txt'

# --- G. usage -----------------------------------------------------------------------------------
run_pkg --verify
check "G: --verify with no sheet in the default folder rc 2 (got $RC)" test "$RC" -eq 2
check "G: ...the default folder is under HOME/LAB/echanges/moteur" err_has "$WORK/home/LAB/echanges/moteur"
run_pkg --bogus
check "G: unknown option rc 2 (got $RC)" test "$RC" -eq 2
run_pkg --compare "$ZIP"
check "G: --compare with one archive rc 2 (got $RC)" test "$RC" -eq 2

# --- H. notarized sheets (sign-engine.sh --deposit) ---------------------------------------------
cat > "$WORK/fake-stapler" <<'STUB'
#!/usr/bin/env bash
echo "stapler $*" >> "$STUB_LOG"
[[ "$1" == validate ]] && exit "${FAKE_STAPLE_RC:-0}"
exit 0
STUB
cat > "$WORK/fake-spctl" <<'STUB'
#!/usr/bin/env bash
echo "spctl $*" >> "$STUB_LOG"
if ! xattr -p com.apple.quarantine "${@: -1}" > /dev/null 2>&1; then echo "${@: -1}: not quarantined" >&2; exit 9; fi
echo "${@: -1}: accepted" >&2
echo "source=${FAKE_SPCTL_SOURCE:-Notarized Developer ID}" >&2
exit "${FAKE_SPCTL_RC:-0}"
STUB
chmod +x "$WORK/fake-stapler" "$WORK/fake-spctl"
NBASE="$BASE-developer-id"
notarized() { # notarized <name>: a copy of the deposit plus a notarized sheet beside it
  variant "$1"
  cp "$VDIR/$BASE.zip" "$VDIR/$NBASE.zip"
  cp "$VDIR/$BASE.zip.sha256" "$VDIR/$NBASE.zip.sha256"
  sed -i '' "s/  $BASE.zip$/  $NBASE.zip/" "$VDIR/$NBASE.zip.sha256"
  # As sign-engine.sh --deposit writes it: its own archive, no signing plan.
  sed "s/^ARCHIVE=.*/ARCHIVE=$NBASE.zip/; /^SIGN_PLAN/d" "$VSHEET" > "$VDIR/$NBASE.txt"
  printf '%s\n' "TEAM_ID=not set" "NOTARIZATION=Accepted" >> "$VDIR/$NBASE.txt"
  NSHEET="$VDIR/$NBASE.txt"
}
fakes() { EXTRA=(TREELAB_STAPLER="$WORK/fake-stapler" TREELAB_SPCTL="$WORK/fake-spctl" "$@"); }

notarized notarized-ok
: > "$WORK/stub.log"
fakes; run_pkg --verify --dest "$VDIR"
check "H: default --verify with a notarized sheet beside rc 0 (got $RC)" test "$RC" -eq 0
check "H: ...both sheets verified" out_has '^SHEETS=2$'
check "H: ...stapler validate asked" grep -q '^stapler validate' "$WORK/stub.log"
check "H: ...Gatekeeper asked" grep -q '^spctl -a -vv -t exec' "$WORK/stub.log"
check "H: ...not for the ad hoc sheet (one Gatekeeper call)" test "$(grep -c '^spctl' "$WORK/stub.log")" -eq 1

notarized notarized-gk
fakes FAKE_SPCTL_RC=3; run_pkg --verify "$NSHEET"
check "H: Gatekeeper refusal rc 1 (got $RC)" test "$RC" -eq 1
check "H: ...names Gatekeeper" err_has "gatekeeper"
notarized notarized-source
fakes "FAKE_SPCTL_SOURCE=Unnotarized Developer ID"; run_pkg --verify "$NSHEET"
check "H: Gatekeeper source not notarized rc 1 (got $RC)" test "$RC" -eq 1
notarized notarized-staple
fakes FAKE_STAPLE_RC=65; run_pkg --verify "$NSHEET"
check "H: stapler validation failure rc 1 (got $RC)" test "$RC" -eq 1
check "H: ...names the stapled ticket" err_has "stapl"
notarized notarized-team
set_value TEAM_ID ABCDEFGHIJ "$NSHEET"
fakes; run_pkg --verify "$NSHEET"
check "H: team not matching the signature rc 1 (got $RC)" test "$RC" -eq 1
check "H: ...names the team" err_has "team"
notarized notarized-adhoc-archive
cp "$VSHEET" "$NSHEET"   # named -developer-id, but it names the ad hoc archive and promises no notarization
fakes; run_pkg --verify --dest "$VDIR"
check "H: a -developer-id sheet naming the ad hoc archive rc 1 (got $RC)" test "$RC" -eq 1
check "H: ...names ARCHIVE" err_has "ARCHIVE"
notarized notarized-no-notarization
set_value NOTARIZATION "" "$NSHEET"
fakes; run_pkg --verify "$NSHEET"
check "H: a -developer-id sheet without NOTARIZATION rc 1 (got $RC)" test "$RC" -eq 1
check "H: ...names NOTARIZATION" err_has "NOTARIZATION"
notarized notarized-orphan
rm -f "$NSHEET"
fakes; run_pkg --verify --dest "$VDIR"
check "H: default --verify with a notarized archive without its sheet rc 1 (got $RC)" test "$RC" -eq 1
check "H: ...names it" err_has "$NBASE.zip"

if ((failures > 0)); then
  echo "test-package: $failures failure(s)" >&2
  exit 1
fi
echo "test-package: all passed"
