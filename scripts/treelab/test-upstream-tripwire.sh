#!/usr/bin/env bash
# Tests scripts/treelab/upstream-tripwire.sh on a throwaway repository:
#   A. a merge that brings Manaflow hosts and measurement calls into shipped code: rc 1, one FINDING
#      per added line with its path and new line number (second line of a hunk, second hunk of a file,
#      an added line starting with "++ ", Markdown shipped in Resources), none for docs/, tests/,
#      *Tests/ inside shipped folders, Markdown elsewhere, or a removed line;
#   B. the same range given as <from> <to>: same findings;
#   E. a user git config with diff.noprefix and diff.interHunkContext: same findings;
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
mkdir -p Sources/docs Sources/Debug/UITests CLI Resources/en.lproj Packages/P/tests Packages/P/Tests
printf 'import Foundation\n// app\n' > Sources/App.swift
printf 'let a = 1\n' > Sources/Plus.swift
printf 'l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\nl10\n' > Sources/Gap.swift
printf 'let old = "https://cmux.com/old"\n' > Sources/Old.swift
printf 'print("cli")\n' > CLI/Main.swift
printf '# Skill\n' > Resources/en.lproj/skill.md
printf 'clean\n' > Resources/clean.txt
git add -A && git commit -q -m base
base="$(git rev-parse HEAD)"

# upstream side: six lines to catch (one per term position), five to ignore (one per excluded pattern),
# plus a removed line.
git checkout -q -b up
printf 'import Foundation\n// app\nlet clean = 1\nlet api = URL(string: "https://api.cmux.com/v1")!\n' > Sources/App.swift
printf 'let a = 1\n++ sentry here\nlet late = "manaflow"\n' > Sources/Plus.swift
printf 'l1\nx2\nl3\nl4\nl5\nl6\nlet t = "telemetry"\nl8\nl9\nl10\n' > Sources/Gap.swift
printf 'print("cli")\nPostHogSDK.shared.capture("x")\n' > CLI/Main.swift
printf '# Skill\ncurl https://api.cmux.com/x\n' > Resources/en.lproj/skill.md
printf 'let d = "https://cmux.com/docs"\n' > Sources/docs/x.swift
printf 'https://manaflow.ai\n' > Packages/P/tests/y.py
printf 'func test() { _ = "https://cmux.com" }\n' > Packages/P/Tests/t.swift
printf 'PostHogSDK.shared\n' > Sources/Debug/UITests/z.swift
printf 'Links: https://cmux.dev\n' > Sources/README.md
printf '\n' > Sources/Old.swift
git add -A && git commit -q -m "upstream: catch six"
git checkout -q main
printf 'fork\n' > Resources/fork.txt
git add -A && git commit -q -m "fork change"
before="$(git rev-parse HEAD)"
git merge -q --no-ff --no-edit up
merge="$(git rev-parse HEAD)"

expect_six() {   # the six findings of A, with their paths and new line numbers
  local label="$1"
  expect "$label: rc 1" test "$rc" -eq 1
  expect "$label: FINDINGS=6" grep -qx 'FINDINGS=6' <<< "$out"
  expect "$label: FILES=5" grep -qx 'FILES=5' <<< "$out"
  expect "$label: second added line of a hunk, Sources/App.swift line 4" grep -qx 'FINDING=Sources/App.swift:4: cmux.com' <<< "$out"
  expect "$label: an added line starting with ++ is a line, not a header" grep -qx 'FINDING=Sources/Plus.swift:2: sentry' <<< "$out"
  expect "$label: the line after it keeps its path and number" grep -qx 'FINDING=Sources/Plus.swift:3: manaflow' <<< "$out"
  expect "$label: second hunk of a file, Sources/Gap.swift line 7" grep -qx 'FINDING=Sources/Gap.swift:7: telemetry' <<< "$out"
  expect "$label: PostHog call in CLI/Main.swift line 2" grep -qx 'FINDING=CLI/Main.swift:2: posthog' <<< "$out"
  expect "$label: Markdown shipped in Resources is read" grep -qx 'FINDING=Resources/en.lproj/skill.md:2: cmux.com' <<< "$out"
  expect "$label: nothing from docs/, tests/, *Tests/, Tests/, Markdown outside Resources or a removed line" \
    bash -c '! grep -E "^FINDING=(Sources/docs/|Packages/P/tests/|Packages/P/Tests/|Sources/Debug/UITests/|Sources/README.md|Sources/Old.swift)" <<< "$1"' _ "$out"
}

# A. the merge commit alone.
run "$merge"
expect_six A
expect "A: RANGE names the first parent" grep -qx "RANGE=$before..$merge" <<< "$out"

# B. the same range given as two refs.
run "$before" "$merge"
expect_six B

# E. the user's git config does not change paths nor line numbers (no prefix, hunks joined by context).
printf '[diff]\n\tnoprefix = true\n\tinterHunkContext = 5\n\tmnemonicPrefix = true\n' > "$WORK/gitconfig"
GIT_CONFIG_GLOBAL="$WORK/gitconfig" run "$merge"
expect_six E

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
