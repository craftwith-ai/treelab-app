#!/usr/bin/env bash
# Tests scripts/treelab/upstream-tripwire.sh on a throwaway repository:
#   A. a merge that brings a Manaflow host and a PostHog call into shipped code: rc 1, one FINDING
#      per added line (path and new line number), none for docs, tests, Markdown or a removed line;
#   B. the same range given as <from> <to>: same findings;
#   C. a merge that brings only clean lines: rc 0, FINDINGS=0;
#   D. usage errors (a commit that is not a merge, an unknown ref, an unknown option): rc 2.
# Usage: scripts/treelab/test-upstream-tripwire.sh   (exit 0 = all pass)
set -euo pipefail

SCRIPT="${UPSTREAM_TRIPWIRE_SCRIPT:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/upstream-tripwire.sh}"   # override: red check
WORK="$(mktemp -d "${TMPDIR:-/tmp}/treelab-tripwire-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid

failures=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
expect() { local label="$1"; shift; if "$@"; then pass "$label"; else fail "$label"; fi; }
run() { rc=0; out="$(cd "$WORK/repo" && "$SCRIPT" "$@" 2>/dev/null)" || rc=$?; }

git init -q -b main "$WORK/repo"
cd "$WORK/repo"
mkdir -p Sources CLI docs tests Resources Packages/macOS/Foo/Tests/FooTests
printf 'import Foundation\n// app\n' > Sources/App.swift
printf 'let old = "https://cmux.com/old"\n' > Sources/Old.swift
printf 'print("cli")\n' > CLI/Main.swift
printf 'clean\n' > Resources/clean.txt
printf 'func test() {}\n' > Packages/macOS/Foo/Tests/FooTests/T.swift
git add -A && git commit -q -m base
base="$(git rev-parse HEAD)"

# upstream side: two lines to catch, five to ignore.
git checkout -q -b up
printf 'import Foundation\n// app\nlet api = URL(string: "https://api.cmux.com/v1")!\n' > Sources/App.swift
printf 'print("cli")\nPostHogSDK.shared.capture("x")\n' > CLI/Main.swift
printf '# guide\nSee https://cmux.com/docs\n' > docs/guide.md
printf 'https://manaflow.ai\n' > tests/x.py
printf 'func test() { _ = "https://cmux.com" }\n' > Packages/macOS/Foo/Tests/FooTests/T.swift
printf 'Links: https://cmux.dev\n' > Sources/README.md
printf '\n' > Sources/Old.swift
git add -A && git commit -q -m "upstream: catch two"
git checkout -q main
printf 'fork\n' > Resources/fork.txt
git add -A && git commit -q -m "fork change"
before="$(git rev-parse HEAD)"
git merge -q --no-ff --no-edit up
merge="$(git rev-parse HEAD)"

# A. the merge commit alone.
run "$merge"
expect "A: rc 1" test "$rc" -eq 1
expect "A: FINDINGS=2" grep -qx 'FINDINGS=2' <<< "$out"
expect "A: Manaflow host in Sources/App.swift line 3" grep -q '^FINDING=Sources/App.swift:3: cmux.com' <<< "$out"
expect "A: PostHog call in CLI/Main.swift line 2" grep -q '^FINDING=CLI/Main.swift:2: posthog' <<< "$out"
expect "A: nothing from docs, tests, Markdown or a removed line" \
  bash -c '! grep -E "^FINDING=(docs/|tests/|Packages/macOS/Foo/Tests/|Sources/README.md|Sources/Old.swift)" <<< "$1"' _ "$out"
expect "A: RANGE names the first parent" grep -qx "RANGE=$before..$merge" <<< "$out"

# B. the same range given as two refs.
run "$before" "$merge"
expect "B: rc 1" test "$rc" -eq 1
expect "B: FINDINGS=2" grep -qx 'FINDINGS=2' <<< "$out"

# C. a merge that brings only clean lines.
git checkout -q -b up2 "$merge"
printf 'clean\nstill clean\n' > Resources/clean.txt
git commit -q -am "upstream: clean"
git checkout -q main
printf 'fork 2\n' > Resources/fork.txt
git commit -q -am "fork change 2"
git merge -q --no-ff --no-edit up2
run HEAD
expect "C: rc 0" test "$rc" -eq 0
expect "C: FINDINGS=0" grep -qx 'FINDINGS=0' <<< "$out"

# D. usage errors.
run "$base"
expect "D: a commit that is not a merge -> rc 2" test "$rc" -eq 2
run no-such-ref
expect "D: unknown ref -> rc 2" test "$rc" -eq 2
run --bogus
expect "D: unknown option -> rc 2" test "$rc" -eq 2

if ((failures)); then echo "$failures failure(s)" >&2; exit 1; fi
echo "all tripwire tests pass"
