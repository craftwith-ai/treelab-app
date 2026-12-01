#!/usr/bin/env bash
# Refuses a hard-coded cmux folder in the code Treelab ships: the app (Sources/), the bundled CLI
# (CLI/) and the macOS packages. Upstream cmux keeps its files in ~/Library/Application Support/cmux
# and reads its Release build's Ghostty config in ~/Library/Application Support/com.cmuxterm.app;
# Treelab reaches its own folder through AppBranding (`applicationSupportDirectory(in:)`,
# `CmuxGhosttyConfigPathResolver.releaseBundleIdentifier(for:)`), so it never writes, reads nor
# watches the folders of the user's cmux.
#
# Refused, outside comments (`//`, `/*`, `*`):
#   - a `cmux` folder component: appendingPathComponent("cmux"), ("cmux", isDirectory: true) or
#     ("cmux/…"), appending(path:|component: "cmux"…), or a "…Application Support/cmux…" string;
#     the bundled CLI binary `bin/cmux` (isDirectory: false) is a file, not a folder;
#   - cmux's Release identifier as a folder: appendingPathComponent("com.cmuxterm.app"…),
#     appending(path:|component: "com.cmuxterm.app"…), a "…Application Support/com.cmuxterm.app…"
#     string or a `releaseBundleIdentifier = "com.cmuxterm.app"` constant.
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

files() {
  local dir
  for dir in Sources CLI; do
    [[ -d "$dir" ]] && find "$dir" -type f -name '*.swift' -not -path '*/Tests/*'
  done
  for dir in Packages/macOS/*/Sources; do
    [[ -d "$dir" ]] && find "$dir" -type f -name '*.swift'
  done
  return 0
}

CMUX_FOLDER='appendingPathComponent\("cmux("[[:space:]]*(\)|,[[:space:]]*isDirectory:[[:space:]]*true)|/)|appending\((path|component):[[:space:]]*"cmux("|/)|Application Support/cmux([^A-Za-z0-9_.-]|$)'
RELEASE_FOLDER='appendingPathComponent\("com\.cmuxterm\.app"|appending\((path|component):[[:space:]]*"com\.cmuxterm\.app("|/)|Application Support/com\.cmuxterm\.app([^A-Za-z0-9_.-]|$)|releaseBundleIdentifier[[:space:]]*=[[:space:]]*"com\.cmuxterm\.app"'
PATTERN="$CMUX_FOLDER|$RELEASE_FOLDER"

# One grep over every file (a grep per file takes a minute on this repository); each hit is
# path:line:text. awk skips comments, then spends the allow list: each listed "path<TAB>line" lets
# one occurrence through (bash 3.2 has no associative array).
report="$(files | LC_ALL=C sort | tr '\n' '\0' | xargs -0 grep -nHE "$PATTERN" /dev/null \
  | awk -v allow="$ALLOW" '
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
      if (text ~ /^\/\// || text ~ /^\/\*/ || text == "*" || text ~ /^\*\// || text ~ /^\* /) next
      key = file "\t" text
      if (allowed[key] > 0) { allowed[key]--; next }
      print file ":" number ": " text
    }' || true)"

if [[ -n "$report" ]]; then
  printf '%s\n' "$report"
  offending="$(printf '%s\n' "$report" | wc -l | tr -d ' ')"
  echo "check-app-support: $offending hard-coded cmux folder(s); use AppBranding.applicationSupportDirectory(in:)" >&2
  exit 1
fi
echo "check-app-support: no hard-coded cmux folder"
