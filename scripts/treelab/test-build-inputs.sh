#!/usr/bin/env bash
# Tests what scripts/treelab/build.sh builds from, up to its xcodebuild call, in a throwaway checkout with a fake
# Zig, Xcode, Cargo and curl (nothing is compiled, nothing goes on the network):
#   A. the terminal (GhosttyKit) is compiled here: never downloaded, and neither a copy left in the ghostty folder nor
#      one of the former cache is taken; what the compilation leaves in ghostty/zig-out never reaches the app;
#   B. xcodebuild must use the package versions of Package.resolved; the ghostty helper is never taken from a cache;
#      Zig keeps its own cache in the output folder, its packages (which Zig checks) copied from the user's;
#   C. a compiled GhosttyKit is reused when it has not changed; altered, or with no fingerprint, it is compiled again;
#   D. the Computer Use helper's source is the pinned commit even when the local mirror is altered;
#   E. --fresh uses none of those caches, nor what Cargo kept, and refuses an output folder already filled;
#   F. an upstream merge whose review is missing is not built.
# Usage: scripts/treelab/test-build-inputs.sh   (exit 0 = all pass)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE="$(cd "$HERE/../.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/treelab-build-inputs.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
trap 'rm -rf "$WORK"' EXIT

failures=0
check() { local label="$1"; shift; if "$@"; then echo "ok: $label"; else echo "FAIL: $label" >&2; failures=$((failures + 1)); fi; }

HOME_DIR="$WORK/home"
BIN="$HOME_DIR/.cargo/bin"   # first folder of build.sh's own PATH after Zig's: the fakes hide the real tools
LOGS="$HOME_DIR/logs"
mkdir -p "$BIN" "$LOGS" "$WORK/zig/bin" "$WORK/brew-bin"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$HOME_DIR/.gitconfig"
cat > "$HOME_DIR/.gitconfig" <<'INI'
[user]
	name = test
	email = test@example.invalid
[init]
	defaultBranch = main
[protocol "file"]
	allow = always
INI

# --- fakes ----------------------------------------------------------------------------------------
fake() { cat > "$1"; chmod +x "$1"; }
fake "$WORK/brew-bin/brew" <<SH
#!/bin/bash
case "\$2" in zig@*) echo "$WORK/zig" ;; *) echo "$WORK/none" ;; esac
SH
# Compiles nothing: writes the archive where Ghostty's build puts it, and the folders that build also fills.
fake "$WORK/zig/bin/zig" <<'SH'
#!/bin/bash
if [[ "$1" == version ]]; then echo 0.16.0; exit 0; fi
echo "$*" >> "$HOME/logs/zig"
echo "${ZIG_GLOBAL_CACHE_DIR:-unset}" >> "$HOME/logs/zig-cache"
mkdir -p macos/GhosttyKit.xcframework/macos-arm64_x86_64 zig-out/share/ghostty/themes
echo "compiled here" > macos/GhosttyKit.xcframework/macos-arm64_x86_64/libghostty.a
echo stray > zig-out/share/ghostty/themes/stray
SH
fake "$BIN/curl" <<'SH'
#!/bin/bash
echo "$*" >> "$HOME/logs/curl"
exit 22
SH
fake "$BIN/xcrun" <<'SH'
#!/bin/bash
if [[ "$1" == --find ]]; then echo /usr/bin/true; fi
exit 0
SH
fake "$BIN/cargo" <<'SH'
#!/bin/bash
exit 0
SH
cp "$BIN/cargo" "$BIN/rustup"
# The build stops here, with 65: what it was given is what the tests look at.
fake "$BIN/xcodebuild" <<'SH'
#!/bin/bash
printf '%s\n' "$@" > "$HOME/logs/xcodebuild-args"
env > "$HOME/logs/xcodebuild-env"
exit 65
SH

# --- checkout -------------------------------------------------------------------------------------
commit_all() { git -C "$1" add -A && git -C "$1" commit -q -m "$2"; }
git init -q "$WORK/ghostty-src"
mkdir -p "$WORK/ghostty-src/include" "$WORK/ghostty-src/macos"
echo '    .minimum_zig_version = "0.16.0",' > "$WORK/ghostty-src/build.zig.zon"
echo '// api' > "$WORK/ghostty-src/include/ghostty.h"
echo keep > "$WORK/ghostty-src/macos/keep"
printf 'GhosttyKit.xcframework\nzig-out/\nzig-pkg/\n.zig-cache/\n' > "$WORK/ghostty-src/.gitignore"
commit_all "$WORK/ghostty-src" ghostty
GHOSTTY_SHA="$(git -C "$WORK/ghostty-src" rev-parse HEAD)"
git init -q "$WORK/bonsplit-src"
echo x > "$WORK/bonsplit-src/x"
commit_all "$WORK/bonsplit-src" bonsplit
git init -q "$WORK/cua-src"
printf 'good line\n' > "$WORK/cua-src/telemetry.rs"
printf 'reviewed\n' > "$WORK/cua-src/main.rs"
commit_all "$WORK/cua-src" cua
CUA_PIN="$(git -C "$WORK/cua-src" rev-parse HEAD)"

REPO="$WORK/repo"
git init -q "$REPO"
mkdir -p "$REPO/scripts/treelab" "$REPO/Native/DiffSidecar" "$REPO/Native/CommandPaletteNucleoFFI"
for file in build.sh ghosttykit.sh; do
  if [[ -f "$SOURCE/scripts/treelab/$file" ]]; then cp "$SOURCE/scripts/treelab/$file" "$REPO/scripts/treelab/"; fi
done
cp "$SOURCE/scripts/ensure-ghosttykit.sh" "$SOURCE/scripts/ghostty-zig-version.sh" \
  "$SOURCE/scripts/validate-xcframework-archive.py" "$REPO/scripts/"
# The former build would try the download: the ghostty commit has a pinned archive.
echo "$GHOSTTY_SHA $(printf '%064d' 0)" > "$REPO/scripts/ghosttykit-checksums.txt"
cat > "$REPO/scripts/build-cmux-cua.sh" <<SH
CMUX_CUA_REPO_URL="\${CMUX_CUA_REPO_URL:-file://$WORK/cua-src}"
CMUX_CUA_PINNED_SHA="$CUA_PIN"
SH
# The guard of upstream merges, red once its file exists.
cat > "$REPO/scripts/treelab/build-chain.py" <<PY
import os, sys
sys.exit(1 if sys.argv[1:] == ["--check"] and os.path.exists("$WORK/unreviewed") else 0)
PY
cat > "$REPO/scripts/treelab/cmux-cua-no-telemetry.patch" <<'PATCH'
--- a/telemetry.rs
+++ b/telemetry.rs
@@ -1 +1 @@
-good line
+no telemetry
PATCH
echo 'channel = "1.88.0"' > "$REPO/Native/DiffSidecar/rust-toolchain.toml"
echo 'channel = "1.88.0"' > "$REPO/Native/CommandPaletteNucleoFFI/rust-toolchain.toml"
echo '#include "ghostty/include/ghostty.h"' > "$REPO/ghostty.h"
printf 'GhosttyKit.xcframework\nbuild/\n' > "$REPO/.gitignore"
git -C "$REPO" submodule --quiet add "file://$WORK/ghostty-src" ghostty
git -C "$REPO" submodule --quiet add "file://$WORK/bonsplit-src" vendor/bonsplit
commit_all "$REPO" base

# build [<option>…]: one build; RC, output in $WORK/out. The logs of the fakes start empty.
build() {
  RC=0
  rm -rf "$LOGS"; mkdir "$LOGS"
  env -u DEVELOPER_DIR HOME="$HOME_DIR" PATH="$WORK/brew-bin:$PATH" bash "$REPO/scripts/treelab/build.sh" "$@" \
    > "$WORK/out" 2>&1 || RC=$?
}
reached_xcode() { [[ "$RC" -eq 65 && -f "$LOGS/xcodebuild-args" ]] || { tail -5 "$WORK/out" >&2; return 1; }; }
zig_calls() { if [[ -f "$LOGS/zig" ]]; then grep -c '' "$LOGS/zig"; else echo 0; fi; }
library() { cat "$REPO/GhosttyKit.xcframework/macos-arm64_x86_64/libghostty.a" 2>/dev/null; }
library_is() { [[ "$(library)" == "$1" ]]; }
cua_is_pinned() { [[ "$(cat "$REPO/build/treelab/cmux-cua-src/main.rs" 2>/dev/null)" == reviewed ]]; }
env_has() { grep -qx -- "$1" "$LOGS/xcodebuild-env"; }

# A. Two copies that say they are the right one: in the former cache, and left in the ghostty folder.
KEY="$GHOSTTY_SHA-crashsubdir-cmux-crash-sentry-off-noi18n-v2"
plant() { # plant <xcframework folder>
  mkdir -p "$1/macos-arm64_x86_64"
  echo "from elsewhere" > "$1/macos-arm64_x86_64/libghostty.a"
  echo "$KEY" > "$1/.ghostty_state_key"
}
mkdir -p "$HOME_DIR/.cache/zig/p"
echo package > "$HOME_DIR/.cache/zig/p/dep-1.tar.gz"
build
check "A: first build reaches xcodebuild" reached_xcode
check "A: the terminal is compiled here" library_is "compiled here"
check "A: nothing is downloaded" test ! -e "$LOGS/curl"
check "A: the compilation leaves no ghostty/zig-out for the app to take" test ! -e "$REPO/ghostty/zig-out"
rm -rf "$HOME_DIR/.cache/treelab"
plant "$REPO/ghostty/macos/GhosttyKit.xcframework"
build
check "A: a copy left in the ghostty folder is not taken" library_is "compiled here"
rm -rf "$HOME_DIR/.cache/treelab"
plant "$HOME_DIR/.cache/treelab/ghosttykit/$KEY/GhosttyKit.xcframework"
build
check "A: the former cache is not taken" library_is "compiled here"
mkdir -p "$REPO/ghostty/zig-out/share/ghostty"
build
check "A: a ghostty/zig-out already there is put away too" test ! -e "$REPO/ghostty/zig-out"

# B.
check "B: xcodebuild must use the versions of Package.resolved" \
  grep -qxE -- '-(onlyUsePackageVersionsFromResolvedFile|disableAutomaticPackageResolution)' "$LOGS/xcodebuild-args"
check "B: no helper cache" env_has CMUX_DISABLE_GHOSTTY_HELPER_CACHE=1
check "B: Zig's cache is the output folder's" env_has "ZIG_GLOBAL_CACHE_DIR=$REPO/build/treelab/zig-cache"
check "B: ...with the user's packages" test -f "$REPO/build/treelab/zig-cache/p/dep-1.tar.gz"
# None of the phases of xcodebuild may download it either.
check "B: no prebuilt terminal for the phases" env_has CMUX_GHOSTTYKIT_NO_PREBUILT=1

# C.
build
check "C: unchanged, the compiled terminal is reused" test "$(zig_calls)" -eq 0
check "C: ...and reaches xcodebuild" reached_xcode
alter() { echo "altered" > "$(cd "$REPO/GhosttyKit.xcframework/macos-arm64_x86_64" && pwd -P)/libghostty.a"; }
alter
mkdir -p "$REPO/ghostty/.zig-cache" "$REPO/ghostty/zig-pkg" "$REPO/build/treelab/zig-cache/o"
build
check "C: altered in the cache, it is compiled again" library_is "compiled here"
check "C: ...by Zig" test "$(zig_calls)" -eq 1
check "C: ...from nothing Zig had kept" \
  test ! -e "$REPO/ghostty/.zig-cache" -a ! -e "$REPO/ghostty/zig-pkg" -a ! -e "$REPO/build/treelab/zig-cache/o"
echo more > "$(cd "$REPO/GhosttyKit.xcframework" && pwd -P)/added.h"
build
check "C: a file added to it, it is compiled again" test "$(zig_calls)" -eq 1
check "C: ...without the added file" test ! -e "$REPO/GhosttyKit.xcframework/added.h"
alter
find "$REPO/.git/treelab" -type f -delete 2>/dev/null || true
build
check "C: with no fingerprint, it is compiled again" library_is "compiled here"
cache="$(dirname "$(dirname "$(readlink "$REPO/GhosttyKit.xcframework")")")"
check "C: the fingerprint is outside the cache" test -z "$(find "$cache" -name '*sha256*')"
mkdir -p "$cache/$KEY.lock"
start=$SECONDS
build
check "C: a lock left by a stopped build holds nothing" test $((SECONDS - start)) -lt 60
rm "$REPO/GhosttyKit.xcframework"
plant "$REPO/GhosttyKit.xcframework"
build
check "C: a folder in place of the link is replaced" library_is "compiled here"

# D. The mirror gives other content under the name of the pinned file.
check "D: the helper's source is the pinned one" cua_is_pinned
MIRROR="$HOME_DIR/.cache/treelab/cmux-cua.git"
object_path() { echo "$1/objects/${2:0:2}/${2:2}"; }
alter_mirror() {
  local good evil packs
  good="$(git -C "$WORK/cua-src" rev-parse "$CUA_PIN:main.rs")"
  packs="$(mktemp -d "$WORK/packs.XXXXXX")"
  find "$MIRROR/objects/pack" -type f -exec mv {} "$packs/" \; 2>/dev/null || true
  for pack in "$packs"/*.pack; do
    [[ ! -f "$pack" ]] || git -C "$MIRROR" unpack-objects -q < "$pack"
  done
  evil="$(echo unreviewed | git -C "$MIRROR" hash-object -w --stdin)"
  mkdir -p "$(dirname "$(object_path "$MIRROR" "$good")")"
  rm -f "$(object_path "$MIRROR" "$good")"
  cp "$(object_path "$MIRROR" "$evil")" "$(object_path "$MIRROR" "$good")"
}
alter_mirror
build
check "D: an altered mirror never gives its content to the build" cua_is_pinned
check "D: ...which goes on, from the source itself" reached_xcode
check "D: ...and puts the mirror away" test ! -e "$MIRROR"
build
check "D: the next build makes the mirror again" test -d "$MIRROR"
alter_mirror
mv "$WORK/cua-src" "$WORK/cua-src.away"
build
check "D: with no source to replace it, the build stops (got $RC)" test "$RC" -eq 1
check "D: ...and the mirror stays" test -d "$MIRROR"
mv "$WORK/cua-src.away" "$WORK/cua-src"

# E.
alter
mkdir -p "$REPO/ghostty/.zig-cache" "$REPO/ghostty/zig-pkg" "$REPO/Native/DiffSidecar/target/release"
build --fresh
check "E: --fresh refuses an output folder already filled" test "$RC" -eq 2
build --fresh --output "$WORK/fresh"
check "E: --fresh reaches xcodebuild" reached_xcode
check "E: --fresh compiles the terminal" test "$(zig_calls)" -eq 1
check "E: ...in its own folder" test "$(cd "$REPO/GhosttyKit.xcframework" && pwd -P | grep -c "^$WORK/fresh/")" -eq 1
check "E: ...with nothing Zig had kept in ghostty" test ! -e "$REPO/ghostty/.zig-cache" -a ! -e "$REPO/ghostty/zig-pkg"
check "E: ...nor what Cargo had" test ! -e "$REPO/Native/DiffSidecar/target"
check "E: the helper's source is the pinned one" test "$(cat "$WORK/fresh/cmux-cua-src/main.rs" 2>/dev/null)" = reviewed
check "E: ...and does not come from the mirror" grep -qF "$WORK/cua-src" "$WORK/fresh/cmux-cua-src/.git/FETCH_HEAD"
check "E: the shared caches are left as they were" \
  test "$(cat "$cache/$KEY/GhosttyKit.xcframework/macos-arm64_x86_64/libghostty.a")" = altered

# F.
touch "$WORK/unreviewed"
build
check "F: an upstream merge not reviewed stops the build (got $RC)" test "$RC" -eq 1
check "F: ...before anything runs" test ! -e "$LOGS/zig" -a ! -e "$LOGS/xcodebuild-args"
rm "$WORK/unreviewed"

if ((failures > 0)); then
  echo "FAIL: $failures check(s)" >&2
  exit 1
fi
echo "PASS: build inputs"
