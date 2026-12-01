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
#   I. the base of lot 03 (841500c4e6) fails: session files, the Ghostty Release config and the
#      CLI's settings.json fallback in cmux's Release folder;
#   J. an "Application Support/com.cmuxterm.app" string fails;
#   K. a path under "com.cmuxterm.app/" built with appending(path:) fails;
#   L. a multi-component appendingPathComponent("cmux/…") fails;
#   M. a listed line lets one occurrence through, not a second identical line in the same file.
# Lot 04 (other cmux folders: logs, caches, state, settings):
#   A. also passes: a displayed text naming ~/.config/cmux (lot 05), a brand subfolder named
#      cmux-cua, a script comment and a script fallback listed in the allow file;
#   N. a "Logs/cmux" folder fails;
#   O. a flat "Logs/cmux-update.log" file fails;
#   P. a ".config/cmux/…" path and a ".local/state/cmux" path fail;
#   Q. a ".cache/cmux" path and a cmux reverse-DNS folder ("com.cmuxterm.simulator-tools") fail;
#   R. a script in Resources/bin writing under $HOME/Library/Caches/cmux fails;
#   S. a script reading ~/.config/cmux or ~/.local/state/cmux fails;
#   T. the base of lot 04 (255c1a4be2) fails: startup log, update log, dock.json, the simulator
#      tools cache and the Claude wrapper's command cache.
# Lot 04 review (paths built by concatenation or interpolation, and "~/" constants read as paths):
#   A. also passes: a displayed list naming ~/.config/cmux/cmux.json and a text naming
#      ~/Library/Logs/cmux (lot 05);
#   U. a dot folder of cmux after "+", "\(home)" or any other path piece fails;
#   V. a Library folder of cmux after a path piece fails;
#   W. the dogfood feedback folder "cmux-dogfood-feedback" as a component fails;
#   X. a constant whose whole value is a "~/" cmux path fails (the CLI expands it into a real path).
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
  cat >>"$root/CLI/cli.swift" <<'SWIFT'
let help = "Write a setting to ~/.config/cmux/cmux.json. <value> is JSON"
let cua = AppBranding.current.applicationSupportDirectory(in: support).appendingPathComponent("cmux-cua", isDirectory: true)
SWIFT
  cat >"$root/CLI/docs.swift" <<'SWIFT'
let example = Example(configFiles: [".cmux/cmux.json", "~/.config/cmux/cmux.json"])
let logsHint = "Logs are in ~/Library/Logs/cmux, settings in ~/.config/cmux/cmux.json"
SWIFT
  mkdir -p "$root/Resources/bin" "$root/scripts/treelab"
  cat >"$root/Resources/bin/cmux-wrapper" <<'SH'
#!/usr/bin/env bash
# Upstream cached this under $HOME/Library/Caches/cmux; the app now exports its own folder.
cache="${CMUX_CACHE_DIR:-}"
[[ "$cache" = /* ]] || cache="$HOME/Library/Caches/cmux"
SH
  printf '# cmux fallback
Resources/bin/cmux-wrapper	[[ "$cache" = /* ]] || cache="$HOME/Library/Caches/cmux"
' \
    >"$root/scripts/treelab/check-app-support.allow"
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
expect_exit "C cmux folder without isDirectory in CLI/ fails" 1 "$WORK/c" "CLI/cli.swift:4:"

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
expect_exit "F Application Support/cmux string fails" 1 "$WORK/f" "CLI/cli.swift:4:"

# G
make_tree "$WORK/g"
echo '        .appendingPathComponent("cmux", isDirectory: true)' >>"$WORK/g/Sources/Store.swift"
mkdir -p "$WORK/g/scripts/treelab"
printf '# listed\nSources/Store.swift\t.appendingPathComponent("cmux", isDirectory: true)\n' \
  >>"$WORK/g/scripts/treelab/check-app-support.allow"
expect_exit "G listed line passes" 0 "$WORK/g"

# H
expect_exit "H this repository passes" 0 "$REPO"

# J
make_tree "$WORK/j"
echo 'static let fallback = "~/Library/Application Support/com.cmuxterm.app/settings.json"' >>"$WORK/j/CLI/cli.swift"
expect_exit "J Application Support/com.cmuxterm.app string fails" 1 "$WORK/j" "CLI/cli.swift:4:"

# K
make_tree "$WORK/k"
echo 'let config = appSupport.appending(path: "com.cmuxterm.app/config.ghostty")' \
  >"$WORK/k/Packages/macOS/Pkg/Sources/Pkg/Paths.swift"
expect_exit "K appending(path:) under com.cmuxterm.app/ fails" 1 "$WORK/k" \
  "Packages/macOS/Pkg/Sources/Pkg/Paths.swift:1:"

# L
make_tree "$WORK/l"
echo 'let prefs = appSupport.appendingPathComponent("cmux/diff-viewer/preferences.json")' >>"$WORK/l/Sources/Store.swift"
expect_exit "L multi-component appendingPathComponent under cmux/ fails" 1 "$WORK/l" "Sources/Store.swift:6:"

# M
make_tree "$WORK/m"
echo '        .appendingPathComponent("cmux", isDirectory: true)' >>"$WORK/m/Sources/Store.swift"
echo '        .appendingPathComponent("cmux", isDirectory: true)' >>"$WORK/m/Sources/Store.swift"
mkdir -p "$WORK/m/scripts/treelab"
printf '# listed once\nSources/Store.swift\t.appendingPathComponent("cmux", isDirectory: true)\n' \
  >>"$WORK/m/scripts/treelab/check-app-support.allow"
expect_exit "M a second identical line beyond the listed one fails" 1 "$WORK/m" "Sources/Store.swift:7:"

# N
make_tree "$WORK/n"
echo '            .appendingPathComponent("Logs/cmux", isDirectory: true)' >>"$WORK/n/Sources/Store.swift"
expect_exit "N Logs/cmux folder fails" 1 "$WORK/n" "Sources/Store.swift:6:"

# O
make_tree "$WORK/o"
echo '        logURL = logsDir.appendingPathComponent("Logs/cmux-update.log")' >>"$WORK/o/Sources/Store.swift"
expect_exit "O flat Logs/cmux-update.log fails" 1 "$WORK/o" "Sources/Store.swift:6:"

# P
make_tree "$WORK/p"
echo '            .appendingPathComponent(".config/cmux/dock.json", isDirectory: false)' >>"$WORK/p/Sources/Store.swift"
echo '    static let installedSkillRelativePath = ".config/cmux/skills/cmux-cloud.md"' >>"$WORK/p/Sources/Store.swift"
echo 'let scratch = home.appending(path: ".local/state/cmux/agent-artifacts")' >>"$WORK/p/CLI/cli.swift"
expect_exit "P .config/cmux path fails" 1 "$WORK/p" "Sources/Store.swift:6:"
expect_exit "P .config/cmux relative constant fails" 1 "$WORK/p" "Sources/Store.swift:7:"
expect_exit "P .local/state/cmux path fails" 1 "$WORK/p" "CLI/cli.swift:4:"

# Q
make_tree "$WORK/q"
echo 'let cache = home.appendingPathComponent(".cache/cmux/task-attachments")' >>"$WORK/q/CLI/cli.swift"
echo '                .appendingPathComponent("com.cmuxterm.simulator-tools", isDirectory: true)' \
  >"$WORK/q/Packages/macOS/Pkg/Sources/Pkg/Adapter.swift"
expect_exit "Q .cache/cmux path fails" 1 "$WORK/q" "CLI/cli.swift:4:"
expect_exit "Q cmux reverse-DNS folder fails" 1 "$WORK/q" "Packages/macOS/Pkg/Sources/Pkg/Adapter.swift:1:"

# R
make_tree "$WORK/r"
echo '        "$HOME/Library/Caches/cmux/claude-commands-v1" 2>/dev/null <<PERL' >>"$WORK/r/Resources/bin/cmux-wrapper"
expect_exit "R script cache under Library/Caches/cmux fails" 1 "$WORK/r" "Resources/bin/cmux-wrapper:5:"

# S
make_tree "$WORK/s"
echo 'config="$HOME/.config/cmux/cmux.json"' >>"$WORK/s/Resources/bin/cmux-wrapper"
echo 'state="${HOME}/.local/state/cmux/lifecycle"' >>"$WORK/s/Resources/bin/cmux-wrapper"
expect_exit "S script reading .config/cmux fails" 1 "$WORK/s" "Resources/bin/cmux-wrapper:5:"
expect_exit "S script reading .local/state/cmux fails" 1 "$WORK/s" "Resources/bin/cmux-wrapper:6:"

# T
mkdir -p "$WORK/t"
git -C "$REPO" archive 255c1a4be2 -- \
  Sources/App/StartupBreadcrumbLog.swift Sources/Update/UpdateLogStore.swift Sources/DockSplitStore+Config.swift \
  Packages/macOS/CmuxSimulator/Sources/CmuxSimulatorWorker/Accessibility/SimulatorAXSettingsAdapter.swift \
  Resources/bin/cmux-claude-wrapper | tar -x -C "$WORK/t"
expect_exit "T base 255c1a4be2 fails on the startup log" 1 "$WORK/t" "Sources/App/StartupBreadcrumbLog.swift:115:"
expect_exit "T base names the update log" 1 "$WORK/t" "Sources/Update/UpdateLogStore.swift:20:"
expect_exit "T base names dock.json" 1 "$WORK/t" "Sources/DockSplitStore+Config.swift:242:"
expect_exit "T base names the simulator tools cache" 1 "$WORK/t" \
  "Packages/macOS/CmuxSimulator/Sources/CmuxSimulatorWorker/Accessibility/SimulatorAXSettingsAdapter.swift:36:"
expect_exit "T base names the Claude command cache" 1 "$WORK/t" "Resources/bin/cmux-claude-wrapper:1569:"

# U (the CLI tree ends at line 3)
make_tree "$WORK/u"
echo 'let dock = NSHomeDirectory() + "/.config/cmux/dock.json"' >>"$WORK/u/CLI/cli.swift"
echo 'let crash = "\(home)/.local/state/cmux/crash"' >>"$WORK/u/CLI/cli.swift"
echo 'let attachments = URL(fileURLWithPath: home + "/.cache/cmux-dogfood-feedback")' >>"$WORK/u/CLI/cli.swift"
expect_exit "U .config/cmux after + fails" 1 "$WORK/u" "CLI/cli.swift:4:"
expect_exit "U .local/state/cmux after an interpolation fails" 1 "$WORK/u" "CLI/cli.swift:5:"
expect_exit "U .cache/cmux-… after + fails" 1 "$WORK/u" "CLI/cli.swift:6:"

# V
make_tree "$WORK/v"
echo 'let hangs = NSHomeDirectory() + "/Library/Logs/cmux/hangs"' >>"$WORK/v/Sources/Store.swift"
echo 'let caches = "\(home)/Library/Caches/cmux"' >>"$WORK/v/Sources/Store.swift"
expect_exit "V Library/Logs/cmux after + fails" 1 "$WORK/v" "Sources/Store.swift:6:"
expect_exit "V Library/Caches/cmux after an interpolation fails" 1 "$WORK/v" "Sources/Store.swift:7:"

# W
make_tree "$WORK/w"
echo '    .appendingPathComponent(".cache").appendingPathComponent("cmux-dogfood-feedback")' \
  >"$WORK/w/Packages/macOS/Pkg/Sources/Pkg/Feedback.swift"
expect_exit "W dogfood feedback folder fails" 1 "$WORK/w" "Packages/macOS/Pkg/Sources/Pkg/Feedback.swift:1:"

# X
make_tree "$WORK/x"
echo '    static let primarySettingsDisplayPath = "~/.config/cmux/cmux.json"' >>"$WORK/x/CLI/cli.swift"
echo '    static let hangsPath: String = "~/Library/Logs/cmux/hangs"' >>"$WORK/x/CLI/cli.swift"
expect_exit "X ~/.config/cmux constant read as a path fails" 1 "$WORK/x" "CLI/cli.swift:4:"
expect_exit "X ~/Library/Logs/cmux constant fails" 1 "$WORK/x" "CLI/cli.swift:5:"

# I
mkdir -p "$WORK/i"
git -C "$REPO" archive 841500c4e6 -- \
  Packages/macOS/CmuxWorkspaces/Sources/CmuxWorkspaces/Session/SessionSnapshotFileLocation.swift \
  Packages/macOS/CmuxFoundation/Sources/CmuxFoundation/ConfigPaths/CmuxGhosttyConfigPathResolver.swift \
  Sources/ClosedItemHistory.swift CLI/CMUXCLI+DocsSettings.swift | tar -x -C "$WORK/i"
expect_exit "I base 841500c4e6 fails on the session folder" 1 "$WORK/i" \
  "Packages/macOS/CmuxWorkspaces/Sources/CmuxWorkspaces/Session/SessionSnapshotFileLocation.swift:115:"
expect_exit "I base names the Ghostty Release config" 1 "$WORK/i" \
  "Packages/macOS/CmuxFoundation/Sources/CmuxFoundation/ConfigPaths/CmuxGhosttyConfigPathResolver.swift:15:"
expect_exit "I base names the closed-item history" 1 "$WORK/i" "Sources/ClosedItemHistory.swift:792:"
expect_exit "I base names the CLI's settings.json fallback" 1 "$WORK/i" "CLI/CMUXCLI+DocsSettings.swift:8:"

if ((failures > 0)); then
  echo "$failures test(s) failed" >&2
  exit 1
fi
echo "all check-app-support tests passed"
