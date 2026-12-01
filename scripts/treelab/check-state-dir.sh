#!/usr/bin/env bash
# Refuses any hard-coded `.cmuxterm` folder in the code Treelab ships: the app (Sources/), the
# bundled CLI (CLI/), the macOS packages, the terminal scripts (Resources/bin,
# Resources/shell-integration) and the agent-chat sidecar (agent-chat/, TypeScript). Upstream cmux
# keeps its agent and terminal working files in ~/.cmuxterm; Treelab reaches its own folder through
# AppBranding.userStateDirectory (Swift) or CMUX_USER_STATE_DIR (scripts, sidecar), so it never
# writes in the user's cmux folder.
#
# Allowed:
#   - comment lines, by language: `#` in Resources/ scripts; `//`, `/*`, `*`, `* `, `*/` elsewhere
#     (a `case` arm `*)` in a script or a Swift raw string `#"…"#` is code, not a comment);
#   - the cmux value in Packages/macOS/CmuxFoundation/.../Branding/TreelabBranding.swift;
#   - in Resources/ scripts, the form `${CMUX_USER_STATE_DIR:-…/.cmuxterm}` alone (its fallback
#     serves upstream cmux); any other `.cmuxterm` on that line still counts;
#   - the lines listed in scripts/treelab/check-state-dir.allow (path, a tab, the trimmed line):
#     translatable texts shown through AppBranding.withUserStatePath, which puts the brand's folder
#     in, and upstream fallbacks behind CMUX_USER_STATE_DIR in another form (fish, agent-chat).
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
  # The sidecar's sources; its tests and dependencies do not count.
  [[ -d agent-chat ]] && find agent-chat \( -name node_modules -o -name test \) -prune -o -type f \
    \( -name '*.ts' -o -name '*.tsx' \) ! -name '*.test.ts' ! -name '*.test.tsx' -print
  return 0
}

# is_comment <path> <trimmed line>: a comment in that file's language.
is_comment() {
  case "$1" in
    Resources/*) [[ "$2" == \#* ]] ;;
    *) case "$2" in //*|/\**|\*|\*/*|\*\ *) return 0 ;; *) return 1 ;; esac ;;
  esac
}

# The upstream fallback behind the brand's variable, e.g. ${CMUX_USER_STATE_DIR:-${HOME%/}/.cmuxterm}.
VARIABLE_FORM='\$\{CMUX_USER_STATE_DIR:-(\$\{[A-Za-z_][A-Za-z0-9_]*[^}]*\}|\$[A-Za-z_][A-Za-z0-9_]*|~)?/\.cmuxterm\}'
NAMES_FOLDER='(^|[^A-Za-z0-9_])\.cmuxterm([^A-Za-z0-9_]|$)'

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
  is_comment "$file" "$trimmed" && continue
  if [[ "$file" == Resources/* ]] \
    && ! sed -E "s#$VARIABLE_FORM##g" <<<"$trimmed" | grep -qE "$NAMES_FOLDER"; then
    continue
  fi
  if [[ -f "$ALLOW" ]] && grep -qxF -- "$file"$'\t'"$trimmed" "$ALLOW"; then
    continue
  fi
  echo "$file:$number: $trimmed"
  offending=$((offending + 1))
done < <(files | LC_ALL=C sort | tr '\n' '\0' \
  | xargs -0 grep -nHE "$NAMES_FOLDER" || true)

if ((offending > 0)); then
  echo "check-state-dir: $offending hard-coded .cmuxterm path(s); use AppBranding.userStateDirectory or CMUX_USER_STATE_DIR" >&2
  exit 1
fi
echo "check-state-dir: no hard-coded .cmuxterm path"
