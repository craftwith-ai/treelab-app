#!/usr/bin/env bash
# Measures a built Treelab engine at rest against the CPU budget (lane repos-processeur: <= 2 % of one core, Alex's
# choice of 2026-12-01), and names what it spends that CPU on.
#
# Usage: scripts/treelab/idle-cpu.sh --case empty|agents|hidden [--app path/to/Treelab.app] [--out DIR]
#        scripts/treelab/idle-cpu.sh --summarize DIR
#        scripts/treelab/idle-cpu.sh --restore
#   --case          empty   the ordinary launch: a window, one terminal, no agent;
#                   agents  the ordinary launch, then 5 terminals, each with a Claude session that answered one short
#                           prompt (model haiku) and waits at its prompt;
#                   hidden  launched as the private app does (open -g -j … --hidden): no window, no Dock icon.
#   --app           default build/treelab/Treelab.app; must be sh.treelab.app with its bundled CLI.
#   --out           folder for the evidence (default: a new folder under $TMPDIR).
#   --summarize     prints the summary of an earlier run's folder again, launches nothing.
#   --restore       puts back the saved session an interrupted run left in ~/.local/state/treelab/idle-cpu-session-backup
#                   (SESSION_BACKUP=none when there is none; refused while a Treelab runs), launches nothing.
#   --agents-in DIR prints the pids of the Claude processes working in DIR (how a run finds the sessions it started),
#                   launches nothing.
# The 300 s window, the 60 s sample and the 5 agents are the agreement of 2026-12-01, not options.
#
# Steps: a run drives the engine as Treelab's private app does: it goes on under the team's stand-in
# (probe/team-standin.sh --under), which every CLI call and probe of the run descends from, so the engine admits them in
# its default cmuxOnly mode, the private app's. Then it refuses (rc 2, nothing launched, nothing moved) a keychain
# without the team's Apple Development identity (right after the arguments, before any other), the user's cmux, another
# app, a Treelab without its CLI, a Treelab already running, a locked screen for a case with a window, and a session
# backup left by an interrupted run. Then it moves the engine's saved session aside (session-sh.treelab.app* in
# Application Support/sh.treelab.app, the only folder the build reads and writes) so the engine starts fresh, launches
# it in a scrubbed environment (cmuxOnly set for this process only, so no stored setting widens the socket), sets the
# case up, waits at least 120 s and then for a 15 s window under 70 % of a core (the start-up; at most 600 s), measures
# 300 s with probe/idle-rusage.py (the screen's lock read at every reading), then samples the main process with
# /usr/bin/sample for 60 s (after the window, not during it: sample stops the process it watches and would add to the
# figure), stops the engine (rpc engine.stop, else SIGTERM, else SIGKILL to its checked pid), ends the Claude sessions
# it started, and puts the saved session back exactly once no Treelab runs (sha256 before = after,
# SESSION_RESTORED=yes). A stop signal (INT, TERM, HUP; sent to this script, it reaches the run through the stand-in)
# goes through that cleanup; one sent again meanwhile is ignored.
#
# Prints KEY=value: CASE, APP, ENGINE_PID, MAC_PROCESSES, SCREEN_LOCKED, USER_IDLE_S, CALM_S, then idle-rusage's
# summary (ENGINE_CPU_PCT: the engine and its helpers, without the programs run in its terminals; TREE_CPU_PCT; …),
# sample-causes' summary (CAUSE_*), BUDGET_PCT, SESSION_RESTORED and RESULT:
#   within   ENGINE_CPU_PCT <= BUDGET_PCT                                  -> rc 0
#   over     ENGINE_CPU_PCT >  BUDGET_PCT                                  -> rc 1
#   invalid  the screen locked (before, after or at any reading of a case with a window), no start-up calm, the engine
#            gone during the window, the session not restored, or the run stopped before its window (ABORTED) -> rc 1
# rc 2: refusal or bad usage.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PROBE_DIR="$ROOT/scripts/treelab/probe"
APP="$ROOT/build/treelab/Treelab.app"
# IDLE_CPU_TEST_HOME, IDLE_CPU_TEST_BUNDLE_ID: the offline tests only (a throwaway home and bundle id, so that no real
# session file is ever read or moved by a test).
HOME_DIR="${IDLE_CPU_TEST_HOME:-$(perl -e 'print((getpwuid($<))[7])')}"
BUNDLE_ID="${IDLE_CPU_TEST_BUNDLE_ID:-sh.treelab.app}"
BUDGET_PCT=2
MEASURE_S=300 SAMPLE_S=60 AGENTS=5
CASE="" OUT="" SUMMARIZE="" AGENTS_IN="" RESTORE=""
CALM_MIN_S=120 CALM_MAX_S=600 CALM_PCT=70
STATE_DIR="$HOME_DIR/.local/state/treelab"
SESSION_DIR="$HOME_DIR/Library/Application Support/$BUNDLE_ID"
BACKUP="$STATE_DIR/idle-cpu-session-backup"
WORK="${TMPDIR:-/tmp}/treelab-idle-cpu"
ENGINE_ENV=(--env CMUX_SOCKET_MODE=cmuxOnly)
ARGS=("$@")

refuse() { echo "REFUSED: $*" >&2; exit 2; }
note() { echo "idle-cpu: $*" >&2; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --case) CASE="${2:?--case needs a value}"; shift 2 ;;
    --app) APP="${2:?--app needs a value}"; shift 2 ;;
    --out) OUT="${2:?--out needs a value}"; shift 2 ;;
    --summarize) SUMMARIZE="${2:?--summarize needs a folder}"; shift 2 ;;
    --agents-in) AGENTS_IN="${2:?--agents-in needs a folder}"; shift 2 ;;
    --restore) RESTORE=yes; shift ;;
    -h|--help) awk 'NR == 1 {next} /^#/ {sub(/^# ?/, ""); print; next} {exit}' "$0"; exit 0 ;;
    *) echo "error: unknown argument $1" >&2; exit 2 ;;
  esac
done

# summarize <dir>: the summary and the verdict from the files a run left in <dir>; rc 0 within, 1 over or invalid.
summarize() {
  local dir="$1" engine="" locked="" result reason="" case_name aborted
  [[ -f "$dir/run.env" ]] || { echo "error: $dir holds no run (run.env)" >&2; return 2; }
  aborted="$(sed -n 's/^ABORTED=//p' "$dir/run.env")"
  [[ -f "$dir/readings.json" || -n "$aborted" ]] || { echo "error: $dir holds no run (readings.json)" >&2; return 2; }
  case_name="$(sed -n 's/^CASE=//p' "$dir/run.env")"
  cat "$dir/run.env"
  if [[ -f "$dir/readings.json" ]]; then
    python3 -I "$PROBE_DIR/idle-rusage.py" summarize "$dir/readings.json" | tee "$dir/rusage.txt" || true
    engine="$(sed -n 's/^ENGINE_CPU_PCT=//p' "$dir/rusage.txt" || true)"
    locked="$(sed -n 's/^LOCKED_READINGS=//p' "$dir/rusage.txt" || true)"
  fi
  if [[ -f "$dir/sample.txt" ]]; then
    python3 -I "$PROBE_DIR/sample-causes.py" "$dir/sample.txt" "$dir/causes-detail.tsv" || true
  fi
  echo "BUDGET_PCT=$BUDGET_PCT"
  [[ -n "$aborted" ]] && reason="stopped before its window: $aborted"
  if grep -qx 'SCREEN_LOCKED=yes' "$dir/run.env" || [[ "$case_name" != hidden && "${locked:-0}" -gt 0 ]]; then
    reason="${reason:+$reason, }screen locked"
  fi
  grep -qx 'CALM=no' "$dir/run.env" && reason="${reason:+$reason, }no start-up calm"
  grep -qx 'ENGINE_GONE=yes' "$dir/run.env" && reason="${reason:+$reason, }engine gone during the window"
  grep -qx 'SESSION_RESTORED=no' "$dir/run.env" && reason="${reason:+$reason, }session not restored"
  [[ -n "$engine" || -n "$aborted" ]] || reason="${reason:+$reason, }no reading"
  if [[ -n "$reason" ]]; then
    result="invalid"; echo "INVALID_BECAUSE=$reason"
  elif python3 -I -c 'import sys; sys.exit(0 if float(sys.argv[1]) <= float(sys.argv[2]) else 1)' "$engine" "$BUDGET_PCT"; then
    result="within"
  else
    result="over"
  fi
  echo "RESULT=$result"
  [[ "$result" == "within" ]]
}

# agents_in <dir>: the pids of the Claude processes whose working folder lies in <dir>. Both sides are compared by
# their real paths: TMPDIR names /var/…/T//…, lsof names /private/var/…/T/….
agents_in() {
  local dir p cwd
  dir="$(cd "$1" 2>/dev/null && pwd -P)" || return 0
  ps -axo pid=,command= | awk '/claude/ && !/awk/ {print $1}' | while read -r p; do
    cwd="$(lsof -a -p "$p" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' || true)"
    cwd="$(cd "$cwd" 2>/dev/null && pwd -P || true)"
    if [[ -n "$cwd" && "$cwd/" == "$dir/"* ]]; then echo "$p"; fi
  done
  return 0
}

# Every running process whose app bundle is $BUNDLE_ID, as "pid path" (the path may hold spaces).
treelab_running() {
  ps -axo pid=,comm= | python3 -I -c '
import plistlib, re, sys
seen = {}
for line in sys.stdin:
    pid, _, exe = line.strip().partition(" ")
    m = re.match(r"^(.*\.app)/Contents/MacOS/[^/]+$", exe.strip())
    if not m: continue
    app = m.group(1)
    if app not in seen:
        try:
            with open(app + "/Contents/Info.plist", "rb") as f: seen[app] = plistlib.load(f).get("CFBundleIdentifier")
        except Exception: seen[app] = None
    if seen[app] == sys.argv[1]: print(pid, exe.strip())
' "$BUNDLE_ID"
}

# put_back: replaces the session files the engine wrote since with the backup, then removes the emptied backup.
put_back() {
  if [[ -d "$SESSION_DIR" ]]; then
    find "$SESSION_DIR" -maxdepth 1 -name "session-$BUNDLE_ID*" -exec rm -rf {} +
  fi
  mkdir -p "$SESSION_DIR"
  find "$BACKUP" -mindepth 1 -maxdepth 1 -exec mv {} "$SESSION_DIR/" \;
  rmdir "$BACKUP"
}

if [[ -n "$AGENTS_IN" ]]; then
  agents_in "$AGENTS_IN"
  exit 0
fi

if [[ -n "$SUMMARIZE" ]]; then
  rc=0; summarize "$SUMMARIZE" || rc=$?
  exit "$rc"
fi

if [[ -n "$RESTORE" ]]; then
  [[ -e "$BACKUP" ]] || { echo "SESSION_BACKUP=none"; exit 0; }
  running="$(treelab_running)"
  [[ -z "$running" ]] || refuse "a Treelab ($BUNDLE_ID) runs: $(tr "\n" " " <<<"$running")- quit it, then --restore again"
  put_back || { echo "error: $BACKUP could not be put back into $SESSION_DIR" >&2; exit 1; }
  echo "SESSION_RESTORED=yes"
  exit 0
fi

# --- Guards: nothing is launched or moved before they all pass --------------------------------------------------
case "$CASE" in empty|agents|hidden) ;; "") refuse "name a case: --case empty|agents|hidden" ;; *) refuse "unknown case '$CASE'" ;; esac
# The run goes on under the team's stand-in, as lab under the private app: rc 2 here without the team's identity.
if [[ "${TEAM_STANDIN_UNDER:-}" != "1" ]]; then
  exec "$BASH" "$PROBE_DIR/team-standin.sh" --under -- "$BASH" "$0" "${ARGS[@]+"${ARGS[@]}"}"
fi
[[ -d "$APP" ]] || refuse "no app at $APP"
APP="$(cd "$APP" && pwd -P)"
id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null || true)"
[[ "$id" == com.cmuxterm.app* ]] && refuse "$APP is the user's cmux ($id): idle-cpu never launches it"
[[ "$id" == "$BUNDLE_ID" ]] || refuse "$APP is '${id:-no bundle id}', not $BUNDLE_ID"
CLI="$APP/Contents/Resources/bin/cmux"
[[ -x "$CLI" ]] || refuse "no bundled CLI at $CLI"
[[ ! -e "$BACKUP" ]] || refuse "a session backup from an interrupted run remains in $BACKUP: put it back with idle-cpu.sh --restore"
running="$(treelab_running)"
[[ -z "$running" ]] || refuse "a Treelab ($BUNDLE_ID) already runs: $(tr "\n" " " <<<"$running")- quit it first"

screen_locked() { python3 -I "$PROBE_DIR/idle-rusage.py" locked >/dev/null; }
if [[ "$CASE" != "hidden" ]] && screen_locked; then refuse "the screen is locked: a case with a window needs it unlocked"; fi


# --- Run ---------------------------------------------------------------------------------------------------------
OUT="${OUT:-$(mktemp -d "${TMPDIR:-/tmp}/treelab-idle-cpu-$CASE.XXXXXX")}"
mkdir -p "$OUT" "$WORK"
RUN_ENV="$OUT/run.env"
: >"$RUN_ENV"
record() { echo "$1" | tee -a "$RUN_ENV" >&2; }

session_files() {
  [[ -d "$SESSION_DIR" ]] || return 0
  find "$SESSION_DIR" -maxdepth 1 -name "session-$BUNDLE_ID*" | sort
}
session_sums() {
  local f
  session_files | while read -r f; do
    if [[ -d "$f" ]]; then find "$f" -type f -exec shasum -a 256 {} +; else shasum -a 256 "$f"; fi
  done | sort
}

ENGINE_PID=""
STARTED_AGENT_PIDS=()
RESTORED=""
session_sums >"$OUT/session-before.sha"
mkdir -p "$BACKUP"
if [[ -d "$SESSION_DIR" ]]; then
  find "$SESSION_DIR" -maxdepth 1 -name "session-$BUNDLE_ID*" -exec mv {} "$BACKUP/" \;
fi
note "saved session moved to $BACKUP (put back at the end)"

socket_path() { head -1 "$STATE_DIR/last-socket-path" 2>/dev/null || echo "$STATE_DIR/treelab.sock"; }
tl() {
  local socket; socket="$(socket_path)"
  case "$socket" in */.local/state/cmux/*|/tmp/cmux*|/private/tmp/cmux*|*"/Application Support/cmux/"*)
    echo "refusing: $socket is a cmux socket path" >&2; return 1 ;; esac
  env -i HOME="$HOME_DIR" USER="${USER:-$(id -un)}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    TMPDIR="${TMPDIR:-/tmp}" LANG="${LANG:-en_US.UTF-8}" CMUX_SOCKET_PATH="$socket" "$CLI" "$@"
}
wait_for() { local s="$1" _; shift; for _ in $(seq 1 $((s * 4))); do "$@" && return 0; sleep 0.25; done; return 1; }
engine_pid() { # the pid of the process running this app's executable
  local pid path
  while read -r pid path; do
    if [[ "$path" == "$APP/Contents/MacOS/"* ]]; then echo "$pid"; return 0; fi
  done < <(treelab_running)
  return 0
}
engine_alive() { [[ -n "$ENGINE_PID" ]] && kill -0 "$ENGINE_PID" 2>/dev/null && [[ "$(engine_pid)" == "$ENGINE_PID" ]]; }
# shellcheck disable=SC2329 # called through wait_for
engine_gone() { ! engine_alive; }
# shellcheck disable=SC2329 # called through socket_newer, called through wait_for
pong() { [[ "$(tl ping 2>/dev/null)" == *PONG* ]]; }

stop_engine() {
  local signal
  engine_alive || return 0
  tl rpc engine.stop >/dev/null 2>&1 || true
  wait_for 15 engine_gone && return 0
  for signal in TERM KILL; do
    if engine_alive; then kill "-$signal" "$ENGINE_PID" 2>/dev/null || true; fi
    wait_for 10 engine_gone && return 0
  done
  note "engine $ENGINE_PID still runs after SIGKILL"
}

restore_session() {
  local still
  still="$(treelab_running)"
  if [[ -n "$still" ]]; then
    RESTORED=no
    note "a Treelab still runs ($(tr "\n" " " <<<"$still")): the saved session stays in $BACKUP; quit it, then run idle-cpu.sh --restore"
    return 0
  fi
  put_back || true
  session_sums >"$OUT/session-after.sha"
  if [[ ! -e "$BACKUP" ]] && cmp -s "$OUT/session-before.sha" "$OUT/session-after.sha"; then
    RESTORED=yes
  else
    RESTORED=no
    note "session not restored: compare $OUT/session-before.sha and session-after.sha; backup in $BACKUP (idle-cpu.sh --restore)"
  fi
}

end_agents() {
  local pid name
  for pid in "${STARTED_AGENT_PIDS[@]+"${STARTED_AGENT_PIDS[@]}"}"; do
    name="$(ps -o comm= -p "$pid" 2>/dev/null || true)"
    if [[ "$name" == *claude* || "$name" == *node* ]]; then kill -TERM "$pid" 2>/dev/null || true; fi
  done
}

# cleanup: stops what this run started and puts the saved session back; safe to run twice. A stop that arrives while it
# runs (the run ended or aborts, or one ^C arrives twice under the stand-in) never cuts it.
cleanup() {
  trap "" INT TERM HUP
  stop_engine || true
  end_agents || true
  if [[ -z "$RESTORED" ]]; then
    restore_session || RESTORED=no
    echo "SESSION_RESTORED=$RESTORED" >>"$RUN_ENV"
  fi
}
trap cleanup EXIT
# An interruption still runs cleanup, once: a stop signal sent again (one ^C arrives twice under the stand-in) is ignored.
trap 'trap "" INT TERM HUP; exit 130' INT TERM HUP

# abort_run <reason>: a run that cannot reach its window stops what it started, puts the session back and says why.
abort_run() {
  note "$1"
  record "ABORTED=$1"
  cleanup
  trap - EXIT
  summarize "$OUT" || true
  echo "OUT=$OUT"
  exit 1
}

record "CASE=$CASE"
record "APP=$APP"
before_socket="$(stat -f %m "$STATE_DIR/last-socket-path" 2>/dev/null || echo 0)"
if [[ "$CASE" == "hidden" ]]; then
  env -i HOME="$HOME_DIR" USER="${USER:-$(id -un)}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    open "${ENGINE_ENV[@]}" -g -j "$APP" --args --hidden || abort_run "open could not launch $APP"
else
  env -i HOME="$HOME_DIR" USER="${USER:-$(id -un)}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    open "${ENGINE_ENV[@]}" -g "$APP" || abort_run "open could not launch $APP"
fi
LAUNCHED_AT="$(date +%s)"
# shellcheck disable=SC2329 # called through wait_for
has_engine() { [[ -n "$(engine_pid)" ]]; }
wait_for 30 has_engine || abort_run "no engine process within 30 s"
ENGINE_PID="$(engine_pid)"
# shellcheck disable=SC2329 # called through wait_for
socket_newer() { [[ "$(stat -f %m "$STATE_DIR/last-socket-path" 2>/dev/null || echo 0)" -ge "$before_socket" ]] && pong; }
wait_for 60 socket_newer || abort_run "the engine never answered ping"
record "ENGINE_PID=$ENGINE_PID"
record "LAUNCHED_AT=$(date -u -r "$LAUNCHED_AT" +%FT%TZ)"

claude_session_of() {
  tl rpc surface.resume.get "{\"workspace_id\":\"$1\"}" 2>/dev/null | python3 -I -c '
import json, sys
b = (json.load(sys.stdin) or {}).get("resume_binding") or {}
print(b.get("checkpoint_id") or "" if b.get("kind") == "claude" else "")' 2>/dev/null || true
}
workspace_in() { # <dir>: prints the id of a new background workspace whose terminal starts in <dir>
  tl rpc workspace.create "{\"working_directory\":\"$1\",\"focus\":false}" | python3 -I -c '
import json, sys
v = json.load(sys.stdin)
print(v.get("workspace_id") or v.get("id") or (v.get("workspace") or {}).get("id") or "")'
}
trust_folder() { # Claude asks once per new folder; its default answer is "No, exit"
  local _
  sleep 1
  tl send-key --workspace "$1" down >/dev/null || return 1
  for _ in $(seq 1 20); do
    if tl read-screen --workspace "$1" 2>/dev/null | grep -qE '❯ *Yes, I trust this folder'; then
      tl send-key --workspace "$1" enter >/dev/null; return 0
    fi
    sleep 0.25
  done
  return 1
}
bound() { [[ -n "$(claude_session_of "$1")" ]]; }
if [[ "$CASE" == "agents" ]]; then
  for i in $(seq 1 "$AGENTS"); do
    dir="$WORK/agents/agent-$i"; mkdir -p "$dir"
    ws="$(workspace_in "$dir" || true)"
    [[ -n "$ws" ]] || abort_run "agent $i: no workspace created"
    sleep 2   # the shell prints its prompt before reading input
    tl send --workspace "$ws" "claude --model haiku 'Reply with the single word ok.'\\n" >/dev/null \
      || abort_run "agent $i: the claude command was not sent"
    for _ in $(seq 1 120); do
      screen="$(tl read-screen --workspace "$ws" 2>/dev/null || true)"
      if grep -q "Yes, I trust this folder" <<<"$screen"; then
        trust_folder "$ws" || abort_run "agent $i: trust question unanswered"
      fi
      bound "$ws" && break
      sleep 0.5
    done
    bound "$ws" || abort_run "agent $i: no Claude session bound within 60 s"
    note "agent $i: Claude session $(claude_session_of "$ws") in $dir"
  done
  sleep 10   # the last answers end
  while read -r pid; do STARTED_AGENT_PIDS+=("$pid"); done < <(agents_in "$WORK/agents")
  record "AGENT_PROCESSES=${#STARTED_AGENT_PIDS[@]}"
fi

# Start-up calm: at least CALM_MIN_S after the launch, then one 15 s window under CALM_PCT.
CALM=no
while (( $(date +%s) - LAUNCHED_AT < CALM_MAX_S )); do
  if (( $(date +%s) - LAUNCHED_AT >= CALM_MIN_S )); then
    pct="$( { python3 -I "$PROBE_DIR/idle-rusage.py" measure "$ENGINE_PID" "$APP" 15 "$OUT/calm.json" --step 15 || true; } \
      | sed -n 's/^ENGINE_CPU_PCT=//p')"
    note "start-up: ${pct:-?} % of a core over 15 s"
    if [[ -n "$pct" ]] && python3 -I -c 'import sys; sys.exit(0 if float(sys.argv[1]) < float(sys.argv[2]) else 1)' "$pct" "$CALM_PCT"; then
      CALM=yes; break
    fi
  else
    sleep 5
  fi
  engine_alive || abort_run "the engine ended during the start-up"
done
record "CALM=$CALM"
record "CALM_S=$(( $(date +%s) - LAUNCHED_AT ))"

record "MAC_PROCESSES=$(ps -A -o pid= | wc -l | tr -d ' ')"
locked=no
if screen_locked; then locked=yes; fi
note "measuring ${MEASURE_S} s"
python3 -I "$PROBE_DIR/idle-rusage.py" measure "$ENGINE_PID" "$APP" "$MEASURE_S" "$OUT/readings.json" --step 10 >/dev/null || true
[[ -s "$OUT/readings.json" ]] || abort_run "the measurement wrote no readings"
if screen_locked; then locked=yes; fi
if [[ "$CASE" == "hidden" ]]; then locked="no"; fi   # no window to hide
record "SCREEN_LOCKED=$locked"
record "USER_IDLE_S=$(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print int($NF/1000000000); exit}')"
if engine_alive; then record "ENGINE_GONE=no"; else record "ENGINE_GONE=yes"; fi
record "MEASURED_UNTIL=$(date -u +%FT%TZ)"
if engine_alive; then
  /usr/bin/sample "$ENGINE_PID" "$SAMPLE_S" 1 -mayDie -file "$OUT/sample.txt" >/dev/null 2>&1 || note "sample failed"
fi

cleanup
trap - EXIT
rc=0
summarize "$OUT" || rc=$?
echo "OUT=$OUT"
exit "$rc"
