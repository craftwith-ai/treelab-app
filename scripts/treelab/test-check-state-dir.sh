#!/usr/bin/env bash
# Tests scripts/treelab/check-state-dir.sh on small fixture trees, then on this repository:
#   A. a tree with only allowed forms passes: comments, the cmux value in TreelabBranding.swift,
#      a script fallback behind CMUX_USER_STATE_DIR, an allow-listed text, `com.cmuxterm.app`;
#   B. a Swift path component ".cmuxterm" in Sources/ fails and is named path:line;
#   C. a script path "$HOME/.cmuxterm" without the variable fails;
#   D. a package source fails; a package test does not count;
#   E. an allow-listed text moved to another file fails (the list is per file);
#   F. this repository passes;
#   G. a shell `case` arm hard-coding .cmuxterm fails (a leading `*` is no comment in a script);
#   H. a Swift raw string `#"…"#` fails (a leading `#` is no comment in Swift);
#   I. a Swift line naming CMUX_USER_STATE_DIR in a trailing comment still fails;
#   J. a Swift fallback `env["CMUX_USER_STATE_DIR"] ?? …/.cmuxterm` fails (the app never has it);
#   K. a script fallback outside `${CMUX_USER_STATE_DIR:-…/.cmuxterm}` fails, even naming it;
#   L. an agent-chat source fails; its tests do not count.
# Usage: scripts/treelab/test-check-state-dir.sh   (exit 0 = all pass)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${CHECK_STATE_DIR_SCRIPT:-$HERE/check-state-dir.sh}"   # override: red check
REPO="$(cd "$HERE/../.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/treelab-check-state-dir-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

failures=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

# A clean fixture tree: every allowed form, nothing offending.
make_tree() {
  local root="$1"
  mkdir -p "$root/Sources" "$root/CLI" "$root/Resources/bin" "$root/Resources/shell-integration" \
    "$root/Packages/macOS/CmuxFoundation/Sources/CmuxFoundation/Branding" \
    "$root/Packages/macOS/Pkg/Sources/Pkg" "$root/Packages/macOS/Pkg/Tests/PkgTests" \
    "$root/agent-chat/test" "$root/scripts/treelab"
  cat >"$root/Sources/Doc.swift" <<'SWIFT'
/* Upstream: ~/.cmuxterm/doc.json
 * still ~/.cmuxterm here
 */
SWIFT
  cat >"$root/agent-chat/sources.ts" <<'TS'
// Hook stores live in the brand's folder (upstream cmux: ~/.cmuxterm).
/** Directory holding hook sessions (~/.cmuxterm for upstream cmux). */
TS
  cat >"$root/agent-chat/test/sources.test.ts" <<'TS'
mkdirSync(join(home, ".cmuxterm"), { recursive: true });
TS
  cat >"$root/Sources/Store.swift" <<'SWIFT'
/// Upstream kept this in `~/.cmuxterm/store.json`.
// The old ~/.cmuxterm path is gone.
let id = "com.cmuxterm.app"
let url = AppBranding.current.userStateDirectory(homeDirectory: home)
let message = String(localized: "store.error", defaultValue: "Check ~/.cmuxterm/store.json.")
SWIFT
  cat >"$root/Packages/macOS/CmuxFoundation/Sources/CmuxFoundation/Branding/TreelabBranding.swift" <<'SWIFT'
    userStateLocation: .homeFolder(".cmuxterm"),
SWIFT
  cat >"$root/Resources/bin/wrapper" <<'SH'
#!/bin/bash
# keep it next to the shims in ~/.cmuxterm
local dir="${CMUX_USER_STATE_DIR:-${HOME%/}/.cmuxterm}"
SH
  cat >"$root/Packages/macOS/Pkg/Tests/PkgTests/PathTests.swift" <<'SWIFT'
let expected = home.appendingPathComponent(".cmuxterm")
SWIFT
  printf '%s\t%s\n' "Sources/Store.swift" \
    'let message = String(localized: "store.error", defaultValue: "Check ~/.cmuxterm/store.json.")' \
    >"$root/scripts/treelab/check-state-dir.allow"
}

# run <label> <expected exit> <root> [text expected in the output]
run() {
  local label="$1" expected="$2" root="$3" needle="${4:-}" rc=0 out
  out="$("$SCRIPT" "$root" 2>&1)" || rc=$?
  if [[ "$rc" != "$expected" ]]; then
    fail "$label: exit $rc, expected $expected"; echo "$out" >&2; return
  fi
  if [[ -n "$needle" && "$out" != *"$needle"* ]]; then
    fail "$label: output does not name $needle"; echo "$out" >&2; return
  fi
  pass "$label"
}

make_tree "$WORK/a"
run "A. allowed forms pass" 0 "$WORK/a"

make_tree "$WORK/b"
printf '%s\n' 'let dir = home.appendingPathComponent(".cmuxterm", isDirectory: true)' >>"$WORK/b/Sources/Store.swift"
run "B. a Swift .cmuxterm path fails" 1 "$WORK/b" "Sources/Store.swift:6:"

make_tree "$WORK/c"
printf '%s\n' 'local shim_state="${HOME:-}/.cmuxterm"' >"$WORK/c/Resources/shell-integration/integration.zsh"
run "C. a script .cmuxterm path fails" 1 "$WORK/c" "Resources/shell-integration/integration.zsh:1:"

make_tree "$WORK/d"
printf '%s\n' 'let dir = home.appendingPathComponent(".cmuxterm/agent-moves")' >"$WORK/d/Packages/macOS/Pkg/Sources/Pkg/Moves.swift"
run "D. a package source fails, its tests do not" 1 "$WORK/d" "Packages/macOS/Pkg/Sources/Pkg/Moves.swift:1:"

make_tree "$WORK/e"
printf '%s\n' 'let message = String(localized: "store.error", defaultValue: "Check ~/.cmuxterm/store.json.")' >"$WORK/e/CLI/Other.swift"
run "E. an allowed text elsewhere fails" 1 "$WORK/e" "CLI/Other.swift:1:"

run "F. this repository passes" 0 "$REPO"

make_tree "$WORK/g"
printf '%s\n' 'case "$x" in' '  *) state_dir="${HOME%/}/.cmuxterm" ;;' 'esac' >"$WORK/g/Resources/bin/case-arm"
run "G. a shell case arm fails" 1 "$WORK/g" "Resources/bin/case-arm:2:"

make_tree "$WORK/g2"
printf '%s\n' 'case "$p" in' '  */.cmuxterm/cmux-cli-shims/*) continue ;;' 'esac' >"$WORK/g2/Resources/bin/case-pattern"
run "G2. a shell case pattern fails" 1 "$WORK/g2" "Resources/bin/case-pattern:2:"

make_tree "$WORK/h"
printf '%s\n' 'let paths = [' '    #"~/.cmuxterm/x"#,' ']' >"$WORK/h/Sources/Raw.swift"
run "H. a Swift raw string fails" 1 "$WORK/h" "Sources/Raw.swift:2:"

make_tree "$WORK/i"
printf '%s\n' 'let d = home.appendingPathComponent(".cmuxterm") // CMUX_USER_STATE_DIR is for scripts' >"$WORK/i/Sources/Trailing.swift"
run "I. a Swift trailing comment naming the variable fails" 1 "$WORK/i" "Sources/Trailing.swift:1:"

make_tree "$WORK/j"
printf '%s\n' 'let d = env["CMUX_USER_STATE_DIR"] ?? home + "/.cmuxterm"' >"$WORK/j/CLI/Fallback.swift"
run "J. a Swift fallback behind the variable fails" 1 "$WORK/j" "CLI/Fallback.swift:1:"

make_tree "$WORK/k"
mkdir -p "$WORK/k/Resources/shell-integration/fish"
printf '%s\n' 'or set shim_state "$HOME/.cmuxterm" # without CMUX_USER_STATE_DIR' >"$WORK/k/Resources/shell-integration/fish/config.fish"
run "K. a script fallback outside the variable form fails" 1 "$WORK/k" "Resources/shell-integration/fish/config.fish:1:"

make_tree "$WORK/l"
printf '%s\n' 'const dir = process.env.X ?? join(home, ".cmuxterm");' >>"$WORK/l/agent-chat/sources.ts"
run "L. an agent-chat source fails, its tests do not" 1 "$WORK/l" "agent-chat/sources.ts:3:"

if ((failures > 0)); then
  echo "test-check-state-dir: $failures failure(s)" >&2
  exit 1
fi
echo "test-check-state-dir: all pass"
