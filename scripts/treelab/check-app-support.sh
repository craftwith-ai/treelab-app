#!/usr/bin/env bash
# Refuses a hard-coded cmux folder in the code Treelab ships: the app (Sources/), the bundled CLI
# (CLI/), the macOS packages and the terminal scripts (Resources/bin, Resources/shell-integration).
# Upstream cmux keeps its files in ~/Library/Application Support/cmux, ~/Library/Logs/cmux,
# ~/Library/Caches/cmux, ~/.config/cmux, ~/.cache/cmux and ~/.local/state/cmux, and reads its Release
# build's Ghostty config in ~/Library/Application Support/com.cmuxterm.app; Treelab reaches its own
# folders through AppBranding (`applicationSupportDirectory(in:)`, `logsDirectory(in:)`,
# `cachesDirectory(in:)`, `configDirectory(homeDirectory:)`, `stateDirectory(homeDirectory:)`…), and
# its scripts through the folders the app exports (CMUX_APP_SUPPORT_DIR, CMUX_CACHE_DIR…), so it
# never writes, reads nor watches the folders of the user's cmux.
#
# Refused in Swift, outside comments (`//`, `/*`, `*`):
#   - a `cmux` folder component: appendingPathComponent("cmux"), ("cmux", isDirectory: true) or
#     ("cmux/…"), appending(path:|component: "cmux"…), or a "…Application Support/cmux…" string;
#     the bundled CLI binary `bin/cmux` (isDirectory: false) is a file, not a folder;
#   - a Library folder of cmux: appendingPathComponent("Logs/cmux…"|"Caches/cmux…"), also with
#     "Library/" first or through appending(path:|component:) (`Logs/cmux-update.log` included);
#   - a dot folder of cmux as a path literal: ".config/cmux…", ".cache/cmux…", ".local/state/cmux…"
#     (a text shown to the user, "~/.config/cmux/…", is not a path literal);
#   - cmux's identifiers as a folder: appendingPathComponent("com.cmuxterm.…"),
#     appending(path:|component: "com.cmuxterm.…"), a "…Application Support/com.cmuxterm.app…"
#     string or a `releaseBundleIdentifier = "com.cmuxterm.app"` constant.
# Refused in scripts, outside `#` comments: Library/Logs/cmux, Library/Caches/cmux,
# Library/Application Support/cmux or …/com.cmuxterm.app, .config/cmux, .cache/cmux, .local/state/cmux.
# Allowed: the lines listed in scripts/treelab/check-app-support.allow (path, a tab, the trimmed
# line; `#` starts a comment there). Each listed line lets one occurrence through: list it twice
# for two identical lines of the same file.
#
# Usage: scripts/treelab/check-app-support.sh [root]   (root defaults to this repository)
# Exit 0: none found. Exit 1: each offending line printed as path:line: text.
set -euo pipefail

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
ALLOW="$ROOT/scripts/treelab/check-app-support.allow"
cd "$ROOT"

swift_files() {
  local dir
  for dir in Sources CLI; do
    [[ -d "$dir" ]] && find "$dir" -type f -name '*.swift' -not -path '*/Tests/*'
  done
  for dir in Packages/macOS/*/Sources; do
    [[ -d "$dir" ]] && find "$dir" -type f -name '*.swift'
  done
  return 0
}

script_files() {
  local dir
  for dir in Resources/bin Resources/shell-integration; do
    [[ -d "$dir" ]] && find "$dir" -type f
  done
  return 0
}

CMUX_FOLDER='appendingPathComponent\("cmux("[[:space:]]*(\)|,[[:space:]]*isDirectory:[[:space:]]*true)|/)|appending\((path|component):[[:space:]]*"cmux("|/)|Application Support/cmux([^A-Za-z0-9_.-]|$)'
LIBRARY_FOLDER='(appendingPathComponent\(|appending\((path|component):[[:space:]]*)"(Library/)?(Logs|Caches)/cmux([/"-])'
DOT_FOLDER='"(\.config|\.cache|\.local/state)/cmux([/"-])'
IDENTIFIER_FOLDER='(appendingPathComponent\(|appending\((path|component):[[:space:]]*)"com\.cmuxterm\.|Application Support/com\.cmuxterm\.app([^A-Za-z0-9_.-]|$)|releaseBundleIdentifier[[:space:]]*=[[:space:]]*"com\.cmuxterm\.app"'
SWIFT_PATTERN="$CMUX_FOLDER|$LIBRARY_FOLDER|$DOT_FOLDER|$IDENTIFIER_FOLDER"
SCRIPT_PATTERN='(Library/(Logs|Caches)/cmux|Library/Application Support/cmux|\.config/cmux|\.cache/cmux|\.local/state/cmux)([^A-Za-z0-9_.]|$)|Library/Application Support/com\.cmuxterm\.app([^A-Za-z0-9_.-]|$)'

# Each list of files goes through one grep (a grep per file takes a minute on this repository);
# -I skips binary files among the scripts.
hits() {
  swift_files | LC_ALL=C sort | tr '\n' '\0' | xargs -0 grep -nHE "$SWIFT_PATTERN" /dev/null || true
  script_files | LC_ALL=C sort | tr '\n' '\0' | xargs -0 grep -nHIE "$SCRIPT_PATTERN" /dev/null || true
}

# Each hit is path:line:text. awk skips comments (by language), then spends the allow list: each
# listed "path<TAB>line" lets one occurrence through (bash 3.2 has no associative array).
report="$(hits | awk -v allow="$ALLOW" '
    BEGIN {
      while ((getline entry < allow) > 0) {
        if (entry == "" || entry ~ /^#/) continue
        allowed[entry]++
      }
    }
    {
      first = index($0, ":")
      file = substr($0, 1, first - 1)
      rest = substr($0, first + 1)
      second = index(rest, ":")
      number = substr(rest, 1, second - 1)
      text = substr(rest, second + 1)
      sub(/^[[:space:]]+/, "", text)
      sub(/[[:space:]]+$/, "", text)
      if (file ~ /^Resources\//) {
        if (text ~ /^#/) next
      } else if (text ~ /^\/\// || text ~ /^\/\*/ || text == "*" || text ~ /^\*\// || text ~ /^\* /) {
        next
      }
      key = file "\t" text
      if (allowed[key] > 0) { allowed[key]--; next }
      print file ":" number ": " text
    }' || true)"

if [[ -n "$report" ]]; then
  printf '%s\n' "$report"
  offending="$(printf '%s\n' "$report" | wc -l | tr -d ' ')"
  echo "check-app-support: $offending hard-coded cmux folder(s); use the AppBranding folder (or the folder the app exports to scripts)" >&2
  exit 1
fi
echo "check-app-support: no hard-coded cmux folder"
