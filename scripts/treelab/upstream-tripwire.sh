#!/usr/bin/env bash
# Lists what an upstream merge brings into shipped code that talks to Manaflow (cmux's publisher)
# or to a usage-measurement tool, so each case is cut or judged harmless before delivery.
#
# Usage: scripts/treelab/upstream-tripwire.sh [<merge commit>]   (default HEAD: diff from its first parent)
#        scripts/treelab/upstream-tripwire.sh <from> <to>
#
# Looks only at added lines, in the folders that ship (Sources, CLI, Packages, Resources,
# TunnelExtension), leaving out docs/, tests/ and *Tests/ folders, and Markdown outside Resources
# (Markdown in Resources ships in the app). Terms: cmux.com, cmux.dev, cmux.ai, manaflow,
# *.vercel.app, posthog, sentry, telemetry, stack-auth/stackframe (cmux's sign-in).
# Prints RANGE=, one FINDING=<path>:<new line>: <term> per added line, then FILES= and FINDINGS=.
# The user's git config (diff prefixes, inter-hunk context, quoted paths) does not change the output.
# Exit: 0 = nothing found, 1 = findings to review, 2 = usage error.
set -euo pipefail

SHIPPED=(Sources CLI Packages Resources TunnelExtension)
EXCLUDED=(':(exclude,glob)**/*Tests/**' ':(exclude,glob)**/tests/**' ':(exclude,glob)**/docs/**'
  ':(exclude,glob)Sources/**/*.md' ':(exclude,glob)CLI/**/*.md' ':(exclude,glob)Packages/**/*.md'
  ':(exclude,glob)TunnelExtension/**/*.md')
TERMS='cmux\.(com|dev|ai)|manaflow|[a-z0-9-]+\.vercel\.app|posthog|sentry|telemetry|stack-?auth|stackframe'

die() { echo "error: $*" >&2; exit 2; }
args=()
for arg in "$@"; do
  case "$arg" in
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    -*) die "unknown option $arg" ;;
    *) args+=("$arg") ;;
  esac
done
((${#args[@]} <= 2)) || die "two refs at most"
git rev-parse --show-toplevel >/dev/null 2>&1 || die "not inside a git repository"
cd "$(git rev-parse --show-toplevel)"
commit() { git rev-parse --verify --quiet "$1^{commit}" || die "unknown ref $1"; }

if ((${#args[@]} == 2)); then
  from="$(commit "${args[0]}")"; to="$(commit "${args[1]}")"
else
  to="$(commit "${args[0]:-HEAD}")"
  [[ "$(git rev-list --parents -n 1 "$to" | wc -w | tr -d ' ')" -ge 3 ]] \
    || die "${args[0]:-HEAD} is not a merge commit: give <from> <to>"
  from="$(git rev-parse "$to^1")"
fi
echo "RANGE=$from..$to"

findings="$(
  git -c core.quotePath=false diff -U0 --inter-hunk-context=0 --src-prefix=a/ --dst-prefix=b/ \
    --no-color --no-ext-diff --no-renames "$from" "$to" -- "${SHIPPED[@]}" "${EXCLUDED[@]}" \
    | awk -v terms="$TERMS" '
        /^diff --git / { header = 1; next }
        header && /^\+\+\+ / { path = substr($0, 7); next }
        /^@@ / { header = 0; split($3, a, ","); line = substr(a[1], 2) + 0; next }
        header { next }
        /^\+/ {
          text = tolower(substr($0, 2))
          if (match(text, terms)) print "FINDING=" path ":" line ": " substr(text, RSTART, RLENGTH)
          line++; next
        }
        /^ / { line++ }'
)"
if [[ -n "$findings" ]]; then
  echo "$findings"
  echo "FILES=$(sed -E 's/^FINDING=([^:]+):.*/\1/' <<< "$findings" | sort -u | grep -c '')"
  echo "FINDINGS=$(grep -c '' <<< "$findings")"
  exit 1
fi
echo "FILES=0"
echo "FINDINGS=0"
