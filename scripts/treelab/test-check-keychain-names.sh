#!/usr/bin/env bash
# Tests scripts/treelab/check-keychain-names.sh on small fixture trees, then on this repository:
#   A. a tree with only allowed forms passes: names read from AppBranding, cmux's bundle
#      identifier alone, the cmux names inside package tests;
#   B. the resume-approvals name hard-coded in Sources/ fails and is named path:line;
#   C. the socket-control name hard-coded in CLI/ fails;
#   D. a package source fails, even in a comment; a package test does not count;
#   E. this repository passes;
#   F. the base of lot 02 (4b0f4f26d) fails: its three files that hard-code the names.
# Usage: scripts/treelab/test-check-keychain-names.sh   (exit 0 = all pass)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${CHECK_KEYCHAIN_NAMES_SCRIPT:-$HERE/check-keychain-names.sh}"   # override: red check
REPO="$(cd "$HERE/../.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/treelab-check-keychain-names-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

failures=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

make_tree() {
  local root="$1"
  mkdir -p "$root/Sources" "$root/CLI" "$root/Packages/macOS/Pkg/Sources/Pkg" \
    "$root/Packages/macOS/Pkg/Tests/PkgTests"
  cat >"$root/Sources/Store.swift" <<'SWIFT'
private static let keychainService = AppBranding.current.surfaceResumeApprovalsKeychainService
let bundle = "com.cmuxterm.app"
SWIFT
  cat >"$root/CLI/cli.swift" <<'SWIFT'
private static let service = AppBranding.current.socketControlKeychainService
SWIFT
  cat >"$root/Packages/macOS/Pkg/Tests/PkgTests/NamesTests.swift" <<'SWIFT'
#expect(AppBranding.cmux.socketControlKeychainService == "com.cmuxterm.app.socket-control")
#expect(AppBranding.cmux.surfaceResumeApprovalsKeychainService == "com.cmuxterm.app.surface-resume-approvals")
SWIFT
}

# Runs the check on a tree; prints its output; returns its exit code.
run_check() { bash "$SCRIPT" "$1" 2>&1; }

expect_exit() {
  local label="$1" want="$2" root="$3" needle="${4:-}" out rc
  set +e
  out="$(run_check "$root")"
  rc=$?
  set -e
  if [[ "$rc" != "$want" ]]; then
    fail "$label: exit $rc, want $want"$'\n'"$out"
    return
  fi
  if [[ -n "$needle" && "$out" != *"$needle"* ]]; then
    fail "$label: output does not name $needle"$'\n'"$out"
    return
  fi
  pass "$label"
}

# A
make_tree "$WORK/a"
expect_exit "A clean tree passes" 0 "$WORK/a"

# B
make_tree "$WORK/b"
echo 'private static let keychainService = "com.cmuxterm.app.surface-resume-approvals"' >>"$WORK/b/Sources/Store.swift"
expect_exit "B resume-approvals name in Sources/ fails" 1 "$WORK/b" "Sources/Store.swift:3:"

# C
make_tree "$WORK/c"
echo 'private static let service = "com.cmuxterm.app.socket-control"' >>"$WORK/c/CLI/cli.swift"
expect_exit "C socket-control name in CLI/ fails" 1 "$WORK/c" "CLI/cli.swift:2:"

# D
make_tree "$WORK/d"
echo '// legacy entry: com.cmuxterm.app.socket-control' >"$WORK/d/Packages/macOS/Pkg/Sources/Pkg/Store.swift"
expect_exit "D package source fails, even in a comment" 1 "$WORK/d" \
  "Packages/macOS/Pkg/Sources/Pkg/Store.swift:1:"

# E
expect_exit "E this repository passes" 0 "$REPO"

# F
mkdir -p "$WORK/f"
git -C "$REPO" archive 4b0f4f26d -- CLI/cmux.swift Sources/SessionPersistence.swift \
  Packages/macOS/CmuxSettings/Sources/CmuxSettings/SocketControl/SocketControlPasswordStore.swift \
  | tar -x -C "$WORK/f"
expect_exit "F base 4b0f4f26d fails" 1 "$WORK/f" "CLI/cmux.swift:3000:"
expect_exit "F base names the resume secret" 1 "$WORK/f" "Sources/SessionPersistence.swift:1022:"

if ((failures > 0)); then
  echo "$failures test(s) failed" >&2
  exit 1
fi
echo "all check-keychain-names tests passed"
