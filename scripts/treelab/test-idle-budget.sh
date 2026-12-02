#!/usr/bin/env bash
# Tests scripts/treelab/idle-budget.sh offline, against a fake idle-cpu.sh (TREELAB_IDLE_CPU_SH) that prints the
# summary and exits with the code the environment gives it for each case (FAKE_RC_<case>, FAKE_RESULT_<case>,
# FAKE_PCT_<case>, FAKE_ABORTED_<case>; "none" leaves the line out). No Treelab is launched.
#   A. three cases within: rc 0, BUDGET_RESULT=within, run in the order hidden, empty, agents, each with --app, its
#      own DIR/<case> and its full output (stdout and stderr) in DIR/<case>.log, one line per case, summary.env;
#   B. one case over: rc 1, BUDGET_RESULT=over;
#   C. one case invalid (rc 1, RESULT=invalid), a case without RESULT, a RESULT its exit code contradicts, a within
#      without its figure, an unexpected exit code (the run stops there): rc 1, BUDGET_RESULT=invalid, the case(s) to
#      rerun named; invalid beats over;
#   D. a refusal (rc 2) on the 2nd case: rc 2, BUDGET_RESULT=refused, the 3rd case not run;
#   E. --cases runs a subset in the order above, never green (a subset within says partial, rc 1); an unknown, repeated or empty case list, a missing --app or --out,
#      an existing --out and an unknown argument are refused (rc 2) before any case runs;
#   F. no CMUX_* variable reaches idle-cpu.sh (the fake refuses when it sees one; checked first on the fake itself).
# Usage: scripts/treelab/test-idle-budget.sh   (exit 0 = all pass)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${IDLE_BUDGET_SCRIPT:-$HERE/idle-budget.sh}"   # override: red check
WORK="$(mktemp -d "${TMPDIR:-/tmp}/treelab-idle-budget-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

FAKE="$WORK/fake-idle-cpu.sh"
CALLS="$WORK/calls"
APP="$WORK/Treelab.app"
mkdir -p "$APP"
cat >"$FAKE" <<'FAKE'
#!/usr/bin/env bash
# Fake idle-cpu.sh: records its call, refuses any CMUX_* variable, prints the summary FAKE_*_<case> asks for.
set -euo pipefail
case_name="" app="" out=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --case) case_name="$2"; shift 2 ;;
    --app) app="$2"; shift 2 ;;
    --out) out="$2"; shift 2 ;;
    *) echo "fake: unknown argument $1" >&2; exit 2 ;;
  esac
done
leak="$(env | sed -nE 's/^(CMUX_[A-Za-z0-9_]*)=.*/\1/p' | tr '\n' ' ')"
echo "case=$case_name app=$app out=$out leak=${leak:-none}" >>"$FAKE_CALLS"
[[ -z "$leak" ]] || { echo "REFUSED: CMUX variables reached idle-cpu.sh: $leak" >&2; exit 2; }
mkdir -p "$out"
echo "fake-stderr $case_name" >&2
rc_var="FAKE_RC_$case_name" result_var="FAKE_RESULT_$case_name" pct_var="FAKE_PCT_$case_name"
aborted_var="FAKE_ABORTED_$case_name"
result="${!result_var:-within}" pct="${!pct_var:-1.50}" aborted="${!aborted_var:-none}"
echo "CASE=$case_name"
[[ "$pct" == none ]] || echo "ENGINE_CPU_PCT=$pct"
echo "BUDGET_PCT=2"
[[ "$aborted" == none ]] || echo "ABORTED=$aborted"
[[ "$result" == none ]] || echo "RESULT=$result"
echo "OUT=$out"
exit "${!rc_var:-0}"
FAKE

failures=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
expect() { local label="$1"; shift; if "$@"; then pass "$label"; else fail "$label"; fi; }
value() { sed -n "s/^$1=//p" "$2" | tail -n 1; }
is() { [[ "$(value "$1" "$3")" == "$2" ]] || { echo "  $1=$(value "$1" "$3"), wanted $2" >&2; return 1; }; }
has_line() { grep -qxF "$1" "$2" || { echo "  no line '$1' in $2" >&2; return 1; }; }
ran() { # <name>: the cases the fake saw, in order, space-separated
  sed -n 's/^case=\([a-z]*\) .*/\1/p' "$WORK/$1.calls" | tr '\n' ' ' | sed 's/ $//'
}

# budget <name> [VAR=value …] [-- idle-budget args]: runs idle-budget.sh against the fake; without args after --,
# with --app $APP --out $WORK/<name>.d. stdout in <name>.out, stderr in <name>.err, the fake's calls in <name>.calls,
# the exit code in RC.
RC=0
budget() {
  local name="$1" vars=() args=()
  shift
  while [[ $# -gt 0 && "$1" != "--" ]]; do vars+=("$1"); shift; done
  if [[ $# -gt 0 ]]; then shift; args=("$@"); else args=(--app "$APP" --out "$WORK/$name.d"); fi
  : >"$CALLS"
  RC=0
  env ${vars[@]+"${vars[@]}"} TREELAB_IDLE_CPU_SH="$FAKE" FAKE_CALLS="$CALLS" \
    bash "$SCRIPT" ${args[@]+"${args[@]}"} >"$WORK/$name.out" 2>"$WORK/$name.err" || RC=$?
  cp "$CALLS" "$WORK/$name.calls"
}
rc_is() { [[ "$RC" == "$1" ]] || { echo "  rc $RC, wanted $1" >&2; return 1; }; }

# Every run below carries CMUX_* variables, as a shell inside the user's cmux does.
export CMUX_FOO=1 CMUX_SOCKET_PATH="$WORK/cmux.sock"

# --- F. the fake itself refuses a CMUX_* variable (so a green below proves idle-budget.sh removed them) -----------
: >"$CALLS"
fake_rc=0
FAKE_CALLS="$CALLS" bash "$FAKE" --case empty --app "$APP" --out "$WORK/f-fake.d" >/dev/null 2>&1 || fake_rc=$?
expect "F: the fake refuses CMUX_FOO (rc 2)" test "$fake_rc" == 2

# --- A. three cases within ---------------------------------------------------------------------------------------
budget a FAKE_PCT_hidden=1.10 FAKE_PCT_empty=1.20 FAKE_PCT_agents=1.30
D="$(cd "$WORK/a.d" 2>/dev/null && pwd || echo "$WORK/a.d")"   # idle-budget.sh passes --out as an absolute path; absent: the checks below fail
expect "A: rc 0" rc_is 0
expect "A: BUDGET_RESULT=within" is BUDGET_RESULT within "$WORK/a.out"
expect "A: cases run in the order hidden, empty, agents" test "$(ran a)" == "hidden empty agents"
expect "A: --app passed, each case in its own DIR/<case>" \
  has_line "case=empty app=$APP out=$D/empty leak=none" "$WORK/a.calls"
expect "F: no CMUX_* reached idle-cpu.sh" bash -c "! grep -q 'leak=CMUX' '$WORK/a.calls'"
expect "A: one line per case" has_line "CASE=hidden RC=0 RESULT=within ENGINE_CPU_PCT=1.10" "$WORK/a.out"
expect "A: one line per case (agents)" has_line "CASE=agents RC=0 RESULT=within ENGINE_CPU_PCT=1.30" "$WORK/a.out"
expect "A: BUDGET_CASES" is BUDGET_CASES "hidden:1.10,empty:1.20,agents:1.30" "$WORK/a.out"
expect "A: BUDGET_PCT from idle-cpu.sh" is BUDGET_PCT 2 "$WORK/a.out"
expect "A: summary.env holds the verdict" has_line "BUDGET_RESULT=within" "$D/summary.env"
expect "A: summary.env holds the figures" has_line "BUDGET_CASES=hidden:1.10,empty:1.20,agents:1.30" "$D/summary.env"
expect "A: summary.env = the summary printed" bash -c "grep -qxFf '$D/summary.env' '$WORK/a.out' &&
  [[ \$(grep -cxFf '$D/summary.env' '$WORK/a.out') == \$(wc -l <'$D/summary.env' | tr -d ' ') ]]"
expect "A: the case's folder exists" test -d "$D/agents"
expect "A: its log holds stdout and stderr" \
  bash -c "grep -qx 'fake-stderr agents' '$D/agents.log' && grep -qx 'RESULT=within' '$D/agents.log'"
expect "A: no rerun named" bash -c "! grep -q '^BUDGET_RERUN=' '$WORK/a.out'"

# --- B. one case over ----------------------------------------------------------------------------------------------
budget b FAKE_RC_empty=1 FAKE_RESULT_empty=over FAKE_PCT_empty=5.45
expect "B: rc 1" rc_is 1
expect "B: BUDGET_RESULT=over" is BUDGET_RESULT over "$WORK/b.out"
expect "B: every case still run" test "$(ran b)" == "hidden empty agents"
expect "B: the case line names it over" has_line "CASE=empty RC=1 RESULT=over ENGINE_CPU_PCT=5.45" "$WORK/b.out"
expect "B: BUDGET_CASES" is BUDGET_CASES "hidden:1.50,empty:5.45,agents:1.50" "$WORK/b.out"
expect "B: summary.env says over" has_line "BUDGET_RESULT=over" "$WORK/b.d/summary.env"

# --- C. invalid ----------------------------------------------------------------------------------------------------
budget c1 FAKE_RC_agents=1 FAKE_RESULT_agents=invalid FAKE_PCT_agents=none FAKE_ABORTED_agents="no start-up calm"
expect "C: one invalid case: rc 1" rc_is 1
expect "C: BUDGET_RESULT=invalid" is BUDGET_RESULT invalid "$WORK/c1.out"
expect "C: the case to rerun is named" is BUDGET_RERUN agents "$WORK/c1.out"
expect "C: the rerun command is given" grep -qF -- '--cases "agents"' "$WORK/c1.err"
expect "C: its line carries ABORTED" \
  has_line "CASE=agents RC=1 RESULT=invalid ENGINE_CPU_PCT=none ABORTED=no start-up calm" "$WORK/c1.out"
expect "C: BUDGET_CASES says none for it" is BUDGET_CASES "hidden:1.50,empty:1.50,agents:none" "$WORK/c1.out"

budget c2 FAKE_RESULT_hidden=none
expect "C: no RESULT: rc 1" rc_is 1
expect "C: no RESULT counts invalid" is BUDGET_RESULT invalid "$WORK/c2.out"
expect "C: no RESULT: its line says invalid" has_line "CASE=hidden RC=0 RESULT=invalid ENGINE_CPU_PCT=1.50" "$WORK/c2.out"
expect "C: no RESULT: rerun hidden" is BUDGET_RERUN hidden "$WORK/c2.out"

budget c3 FAKE_RC_empty=1 FAKE_RESULT_empty=over FAKE_PCT_empty=3.00 FAKE_RC_agents=1 FAKE_RESULT_agents=within \
  FAKE_PCT_hidden=none
expect "C: invalid beats over: rc 1" rc_is 1
expect "C: invalid beats over" is BUDGET_RESULT invalid "$WORK/c3.out"
expect "C: within with rc 1, within without figure: both to rerun" is BUDGET_RERUN "hidden agents" "$WORK/c3.out"
expect "C: the over case keeps its verdict" has_line "CASE=empty RC=1 RESULT=over ENGINE_CPU_PCT=3.00" "$WORK/c3.out"

budget c4 FAKE_RC_empty=3 FAKE_RESULT_empty=none
expect "C: an unexpected exit code: rc 1" rc_is 1
expect "C: it counts invalid" is BUDGET_RESULT invalid "$WORK/c4.out"
expect "C: the run stops there" test "$(ran c4)" == "hidden empty"
expect "C: that case and the ones not run are to rerun" is BUDGET_RERUN "empty agents" "$WORK/c4.out"
expect "C: the case not run is named" is BUDGET_NOT_RUN agents "$WORK/c4.out"

# --- D. refusal on the 2nd case ------------------------------------------------------------------------------------
budget d FAKE_RC_empty=2 FAKE_RESULT_empty=none FAKE_PCT_empty=none
expect "D: rc 2" rc_is 2
expect "D: BUDGET_RESULT=refused" is BUDGET_RESULT refused "$WORK/d.out"
expect "D: the 3rd case is not run" test "$(ran d)" == "hidden empty"
expect "D: the refused case's line" has_line "CASE=empty RC=2 RESULT=refused ENGINE_CPU_PCT=none" "$WORK/d.out"
expect "D: the case not run is named" is BUDGET_NOT_RUN agents "$WORK/d.out"
expect "D: summary.env says refused" has_line "BUDGET_RESULT=refused" "$WORK/d.d/summary.env"

# --- E. --cases and usage ------------------------------------------------------------------------------------------
budget e1 -- --app "$APP" --out "$WORK/e1.d" --cases "agents hidden"
expect "E: --cases: a subset within is not a green: rc 1" rc_is 1
expect "E: --cases: a subset within says partial" is BUDGET_RESULT partial "$WORK/e1.out"
expect "E: --cases: never BUDGET_RESULT=within for a subset" sh -c "! grep -q '^BUDGET_RESULT=within' '$WORK/e1.out'"
expect "E: --cases: the case not asked is named" is BUDGET_NOT_ASKED empty "$WORK/e1.out"
expect "E: --cases runs the subset in the order hidden, empty, agents" test "$(ran e1)" == "hidden agents"
expect "E: --cases: BUDGET_CASES has the subset only" is BUDGET_CASES "hidden:1.50,agents:1.50" "$WORK/e1.out"
budget e1b FAKE_PCT_agents=2.40 FAKE_RC_agents=1 FAKE_RESULT_agents=over -- --app "$APP" --out "$WORK/e1b.d" --cases "agents"
expect "E: --cases: a subset over stays over (rc 1)" is BUDGET_RESULT over "$WORK/e1b.out"
budget e1c -- --app "$APP" --out "$WORK/e1c.d" --cases "agents empty hidden"
expect "E: --cases naming the three cases: rc 0" rc_is 0
expect "E: --cases naming the three cases: within" is BUDGET_RESULT within "$WORK/e1c.out"

refused() { # <name>: rc 2, no case run, no BUDGET_RESULT=within
  rc_is 2 && [[ ! -s "$WORK/$1.calls" ]] && ! grep -q '^BUDGET_RESULT=within' "$WORK/$1.out"
}
budget e2 -- --app "$APP" --out "$WORK/e2.d" --cases "hidden bogus"
expect "E: an unknown case is refused (rc 2), nothing run" refused e2
expect "E: an unknown case: no --out folder made" test ! -e "$WORK/e2.d"
budget e3 -- --app "$APP" --out "$WORK/e3.d" --cases "empty empty"
expect "E: a repeated case is refused (rc 2)" refused e3
budget e4 -- --app "$APP" --out "$WORK/e4.d" --cases " "
expect "E: an empty case list is refused (rc 2)" refused e4
mkdir -p "$WORK/e5.d"
budget e5
expect "E: an existing --out is refused (rc 2)" refused e5
expect "E: an existing --out is left empty" test -z "$(ls -A "$WORK/e5.d")"
budget e6 -- --out "$WORK/e6.d"
expect "E: a missing --app is refused (rc 2)" refused e6
budget e7 -- --app "$APP"
expect "E: a missing --out is refused (rc 2)" refused e7
budget e8 -- --app "$APP" --out "$WORK/e8.d" --minutes 3
expect "E: an unknown argument is refused (rc 2)" refused e8

if ((failures)); then echo "test-idle-budget: $failures failure(s)" >&2; exit 1; fi
echo "test-idle-budget: all passed"
