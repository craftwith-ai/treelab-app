#!/usr/bin/env bash
# Merges upstream cmux into the current branch and keeps out the folders this fork does not ship:
# the server folders under the Business Source License (see LICENSE, which stays unchanged).
#
# Usage: scripts/treelab/merge-upstream.sh [--no-commit] [--reviewed <fingerprint>] [<ref>]   (default: upstream/main)
#        scripts/treelab/merge-upstream.sh --continue [--no-commit] [--reviewed <fingerprint>]
#          goes on with the merge left in place, once its conflicts are solved or its build files reviewed
#
# 1. git merge --no-commit <ref> (clean tree and no merge in progress required);
# 2. every path the merge brings back under a removed folder is removed again (git rm): an
#    upstream change to a file we deleted is a modify/delete conflict, resolved here alone;
# 3. a conflict left anywhere else stops the script: exit code 1, merge left in place for a
#    person to resolve (git merge --abort undoes it);
# 4. so does a BUSL folder upstream added (listed in LICENSE, or with a BUSL LICENSE file):
#    exit code 1, BUSL_UNKNOWN= per folder, MERGE=busl-unknown;
# 5. so does a change in what the build runs or signs with (scripts, Xcode project, entitlements, package pins,
#    submodules; build-chain.py has the list): exit code 1, CHAIN= per file, CHAIN_DIGEST=, MERGE=review. Read those
#    changes (git diff --cached), then --continue --reviewed <CHAIN_DIGEST>: the commit keeps it, in a line
#    Build-chain-reviewed: that verify.sh asks of every upstream merge;
# 6. otherwise the merge is committed (or left staged with --no-commit), exit code 0.
# Prints KEY=value lines: BUSL_RESOLVED, BUSL_DROPPED, BUSL_UNKNOWN, CONFLICTS, CHAIN…, then MERGE=.
set -euo pipefail

REMOVED_PATHS=(
  web
  workers/ci-artifacts
  workers/iroh-v2
  workers/presence
  services/iroh-relay-minter
  cmux-tui/relays/cloudflare-do
)

# Read before the merge, which may change the file itself.
BUILD_CHAIN="$(cat "$(dirname "${BASH_SOURCE[0]}")/build-chain.py")"

commit=1
continuing=0
reviewed=""
ref=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-commit) commit=0; shift ;;
    --continue) continuing=1; shift ;;
    --reviewed) [[ "${2:-}" =~ ^[0-9a-f]{64}$ ]] || { echo "error: --reviewed needs a CHAIN_DIGEST" >&2; exit 2; }
      reviewed="$2"; shift 2 ;;
    -h|--help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
    -*) echo "error: unknown option $1" >&2; exit 2 ;;
    *) [[ -z "$ref" ]] || { echo "error: one ref at most" >&2; exit 2; }; ref="$1"; shift ;;
  esac
done

die() { echo "error: $*" >&2; exit 2; }
git rev-parse --show-toplevel >/dev/null 2>&1 || die "not inside a git repository"
cd "$(git rev-parse --show-toplevel)"
if ((continuing)); then
  [[ -z "$ref" ]] || die "--continue takes no ref: it goes on with the merge in progress"
  ref="$(git rev-parse --verify --quiet MERGE_HEAD)" || die "no merge in progress"
else
  ref="${ref:-upstream/main}"
  git rev-parse --verify --quiet "$ref^{commit}" >/dev/null || die "unknown ref $ref (git fetch first?)"
  [[ ! -e "$(git rev-parse --git-path MERGE_HEAD)" ]] || die "a merge is already in progress (--continue goes on with it)"
  if ! git diff --quiet || ! git diff --cached --quiet; then die "uncommitted changes: commit or set them aside first"; fi

  merge_rc=0
  git merge --no-ff --no-commit "$ref" >/dev/null 2>&1 || merge_rc=$?
  if [[ ! -e "$(git rev-parse --git-path MERGE_HEAD)" ]]; then
    ((merge_rc == 0)) || die "git merge $ref failed (rc $merge_rc) before starting"
    echo "BUSL_RESOLVED=0"; echo "BUSL_DROPPED=0"; echo "CONFLICTS=0"; echo "MERGE=up-to-date"
    exit 0
  fi
fi

# Paths under the removed folders: unmerged ones are conflicts, staged ones are files brought back.
resolved="$(git diff --name-only --diff-filter=U -- "${REMOVED_PATHS[@]}" | sort -u)"
dropped="$(git ls-files -- "${REMOVED_PATHS[@]}" | sort -u)"
git rm -r -q -f --ignore-unmatch -- "${REMOVED_PATHS[@]}" >/dev/null
count() { if [[ -z "$1" ]]; then echo 0; else grep -c '' <<< "$1"; fi; }
echo "BUSL_RESOLVED=$(count "$resolved")"
echo "BUSL_DROPPED=$(count "$(comm -23 <(echo "$dropped") <(echo "$resolved") | sed '/^$/d')")"

# A BUSL folder this script does not know: listed in the merged LICENSE (indented "  path/" lines)
# or holding a LICENSE file under the Business Source License. Committing would bring it in.
busl_folders="$(
  sed -nE 's#^  ([A-Za-z0-9._-][A-Za-z0-9._/-]*)/$#\1#p' LICENSE 2>/dev/null || true
  git grep --cached -l -I 'Business Source License' -- '*LICENSE*' ':(exclude)LICENSE' 2>/dev/null \
    | while IFS= read -r file; do dirname "$file"; done || true
)"
unknown="$(sed '/^$/d' <<< "$busl_folders" | sort -u | grep -v -x -F -f <(printf '%s\n' "${REMOVED_PATHS[@]}") || true)"
if [[ -n "$unknown" ]]; then
  while IFS= read -r path; do echo "BUSL_UNKNOWN=$path"; done <<< "$unknown"
fi

remaining="$(git diff --name-only --diff-filter=U | sort -u)"
echo "CONFLICTS=$(count "$remaining")"
if [[ -n "$remaining" ]]; then
  while IFS= read -r path; do echo "CONFLICT=$path"; done <<< "$remaining"
  echo "MERGE=conflict"
  echo "Merge of $ref left in place: resolve the conflicts above, or git merge --abort." >&2
  exit 1
fi
if [[ -n "$unknown" ]]; then
  echo "MERGE=busl-unknown"
  echo "Merge of $ref left in place: upstream has BUSL folders this script does not remove" \
    "(BUSL_UNKNOWN above). Add them to REMOVED_PATHS and run it again, or git merge --abort." >&2
  exit 1
fi

# What is committed is what is in the folder, so what was read is what gets built (a submodule moves at the build).
git diff --quiet --ignore-submodules=all || die "changed files not staged: git add them, or put them back, then --continue"
chain="$(python3 -I -c "$BUILD_CHAIN" --staged)" || die "build-chain.py failed"
echo "$chain"
digest="$(sed -n 's/^CHAIN_DIGEST=//p' <<< "$chain")"
if [[ -n "$digest" && "$digest" != "$reviewed" ]]; then
  echo "MERGE=review"
  [[ -z "$reviewed" ]] || echo "What was reviewed ($reviewed) is not what is here." >&2
  echo "Merge of $ref left in place: it changes what the build runs (CHAIN above). Read those changes, then" \
    "--continue --reviewed $digest, or git merge --abort." >&2
  exit 1
fi

if ((commit)); then
  git commit -q --no-edit ${digest:+--trailer "Build-chain-reviewed: $digest"}
  echo "MERGE=committed"
else
  echo "MERGE=staged"
fi
