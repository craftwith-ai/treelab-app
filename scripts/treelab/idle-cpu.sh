#!/usr/bin/env bash
# Measures a built Treelab engine at rest against the CPU budget (lane repos-processeur: <= 2 % of one core, Alex's
# choice of 2026-12-01), and names what it spends that CPU on.
#
# Usage: scripts/treelab/idle-cpu.sh --case empty|agents|hidden [--app path/to/Treelab.app] [--seconds N]
#                                    [--sample-seconds N] [--agents N] [--out DIR]
#        scripts/treelab/idle-cpu.sh --summarize DIR
#   --case          empty   the ordinary launch: a window, one terminal, no agent;
#                   agents  the ordinary launch, then N terminals (--agents, default 5), each with a Claude session
#                           that answered one short prompt (model haiku) and waits at its prompt;
#                   hidden  launched as the private app does (open -g -j … --hidden): no window, no Dock icon.
#   --app           default build/treelab/Treelab.app; must be sh.treelab.app with its bundled CLI.
#   --seconds       measurement window, default 300, after the start-up calm (see below).
#   --sample-seconds  length of the `sample` run that follows the window (default 60; 0 skips it).
#   --out           folder for the evidence (default: a new folder under $TMPDIR).
#   --summarize     prints the summary of an earlier run's folder again, launches nothing.
#   --agents-in DIR prints the pids of the Claude processes working in DIR (how a run finds the sessions it started),
#                   launches nothing.
#
# Steps: refuses (rc 2, nothing launched, nothing moved) the user's cmux, another app, a Treelab without its CLI, a
# Treelab already running, a locked screen for a case with a window, and a session backup left by an interrupted run.
# Then it moves the engine's saved session aside (session-sh.treelab.app* in Application Support/sh.treelab.app and
# Application Support/cmux) so the engine starts fresh, launches it in a scrubbed environment (the socket's automation
# mode set for this process only), sets the case up, waits at least 120 s and then for a 15 s window under 70 % of a
# core (the start-up; at most 600 s), measures --seconds with probe/idle-rusage.py, samples the main process with
# /usr/bin/sample, stops the engine (rpc engine.stop, else SIGTERM to its checked pid), ends the Claude sessions it
# started, and puts the saved session back exactly (sha256 before = after, SESSION_RESTORED=yes).
#
# Prints KEY=value: CASE, APP, ENGINE_PID, MAC_PROCESSES, SCREEN_LOCKED, USER_IDLE_S, CALM_S, then idle-rusage's
# summary (ENGINE_CPU_PCT: the engine and its helpers, without the programs run in its terminals; TREE_CPU_PCT; …),
# sample-causes' summary (CAUSE_*), BUDGET_PCT, SESSION_RESTORED and RESULT:
#   within   ENGINE_CPU_PCT <= BUDGET_PCT                                  -> rc 0
#   over     ENGINE_CPU_PCT >  BUDGET_PCT                                  -> rc 1
#   invalid  screen locked, no calm, the engine gone during the window, or the session not restored -> rc 1
# rc 2: refusal or bad usage.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PROBE_DIR="$ROOT/scripts/treelab/probe"
APP="$ROOT/build/treelab/Treelab.app"
BUNDLE_ID="sh.treelab.app"
BUDGET_PCT=2
CASE="" MEASURE_S=300 SAMPLE_S=60 AGENTS=5 OUT="" SUMMARIZE="" AGENTS_IN=""
CALM_MIN_S=120 CALM_MAX_S=600 CALM_PCT=70
HOME_DIR="$(perl -e 'print((getpwuid($<))[7])')"
STATE_DIR="$HOME_DIR/.local/state/treelab"
SUPPORT="$HOME_DIR/Library/Application Support"
SESSION_DIRS=("$SUPPORT/sh.treelab.app" "$SUPPORT/cmux")
WORK="${IDLE_CPU_WORK:-${TMPDIR:-/tmp}/treelab-idle-cpu}"   # IDLE_CPU_WORK: the offline tests only
ENGINE_ENV=(--env CMUX_SOCKET_MODE=automation)

refuse() { echo "REFUSED: $*" >&2; exit 2; }
note() { echo "idle-cpu: $*" >&2; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --case) CASE="${2:?--case needs a value}"; shift 2 ;;
    --app) APP="${2:?--app needs a value}"; shift 2 ;;
    --seconds) MEASURE_S="${2:?--seconds needs a value}"; shift 2 ;;
    --sample-seconds) SAMPLE_S="${2:?--sample-seconds needs a value}"; shift 2 ;;
    --agents) AGENTS="${2:?--agents needs a value}"; shift 2 ;;
    --out) OUT="${2:?--out needs a value}"; shift 2 ;;
    --summarize) SUMMARIZE="${2:?--summarize needs a folder}"; shift 2 ;;
    --agents-in) AGENTS_IN="${2:?--agents-in needs a folder}"; shift 2 ;;
    -h|--help) sed -n '2,35p' "$0"; exit 0 ;;
    *) echo "error: unknown argument $1" >&2; exit 2 ;;
  esac
done

# summarize <dir>: the summary and the verdict from the files a run left in <dir>; rc 0 within, 1 over or invalid.
summarize() {
  local dir="$1" engine result="within" reason=""
  [[ -f "$dir/run.env" && -f "$dir/readings.json" ]] || { echo "error: $dir holds no run (run.env, readings.json)" >&2; return 2; }
  cat "$dir/run.env"
  python3 -I "$PROBE_DIR/idle-rusage.py" summarize "$dir/readings.json" | tee "$dir/rusage.txt"
  [[ -f "$dir/sample.txt" ]] && python3 -I "$PROBE_DIR/sample-causes.py" "$dir/sample.txt" "$dir/causes-detail.tsv"
  echo "BUDGET_PCT=$BUDGET_PCT"
  engine="$(sed -n 's/^ENGINE_CPU_PCT=//p' "$dir/rusage.txt")"
  grep -qx 'SCREEN_LOCKED=yes' "$dir/run.env" && reason="screen locked"
  grep -qx 'CALM=no' "$dir/run.env" && reason="${reason:+$reason, }no start-up calm"
  grep -qx 'ENGINE_GONE=yes' "$dir/run.env" && reason="${reason:+$reason, }engine gone during the window"
  grep -qx 'SESSION_RESTORED=no' "$dir/run.env" && reason="${reason:+$reason, }session not restored"
  [[ -n "$engine" ]] || reason="${reason:+$reason, }no reading"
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

if [[ -n "$AGENTS_IN" ]]; then
  agents_in "$AGENTS_IN"
  exit 0
fi

if [[ -n "$SUMMARIZE" ]]; then
  rc=0; summarize "$SUMMARIZE" || rc=$?
  exit "$rc"
fi

# --- Guards: nothing is launched or moved before they all pass --------------------------------------------------
case "$CASE" in empty|agents|hidden) ;; "") refuse "name a case: --case empty|agents|hidden" ;; *) refuse "unknown case '$CASE'" ;; esac
for n in "$MEASURE_S" "$SAMPLE_S" "$AGENTS"; do [[ "$n" =~ ^[0-9]+$ ]] || refuse "'$n' is not a whole number"; done
((MEASURE_S >= 20)) || refuse "--seconds must be at least 20"
[[ -d "$APP" ]] || refuse "no app at $APP"
APP="$(cd "$APP" && pwd -P)"
id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null || true)"
[[ "$id" == com.cmuxterm.app* ]] && refuse "$APP is the user's cmux ($id): idle-cpu never launches it"
[[ "$id" == "$BUNDLE_ID" ]] || refuse "$APP is '${id:-no bundle id}', not $BUNDLE_ID"
CLI="$APP/Contents/Resources/bin/cmux"
[[ -x "$CLI" ]] || refuse "no bundled CLI at $CLI"

BACKUP="$WORK/session-backup"
[[ ! -e "$BACKUP" ]] || refuse "a session backup from an interrupted run remains in $BACKUP: put it back first"

# Every running process whose app bundle is sh.treelab.app, as "pid path".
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
running="$(treelab_running)"
[[ -z "$running" ]] || refuse "a Treelab ($BUNDLE_ID) already runs: $(tr "\n" " " <<<"$running")- quit it first"

screen_locked() {
  [[ "$(ioreg -n Root -d1 -a | plutil -extract IOConsoleUsers.0.CGSSessionScreenIsLocked raw -o - - 2>/dev/null)" == "true" ]]
}
if [[ "$CASE" != "hidden" ]] && screen_locked; then refuse "the screen is locked: a case with a window needs it unlocked"; fi


# --- Run ---------------------------------------------------------------------------------------------------------
OUT="${OUT:-$(mktemp -d "${TMPDIR:-/tmp}/treelab-idle-cpu-$CASE.XXXXXX")}"
mkdir -p "$OUT" "$WORK"
RUN_ENV="$OUT/run.env"
: >"$RUN_ENV"
record() { echo "$1" | tee -a "$RUN_ENV" >&2; }

session_files() { local d; for d in "${SESSION_DIRS[@]}"; do find "$d" -maxdepth 1 -name "session-$BUNDLE_ID*" 2>/dev/null; done | sort; }
session_sums() { session_files | while read -r f; do [[ -d "$f" ]] && find "$f" -type f -exec shasum -a 256 {} + || shasum -a 256 "$f"; done | sort; }

ENGINE_PID=""
STARTED_AGENT_PIDS=()
RESTORED=""
mkdir -p "$BACKUP"
session_sums >"$OUT/session-before.sha"
for d in "${SESSION_DIRS[@]}"; do
  mkdir -p "$BACKUP/$(basename "$d")"
  find "$d" -maxdepth 1 -name "session-$BUNDLE_ID*" -exec mv {} "$BACKUP/$(basename "$d")/" \; 2>/dev/null || true
done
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
engine_pid() { treelab_running | awk -v app="$APP/Contents/MacOS/" 'index($2, app) == 1 {print $1; exit}'; }
engine_alive() { [[ -n "$ENGINE_PID" ]] && kill -0 "$ENGINE_PID" 2>/dev/null && [[ "$(engine_pid)" == "$ENGINE_PID" ]]; }
pong() { [[ "$(tl ping 2>/dev/null)" == *PONG* ]]; }

stop_engine() {
  engine_alive || return 0
  tl rpc engine.stop >/dev/null 2>&1 || true
  if ! wait_for 15 engine_gone; then
    engine_alive && kill -TERM "$ENGINE_PID" 2>/dev/null || true
    wait_for 15 engine_gone || note "engine $ENGINE_PID still runs after SIGTERM"
  fi
}
engine_gone() { ! engine_alive; }

restore_session() {
  local d
  for d in "${SESSION_DIRS[@]}"; do
    find "$d" -maxdepth 1 -name "session-$BUNDLE_ID*" -exec rm -rf {} + 2>/dev/null || true
    [[ -d "$BACKUP/$(basename "$d")" ]] && find "$BACKUP/$(basename "$d")" -mindepth 1 -maxdepth 1 -exec mv {} "$d/" \;
  done
  session_sums >"$OUT/session-after.sha"
  if cmp -s "$OUT/session-before.sha" "$OUT/session-after.sha"; then
    rm -rf "$BACKUP"; RESTORED=yes
  else
    RESTORED=no; note "session not restored: compare $OUT/session-before.sha and session-after.sha; backup kept in $BACKUP"
  fi
}

end_agents() {
  local pid name
  for pid in "${STARTED_AGENT_PIDS[@]+"${STARTED_AGENT_PIDS[@]}"}"; do
    name="$(ps -o comm= -p "$pid" 2>/dev/null || true)"
    [[ "$name" == *claude* || "$name" == *node* ]] && kill -TERM "$pid" 2>/dev/null || true
  done
}

cleanup() { # stops what this run started and puts the saved session back, once
  stop_engine || true
  end_agents || true
  if [[ -z "$RESTORED" ]]; then
    restore_session || RESTORED=no
    echo "SESSION_RESTORED=$RESTORED" >>"$RUN_ENV"
  fi
}
trap cleanup EXIT

before_socket="$(stat -f %m "$STATE_DIR/last-socket-path" 2>/dev/null || echo 0)"
if [[ "$CASE" == "hidden" ]]; then
  env -i HOME="$HOME_DIR" USER="${USER:-$(id -un)}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    open "${ENGINE_ENV[@]}" -g -j "$APP" --args --hidden
else
  env -i HOME="$HOME_DIR" USER="${USER:-$(id -un)}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    open "${ENGINE_ENV[@]}" -g "$APP"
fi
LAUNCHED_AT="$(date +%s)"
has_engine() { [[ -n "$(engine_pid)" ]]; }
wait_for 30 has_engine || { note "no engine process within 30 s"; exit 1; }
ENGINE_PID="$(engine_pid)"
socket_newer() { [[ "$(stat -f %m "$STATE_DIR/last-socket-path" 2>/dev/null || echo 0)" -ge "$before_socket" ]] && pong; }
wait_for 60 socket_newer || { note "the engine never answered ping"; exit 1; }
record "CASE=$CASE"
record "APP=$APP"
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
    ws="$(workspace_in "$dir")"
    [[ -n "$ws" ]] || { note "agent $i: no workspace created"; exit 1; }
    sleep 2   # the shell prints its prompt before reading input
    tl send --workspace "$ws" "claude --model haiku 'Reply with the single word ok.'\\n" >/dev/null
    for _ in $(seq 1 120); do
      screen="$(tl read-screen --workspace "$ws" 2>/dev/null || true)"
      if grep -q "Yes, I trust this folder" <<<"$screen"; then trust_folder "$ws" || { note "agent $i: trust question unanswered"; exit 1; }; fi
      bound "$ws" && break
      sleep 0.5
    done
    bound "$ws" || { note "agent $i: no Claude session bound within 60 s"; exit 1; }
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
    pct="$(python3 -I "$PROBE_DIR/idle-rusage.py" measure "$ENGINE_PID" "$APP" 15 "$OUT/calm.json" --step 15 | sed -n 's/^ENGINE_CPU_PCT=//p')"
    note "start-up: ${pct:-?} % of a core over 15 s"
    if [[ -n "$pct" ]] && python3 -I -c 'import sys; sys.exit(0 if float(sys.argv[1]) < float(sys.argv[2]) else 1)' "$pct" "$CALM_PCT"; then
      CALM=yes; break
    fi
  else
    sleep 5
  fi
  engine_alive || break
done
record "CALM=$CALM"
record "CALM_S=$(( $(date +%s) - LAUNCHED_AT ))"

record "MAC_PROCESSES=$(ps -A -o pid= | wc -l | tr -d ' ')"
locked=no; screen_locked && locked=yes
note "measuring ${MEASURE_S} s"
python3 -I "$PROBE_DIR/idle-rusage.py" measure "$ENGINE_PID" "$APP" "$MEASURE_S" "$OUT/readings.json" --step 10 >/dev/null
screen_locked && locked=yes
[[ "$CASE" == "hidden" ]] && locked="no"   # no window to hide
record "SCREEN_LOCKED=$locked"
record "USER_IDLE_S=$(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print int($NF/1000000000); exit}')"
engine_alive && record "ENGINE_GONE=no" || record "ENGINE_GONE=yes"
record "MEASURED_UNTIL=$(date -u +%FT%TZ)"
if ((SAMPLE_S > 0)) && engine_alive; then
  /usr/bin/sample "$ENGINE_PID" "$SAMPLE_S" 1 -mayDie -file "$OUT/sample.txt" >/dev/null 2>&1 || note "sample failed"
fi

trap - EXIT
cleanup
rc=0
summarize "$OUT" || rc=$?
echo "OUT=$OUT"
exit "$rc"
