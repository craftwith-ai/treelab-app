#!/usr/bin/env bash
# Tests scripts/treelab/package.sh without a real build: a throwaway git repository holds a copy of the
# script, a fake build writes a tiny Treelab.app signed ad hoc, a fake identity check records its call,
# and HOME points inside the test folder (the real ~/LAB/echanges is never touched).
#   A. a clean commit is packaged (a leftover in the work folder is emptied first): archive, sheet and
#      .sha256 deposited, sheet fields right (build script and identity check named), no partial file;
#   B. --verify (every sheet, one named sheet) rc 0, and `shasum -a 256 -c` agrees without the script;
#   C. refused rc 2 before any build: the same commit already deposited, a changed tracked file, an
#      untracked file;
#   D. rc 1 and nothing deposited when the build fails, leaves the tree changed or moves HEAD, and no
#      archive left behind when the deposit stops before its sheet;
#   E. --verify rc 1 for a changed byte, a missing archive, a sheet without SHA256, an archive name with
#      a "/", a wrong version, a wrong .sha256 file, an app whose content no longer matches its
#      signature (archive and fingerprints rebuilt around it), and, by default, a broken sheet or an
#      archive without its sheet next to a good one;
#   F. --compare: 0 difference for the same archive, the changed file named otherwise;
#   G. usage: --verify with no sheet in the default folder and an unknown option are refused rc 2.
# Usage: scripts/treelab/test-package.sh   (exit 0 = all pass)
set -euo pipefail

SCRIPT="${PACKAGE_SCRIPT:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/package.sh}"   # override: red check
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
chmod +x "$WORK/stub-build.sh" "$WORK/stub-check.sh"
: > "$WORK/stub.log"

# A clean repository with the script under test at its usual place.
REPO="$WORK/repo"
mkdir -p "$REPO/scripts/treelab"
if [[ -f "$SCRIPT" ]]; then cp "$SCRIPT" "$REPO/scripts/treelab/package.sh"; fi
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
check "A: one build into build/treelab-package" grep -qx "build $REPO/build/treelab-package" "$WORK/stub.log"
check "A: identity check run on the built app" grep -qx "check $REPO/build/treelab-package/Treelab.app" "$WORK/stub.log"
check "A: stdout gives the sheet" out_has "^SHEET=$SHEET$"

# --- B. verification ----------------------------------------------------------------------------
run_pkg --verify --dest "$DEST"
check "B: --verify (every sheet of --dest) rc 0 (got $RC)" test "$RC" -eq 0
[[ "$RC" -eq 0 ]] || sed 's/^/  err: /' "$WORK/err" >&2
run_pkg --verify "$SHEET"
check "B: --verify <sheet> rc 0 (got $RC)" test "$RC" -eq 0
check "B: shasum -a 256 -c agrees without the script" \
  bash -c 'cd "$1" && shasum -a 256 -c "$2.zip.sha256" >/dev/null' _ "$DEST" "$BASE"

# --- C. refusals before any build ---------------------------------------------------------------
before="$(builds)"
run_pkg --dest "$DEST"
check "C: same commit already deposited refused rc 2 (got $RC)" test "$RC" -eq 2
check "C: ...without building" test "$(builds)" = "$before"
check "C: ...and says it is already there" err_has "already"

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

# --- F. comparison ------------------------------------------------------------------------------
run_pkg --compare "$ZIP" "$ZIP"
check "F: same archive compared rc 0 (got $RC)" test "$RC" -eq 0
check "F: ...DIFFERENT=0" out_has '^DIFFERENT=0$'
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

if ((failures > 0)); then
  echo "test-package: $failures failure(s)" >&2
  exit 1
fi
echo "test-package: all passed"
