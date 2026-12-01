#!/usr/bin/env bash
# Tests the live Computer Use switch read by Resources/bin/cmux-codex-wrapper
# (cmux_codex_computer_use_app_enabled). The app exports its Application Support folder in
# CMUX_APP_SUPPORT_DIR (AppBranding); the wrapper reads the switch there, never in cmux's folder:
#   A. without the variable, cmux's cmux-cua/enabled decides (upstream unchanged);
#   B. without the variable, cmux's legacy computer-use/enabled decides when the new file is absent;
#   C. without the variable and without a file, CMUX_COMPUTER_USE_APP_ENABLED decides (default on);
#   D. with the variable, the brand's "1" wins over cmux's "0";
#   E. with the variable, the brand's "0" wins over cmux's "1";
#   F. with the variable and no brand file, cmux's "0" is ignored (spawn-time value, default on);
#   G. with the variable and no brand file, CMUX_COMPUTER_USE_APP_ENABLED=0 still disables;
#   H. the app exports the variable from AppBranding, next to the Computer Use runtime paths.
# Usage: scripts/treelab/test-codex-wrapper-cua-setting.sh   (exit 0 = all pass)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
WRAPPER="${CODEX_WRAPPER:-$REPO/Resources/bin/cmux-codex-wrapper}"   # override: red wrapper
APP_SOURCES="${CODEX_WRAPPER_APP_SOURCES:-$REPO}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/treelab-codex-wrapper-cua-setting.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

FUNCTION="$WORK/function.sh"
sed -n '/^cmux_codex_computer_use_app_enabled()/,/^}/p' "$WRAPPER" >"$FUNCTION"
[[ -s "$FUNCTION" ]] || { echo "FAIL: cmux_codex_computer_use_app_enabled not found in $WRAPPER" >&2; exit 1; }

failures=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

CMUX_SUPPORT="Library/Application Support/cmux"
BRAND_SUPPORT="Library/Application Support/sh.treelab.app"

# new_home <name> [relative-file value]... : a fresh HOME holding the given switch files.
new_home() {
  local home="$WORK/$1"
  shift
  mkdir -p "$home"
  while (($# > 0)); do
    mkdir -p "$home/$(dirname "$1")"
    printf '%s\n' "$2" >"$home/$1"
    shift 2
  done
  printf '%s' "$home"
}

# expect <label> <on|off> <home> [VAR=value]... : runs the function with only those variables.
expect() {
  local label="$1" want="$2" home="$3" got
  shift 3
  if env -i PATH="/usr/bin:/bin" HOME="$home" "$@" bash -c 'source "$1"; cmux_codex_computer_use_app_enabled' \
    _ "$FUNCTION"; then
    got=on
  else
    got=off
  fi
  if [[ "$got" == "$want" ]]; then pass "$label"; else fail "$label: $got, want $want"; fi
}

home="$(new_home a "$CMUX_SUPPORT/cmux-cua/enabled" 0)"
expect "A without the variable, cmux's switch decides" off "$home"

home="$(new_home b "$CMUX_SUPPORT/computer-use/enabled" 0)"
expect "B without the variable, cmux's legacy switch decides" off "$home"

home="$(new_home c)"
expect "C without the variable or a file, default on" on "$home"
expect "C without the variable or a file, spawn-time off" off "$home" CMUX_COMPUTER_USE_APP_ENABLED=0

home="$(new_home d "$CMUX_SUPPORT/cmux-cua/enabled" 0 "$BRAND_SUPPORT/cmux-cua/enabled" 1)"
expect "D the brand's on wins over cmux's off" on "$home" CMUX_APP_SUPPORT_DIR="$home/$BRAND_SUPPORT"

home="$(new_home e "$CMUX_SUPPORT/cmux-cua/enabled" 1 "$BRAND_SUPPORT/cmux-cua/enabled" 0)"
expect "E the brand's off wins over cmux's on" off "$home" CMUX_APP_SUPPORT_DIR="$home/$BRAND_SUPPORT"

home="$(new_home f "$CMUX_SUPPORT/cmux-cua/enabled" 0 "$CMUX_SUPPORT/computer-use/enabled" 0)"
expect "F no brand file: cmux's off is ignored" on "$home" CMUX_APP_SUPPORT_DIR="$home/$BRAND_SUPPORT"

home="$(new_home g "$CMUX_SUPPORT/cmux-cua/enabled" 1)"
expect "G no brand file: spawn-time off still disables" off "$home" \
  CMUX_APP_SUPPORT_DIR="$home/$BRAND_SUPPORT" CMUX_COMPUTER_USE_APP_ENABLED=0

# H
if grep -q 'applicationSupportDirectoryEnvironmentKey = "CMUX_APP_SUPPORT_DIR"' \
  "$APP_SOURCES/Packages/macOS/CmuxTerminal/Sources/CmuxTerminal/Spawn/TerminalSurface+StartupEnvironment.swift" \
  && grep -q 'TerminalSurface.applicationSupportDirectoryEnvironmentKey' "$APP_SOURCES/Sources/cmuxApp.swift"; then
  pass "H the app exports CMUX_APP_SUPPORT_DIR"
else
  fail "H the app exports CMUX_APP_SUPPORT_DIR"
fi

if ((failures > 0)); then
  echo "$failures test(s) failed" >&2
  exit 1
fi
echo "all codex wrapper Computer Use switch tests passed"
