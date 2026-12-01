#!/usr/bin/env bash
# Tests scripts/treelab/check-app-support.sh on small fixture trees, then on this repository:
#   A. a tree with only allowed forms passes: the brand's folder, the bundled CLI binary
#      bin/cmux (a file), comments, a logger subsystem, a cmux folder inside package tests;
#   B. a cmux folder in Sources/ fails and is named path:line;
#   C. a cmux folder without isDirectory in CLI/ fails;
#   D. a package source building a path under "cmux/" with appending(path:) fails;
#   E. cmux's Release identifier as a folder (constant or path component) fails;
#   F. an "Application Support/cmux" string fails;
#   G. a line listed in scripts/treelab/check-app-support.allow passes;
#   H. this repository passes;
#   I. the base of lot 03 (841500c4e6) fails: session files and the Ghostty Release config.
# Usage: scripts/treelab/test-check-app-support.sh   (exit 0 = all pass)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${CHECK_APP_SUPPORT_SCRIPT:-$HERE/check-app-support.sh}"   # override: red check
REPO="$(cd "$HERE/../.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/treelab-check-app-support-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

failures=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

make_tree() {
  local root="$1"
  mkdir -p "$root/Sources" "$root/CLI" "$root/Packages/macOS/Pkg/Sources/Pkg" \
    "$root/Packages/macOS/Pkg/Tests/PkgTests"
  cat >"$root/Sources/Store.swift" <<'SWIFT'
/// `~/Library/Application Support/cmux/agent-messages.jsonl` upstream.
// appSupport.appendingPathComponent("cmux", isDirectory: true)
let directory = AppBranding.current.applicationSupportDirectory(in: appSupport)
let cli = resources.appendingPathComponent("cmux", isDirectory: false)
let logger = Logger(subsystem: "com.cmuxterm.app", category: "store")
SWIFT
  cat >"$root/CLI/cli.swift" <<'SWIFT'
let release = CmuxGhosttyConfigPathResolver.releaseBundleIdentifier(for: AppBranding.current)
SWIFT
  cat >"$root/Packages/macOS/Pkg/Tests/PkgTests/FolderTests.swift" <<'SWIFT'
#expect(location.path == support.appendingPathComponent("cmux", isDirectory: true).path)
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
echo '        .appendingPathComponent("cmux", isDirectory: true)' >>"$WORK/b/Sources/Store.swift"
expect_exit "B cmux folder in Sources/ fails" 1 "$WORK/b" "Sources/Store.swift:6:"

# C
make_tree "$WORK/c"
echo 'let store = appSupport.appendingPathComponent("cmux")' >>"$WORK/c/CLI/cli.swift"
expect_exit "C cmux folder without isDirectory in CLI/ fails" 1 "$WORK/c" "CLI/cli.swift:2:"

# D
make_tree "$WORK/d"
echo 'let sessions = appSupport.appending(path: "cmux/sessions")' >"$WORK/d/Packages/macOS/Pkg/Sources/Pkg/Store.swift"
expect_exit "D appending(path:) under cmux/ in a package fails" 1 "$WORK/d" \
  "Packages/macOS/Pkg/Sources/Pkg/Store.swift:1:"

# E
make_tree "$WORK/e"
echo 'public static let releaseBundleIdentifier = "com.cmuxterm.app"' >"$WORK/e/Packages/macOS/Pkg/Sources/Pkg/Paths.swift"
expect_exit "E Release identifier constant fails" 1 "$WORK/e" "Packages/macOS/Pkg/Sources/Pkg/Paths.swift:1:"
make_tree "$WORK/e2"
echo 'let themes = appSupport.appendingPathComponent("com.cmuxterm.app", isDirectory: true)' >>"$WORK/e2/Sources/Store.swift"
expect_exit "E Release identifier as a folder fails" 1 "$WORK/e2" "Sources/Store.swift:6:"

# F
make_tree "$WORK/f"
echo 'let file = home + "/Library/Application Support/cmux/trusted-actions.json"' >>"$WORK/f/CLI/cli.swift"
expect_exit "F Application Support/cmux string fails" 1 "$WORK/f" "CLI/cli.swift:2:"

# G
make_tree "$WORK/g"
echo '        .appendingPathComponent("cmux", isDirectory: true)' >>"$WORK/g/Sources/Store.swift"
mkdir -p "$WORK/g/scripts/treelab"
printf '# listed\nSources/Store.swift\t.appendingPathComponent("cmux", isDirectory: true)\n' \
  >"$WORK/g/scripts/treelab/check-app-support.allow"
expect_exit "G listed line passes" 0 "$WORK/g"

# H
expect_exit "H this repository passes" 0 "$REPO"

# I
mkdir -p "$WORK/i"
git -C "$REPO" archive 841500c4e6 -- \
  Packages/macOS/CmuxWorkspaces/Sources/CmuxWorkspaces/Session/SessionSnapshotFileLocation.swift \
  Packages/macOS/CmuxFoundation/Sources/CmuxFoundation/ConfigPaths/CmuxGhosttyConfigPathResolver.swift \
  Sources/ClosedItemHistory.swift | tar -x -C "$WORK/i"
expect_exit "I base 841500c4e6 fails on the session folder" 1 "$WORK/i" \
  "Packages/macOS/CmuxWorkspaces/Sources/CmuxWorkspaces/Session/SessionSnapshotFileLocation.swift:115:"
expect_exit "I base names the Ghostty Release config" 1 "$WORK/i" \
  "Packages/macOS/CmuxFoundation/Sources/CmuxFoundation/ConfigPaths/CmuxGhosttyConfigPathResolver.swift:15:"
expect_exit "I base names the closed-item history" 1 "$WORK/i" "Sources/ClosedItemHistory.swift:792:"

if ((failures > 0)); then
  echo "$failures test(s) failed" >&2
  exit 1
fi
echo "all check-app-support tests passed"
