#!/usr/bin/env bash
# Refuses any hard-coded `.cmuxterm` folder in the code Treelab ships: the app (Sources/), the
# bundled CLI (CLI/), the macOS packages and the terminal scripts (Resources/bin,
# Resources/shell-integration). Upstream cmux keeps its agent and terminal working files in
# ~/.cmuxterm; Treelab reaches its own folder through AppBranding.userStateDirectory (Swift) or
# CMUX_USER_STATE_DIR (scripts), so it never writes in the user's cmux folder.
#
# Allowed:
#   - comment lines (//, /*, *, #);
#   - the cmux value in Packages/macOS/CmuxFoundation/.../Branding/TreelabBranding.swift;
#   - script lines that read CMUX_USER_STATE_DIR (their ~/.cmuxterm fallback serves upstream cmux);
#   - the translatable texts listed in scripts/treelab/check-state-dir.allow (path, a tab, the
#     trimmed line), shown through AppBranding.withUserStatePath, which puts the brand's folder in.
# `com.cmuxterm.app` and other identifiers are not folders and are not matched.
#
# Usage: scripts/treelab/check-state-dir.sh [root]   (root defaults to this repository)
# Exit 0: none found. Exit 1: each offending line printed as path:line: text.
set -euo pipefail

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
ALLOW="$ROOT/scripts/treelab/check-state-dir.allow"
BRANDING="Packages/macOS/CmuxFoundation/Sources/CmuxFoundation/Branding/TreelabBranding.swift"
cd "$ROOT"

files() {
  local dir
  for dir in Sources CLI; do
    [[ -d "$dir" ]] && find "$dir" -type f -name '*.swift' -not -path '*/Tests/*'
  done
  for dir in Packages/macOS/*/Sources; do
    [[ -d "$dir" ]] && find "$dir" -type f -name '*.swift'
  done
  for dir in Resources/bin Resources/shell-integration; do
    [[ -d "$dir" ]] && find "$dir" -type f
  done
  return 0
}

offending=0
# One grep over every file (a grep per file took a minute on this repository); each hit is
# path:line:text.
while IFS= read -r hit; do
  file="${hit%%:*}"
  rest="${hit#*:}"
  number="${rest%%:*}"
  text="${rest#*:}"
  [[ "$file" == "$BRANDING" ]] && continue
  trimmed="$(sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' <<<"$text")"
  case "$trimmed" in
    //*|/\**|\**|\#*) continue ;;
  esac
  [[ "$trimmed" == *CMUX_USER_STATE_DIR* ]] && continue
  if [[ -f "$ALLOW" ]] && grep -qxF -- "$file"$'\t'"$trimmed" "$ALLOW"; then
    continue
  fi
  echo "$file:$number: $trimmed"
  offending=$((offending + 1))
done < <(files | LC_ALL=C sort | tr '\n' '\0' \
  | xargs -0 grep -nHE '(^|[^A-Za-z0-9_])\.cmuxterm([^A-Za-z0-9_]|$)' || true)

if ((offending > 0)); then
  echo "check-state-dir: $offending hard-coded .cmuxterm path(s); use AppBranding.userStateDirectory or CMUX_USER_STATE_DIR" >&2
  exit 1
fi
echo "check-state-dir: no hard-coded .cmuxterm path"
