#!/usr/bin/env bash
# Refuses a hard-coded cmux folder in the code Treelab ships: the app (Sources/), the bundled CLI
# (CLI/) and the macOS packages. Upstream cmux keeps its files in ~/Library/Application Support/cmux
# and reads its Release build's Ghostty config in ~/Library/Application Support/com.cmuxterm.app;
# Treelab reaches its own folder through AppBranding (`applicationSupportDirectory(in:)`,
# `CmuxGhosttyConfigPathResolver.releaseBundleIdentifier(for:)`), so it never writes, reads nor
# watches the folders of the user's cmux.
#
# Refused, outside comments (`//`, `/*`, `*`):
#   - a `cmux` folder component: appendingPathComponent("cmux") or ("cmux", isDirectory: true),
#     appending(path:|component: "cmux"…), or a "…Application Support/cmux…" string;
#     the bundled CLI binary `bin/cmux` (isDirectory: false) is a file, not a folder;
#   - cmux's Release identifier as a folder: appendingPathComponent("com.cmuxterm.app"…) or a
#     `releaseBundleIdentifier = "com.cmuxterm.app"` constant.
# Allowed: the lines listed in scripts/treelab/check-app-support.allow (path, a tab, the trimmed
# line; `#` starts a comment there).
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

CMUX_FOLDER='appendingPathComponent\("cmux"[[:space:]]*(\)|,[[:space:]]*isDirectory:[[:space:]]*true)|appending\((path|component):[[:space:]]*"cmux("|/)|Application Support/cmux([^A-Za-z0-9_.-]|$)'
RELEASE_FOLDER='appendingPathComponent\("com\.cmuxterm\.app"|releaseBundleIdentifier[[:space:]]*=[[:space:]]*"com\.cmuxterm\.app"'
PATTERN="$CMUX_FOLDER|$RELEASE_FOLDER"

offending=0
# One grep over every file (a grep per file takes a minute on this repository); each hit is
# path:line:text.
while IFS= read -r hit; do
  file="${hit%%:*}"
  rest="${hit#*:}"
  number="${rest%%:*}"
  text="${rest#*:}"
  trimmed="$(sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' <<<"$text")"
  case "$trimmed" in //*|/\**|\*|\*/*|\*\ *) continue ;; esac
  if [[ -f "$ALLOW" ]] && grep -qxF -- "$file"$'\t'"$trimmed" "$ALLOW"; then
    continue
  fi
  echo "$file:$number: $trimmed"
  offending=$((offending + 1))
done < <(files | LC_ALL=C sort | tr '\n' '\0' | xargs -0 grep -nHE "$PATTERN" /dev/null || true)

if ((offending > 0)); then
  echo "check-app-support: $offending hard-coded cmux folder(s); use AppBranding.applicationSupportDirectory(in:)" >&2
  exit 1
fi
echo "check-app-support: no hard-coded cmux folder"
