#!/usr/bin/env bash
# Tests where Resources/bin/cmux-claude-wrapper caches the Claude commands it discovers
# (cmux_claude_command_cache_dir). The app exports its own cache folder in CMUX_CACHE_DIR
# (AppBranding); the wrapper caches there, never in the folder of the user's cmux:
#   A. without the variable, the cache stays under ~/Library/Caches/cmux (upstream unchanged);
#   B. with the variable, the cache goes under the app's folder;
#   C. a relative variable is ignored (upstream fallback);
#   D. command discovery uses that folder, with no hard-coded cmux cache path left;
#   E. the app exports the variable from AppBranding, next to CMUX_APP_SUPPORT_DIR.
# Usage: scripts/treelab/test-claude-wrapper-cache-dir.sh   (exit 0 = all pass)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
WRAPPER="${CLAUDE_WRAPPER:-$REPO/Resources/bin/cmux-claude-wrapper}"   # override: red wrapper
APP_SOURCES="${CLAUDE_WRAPPER_APP_SOURCES:-$REPO}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/treelab-claude-wrapper-cache-dir.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

failures=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

FUNCTION="$WORK/function.sh"
sed -n '/^cmux_claude_command_cache_dir()/,/^}/p' "$WRAPPER" >"$FUNCTION"

# cache_dir <home> [CMUX_CACHE_DIR value]: the folder the wrapper's function prints.
cache_dir() {
  local home="$1"
  if (($# > 1)); then
    env -i HOME="$home" CMUX_CACHE_DIR="$2" /bin/bash -c ". '$FUNCTION'; cmux_claude_command_cache_dir"
  else
    env -i HOME="$home" /bin/bash -c ". '$FUNCTION'; cmux_claude_command_cache_dir"
  fi
}

expect_dir() {
  local label="$1" want="$2" got
  shift 2
  if [[ ! -s "$FUNCTION" ]]; then
    fail "$label: cmux_claude_command_cache_dir not found in $WRAPPER"
    return
  fi
  got="$(cache_dir "$@" 2>&1)" || true
  if [[ "$got" == "$want" ]]; then
    pass "$label"
  else
    fail "$label: got '$got', want '$want'"
  fi
}

HOME_DIR="$WORK/home"
mkdir -p "$HOME_DIR"

# A
expect_dir "A without the variable, cmux's cache folder" \
  "$HOME_DIR/Library/Caches/cmux/claude-commands-v1" "$HOME_DIR"

# B
expect_dir "B with the variable, the app's cache folder" \
  "$HOME_DIR/Library/Caches/sh.treelab.app/claude-commands-v1" "$HOME_DIR" "$HOME_DIR/Library/Caches/sh.treelab.app"

# C
expect_dir "C a relative variable is ignored" \
  "$HOME_DIR/Library/Caches/cmux/claude-commands-v1" "$HOME_DIR" "Library/Caches/sh.treelab.app"

# D
discovery="$(sed -n '/^claude_discovered_command_name()/,/^)/p' "$WRAPPER")"
if [[ -z "$discovery" ]]; then
  fail "D claude_discovered_command_name not found in $WRAPPER"
elif [[ "$discovery" != *'"$(cmux_claude_command_cache_dir)"'* ]]; then
  fail "D discovery does not use cmux_claude_command_cache_dir"
elif grep -n 'Library/Caches/cmux/claude-commands' "$WRAPPER" | grep -v '^[0-9]*:[[:space:]]*#' >/dev/null; then
  fail "D a hard-coded Library/Caches/cmux/claude-commands path is left in $WRAPPER"
else
  pass "D discovery uses the function, no hard-coded cmux cache path"
fi

# E
environment="$APP_SOURCES/Packages/macOS/CmuxTerminal/Sources/CmuxTerminal/Spawn/TerminalSurface+StartupEnvironment.swift"
if ! grep -q 'cacheDirectoryEnvironmentKey = "CMUX_CACHE_DIR"' "$environment" 2>/dev/null; then
  fail "E TerminalSurface declares no CMUX_CACHE_DIR key"
elif ! grep -q 'AppBranding.current.cachesDirectory(' "$environment"; then
  fail "E the exported cache folder does not come from AppBranding"
elif ! grep -q 'TerminalSurface.cacheDirectoryEnvironmentKey' "$APP_SOURCES/Sources/cmuxApp.swift"; then
  fail "E the app does not export CMUX_CACHE_DIR"
else
  pass "E the app exports CMUX_CACHE_DIR from AppBranding"
fi

if ((failures > 0)); then
  echo "$failures test(s) failed" >&2
  exit 1
fi
echo "all claude-wrapper cache-dir tests passed"
