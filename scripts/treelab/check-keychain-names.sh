#!/usr/bin/env bash
# Refuses cmux's two keychain names hard-coded in the code Treelab ships: the app (Sources/), the
# bundled CLI (CLI/) and the packages. Treelab runs beside the user's cmux; the secret that signs
# approved resume commands and the legacy control-socket password (which the launch migration
# reads, then deletes) take their names from AppBranding (`surfaceResumeApprovalsKeychainService`,
# `socketControlKeychainService`), so Treelab never reads nor deletes the entries of cmux.
#
# Matched anywhere on a line, comments included: the names are built from the bundle identifier in
# TreelabBranding.swift, so the shipped code never needs to spell them. Tests do not count (they
# check cmux's upstream values).
#
# Usage: scripts/treelab/check-keychain-names.sh [root]   (root defaults to this repository)
# Exit 0: none found. Exit 1: each offending line printed as path:line: text.
set -euo pipefail

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
cd "$ROOT"

PATTERN='com\.cmuxterm\.app\.(surface-resume-approvals|socket-control)'

files() {
  local dir
  for dir in Sources CLI Packages; do
    [[ -d "$dir" ]] && find "$dir" -type f -name '*.swift' \
      -not -path '*/Tests/*' -not -path '*/.build/*'
  done
  return 0
}

found=0
while IFS= read -r file; do
  while IFS= read -r hit; do
    echo "$file:$hit"
    found=$((found + 1))
  done < <(grep -nE "$PATTERN" "$file" || true)
done < <(files | sort)

if ((found > 0)); then
  echo "error: $found line(s) hard-code a cmux keychain name; read it from AppBranding" >&2
  exit 1
fi
echo "ok: no cmux keychain name hard-coded"
