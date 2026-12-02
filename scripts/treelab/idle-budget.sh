#!/usr/bin/env bash
# Delivery check of lane repos-processeur, red and blocking ("rouge et bloquant"): measures one Treelab build at rest
# with idle-cpu.sh for the three cases in order, hidden, empty, agents, and turns red when any case spends more than
# the budget (2 % of one core). A change to the engine folders is delivered only with this check green on its build.
# It launches Treelab (about 9 min per case): run it only inside an engine slot given by the project's tower.
#
# Usage: scripts/treelab/idle-budget.sh --app path/to/Treelab.app --out DIR [--cases "hidden empty agents"]
#   --app    the build to measure; idle-cpu.sh checks it is sh.treelab.app with its CLI.
#   --out    a folder that must not exist yet: DIR/<case>/ holds each case's evidence, DIR/<case>.log its full output
#            (stdout and stderr), DIR/summary.env the verdict.
#   --cases  a subset to run again (the cases an earlier run found invalid); they run in the order above. A subset is
#            never green: the check is green only when one run finds the three cases within the budget.
# Every CMUX_* variable is removed from the environment first: the user's cmux runs beside Treelab and must not steer
# the measure.
#
# Prints one line per case: CASE=<case> RC=<rc> RESULT=<within|over|invalid|refused> ENGINE_CPU_PCT=<pct|none>
# [ABORTED=<why>], then KEY=value lines, also written to DIR/summary.env: APP, OUT, BUDGET_PCT,
# BUDGET_CASES=<case>:<pct>,…, BUDGET_RESULTS=<case>:<result>,…, BUDGET_NOT_RUN, BUDGET_RERUN and BUDGET_NOT_ASKED
# when some, and BUDGET_RESULT:
#   within   the three cases run and within the budget                                 -> rc 0
#   partial  every case run within the budget, but --cases left some out: not a green  -> rc 1
#   over     at least one case over the budget, none invalid                           -> rc 1
#   invalid  at least one case invalid: idle-cpu.sh said so, gave no RESULT, gave a RESULT its exit code contradicts
#            or a verdict without its figure, or ended with an unexpected code (the run stops there). BUDGET_RERUN
#            names the cases to run again with --cases on the same build                -> rc 1
#   refused  idle-cpu.sh refused a case (rc 2: nothing launched); later cases are not run -> rc 2
# rc 2 also for bad usage: a missing --app or --out, an existing --out, an unknown or repeated case.
# TREELAB_IDLE_CPU_SH: another idle-cpu.sh, for the offline test (test-idle-budget.sh) only.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDLE_CPU="${TREELAB_IDLE_CPU_SH:-$HERE/idle-cpu.sh}"
ALL_CASES="hidden empty agents"
APP="" OUT="" CASES="$ALL_CASES"

refuse() { echo "REFUSED: $*" >&2; exit 2; }
note() { echo "idle-budget: $*" >&2; }

# The user's cmux exports CMUX_* in its terminals; none may reach the engine under measure.
for name in $(compgen -e); do
  case "$name" in CMUX_*) unset "$name" ;; esac
done

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app) APP="${2:?--app needs a value}"; shift 2 ;;
    --out) OUT="${2:?--out needs a value}"; shift 2 ;;
    --cases) CASES="${2?--cases needs a value}"; shift 2 ;;
    -h|--help) awk 'NR == 1 {next} /^#/ {sub(/^# ?/, ""); print; next} {exit}' "$0"; exit 0 ;;
    *) refuse "unknown argument $1" ;;
  esac
done

[[ -n "$APP" ]] || refuse "--app is required"
[[ -n "$OUT" ]] || refuse "--out is required"
[[ -f "$IDLE_CPU" ]] || refuse "no idle-cpu.sh at $IDLE_CPU"
read -r -a asked <<<"$CASES"   # split on blanks, never expanded as a file pattern
wanted=" "
for c in ${asked[@]+"${asked[@]}"}; do
  case " $ALL_CASES " in *" $c "*) ;; *) refuse "unknown case $c (hidden, empty or agents)" ;; esac
  case "$wanted" in *" $c "*) refuse "case $c given twice" ;; esac
  wanted="$wanted$c "
done
[[ "$wanted" != " " ]] || refuse "--cases names no case"
RUN=()   # the wanted cases, in the order of ALL_CASES
for c in $ALL_CASES; do
  case "$wanted" in *" $c "*) RUN+=("$c") ;; esac
done

[[ ! -e "$OUT" && ! -L "$OUT" ]] || refuse "--out $OUT already exists; give a new folder"
if ! { mkdir -p "$(dirname "$OUT")" && mkdir "$OUT"; }; then refuse "cannot make --out $OUT"; fi
OUT="$(cd "$OUT" && pwd)"

trap 'note "interrupted: no verdict"; exit 130' INT TERM HUP

value() { sed -n "s/^$1=//p" "$2" | tail -n 1; }   # <key> <file>: the last value printed for key
join() { local IFS=,; echo "$*"; }

figures=() results=() not_run=() rerun=() budget_pct="" verdict=within stopped=""
for i in "${!RUN[@]}"; do
  c="${RUN[$i]}"
  if [[ -n "$stopped" ]]; then
    not_run+=("$c")
    [[ "$stopped" == invalid ]] && rerun+=("$c")
    continue
  fi
  log="$OUT/$c.log"
  note "case $c ($((i + 1))/${#RUN[@]}) running, about 9 min; log: $log"
  rc=0
  bash "$IDLE_CPU" --case "$c" --app "$APP" --out "$OUT/$c" >"$log" 2>&1 || rc=$?
  result="$(value RESULT "$log")" pct="$(value ENGINE_CPU_PCT "$log")" aborted="$(value ABORTED "$log")"
  [[ -n "$budget_pct" ]] || budget_pct="$(value BUDGET_PCT "$log")"
  why=""
  case "$rc:$result" in
    2:*) result=refused ;;
    0:within|1:over) [[ -n "$pct" ]] || why="RESULT=$result without ENGINE_CPU_PCT" ;;
    1:invalid) ;;
    0:*|1:*) why="${result:+RESULT=$result with rc $rc}"; why="${why:-no RESULT in its output}" ;;
    *) why="idle-cpu.sh ended with rc $rc"; stopped=invalid ;;
  esac
  if [[ -n "$why" ]]; then
    note "case $c counted invalid: $why"
    result=invalid
  fi
  echo "CASE=$c RC=$rc RESULT=$result ENGINE_CPU_PCT=${pct:-none}${aborted:+ ABORTED=$aborted}"
  figures+=("$c:${pct:-none}")
  results+=("$c:$result")
  case "$result" in
    refused) verdict=refused; stopped=refused; note "case $c refused (see $log); later cases not run" ;;
    invalid) [[ "$verdict" == refused ]] || verdict=invalid; rerun+=("$c") ;;
    over) [[ "$verdict" != within ]] || verdict=over ;;
  esac
done

not_asked=()
for c in $ALL_CASES; do
  case "$wanted" in *" $c "*) ;; *) not_asked+=("$c") ;; esac
done
((${#not_asked[@]} == 0)) || [[ "$verdict" != within ]] || verdict=partial

summary=("APP=$APP" "OUT=$OUT" "BUDGET_PCT=${budget_pct:-unknown}" "BUDGET_CASES=$(join "${figures[@]}")"
  "BUDGET_RESULTS=$(join "${results[@]}")")
((${#not_run[@]} == 0)) || summary+=("BUDGET_NOT_RUN=${not_run[*]}")
((${#rerun[@]} == 0)) || summary+=("BUDGET_RERUN=${rerun[*]}")
((${#not_asked[@]} == 0)) || summary+=("BUDGET_NOT_ASKED=${not_asked[*]}")
summary+=("BUDGET_RESULT=$verdict")
printf '%s\n' "${summary[@]}" | tee "$OUT/summary.env"

case "$verdict" in
  within) exit 0 ;;
  partial)
    note "within on the cases run only (${not_asked[*]} not asked): green needs the three cases within on one run"
    exit 1 ;;
  over) note "over the budget on this build: see BUDGET_CASES and $OUT/<case>/causes-detail.tsv"; exit 1 ;;
  invalid)
    note "rerun on the same build: scripts/treelab/idle-budget.sh --app $APP --out <new folder> --cases \"${rerun[*]}\""
    exit 1 ;;
  *) exit 2 ;;
esac
