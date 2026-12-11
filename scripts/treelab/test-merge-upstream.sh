#!/usr/bin/env bash
# Tests scripts/treelab/merge-upstream.sh on throwaway repositories:
#   A. an upstream change in a removed folder (modify/delete) and a new file there are resolved
#      alone, the rest of the upstream change lands, the merge is committed;
#   B. a conflict outside the removed folders stops the script (rc != 0), merge left in place,
#      the removed folder already resolved;
#   C. a dirty tree is refused before any merge;
#   D. a BUSL folder upstream adds stops the script;
#   E. a merge that changes what the build runs or signs with (scripts, Xcode project, entitlements, package pins,
#      submodules…) is not committed until the fingerprint of what was reviewed is given back;
#   F. ...also after a conflict solved by hand;
#   G. build-chain.py --check names an upstream merge committed without it, wherever the review note is missing,
#      changed since, or written by upstream, and leaves every other merge alone.
# Usage: scripts/treelab/test-merge-upstream.sh   (exit 0 = all pass)
set -euo pipefail

SCRIPT="${MERGE_UPSTREAM_SCRIPT:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/merge-upstream.sh}"   # override: red check
WORK="$(mktemp -d "${TMPDIR:-/tmp}/treelab-merge-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid

failures=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
expect() { local label="$1"; shift; if "$@"; then pass "$label"; else fail "$label"; fi; }

# upstream: one BUSL folder (web/), one kept file, a GPL folder holding a BUSL subfolder.
new_pair() {
  local name="$1"
  git init -q -b main "$WORK/$name-upstream"
  (
    cd "$WORK/$name-upstream"
    mkdir -p web/app Sources cmux-tui/relays/cloudflare-do cmux-tui/src
    printf 'server v1\n' > web/app/page.ts
    printf 'relay v1\n' > cmux-tui/relays/cloudflare-do/index.ts
    printf 'tui v1\n' > cmux-tui/src/main.rs
    printf 'line 1\nline 2\nline 3\n' > Sources/App.swift
    printf 'license\n' > LICENSE
    git add -A && git commit -q -m "upstream base"
  )
  git clone -q "$WORK/$name-upstream" "$WORK/$name-fork"
  (
    cd "$WORK/$name-fork"
    git remote rename origin upstream
    git rm -r -q web cmux-tui/relays/cloudflare-do
    git commit -q -m "fork: drop BUSL folders"
  )
}

# A. modify/delete in web/, a new file in web/ and in the BUSL subfolder, a clean change elsewhere.
new_pair a
(
  cd "$WORK/a-upstream"
  printf 'server v2\n' > web/app/page.ts
  printf 'new route\n' > web/app/new.ts
  printf 'relay v2\n' > cmux-tui/relays/cloudflare-do/index.ts
  printf 'tui v2\n' > cmux-tui/src/main.rs
  printf 'line 1\nline 2 upstream\nline 3\n' > Sources/App.swift
  git add -A && git commit -q -m "upstream change"
)
(cd "$WORK/a-fork" && git fetch -q upstream)
rc=0; out="$(cd "$WORK/a-fork" && "$SCRIPT" upstream/main)" || rc=$?
cd "$WORK/a-fork"
expect "A: rc 0" test "$rc" -eq 0
expect "A: MERGE=committed" grep -qx 'MERGE=committed' <<< "$out"
expect "A: BUSL_RESOLVED=2 (page.ts, index.ts)" grep -qx 'BUSL_RESOLVED=2' <<< "$out"
expect "A: BUSL_DROPPED=1 (new.ts)" grep -qx 'BUSL_DROPPED=1' <<< "$out"
expect "A: no tracked file under removed folders" test -z "$(git ls-files web cmux-tui/relays/cloudflare-do)"
expect "A: removed folders absent from disk" test ! -e web -a ! -e cmux-tui/relays/cloudflare-do
expect "A: upstream change elsewhere landed" grep -q 'line 2 upstream' Sources/App.swift
expect "A: GPL sibling folder kept and merged" grep -q 'tui v2' cmux-tui/src/main.rs
expect "A: merge commit has two parents" test "$(git rev-list --parents -n 1 HEAD | wc -w)" -eq 3
expect "A: no merge left in progress" test ! -e "$(git rev-parse --git-path MERGE_HEAD)"
cd "$WORK"

# B. same line changed on both sides outside the removed folders, plus a change in web/.
new_pair b
(
  cd "$WORK/b-fork"
  printf 'line 1\nline 2 fork\nline 3\n' > Sources/App.swift
  git commit -q -am "fork change"
)
(
  cd "$WORK/b-upstream"
  printf 'line 1\nline 2 upstream\nline 3\n' > Sources/App.swift
  printf 'server v2\n' > web/app/page.ts
  git commit -q -am "upstream change"
)
(cd "$WORK/b-fork" && git fetch -q upstream)
rc=0; out="$(cd "$WORK/b-fork" && "$SCRIPT" upstream/main 2>/dev/null)" || rc=$?
cd "$WORK/b-fork"
expect "B: rc != 0" test "$rc" -ne 0
expect "B: MERGE=conflict" grep -qx 'MERGE=conflict' <<< "$out"
expect "B: CONFLICTS=1 naming Sources/App.swift" grep -qx 'CONFLICT=Sources/App.swift' <<< "$out"
expect "B: web/ conflict resolved" grep -qx 'BUSL_RESOLVED=1' <<< "$out"
expect "B: merge left in place" test -e "$(git rev-parse --git-path MERGE_HEAD)"
expect "B: no unmerged path under web/" test -z "$(git diff --name-only --diff-filter=U -- web)"
cd "$WORK"

# C. a dirty tree is refused before any merge.
new_pair c
(cd "$WORK/c-upstream" && printf 'line 1\nline 2 up\nline 3\n' > Sources/App.swift && git commit -q -am up)
(cd "$WORK/c-fork" && git fetch -q upstream && printf 'dirty\n' >> Sources/App.swift)
rc=0; (cd "$WORK/c-fork" && "$SCRIPT" upstream/main >/dev/null 2>&1) || rc=$?
cd "$WORK/c-fork"
expect "C: dirty tree refused (rc != 0)" test "$rc" -ne 0
expect "C: no merge started" test ! -e "$(git rev-parse --git-path MERGE_HEAD)"
cd "$WORK"

# D. upstream adds a BUSL folder: listed in LICENSE (workers/foo/) or only carrying its own
#    BUSL LICENSE file (tools/bar/). The script must stop instead of committing BUSL code.
new_pair d
(
  cd "$WORK/d-upstream"
  mkdir -p workers/foo tools/bar
  printf 'worker\n' > workers/foo/index.ts
  printf 'Business Source License 1.1\n' > workers/foo/LICENSE
  printf 'tool\n' > tools/bar/main.ts
  printf 'Business Source License 1.1\n' > tools/bar/LICENSE
  printf 'license\n\n  web/\n  workers/foo/\n  cmux-tui/relays/cloudflare-do/\n' > LICENSE
  git add -A && git commit -q -m "upstream adds BUSL folders"
)
(cd "$WORK/d-fork" && git fetch -q upstream)
rc=0; out="$(cd "$WORK/d-fork" && "$SCRIPT" upstream/main 2>/dev/null)" || rc=$?
cd "$WORK/d-fork"
expect "D: rc != 0" test "$rc" -ne 0
expect "D: MERGE=busl-unknown" grep -qx 'MERGE=busl-unknown' <<< "$out"
expect "D: folder listed in LICENSE named" grep -qx 'BUSL_UNKNOWN=workers/foo' <<< "$out"
expect "D: folder with a BUSL LICENSE file named" grep -qx 'BUSL_UNKNOWN=tools/bar' <<< "$out"
expect "D: merge left in place, nothing committed" test -e "$(git rev-parse --git-path MERGE_HEAD)"
cd "$WORK"

# E. upstream changes one file of each kind the build runs or signs with, and an ordinary one.
BUILD_CHAIN="${BUILD_CHAIN_SCRIPT:-$(dirname "$SCRIPT")/build-chain.py}"
value() { sed -n "s/^$1=//p" <<< "$out"; }
merging() { test -e "$(git rev-parse --git-path MERGE_HEAD)"; }
chain_change() { # chain_change <upstream checkout>
  mkdir -p "$1/scripts" "$1/tui/scripts/ci" "$1/app.xcodeproj/xcshareddata" "$1/Pkg" "$1/native/.cargo"
  echo run > "$1/scripts/build.sh"
  echo run > "$1/tui/scripts/ci/job.py"
  printf 'run\n' > "$1/scripts/odd \"name\".sh"
  echo project > "$1/app.xcodeproj/project.pbxproj"
  echo scheme > "$1/app.xcodeproj/xcshareddata/app.xcscheme"
  echo rights > "$1/app.entitlements"
  echo pins > "$1/Pkg/Package.resolved"
  echo manifest > "$1/Pkg/Package.swift"
  echo build > "$1/native/build.rs"
  echo config > "$1/native/.cargo/config.toml"
  echo settings > "$1/App.xcconfig"
  mkdir -p "$1/cased/.Cargo" "$1/linked"
  echo build > "$1/cased/Build.rs"
  echo config > "$1/cased/.Cargo/config.toml"
  ln -s ../tui "$1/linked/.cargo"
  printf '[submodule "lib"]\n\tpath = lib\n\turl = https://example.invalid/lib\n' > "$1/.gitmodules"
  git -C "$1" update-index --add --cacheinfo "160000,$(git -C "$1" rev-parse HEAD),lib"
  printf 'line 1\nline 2 upstream\nline 3\n' > "$1/Sources/App.swift"
  git -C "$1" add -A -- ':!lib'
  git -C "$1" commit -q -m "upstream build change"
}
CHAIN_PATHS=(scripts/build.sh tui/scripts/ci/job.py 'scripts/odd "name".sh' app.xcodeproj/project.pbxproj
  app.xcodeproj/xcshareddata/app.xcscheme app.entitlements Pkg/Package.resolved Pkg/Package.swift native/build.rs
  native/.cargo/config.toml App.xcconfig .gitmodules lib cased/Build.rs cased/.Cargo/config.toml linked/.cargo)
new_pair e
chain_change "$WORK/e-upstream"
cd "$WORK/e-fork"
git fetch -q upstream
fork_head="$(git rev-parse HEAD)"
rc=0; out="$("$SCRIPT" upstream/main 2>/dev/null)" || rc=$?
expect "E: rc 1 (got $rc)" test "$rc" -eq 1
expect "E: MERGE=review" grep -qx 'MERGE=review' <<< "$out"
for path in "${CHAIN_PATHS[@]}"; do expect "E: CHAIN=$path" grep -qxF "CHAIN=$path" <<< "$out"; done
expect "E: the ordinary file is not listed" test -z "$(grep -F 'Sources/App.swift' <<< "$out" || true)"
expect "E: CHAIN_FILES=${#CHAIN_PATHS[@]}" grep -qx "CHAIN_FILES=${#CHAIN_PATHS[@]}" <<< "$out"
digest="$(value CHAIN_DIGEST)"
expect "E: a fingerprint of 64 characters" test "${#digest}" -eq 64
expect "E: nothing committed" test "$(git rev-parse HEAD)" = "$fork_head"
expect "E: merge left in place" merging
for args in "--continue" "--continue --reviewed $(printf '%064d' 0)" "--continue --reviewed"; do
  rc=0
  # shellcheck disable=SC2086 # one option per word
  "$SCRIPT" $args >/dev/null 2>&1 || rc=$?
  expect "E: '$args' refused (got $rc)" test "$rc" -ne 0 -a "$(git rev-parse HEAD)" = "$fork_head"
done
echo later > scripts/build.sh
rc=0; "$SCRIPT" --continue --reviewed "$digest" >/dev/null 2>&1 || rc=$?
expect "E: a file changed and not staged is refused (got $rc)" test "$rc" -ne 0 -a "$(git rev-parse HEAD)" = "$fork_head"
git add scripts/build.sh
rc=0; "$SCRIPT" --continue --reviewed "$digest" >/dev/null 2>&1 || rc=$?
expect "E: a file changed since the review is refused (got $rc)" test "$rc" -ne 0 -a "$(git rev-parse HEAD)" = "$fork_head"
echo run > scripts/build.sh && git add scripts/build.sh
rc=0; out="$("$SCRIPT" --continue --reviewed "$digest" 2>/dev/null)" || rc=$?
expect "E: with the reviewed fingerprint, committed (got $rc)" test "$rc" -eq 0
expect "E: MERGE=committed" grep -qx 'MERGE=committed' <<< "$out"
expect "E: two parents" test "$(git rev-list --parents -n 1 HEAD | wc -w)" -eq 3
expect "E: the review is written in the commit" test "$(git log -1 --format='%(trailers:key=Build-chain-reviewed,valueonly)')" = "$digest"
rc=0; "$SCRIPT" --continue >/dev/null 2>&1 || rc=$?
expect "E: --continue without a merge is refused (got $rc)" test "$rc" -eq 2
rc=0; "$SCRIPT" --no-commit upstream/main >/dev/null 2>&1 || rc=$?
expect "E: up to date afterwards (got $rc)" test "$rc" -eq 0
cd "$WORK"

# F. a conflict, solved by hand, in a merge that also changes a script.
new_pair f
(cd "$WORK/f-fork" && printf 'line 1\nline 2 fork\nline 3\n' > Sources/App.swift && git commit -q -am "fork change")
chain_change "$WORK/f-upstream"
cd "$WORK/f-fork"
git fetch -q upstream
fork_head="$(git rev-parse HEAD)"
rc=0; out="$("$SCRIPT" upstream/main 2>/dev/null)" || rc=$?
expect "F: the conflict comes first" grep -qx 'MERGE=conflict' <<< "$out"
rc=0; out="$("$SCRIPT" --continue 2>/dev/null)" || rc=$?
expect "F: --continue, conflict still there (got $rc)" test "$rc" -eq 1 -a "$(git rev-parse HEAD)" = "$fork_head"
printf 'line 1\nline 2 both\nline 3\n' > Sources/App.swift && git add Sources/App.swift
rc=0; out="$("$SCRIPT" --continue 2>/dev/null)" || rc=$?
expect "F: solved, the review is asked (got $rc)" test "$rc" -eq 1
expect "F: MERGE=review" grep -qx 'MERGE=review' <<< "$out"
rc=0; "$SCRIPT" --continue --reviewed "$(value CHAIN_DIGEST)" >/dev/null 2>&1 || rc=$?
expect "F: reviewed, committed (got $rc)" test "$rc" -eq 0 -a "$(git rev-parse HEAD)" != "$fork_head"
cd "$WORK"

# G. the guard, on a fork whose first own commit and starting point are known.
new_pair g
chain_change "$WORK/g-upstream"
cd "$WORK/g-fork"
git fetch -q upstream
fork="$(git rev-parse HEAD)"
guard() { rc=0; out="$(python3 -I "$BUILD_CHAIN" --check --fork "$fork" --since "$fork" 2>&1)" || rc=$?; }
guard; expect "G: no merge yet, rc 0 (got $rc)" test "$rc" -eq 0
git merge -q --no-ff --no-commit upstream/main >/dev/null 2>&1 || true
expect "G: a merge in progress" merging
guard; expect "G: ...not committed yet, rc 1 (got $rc)" test "$rc" -eq 1
git merge --abort
git switch -q -c ours && mkdir -p scripts && echo ours > scripts/ours.sh && git add -A && git commit -q -m "ours" && git switch -q main
git merge -q --no-ff --no-commit ours >/dev/null 2>&1 || true
guard; expect "G: a merge of our own in progress, rc 0 (got $rc)" test "$rc" -eq 0
git merge --abort
git merge -q --no-ff -m "by hand" upstream/main >/dev/null 2>&1 || { git rm -r -q -f --ignore-unmatch web cmux-tui/relays; git commit -q --no-edit; }
guard
expect "G: merged by hand, rc 1 (got $rc)" test "$rc" -eq 1
expect "G: ...the merge is named" grep -qF "$(git rev-parse HEAD)" <<< "$out"
digest="$(sed -n 's/.*CHAIN_DIGEST=\([0-9a-f]\{64\}\).*/\1/p' <<< "$out" | head -1)"
git commit -q --allow-empty -m "note" --trailer "Build-chain-reviewed: $(printf '%064d' 0)"
guard; expect "G: another fingerprint, rc 1 (got $rc)" test "$rc" -eq 1
git commit -q --allow-empty -m "note" --trailer "Build-chain-reviewed: $digest"
guard; expect "G: reviewed afterwards, rc 0 (got $rc)" test "$rc" -eq 0
git switch -q -c lane "$fork" && echo own > own.txt && mkdir -p scripts && echo own > scripts/own.sh && git add -A && git commit -q -m "own script"
git merge -q --no-ff -m "sync" main >/dev/null 2>&1
guard; expect "G: our own branches merged, rc 0 (got $rc)" test "$rc" -eq 0
# Upstream writes the note itself: its commits do not count.
cd "$WORK/g-upstream" && echo again > scripts/build.sh && git add scripts/build.sh && git commit -q -m "upstream again"
cd "$WORK/g-fork" && git fetch -q upstream && git merge -q --no-ff -m "by hand" upstream/main >/dev/null 2>&1
git branch -q nested && git switch -q -c beside HEAD^1 && git commit -q --allow-empty -m "beside"
git merge -q --no-ff --no-commit nested >/dev/null 2>&1 || true
guard; expect "G: our own branch in progress, with an upstream merge not reviewed, rc 1 (got $rc)" test "$rc" -eq 1
git merge --abort && git switch -q lane
guard
digest="$(sed -n 's/.*CHAIN_DIGEST=\([0-9a-f]\{64\}\).*/\1/p' <<< "$out" | head -1)"
git reset -q --keep HEAD^1
(cd "$WORK/g-upstream" && git commit -q --allow-empty -m "upstream note" --trailer "Build-chain-reviewed: $digest")
git fetch -q upstream && git merge -q --no-ff -m "by hand" upstream/main >/dev/null 2>&1
guard; expect "G: a note written by upstream does not count, rc 1 (got $rc)" test "$rc" -eq 1
git commit -q --amend -m "by hand" --trailer "Build-chain-reviewed: $digest"
guard; expect "G: the note in the merge itself, rc 0 (got $rc)" test "$rc" -eq 0
echo more > scripts/build.sh && git add scripts/build.sh && git commit -q --amend --no-edit
guard; expect "G: the merge changed since, rc 1 (got $rc)" test "$rc" -eq 1
rc=0; python3 -I "$BUILD_CHAIN" --check --fork "$fork" --since 0000000000000000000000000000000000000000 >/dev/null 2>&1 || rc=$?
expect "G: a starting point that does not exist is an error, not a pass (got $rc)" test "$rc" -eq 2
cd "$WORK"

if ((failures > 0)); then
  echo "FAIL: $failures check(s)" >&2
  exit 1
fi
echo "PASS: merge-upstream.sh"
