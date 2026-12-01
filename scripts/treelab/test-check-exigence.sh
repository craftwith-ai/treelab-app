#!/usr/bin/env bash
# Tests scripts/treelab/check-exigence.sh on small fixture trees, then on this repository. The
# fixtures reuse the Exigence line of this repository's CLAUDE.md, so the text lives once.
#   A. the line under the title, AGENTS.md a link to CLAUDE.md (the repository's layout) passes;
#   B. a header without the line fails and names AGENTS.md;
#   C. the line with one character changed fails on its fingerprint;
#   D. the line moved below the first "## " section fails;
#   E. the line written twice fails;
#   F. AGENTS.md turned into a separate file without the line fails on AGENTS.md alone;
#   G. this repository passes;
#   H. main before lot 01 (841500c4e6) fails: its CLAUDE.md has no Exigence line.
# Usage: scripts/treelab/test-check-exigence.sh   (exit 0 = all pass)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${CHECK_EXIGENCE_SCRIPT:-$HERE/check-exigence.sh}"   # override: red check
REPO="$(cd "$HERE/../.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/treelab-check-exigence-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

failures=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

LINE="$(grep -m1 '^\*\*Exigence\*\* ' "$REPO/CLAUDE.md" || true)"
if [[ -z "$LINE" ]]; then
  echo "FAIL: $REPO/CLAUDE.md has no Exigence line; the fixtures are built from it" >&2
  exit 1
fi

# make_tree <root> <header line or empty> [tail line]: CLAUDE.md with a title, the header line,
# a paragraph and one section; AGENTS.md a symbolic link to it, as in this repository.
make_tree() {
  local root="$1" head="$2" tail="${3:-}"
  mkdir -p "$root"
  {
    printf '# cmux agent notes\n\n'
    [[ -n "$head" ]] && printf '%s\n\n' "$head"
    printf 'Keep repo-wide decisions here.\n\n## Verification\n\n- Run the checks.\n'
    [[ -n "$tail" ]] && printf '%s\n' "$tail"
  } >"$root/CLAUDE.md"
  ln -s CLAUDE.md "$root/AGENTS.md"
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
make_tree "$WORK/a" "$LINE"
expect_exit "A line under the title passes" 0 "$WORK/a"

# B
make_tree "$WORK/b" ""
expect_exit "B header without the line fails" 1 "$WORK/b" "AGENTS.md: no Exigence line"

# C: the last character replaced (the line ends with a full stop).
make_tree "$WORK/c" "${LINE%?}!"
expect_exit "C one character changed fails" 1 "$WORK/c" "fingerprint"

# D
make_tree "$WORK/d" "" "$LINE"
expect_exit "D line below the first section fails" 1 "$WORK/d" "below the first section"

# E
make_tree "$WORK/e" "$LINE"$'\n\n'"$LINE"
expect_exit "E line written twice fails" 1 "$WORK/e" "2 Exigence lines"

# F
make_tree "$WORK/f" "$LINE"
rm "$WORK/f/AGENTS.md"
printf '# Agents\n\nNo rule here.\n' >"$WORK/f/AGENTS.md"
set +e
out_f="$(run_check "$WORK/f")"
rc_f=$?
set -e
if [[ "$rc_f" == 1 && "$out_f" == *"AGENTS.md: no Exigence line"* && "$out_f" != *"CLAUDE.md:"* ]]; then
  pass "F separate AGENTS.md without the line fails on AGENTS.md alone"
else
  fail "F separate AGENTS.md: exit $rc_f, want 1 naming AGENTS.md alone"$'\n'"$out_f"
fi

# G
expect_exit "G this repository passes" 0 "$REPO"

# H
mkdir -p "$WORK/h"
git -C "$REPO" archive 841500c4e6 -- CLAUDE.md AGENTS.md | tar -x -C "$WORK/h"
expect_exit "H main before lot 01 (841500c4e6) fails" 1 "$WORK/h" "AGENTS.md: no Exigence line"

if ((failures > 0)); then
  echo "$failures test(s) failed" >&2
  exit 1
fi
echo "all check-exigence tests passed"
