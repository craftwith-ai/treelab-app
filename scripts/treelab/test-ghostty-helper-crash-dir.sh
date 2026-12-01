#!/usr/bin/env bash
# Tests where the Ghostty CLI helper bundled in the app (Contents/Resources/bin/ghostty, built by
# scripts/build-ghostty-cli-helper.sh from the build-app-bundled-resources.sh phase) writes its crash
# reports. Sentry is on in that helper, so a crash writes <uuid>.ghosttycrash under
# $XDG_STATE_HOME/<crash-report-subdir>; Treelab's helper must use its own folder, never cmux's:
#   A. without the variable, the helper is built with cmux/crash (upstream unchanged);
#   B. with CMUX_GHOSTTY_HELPER_CRASH_REPORT_SUBDIR=treelab/crash, it is built with treelab/crash;
#   C. a helper cached for cmux/crash is never reused for another folder: Zig builds again;
#   D. scripts/treelab/build.sh hands the build treelab/crash and a helper cache of its own;
#   E. the bundled-resources phase rebuilds when the folder changes (it is in its fingerprint).
# A fake Zig records its arguments and writes an empty helper: nothing is compiled.
# Usage: scripts/treelab/test-ghostty-helper-crash-dir.sh   (exit 0 = all pass)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
HELPER="$REPO/scripts/build-ghostty-cli-helper.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/treelab-ghostty-helper-crash-dir.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

failures=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

FAKE_ZIG="$WORK/zig"
cat >"$FAKE_ZIG" <<'SH'
#!/bin/bash
if [[ "${1:-}" == "version" ]]; then echo "0.0.0-fake"; exit 0; fi
printf '%s\n' "$*" >>"$FAKE_ZIG_LOG"
prefix=""
while (($#)); do
  if [[ "$1" == "--prefix" ]]; then prefix="$2"; fi
  shift
done
mkdir -p "$prefix/bin"
printf '#!/bin/sh\n' >"$prefix/bin/ghostty"
chmod +x "$prefix/bin/ghostty"
SH
chmod +x "$FAKE_ZIG"

# build_helper <log> <cache dir> [crash subdir]: runs the helper build in a clean environment.
build_helper() {
  local log="$1" cache="$2" vars=()
  (($# > 2)) && vars+=(CMUX_GHOSTTY_HELPER_CRASH_REPORT_SUBDIR="$3")
  : >"$log"
  env -i HOME="$WORK/home" PATH="/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="$WORK" \
    CMUX_ZIG="$FAKE_ZIG" ZIG_REQUIRED="0.0.0-fake" FAKE_ZIG_LOG="$log" \
    CMUX_GHOSTTY_HELPER_CACHE_DIR="$cache" ${vars[@]+"${vars[@]}"} \
    /bin/bash "$HELPER" --target aarch64-macos --output "$WORK/out/ghostty" >"$log.out" 2>&1
}

# A
build_helper "$WORK/a.log" "$WORK/cache-a"
if grep -q -- '-Dcrash-report-subdir=cmux/crash ' "$WORK/a.log"; then
  pass "A without the variable, the helper keeps cmux/crash"
else
  fail "A without the variable: $(cat "$WORK/a.log" "$WORK/a.log.out")"
fi

# B
build_helper "$WORK/b.log" "$WORK/cache-b" treelab/crash
if grep -q -- '-Dcrash-report-subdir=treelab/crash ' "$WORK/b.log" && ! grep -q 'cmux/crash' "$WORK/b.log"; then
  pass "B the variable sets the helper's crash folder"
else
  fail "B with treelab/crash: $(cat "$WORK/b.log" "$WORK/b.log.out")"
fi

# C
build_helper "$WORK/c1.log" "$WORK/cache-c"
build_helper "$WORK/c2.log" "$WORK/cache-c" treelab/crash
if grep -q -- '-Dcrash-report-subdir=treelab/crash ' "$WORK/c2.log"; then
  pass "C a helper cached for cmux/crash is not reused for treelab/crash"
else
  fail "C Zig did not build for treelab/crash (cached cmux helper reused): $(cat "$WORK/c2.log.out")"
fi

# D
BUILD="$REPO/scripts/treelab/build.sh"
if grep -qE '^[[:space:]]*CMUX_GHOSTTY_HELPER_CRASH_REPORT_SUBDIR="treelab/crash"$' "$BUILD"; then
  pass "D build.sh hands the build treelab/crash"
else
  fail "D build.sh does not set CMUX_GHOSTTY_HELPER_CRASH_REPORT_SUBDIR=treelab/crash"
fi
if grep -qE '^[[:space:]]*CMUX_GHOSTTY_HELPER_CACHE_DIR="\$HOME/\.cache/treelab/ghostty-cli-helper"$' "$BUILD"; then
  pass "D build.sh keeps its helper cache in its own folder"
else
  fail "D build.sh does not set CMUX_GHOSTTY_HELPER_CACHE_DIR under ~/.cache/treelab"
fi

# E
if grep -q 'CMUX_GHOSTTY_HELPER_CRASH_REPORT_SUBDIR' "$REPO/scripts/build-app-bundled-resources.sh"; then
  pass "E the bundled-resources fingerprint includes the crash folder"
else
  fail "E build-app-bundled-resources.sh ignores CMUX_GHOSTTY_HELPER_CRASH_REPORT_SUBDIR"
fi

if ((failures > 0)); then
  echo "$failures test(s) failed" >&2
  exit 1
fi
echo "all ghostty helper crash folder tests passed"
