#!/usr/bin/env bash
# Refuses an AGENTS.md or CLAUDE.md that lost the Exigence line: the product requirement of
# 2026-12-01 ("l'application d'une vie"), shared with treelab, which every agent must read
# first. Each file must hold the line once, above its first "## " section, with the
# fingerprint of the validated text. Upstream merges touch the top of CLAUDE.md (AGENTS.md
# links to it): a conflict resolved the wrong way turns scripts/treelab/verify.sh red.
#
# The text lives once, in CLAUDE.md; this script keeps only its fingerprint. A wanted change of
# the text updates WANT_SHA256 in the same pull request.
#
# Usage: scripts/treelab/check-exigence.sh [root]   (root defaults to this repository)
# Exit 0: both files open with the line. Exit 1: each problem printed as file[:line]: reason.
set -euo pipefail

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
cd "$ROOT"

# sha256 of the validated line, without its newline.
WANT_SHA256=3e0ae6c0c5b7f3ecba5481803ed455036becf769adbd40537a20a5224e231d3a

problems=0
problem() { echo "$*" >&2; problems=$((problems + 1)); }

for file in AGENTS.md CLAUDE.md; do
  if [[ ! -f "$file" ]]; then
    problem "$file: missing"
    continue
  fi
  # One pass: count, line number of the first Exigence line, line number of the first one below
  # the first section (0: none), then the first line itself (two processes per file keep the
  # check fast). Bytes, not characters: a stray non-UTF-8 byte elsewhere must not stop awk.
  { read -r count at below; IFS= read -r line || true; } < <(LC_ALL=C awk '
    /^## / && !section { section = NR }
    /^\*\*Exigence\*\* / {
      count++
      if (!at) { at = NR; text = $0 }
      if (section && !below) below = NR
    }
    END { print count + 0, at + 0, below + 0; print text }' "$file")
  if ((count == 0)); then
    problem "$file: no Exigence line; the product requirement of 2026-12-01 must head the file"
    continue
  fi
  ((count > 1)) && problem "$file: $count Exigence lines, want 1"
  ((below)) && problem "$file:$below: the Exigence line sits below the first section; it heads the file"
  got="$(printf '%s' "$line" | shasum -a 256)"
  got="${got%% *}"
  [[ "$got" == "$WANT_SHA256" ]] \
    || problem "$file:$at: the Exigence line differs from the validated text (fingerprint $got, want $WANT_SHA256)"
done

if ((problems > 0)); then
  echo "error: $problems problem(s) with the Exigence line; restore it from git history (git log -S'**Exigence**' -- CLAUDE.md)" >&2
  exit 1
fi
echo "ok: AGENTS.md and CLAUDE.md open with the Exigence line of 2026-12-01"
