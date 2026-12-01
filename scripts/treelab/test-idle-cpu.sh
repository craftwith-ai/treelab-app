#!/usr/bin/env bash
# Tests scripts/treelab/idle-cpu.sh and its probes, offline (no Treelab is launched):
#   A. probe/idle-rusage.py summarize on frozen readings: the engine's CPU in percent of one core (main process,
#      helper, XPC service born during the window, a pid reused by a new process), the terminal's programs counted
#      apart, wakeups per second, processes gone;
#   B. probe/idle-rusage.py measure on a live throwaway app: a child inside the bundle and a tool the engine runs
#      itself without a terminal are the engine's; a program on a pseudo-terminal and its descendants, even detached
#      from it, are the terminal's;
#   C. probe/sample-causes.py on a frozen `sample` report: waiting threads use no CPU, the census and drawing
#      frames are named, an unknown frame is counted apart;
#   D. idle-cpu.sh --summarize on a frozen run: within (rc 0), over (rc 1), invalid when the screen was locked or
#      the saved session was not put back (rc 1);
#   E. idle-cpu.sh refusals (rc 2, nothing printed on stdout, no session backup made): no case, an unknown case, no
#      app, the user's cmux, another app, a Treelab without its CLI, a session backup left by an interrupted run, a
#      Treelab already running;
#   F. idle-cpu.sh --agents-in: the Claude process working in the folder is found by its real path, another is not.
# Usage: scripts/treelab/test-idle-cpu.sh   (exit 0 = all pass)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${IDLE_CPU_SCRIPT:-$HERE/idle-cpu.sh}"   # override: red check
RUSAGE="$HERE/probe/idle-rusage.py"
CAUSES="$HERE/probe/sample-causes.py"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/treelab-idle-cpu-test.XXXXXX")"
PIDS=()
descendants() { # <pid>: its children and theirs (ps, not pgrep: pgrep misses processes of agent shells here)
  ps -axo pid=,ppid= | awk -v p="$1" '{kid[$2] = kid[$2] " " $1} END {n = split(kid[p], q, " ");
    for (i = 1; i <= n; i++) { m = split(kid[q[i]], r, " "); for (j = 1; j <= m; j++) q[++n] = r[j]; print q[i] } }'
}
cleanup() {
  for pid in "${PIDS[@]+"${PIDS[@]}"}"; do
    descendants "$pid" | xargs kill 2>/dev/null || true
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done
  rm -rf "$WORK"
}
trap cleanup EXIT

failures=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
expect() { local label="$1"; shift; if "$@"; then pass "$label"; else fail "$label"; fi; }
value() { sed -n "s/^$1=//p" "$2" | head -n 1; }
is() { [[ "$(value "$1" "$3")" == "$2" ]] || { echo "  $1=$(value "$1" "$3"), wanted $2" >&2; return 1; }; }

# --- A. frozen readings (time unit 1/1: ticks are nanoseconds) ---------------------------------------------------
cat >"$WORK/readings.json" <<'JSON'
{"root": 100, "numer": 1, "denom": 1, "readings": [
 {"t": 0, "procs": [
  {"pid": 100, "kind": "engine", "name": "Treelab", "ticks": 0, "wakeups": 0, "start": 1},
  {"pid": 101, "kind": "engine", "name": "helper", "ticks": 5000000000, "wakeups": 0, "start": 1},
  {"pid": 300, "kind": "engine", "name": "old", "ticks": 1000000000, "wakeups": 9, "start": 1},
  {"pid": 200, "kind": "terminal", "name": "claude", "ticks": 1000000000, "wakeups": 0, "start": 1}]},
 {"t": 10, "procs": [
  {"pid": 100, "kind": "engine", "name": "Treelab", "ticks": 100000000, "wakeups": 100, "start": 1},
  {"pid": 101, "kind": "engine", "name": "helper", "ticks": 5100000000, "wakeups": 50, "start": 1},
  {"pid": 102, "kind": "engine", "name": "xpc", "ticks": 50000000, "wakeups": 10, "start": 5},
  {"pid": 300, "kind": "engine", "name": "new", "ticks": 20000000, "wakeups": 4, "start": 7},
  {"pid": 200, "kind": "terminal", "name": "claude", "ticks": 2000000000, "wakeups": 0, "start": 1}]},
 {"t": 20, "procs": [
  {"pid": 100, "kind": "engine", "name": "Treelab", "ticks": 200000000, "wakeups": 200, "start": 1},
  {"pid": 102, "kind": "engine", "name": "xpc", "ticks": 50000000, "wakeups": 10, "start": 5},
  {"pid": 300, "kind": "engine", "name": "new", "ticks": 40000000, "wakeups": 6, "start": 7},
  {"pid": 200, "kind": "terminal", "name": "claude", "ticks": 3000000000, "wakeups": 0, "start": 1}]}]}
JSON
python3 -I "$RUSAGE" summarize "$WORK/readings.json" >"$WORK/a.out"
expect "A: window 20 s" is WINDOW_S 20.0 "$WORK/a.out"
# 0.2 s main + 0.1 s helper (gone after) + 0.05 s xpc (born) + 0.04 s new pid 300 (born, then +0.02) = 0.39 s / 20 s
expect "A: engine 1.95 % of a core" is ENGINE_CPU_PCT 1.95 "$WORK/a.out"
expect "A: main process 1.00 %" is ENGINE_MAIN_CPU_PCT 1.00 "$WORK/a.out"
expect "A: whole tree 11.95 % (the terminal's 2 s apart)" is TREE_CPU_PCT 11.95 "$WORK/a.out"
expect "A: wakeups 13.3/s (266 in 20 s)" is WAKEUPS_PER_S 13.3 "$WORK/a.out"
expect "A: 5 engine processes (reused pid = 2)" is ENGINE_PROCS 5 "$WORK/a.out"
expect "A: 1 terminal process" is TERMINAL_PROCS 1 "$WORK/a.out"
expect "A: 2 processes gone" is GONE 2 "$WORK/a.out"
expect "A: heaviest engine process listed first" test "$(value ENGINE_PROC "$WORK/a.out")" == "100 1.00 Treelab"

# --- B. live classification -----------------------------------------------------------------------------------
# waiter fork: a child inside the bundle; exec: a child running /bin/sleep with no terminal (a tool the engine runs
# itself, as git or sample); tty: a child on a pseudo-terminal (a terminal's shell) and its grandchild detached from
# it (setsid), which stays the terminal's.
printf '%s\n' '#include <unistd.h>' '#include <util.h>' \
  'int main(int argc, char **argv) {' \
  '  int m;' \
  '  if (argc > 1 && argv[1][0] == 116) {' \
  '    if (forkpty(&m, 0, 0, 0) == 0) {' \
  '      if (fork() == 0) { setsid(); execl("/bin/sleep", "sleep", "60", (char *)0); }' \
  '      execl("/bin/sleep", "sleep", "60", (char *)0); }' \
  '    sleep(60); return 0; }' \
  '  if (argc > 1 && fork() == 0) {' \
  '    if (argv[1][0] == 101) execl("/bin/sleep", "sleep", "60", (char *)0);' \
  '    sleep(60); return 0; }' \
  '  sleep(60); return 0; }' \
  | xcrun clang -x c -o "$WORK/waiter" -
fake_app() { # <name> <bundle id> [fork|exec]: <name>.app running the waiter, pid in FAKE_PID
  local app="$WORK/$1.app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/bin"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string $2" "$app/Contents/Info.plist" >/dev/null
  cp "$WORK/waiter" "$app/Contents/MacOS/$1"
  if [[ -n "${3:-}" ]]; then
    "$app/Contents/MacOS/$1" "$3" >/dev/null 2>&1 &
    FAKE_PID=$!; PIDS+=("$FAKE_PID")
  fi
}
fake_app ForkEngine dev.example.fork fork; fork_pid="$FAKE_PID"
fake_app ExecEngine dev.example.exec exec; exec_pid="$FAKE_PID"
fake_app TtyEngine dev.example.tty tty; tty_pid="$FAKE_PID"
sleep 0.5
python3 -I "$RUSAGE" measure "$fork_pid" "$WORK/ForkEngine.app" 2 "$WORK/b1.json" --step 1 >"$WORK/b1.out"
expect "B: a child inside the bundle is the engine's (2 engine processes)" is ENGINE_PROCS 2 "$WORK/b1.out"
expect "B: no terminal process" is TERMINAL_PROCS 0 "$WORK/b1.out"
expect "B: 3 readings over 2 s" is READINGS 3 "$WORK/b1.out"
python3 -I "$RUSAGE" measure "$exec_pid" "$WORK/ExecEngine.app" 2 "$WORK/b2.json" --step 1 >"$WORK/b2.out"
expect "B: a tool the engine runs itself, with no terminal, is the engine's (2 engine, 0 terminal)" \
  bash -c "grep -qx 'ENGINE_PROCS=2' '$WORK/b2.out' && grep -qx 'TERMINAL_PROCS=0' '$WORK/b2.out'"
expect "B: an idle waiter uses well under 1 % of a core" \
  python3 -I -c 'import sys; sys.exit(0 if float(sys.argv[1]) < 1 else 1)' "$(value ENGINE_CPU_PCT "$WORK/b2.out")"
python3 -I "$RUSAGE" measure "$tty_pid" "$WORK/TtyEngine.app" 2 "$WORK/b3.json" --step 1 >"$WORK/b3.out"
expect "B: a program on a terminal and its detached child are the terminal's (1 engine, 2 terminal)" \
  bash -c "grep -qx 'ENGINE_PROCS=1' '$WORK/b3.out' && grep -qx 'TERMINAL_PROCS=2' '$WORK/b3.out'"

# --- C. frozen sample report --------------------------------------------------------------------------------
cat >"$WORK/sample.txt" <<'SAMPLE'
Analysis of sampling Treelab (pid 100) every 1 millisecond
Process:         Treelab [100]

Call graph:
    1000 Thread_1   DispatchQueue_1: com.apple.main-thread  (serial)
    + 1000 start  (in dyld) + 6652  [0x18eec4d7c]
    +   1000 main  (in Treelab) + 44  [0x101062958]
    +     980 mach_msg2_trap  (in libsystem_kernel.dylib) + 8  [0x18ef4a]
    +     20 CA::Transaction::commit()  (in QuartzCore) + 12  [0x19a]
    1000 Thread_2   DispatchQueue_2: com.apple.root.utility-qos  (concurrent)
    + 1000 start_wqthread  (in libsystem_pthread.dylib) + 8  [0x18ef9]
    +   700 __workq_kernreturn  (in libsystem_kernel.dylib) + 8  [0x18ef4]
    +   300 closure #1 in ProcessSnapshotService.startIfNeeded(at:)  (in Treelab) + 120  [0x1010]
    +     300 CmuxTopProcessSampler.capture()  (in Treelab) + 64  [0x1011]
    +       200 __sysctl  (in libsystem_kernel.dylib) + 8  [0x18ef5]
    +       100 proc_pidinfo  (in libsystem_kernel.dylib) + 8  [0x18ef6]
    500 Thread_3
    + 500 thread_start  (in libsystem_pthread.dylib) + 8  [0x18ef9]
    +   400 read  (in libsystem_kernel.dylib) + 8  [0x18ef7]
    +   100 ???  (in Treelab) + 16  [0x1012]
    100 Thread_4
    + 100 start_wqthread  (in libsystem_pthread.dylib) + 8  [0x18ef9]
    +   60 closure #2 in LanesService.watchSnapshotFolders()  (in Treelab) + 40  [0x1020]
    +     60 SnapshotFolderReader.read()  (in Treelab) + 88  [0x1021]
    +       60 __getattrlist  (in libsystem_kernel.dylib) + 8  [0x18ef8]
    +   30 closure #1 in static ComputerUseRuntimeService.send(_:)  (in Treelab) + 12  [0x1030]
    +     30 SocketTransport.probeCommandWithPeerProcessID(_:at:)  (in Treelab) + 64  [0x1031]
    +   10 __workq_kernreturn  (in libsystem_kernel.dylib) + 8  [0x18ef4]

Total number in stack (recursive counted multiple times):
    1000 start  (in dyld) + 6652  [0x18eec4d7c]
SAMPLE
python3 -I "$CAUSES" "$WORK/sample.txt" "$WORK/c-detail.tsv" >"$WORK/c.out"
expect "C: 1000 ticks (busiest thread)" is TICKS 1000 "$WORK/c.out"
expect "C: 510 active samples (waits left out)" is ACTIVE_SAMPLES 510 "$WORK/c.out"
expect "C: busy 51 % of the sampled time" is ACTIVE_BUSY_PCT 51.00 "$WORK/c.out"
expect "C: process census 58.8 % of the active samples" is CAUSE_PROCESS_CENSUS_PCT 58.8 "$WORK/c.out"
expect "C: process census busy 30 %" is CAUSE_PROCESS_CENSUS_BUSY_PCT 30.00 "$WORK/c.out"
expect "C: drawing named" is CAUSE_DRAWING_BUSY_PCT 2.00 "$WORK/c.out"
expect "C: the lanes panel reading lab's folders named" is CAUSE_LANES_BUSY_PCT 6.00 "$WORK/c.out"
expect "C: the Computer Use socket probe named" is CAUSE_COMPUTER_USE_BUSY_PCT 3.00 "$WORK/c.out"
expect "C: unknown counted apart" is CAUSE_UNKNOWN_BUSY_PCT 10.00 "$WORK/c.out"
expect "C: 80.4 % of the active samples named" is CAUSES_NAMED_PCT 80.4 "$WORK/c.out"
expect "C: details list the census leaf" grep -q $'^200\tPROCESS_CENSUS\t__sysctl$' "$WORK/c-detail.tsv"

# --- D. verdict on a frozen run ------------------------------------------------------------------------------------
frozen_run() { # <dir> <main ticks at t=20> <run.env lines…>
  local dir="$WORK/$1" ticks="$2"; shift 2
  mkdir -p "$dir"
  printf '%s\n' "$@" >"$dir/run.env"
  python3 -I -c '
import json, sys
d = json.load(open(sys.argv[1]))
d["readings"][2]["procs"][0]["ticks"] = int(sys.argv[2])
json.dump(d, open(sys.argv[3], "w"))' "$WORK/readings.json" "$ticks" "$dir/readings.json"
  cp "$WORK/sample.txt" "$dir/sample.txt"
}
verdict() { # <dir>: RC and the output file
  RC=0; "$SCRIPT" --summarize "$WORK/$1" >"$WORK/$1.out" 2>"$WORK/$1.err" || RC=$?
}
ok_env=(CASE=hidden CALM=yes SCREEN_LOCKED=no ENGINE_GONE=no SESSION_RESTORED=yes)
frozen_run d-within 200000000 "${ok_env[@]}"; verdict d-within
expect "D: 1.95 % <= 2 % is within, rc 0" bash -c "[[ $RC == 0 ]] && grep -qx 'RESULT=within' '$WORK/d-within.out'"
expect "D: the summary names the budget and the causes" \
  bash -c "grep -qx 'BUDGET_PCT=2' '$WORK/d-within.out' && grep -q '^CAUSE_PROCESS_CENSUS_PCT=' '$WORK/d-within.out'"
frozen_run d-over 300000000 "${ok_env[@]}"; verdict d-over
expect "D: 2.45 % > 2 % is over, rc 1" bash -c "[[ $RC == 1 ]] && grep -qx 'RESULT=over' '$WORK/d-over.out'"
frozen_run d-locked 200000000 CASE=empty CALM=yes SCREEN_LOCKED=yes ENGINE_GONE=no SESSION_RESTORED=yes; verdict d-locked
expect "D: a locked screen makes the run invalid, rc 1" \
  bash -c "[[ $RC == 1 ]] && grep -qx 'RESULT=invalid' '$WORK/d-locked.out' && grep -q '^INVALID_BECAUSE=screen locked' '$WORK/d-locked.out'"
frozen_run d-session 200000000 CASE=hidden CALM=yes SCREEN_LOCKED=no ENGINE_GONE=no SESSION_RESTORED=no; verdict d-session
expect "D: a session not put back makes the run invalid, rc 1" \
  bash -c "[[ $RC == 1 ]] && grep -q 'session not restored' '$WORK/d-session.out'"

# --- E. refusals ------------------------------------------------------------------------------------------------
export IDLE_CPU_WORK="$WORK/idle-work"
refused() { # <label> <expected text> <args…>
  local label="$1" text="$2"; shift 2
  local rc=0
  "$SCRIPT" --out "$WORK/out-$label" "$@" >"$WORK/$label.stdout" 2>"$WORK/$label.stderr" || rc=$?
  expect "E $label: rc 2" test "$rc" -eq 2
  expect "E $label: says '$text'" grep -qF -- "$text" "$WORK/$label.stderr"
  expect "E $label: nothing on stdout, no evidence folder" bash -c "[[ ! -s '$WORK/$label.stdout' && ! -e '$WORK/out-$label' ]]"
  expect "E $label: no session backup made" test ! -e "$IDLE_CPU_WORK/session-backup"
}
fake_app Treelab sh.treelab.app
printf '#!/bin/sh\nexit 0\n' >"$WORK/Treelab.app/Contents/Resources/bin/cmux"; chmod +x "$WORK/Treelab.app/Contents/Resources/bin/cmux"
fake_app NoCli sh.treelab.app
fake_app cmux com.cmuxterm.app
fake_app Other dev.example.other
refused no-case "name a case" --app "$WORK/Treelab.app"
refused bad-case "unknown case" --case idle --app "$WORK/Treelab.app"
refused no-app "no app at" --case hidden --app "$WORK/Missing.app"
refused cmux "the user's cmux" --case hidden --app "$WORK/cmux.app"
refused other "not sh.treelab.app" --case hidden --app "$WORK/Other.app"
refused no-cli "no bundled CLI" --case hidden --app "$WORK/NoCli.app"
mkdir -p "$IDLE_CPU_WORK/session-backup"
rc=0; "$SCRIPT" --case hidden --app "$WORK/Treelab.app" >"$WORK/left.stdout" 2>"$WORK/left.stderr" || rc=$?
expect "E left-backup: rc 2" test "$rc" -eq 2
expect "E left-backup: names the interrupted run" grep -qF "interrupted run" "$WORK/left.stderr"
expect "E left-backup: the backup is left untouched" test -d "$IDLE_CPU_WORK/session-backup"
rmdir "$IDLE_CPU_WORK/session-backup"
"$WORK/Treelab.app/Contents/MacOS/Treelab" >/dev/null 2>&1 &
PIDS+=("$!"); running_pid=$!
sleep 0.3
refused running "already runs:" --case hidden --app "$WORK/Treelab.app"
# another Treelab (the user's, or a measure in progress) may be listed first: the throwaway's pid is anywhere in it
expect "E running: names the running pid" grep -qE "already runs: .*\\b$running_pid\\b" "$WORK/running.stderr"

# --- F. the Claude sessions a run started, found by their working folder ------------------------------------------
mkdir -p "$WORK/agents-f/agent-1" "$WORK/elsewhere" "$WORK/bin"
cp "$WORK/waiter" "$WORK/bin/claude"
(cd "$WORK/agents-f/agent-1" && exec "$WORK/bin/claude") & inside_pid=$!; PIDS+=("$inside_pid")
(cd "$WORK/elsewhere" && exec "$WORK/bin/claude") & outside_pid=$!; PIDS+=("$outside_pid")
sleep 0.3
# the folder as TMPDIR names it (/var/…/T//…), while lsof names the working folder by its real path (/private/var/…)
"$SCRIPT" --agents-in "$WORK//agents-f" >"$WORK/f.out" 2>"$WORK/f.err"
expect "F: the Claude process working in the run's folder is found" grep -qx "$inside_pid" "$WORK/f.out"
expect "F: a Claude process working elsewhere is not" bash -c "! grep -qx '$outside_pid' '$WORK/f.out'"

if ((failures)); then echo "test-idle-cpu: $failures failure(s)" >&2; exit 1; fi
echo "test-idle-cpu: all passed"
