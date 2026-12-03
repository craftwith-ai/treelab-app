#!/usr/bin/env bash
# Tests scripts/treelab/hidden-mode-check.sh's guards, offline:
# - socket guard: when Treelab's last-socket-path names a cmux socket (the user's cmux), a phase that talks to the
#   engine (always, crash, agent) stops with rc 1 and a "refusing" message, and the bundled CLI is never run (an empty
#   CMUX_SOCKET_PATH would send it to its default socket);
# - bundle guard (crash, agent): an app that is not sh.treelab.app (here one named com.cmuxterm.app) is refused before
#   anything runs;
# - kill guard (crash, agent): the pid the engine's status gives is killed only when it is the running sh.treelab.app
#   of the app aimed at; here it is a throwaway `sleep`, which must survive. With a stand-in presence probe
#   (HIDDEN_MODE_CHECK_PROBE) and a stand-in engine process inside the app: a running pid outside the app is refused,
#   an app given through a symbolic link is accepted, and the kill checks the pid again (the engine changed meanwhile);
#   the crash phase reads the session where Treelab saves it (Application Support/sh.treelab.app);
# - agent: a workspace already open in the agent folder (Claude resumed by an earlier run) is closed before a new one
#   is made, so a second run never types into the resumed Claude;
# - stand-in: every phase drives the engine as the private app does, under the team's stand-in (probe/team-standin.sh
#   --under): without the team's identity a phase is refused (rc 2) before anything runs (a script without the stand-in
#   stops later, never at `open`); the only socket mode the engine is launched with is cmuxOnly;
# - all: close-window gives the front back between open and always.
# The other checks run as if under the stand-in already (TEAM_STANDIN_UNDER=1): they test what follows it.
# The home folder is a throwaway one, given through a fake perl (the script reads the home from perl's getpwuid),
# and the app is a throwaway sh.treelab.app bundle whose CLI only records its calls: no real socket is touched.
# Usage: scripts/treelab/test-hidden-mode-check.sh   (exit 0 = all pass)
set -euo pipefail

SCRIPT="${HIDDEN_MODE_CHECK_SCRIPT:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/hidden-mode-check.sh}" # override: red check
WORK="$(mktemp -d "${TMPDIR:-/tmp}/treelab-hidden-mode-check-test.XXXXXX")"
VICTIM=""
cleanup() { [[ -n "$VICTIM" ]] && kill "$VICTIM" 2>/dev/null; rm -rf "$WORK"; }
trap cleanup EXIT

failures=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

mkdir -p "$WORK/home/.local/state/treelab" "$WORK/bin"
printf '#!/bin/sh\nprintf %%s "%s"\n' "$WORK/home" >"$WORK/bin/perl"
chmod +x "$WORK/bin/perl"

# A throwaway Treelab whose CLI records every call; it answers ping and engine.status (pid from $WORK/status-pid).
APP="$WORK/Treelab.app"
mkdir -p "$APP/Contents/Resources/bin"
cat >"$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>sh.treelab.app</string></dict></plist>
PLIST
# Workspaces live in $WORK/workspaces.json; a create also swaps in $WORK/presence-after-create when it exists (the
# engine changed between the phase's first check and its kill); `send` fails, which ends the agent phase there.
cat >"$APP/Contents/Resources/bin/cmux" <<CLI
#!/usr/bin/python3
import json, os, sys
W = "$WORK"
args = sys.argv[1:]
with open(W + "/cli-calls", "a") as f:
    f.write("socket=[%s] args=%s\\n" % (os.environ.get("CMUX_SOCKET_PATH", ""), " ".join(args)))
def load():
    try:
        return json.load(open(W + "/workspaces.json"))
    except FileNotFoundError:
        return {"workspaces": []}
def save(state):
    json.dump(state, open(W + "/workspaces.json", "w"))
if args == ["ping"]:
    print("PONG")
elif args[:2] == ["rpc", "engine.status"]:
    pid = int(open(W + "/status-pid").read())
    print(json.dumps({"contract": 1, "dock_icon": False, "mode": "hidden", "pid": pid, "terminal_shown": False}))
elif args[:2] == ["rpc", "workspace.list"]:
    print(json.dumps(load()))
elif args[:2] == ["rpc", "workspace.create"]:
    state = load()
    state["workspaces"].append({"id": "W%d" % (len(state["workspaces"]) + 2), "directory": json.loads(args[2])["working_directory"]})
    save(state)
    if os.path.exists(W + "/presence-after-create"):
        os.replace(W + "/presence-after-create", W + "/presence")
    print("OK")
elif args[:2] == ["rpc", "workspace.close"]:
    gone = json.loads(args[2])["workspace_id"]
    state = load()
    state["workspaces"] = [w for w in state["workspaces"] if w["id"] != gone]
    save(state)
    print("OK")
else:
    sys.exit(1)
CLI
chmod +x "$APP/Contents/Resources/bin/cmux"

run_phase() { # <phase> [app] -> rc in $rc, output in $WORK/out
  rc=0
  PATH="$WORK/bin:$PATH" TEAM_STANDIN_UNDER=1 bash "$SCRIPT" --app "${2:-$APP}" "$1" >"$WORK/out" 2>&1 || rc=$?
}

# Bundle guard: an app that is not sh.treelab.app (the user's cmux id here) is refused before its CLI runs.
OTHER="$WORK/Other.app"
mkdir -p "$OTHER/Contents/Resources/bin"
sed 's/sh.treelab.app/com.cmuxterm.app/' "$APP/Contents/Info.plist" >"$OTHER/Contents/Info.plist"
cp "$APP/Contents/Resources/bin/cmux" "$OTHER/Contents/Resources/bin/cmux"
for phase in crash agent; do
  rm -f "$WORK/cli-calls"
  run_phase "$phase" "$OTHER"
  if [[ "$rc" == "1" ]]; then pass "$phase: another app id stops with rc 1"; else fail "$phase: another app id exited $rc, expected 1"; fi
  if grep -q "refusing: .*'com.cmuxterm.app', not sh.treelab.app" "$WORK/out"; then
    pass "$phase: the refusal names the other app id"
  else
    fail "$phase: no bundle refusal ($(tail -1 "$WORK/out"))"
  fi
  if [[ ! -e "$WORK/cli-calls" ]]; then pass "$phase: the other app's CLI never ran"; else fail "$phase: the other app's CLI ran"; fi
done

# Socket guard: Treelab's state names the user's cmux socket.
echo "$WORK/home/.local/state/cmux/cmux.sock" >"$WORK/home/.local/state/treelab/last-socket-path"
for phase in always crash agent; do
  rm -f "$WORK/cli-calls"
  run_phase "$phase"
  if [[ "$rc" == "1" ]]; then pass "$phase: stops with rc 1"; else fail "$phase: exited $rc, expected 1 ($(tail -1 "$WORK/out"))"; fi
  if grep -q "refusing: .*cmux socket" "$WORK/out"; then pass "$phase: the refusal names the cmux socket"; else fail "$phase: no refusal message"; fi
  if [[ ! -e "$WORK/cli-calls" ]]; then
    pass "$phase: the bundled CLI never ran"
  else
    fail "$phase: the bundled CLI ran despite the refusal: $(head -1 "$WORK/cli-calls")"
  fi
done

# Kill guard: a Treelab socket, an engine status naming a pid that is not the running engine of this app.
echo "$WORK/home/.local/state/treelab/treelab.sock" >"$WORK/home/.local/state/treelab/last-socket-path"
for phase in crash agent; do
  sleep 300 &
  VICTIM=$!
  echo "$VICTIM" >"$WORK/status-pid"
  run_phase "$phase"
  if [[ "$rc" == "1" ]]; then pass "$phase: stops with rc 1"; else fail "$phase: exited $rc, expected 1 ($(tail -1 "$WORK/out"))"; fi
  if grep -q "refusing to kill pid $VICTIM" "$WORK/out"; then pass "$phase: the refusal names the pid"; else fail "$phase: no kill refusal ($(tail -1 "$WORK/out"))"; fi
  if kill -0 "$VICTIM" 2>/dev/null; then pass "$phase: the foreign process survived"; else fail "$phase: the foreign process $VICTIM was killed"; fi
  kill "$VICTIM" 2>/dev/null || true
  VICTIM=""
done

# Session gate (agent): the engine saves its session every 8 s, so a kill -9 before the save that records Claude leaves
# nothing to resume. The phase kills only once session-agent-running.py finds the session recorded as running.
GATE="$(dirname "$SCRIPT")/session-agent-running.py"
SID="0c8a52f4-1d2e-4b7a-9f00-5a1e2b3c4d5e"
session_with() { # <terminal JSON> -> a session file shaped like the engine's, with one workspace holding that terminal
  printf '{"version":1,"windows":[{"tabManager":{"workspaces":[{"panels":[{"id":"P","terminal":%s}]}]}}]}\n' "$1" \
    >"$WORK/session.json"
}
gate_case() { # <name> <expected rc> [args...]
  local name="$1" want="$2" got=0
  shift 2
  python3 "$GATE" "$@" >/dev/null 2>&1 || got=$?
  if [[ "$got" == "$want" ]]; then pass "session gate: $name -> rc $want"; else fail "session gate: $name -> rc $got, expected $want"; fi
}
session_with "{\"workingDirectory\":\"/w\",\"agent\":{\"kind\":\"claude\",\"sessionId\":\"$SID\"},\"resumeBinding\":{\"kind\":\"claude\",\"checkpointId\":\"$SID\"},\"wasAgentRunning\":true}"
gate_case "agent recorded as running" 0 "$WORK/session.json" "$SID"
gate_case "another session id" 1 "$WORK/session.json" "ffffffff-0000-0000-0000-000000000000"
session_with "{\"workingDirectory\":\"/w\",\"resumeBinding\":{\"kind\":\"claude\",\"checkpointId\":\"$SID\"},\"wasAgentRunning\":true}"
gate_case "binding only, recorded as running" 0 "$WORK/session.json" "$SID"
session_with "{\"workingDirectory\":\"/w\",\"agent\":{\"kind\":\"claude\",\"sessionId\":\"$SID\"},\"resumeBinding\":{\"kind\":\"claude\",\"checkpointId\":\"$SID\"},\"wasAgentRunning\":false}"
gate_case "agent recorded as stopped" 1 "$WORK/session.json" "$SID"
session_with '{"workingDirectory":"/w"}'
gate_case "terminal saved before the agent started" 1 "$WORK/session.json" "$SID"
gate_case "no session file" 1 "$WORK/missing.json" "$SID"
gate_case "no session id" 2 "$WORK/session.json"
if grep -q 'wait_for [0-9]* session_records_running "$sid"' "$SCRIPT" \
  && [[ "$(grep -n 'session_records_running "$sid"\|kill_engine "$pid"' "$SCRIPT" | sed -n '/session_records_running/{n;p;q;}')" == *kill_engine* ]]; then
  pass "agent: the phase waits for the recorded session before its kill"
else
  fail "agent: the phase does not wait for session_records_running before kill_engine"
fi

if awk '/wait_for [0-9]+ session_records_running "\$sid" \\$/ { getline; ok = ($0 ~ /^ *\|\| fail /) } END { exit !ok }' "$SCRIPT"; then
  pass "agent: a session never recorded as running fails the phase (|| fail on the wait)"
else
  fail "agent: the wait for session_records_running is not followed by || fail"
fi

# With a stand-in presence probe and a stand-in engine: a compiled sleeper inside the app, so `ps` names a path in it.
cat >"$WORK/bin/presence" <<PROBE
#!/bin/sh
cat "$WORK/presence" 2>/dev/null || echo running=0
PROBE
chmod +x "$WORK/bin/presence"
mkdir -p "$APP/Contents/MacOS" "$WORK/tmp"
printf '#include <unistd.h>\nint main(void) { sleep(300); return 0; }\n' >"$WORK/engine.c"
env -i HOME="$HOME" PATH="/usr/bin:/bin" xcrun clang -o "$APP/Contents/MacOS/Treelab" "$WORK/engine.c" \
  || { echo "FAIL: cannot build the stand-in engine" >&2; exit 1; }
ln -s "$APP" "$WORK/Linked.app"
BENCH_WORK="$WORK/tmp/treelab-hidden-mode-check" # the script's own folder under TMPDIR
# Treelab saves its session in its brand's folder (SessionSnapshotFileLocation with AppBranding: Application
# Support/sh.treelab.app), never in upstream's Application Support/cmux, which this home also holds, empty.
SESSION_DIR="$WORK/home/Library/Application Support/sh.treelab.app"
mkdir -p "$SESSION_DIR" "$WORK/home/Library/Application Support/cmux"
run_staged() { # <phase> [app] -> like run_phase, with the stand-in probe and a throwaway TMPDIR
  rc=0
  PATH="$WORK/bin:$PATH" TMPDIR="$WORK/tmp" HIDDEN_MODE_CHECK_PROBE="$WORK/bin/presence" TEAM_STANDIN_UNDER=1 \
    bash "$SCRIPT" --app "${2:-$APP}" "$1" >"$WORK/out" 2>&1 || rc=$?
}
start_engine() { "$APP/Contents/MacOS/Treelab" & ENGINE=$!; VICTIM="$ENGINE"; echo "$ENGINE" >"$WORK/status-pid"; }
stop_engine() { kill "$ENGINE" 2>/dev/null || true; VICTIM=""; }
presence_line() { # <pid> <policy> <windows>
  echo "pid=$1 policy=$2 hidden=0 active=0 windows=$3 statusitems=0"
}

# A running pid outside the app: refused, left alone.
for phase in crash agent; do
  sleep 300 &
  VICTIM=$!
  echo "$VICTIM" >"$WORK/status-pid"
  presence_line "$VICTIM" accessory 0 >"$WORK/presence"
  run_staged "$phase"
  if [[ "$rc" == "1" ]] && grep -q "refusing to kill pid $VICTIM: .* is not inside" "$WORK/out"; then
    pass "$phase: a running pid outside the app is refused"
  else
    fail "$phase: no refusal of a pid outside the app (rc $rc, $(tail -1 "$WORK/out"))"
  fi
  if kill -0 "$VICTIM" 2>/dev/null; then pass "$phase: the process outside the app survived"; else fail "$phase: $VICTIM was killed"; fi
  kill "$VICTIM" 2>/dev/null || true
  VICTIM=""
done

# An app named through a symbolic link: its running engine is the app's (shown here, so the phase stops right after).
for phase in crash agent; do
  start_engine
  presence_line "$ENGINE" regular 1 >"$WORK/presence"
  run_staged "$phase" "$WORK/Linked.app"
  if [[ "$rc" == "1" ]] && grep -q "$phase: the engine is not hidden" "$WORK/out" && ! grep -q "refusing" "$WORK/out"; then
    pass "$phase: an app given through a link passes the kill guard"
  else
    fail "$phase: an app given through a link is refused (rc $rc, $(tail -1 "$WORK/out"))"
  fi
  stop_engine
done

# The kill checks the pid again: the engine changed while the workspaces were made.
start_engine
rm -f "$WORK/workspaces.json"
presence_line "$ENGINE" accessory 0 >"$WORK/presence"
presence_line 999999 accessory 0 >"$WORK/presence-after-create"
printf '{"windows":[{"dirs":["%s","%s"]}]}\n' "$BENCH_WORK/crash-a" "$BENCH_WORK/crash-b" >"$SESSION_DIR/session-sh.treelab.app.json"
run_staged crash
if [[ "$rc" == "1" ]] && grep -q "ok: crash: two workspaces in their folders" "$WORK/out" \
  && grep -q "refusing to kill pid $ENGINE: not the running" "$WORK/out"; then
  pass "crash: the session saved in Application Support/sh.treelab.app is read; the kill checks the pid again"
else
  fail "crash: the kill did not check the pid again (rc $rc, $(tail -1 "$WORK/out"))"
fi
if kill -0 "$ENGINE" 2>/dev/null; then pass "crash: the old pid survived"; else fail "crash: the old pid $ENGINE was killed"; fi
stop_engine
rm -f "$WORK/presence-after-create" "$SESSION_DIR/session-sh.treelab.app.json"

# agent: a workspace already in the agent folder is closed (forced) before the new one is made.
start_engine
presence_line "$ENGINE" accessory 0 >"$WORK/presence"
printf '{"workspaces":[{"id":"W1","directory":"%s"}]}\n' "$BENCH_WORK/agent" >"$WORK/workspaces.json"
rm -f "$WORK/cli-calls"
run_staged agent
calls="$(grep -nE 'workspace\.(close|create)' "$WORK/cli-calls" 2>/dev/null || true)"
if [[ "$(sed -n 1p <<<"$calls")" == *'workspace.close {"workspace_id":"W1","force":true}'* \
  && "$(sed -n 2p <<<"$calls")" == *"workspace.create"* ]]; then
  pass "agent: the workspace left in the agent folder is closed before a new one is made"
else
  fail "agent: no forced close of the earlier agent workspace before the create (${calls:-no call})"
fi
if grep -q "agent: cannot type into the agent workspace" "$WORK/out"; then
  pass "agent: the phase goes on in the new workspace"
else
  fail "agent: the phase stopped elsewhere ($(tail -1 "$WORK/out"))"
fi
stop_engine

# Stand-in: no team identity (an empty keychain listing), not yet under the stand-in. A Treelab is said running.
printf '     0 valid identities found\n' >"$WORK/no-identities"
sleep 300 &
VICTIM=$!
presence_line "$VICTIM" accessory 0 >"$WORK/presence"
echo "$VICTIM" >"$WORK/status-pid"
# hidden stops at "already runs", stop at a CLI that refuses engine.stop: neither reaches `open` without the stand-in.
for phase in hidden stop; do
  rm -f "$WORK/cli-calls"
  rc=0
  PATH="$WORK/bin:$PATH" TMPDIR="$WORK/tmp" HIDDEN_MODE_CHECK_PROBE="$WORK/bin/presence" \
    TEAM_STANDIN_TEST_IDENTITIES="$WORK/no-identities" bash "$SCRIPT" --app "$APP" "$phase" >"$WORK/out" 2>&1 || rc=$?
  if [[ "$rc" == "2" ]] && grep -q "no Apple Development identity of team G7Z5T23RVC" "$WORK/out"; then
    pass "$phase: without the team's identity, refused (rc 2) before anything runs"
  else
    fail "$phase: not refused for the missing team identity (rc $rc, $(tail -1 "$WORK/out"))"
  fi
  if [[ ! -e "$WORK/cli-calls" ]]; then pass "$phase: no identity, the CLI never ran"; else fail "$phase: no identity, the CLI ran"; fi
done
# The same phase under a stand-in signed ad hoc (TEAM_STANDIN_TEST_ADHOC=1: the engine would refuse it): the bench runs
# again under it with its arguments and the presence probe, so it reaches its "already runs" refusal.
rc=0
PATH="$WORK/bin:$PATH" TMPDIR="$WORK/tmp" HIDDEN_MODE_CHECK_PROBE="$WORK/bin/presence" TEAM_STANDIN_TEST_ADHOC=1 \
  bash "$SCRIPT" --app "$APP" hidden >"$WORK/out" 2>&1 || rc=$?
if [[ "$rc" == "1" ]] && grep -q "already runs" "$WORK/out"; then
  pass "hidden under the stand-in, with its arguments: stops at a Treelab already running"
else
  fail "hidden under the stand-in: did not reach the running-engine refusal (rc $rc, $(tail -1 "$WORK/out"))"
fi
if kill -0 "$VICTIM" 2>/dev/null; then pass "stand-in: the running process was left alone"; else fail "stand-in: $VICTIM was killed"; fi
kill "$VICTIM" 2>/dev/null || true
VICTIM=""
modes="$(grep -oE 'CMUX_SOCKET_MODE=[A-Za-z]*' "$SCRIPT" | sort -u | tr '\n' ' ')"
if [[ "$modes" == "CMUX_SOCKET_MODE=cmuxOnly " ]]; then
  pass "the engine is launched in cmuxOnly only"
else
  fail "the engine is launched with socket modes other than cmuxOnly: ${modes:-none}"
fi

# all: open leaves the engine in front (the contract asks it), and always measures a focus theft only with the engine
# not in front: stop then hidden (the private app's own relaunch) come between the two. Never close-window there: it
# closes the session's terminals, and the stop after always would save a session without them. Text-level check: the
# behaviour is proven live (C2), an offline all would need a real open.
all_line="$(sed -nE 's/^ *all\) *(.*)/\1/p' "$SCRIPT")"
if [[ "$all_line" == *"phase_open; phase_stop; phase_hidden; phase_always;"* ]]; then
  pass "all: calls stop then hidden between open and always"
else
  fail "all: does not call stop then hidden between open and always (${all_line:-no all line})"
fi
if [[ "$all_line" == *phase_close_window* ]]; then
  fail "all: calls close-window, which closes the saved session's terminals"
else
  pass "all: never calls close-window"
fi

if ((failures > 0)); then echo "FAILED: $failures" >&2; exit 1; fi
echo "PASS: hidden-mode-check bundle, socket and kill guards, session gate, agent workspace reset, team stand-in"
