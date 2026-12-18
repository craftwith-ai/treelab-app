#!/usr/bin/env bash
# Tests how the command palette's Nucleo library (Native/CommandPaletteNucleoFFI, built by
# scripts/build-command-palette-nucleo-ffi.sh from an Xcode phase) is compiled:
#   A. Cargo gets --locked: the crate versions are those of its Cargo.lock, never newer ones;
#   B. rustup and Cargo run in the crate's folder, so its rust-toolchain.toml chooses the compiler;
#   C. that file names one exact Rust version, which scripts/treelab/build.sh installs.
# A fake Cargo and rustup record their folder and arguments; a tiny library stands in for the real one.
# Usage: scripts/treelab/test-nucleo-build.sh   (exit 0 = all pass)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
CRATE="$REPO/Native/CommandPaletteNucleoFFI"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/treelab-nucleo-build.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

failures=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

mkdir -p "$WORK/bin"
printf 'void f(void) {}\n' >"$WORK/lib.c"
xcrun clang -dynamiclib -o "$WORK/stand-in.dylib" "$WORK/lib.c"

# Cargo writes the stand-in where the real build puts the library, under a target folder of the test.
cat >"$WORK/bin/cargo" <<'SH'
#!/bin/bash
printf '%s|%s\n' "$(pwd -P)" "$*" >>"$FAKE_LOG/cargo"
target=""
while (($#)); do [[ "$1" == --target ]] && target="$2"; shift; done
mkdir -p "$FAKE_TARGET/$target/release"
cp "$FAKE_LIB" "$FAKE_TARGET/$target/release/libcmux_command_palette_nucleo_ffi.dylib"
SH
cat >"$WORK/bin/rustup" <<'SH'
#!/bin/bash
printf '%s|%s\n' "$(pwd -P)" "$*" >>"$FAKE_LOG/rustup"
[[ "$1 $2" == "target list" ]] && echo aarch64-apple-darwin
exit 0
SH
chmod +x "$WORK/bin/cargo" "$WORK/bin/rustup"
mkdir -p "$WORK/logs"

# The script runs from a copy of its files, so the checkout's own target folder is never touched.
COPY="$WORK/repo"
mkdir -p "$COPY/scripts" "$COPY/Native/CommandPaletteNucleoFFI"
cp "$REPO/scripts/build-command-palette-nucleo-ffi.sh" "$REPO/scripts/build-phase-caller-path.sh" "$COPY/scripts/"
cp "$CRATE/Cargo.toml" "$CRATE/Cargo.lock" "$COPY/Native/CommandPaletteNucleoFFI/"
if [[ -f "$CRATE/rust-toolchain.toml" ]]; then cp "$CRATE/rust-toolchain.toml" "$COPY/Native/CommandPaletteNucleoFFI/"; fi
rc=0
(cd "$WORK" && env -i HOME="$WORK" PATH="$WORK/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
  FAKE_LOG="$WORK/logs" FAKE_TARGET="$COPY/Native/CommandPaletteNucleoFFI/target" FAKE_LIB="$WORK/stand-in.dylib" \
  CMUX_NUCLEO_FFI_TARGETS=aarch64-apple-darwin \
  /bin/bash "$COPY/scripts/build-command-palette-nucleo-ffi.sh") >"$WORK/out" 2>&1 || rc=$?
if [[ $rc -eq 0 ]]; then pass "the build ends rc 0"; else fail "the build ended rc $rc: $(tail -5 "$WORK/out")"; fi

# A
if grep -q 'build .*--locked' "$WORK/logs/cargo" 2>/dev/null; then
  pass "A Cargo builds with --locked"
else
  fail "A Cargo builds without --locked: $(cat "$WORK/logs/cargo" 2>/dev/null)"
fi

# B
crate_real="$(cd "$COPY/Native/CommandPaletteNucleoFFI" && pwd -P)"
if [[ -s "$WORK/logs/cargo" ]] && ! grep -qv "^$crate_real|" "$WORK/logs/cargo" "$WORK/logs/rustup"; then
  pass "B rustup and Cargo run in the crate's folder"
else
  fail "B rustup or Cargo ran elsewhere: $(cat "$WORK/logs/cargo" "$WORK/logs/rustup" 2>/dev/null)"
fi

# C
channel="$(awk -F '"' '/^[[:space:]]*channel[[:space:]]*=/{print $2; exit}' "$CRATE/rust-toolchain.toml" 2>/dev/null || true)"
if [[ "$channel" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  pass "C the crate's rust-toolchain.toml names Rust $channel"
else
  fail "C Native/CommandPaletteNucleoFFI/rust-toolchain.toml names no exact Rust version (got '${channel}')"
fi
if grep -q 'Native/CommandPaletteNucleoFFI/rust-toolchain.toml' "$REPO/scripts/treelab/build.sh"; then
  pass "C build.sh installs the crate's Rust"
else
  fail "C build.sh does not install the Rust of Native/CommandPaletteNucleoFFI/rust-toolchain.toml"
fi

if ((failures > 0)); then
  echo "$failures test(s) failed" >&2
  exit 1
fi
echo "all Nucleo build tests passed"
