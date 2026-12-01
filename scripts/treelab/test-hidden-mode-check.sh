#!/usr/bin/env bash
# Tests scripts/treelab/hidden-mode-check.sh's guards, offline:
# - socket guard: when Treelab's last-socket-path names a cmux socket (the user's cmux), a phase that talks to the
#   engine (always, crash, agent) stops with rc 1 and a "refusing" message, and the bundled CLI is never run (an empty
#   CMUX_SOCKET_PATH would send it to its default socket);
# - kill guard (crash, agent): the pid the engine's status gives is killed only when it is the running sh.treelab.app
#   of the app aimed at; here it is a throwaway `sleep`, which must survive.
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
cat >"$APP/Contents/Resources/bin/cmux" <<CLI
#!/bin/sh
echo "socket=[\$CMUX_SOCKET_PATH] args=\$*" >>"$WORK/cli-calls"
case "\$*" in
  ping) echo PONG ;;
  "rpc engine.status") printf '{"contract":1,"dock_icon":false,"mode":"hidden","pid":%s,"terminal_shown":false}\n' "\$(cat "$WORK/status-pid")" ;;
esac
CLI
chmod +x "$APP/Contents/Resources/bin/cmux"

run_phase() { # <phase> -> rc in $rc, output in $WORK/out
  rc=0
  PATH="$WORK/bin:$PATH" bash "$SCRIPT" --app "$APP" "$1" >"$WORK/out" 2>&1 || rc=$?
}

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

if ((failures > 0)); then echo "FAILED: $failures" >&2; exit 1; fi
echo "PASS: hidden-mode-check socket and kill guards, session gate"
