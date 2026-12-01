#!/usr/bin/env bash
# Tests scripts/treelab/app-access-check.sh without an engine: bad usage exits 2; a missing app, an app that is not
# sh.treelab.app, and a last-socket-path naming the user's cmux socket each exit 1 with a refusal before the bundled
# CLI ever runs. Then the stand-in app's probe (probe/launcher-app.swift), built for real: it exits with its child's
# code (127 when the program cannot start, 128+n when the child dies of signal n, 2 without arguments) and is the
# parent of the program it runs, as the private app is the parent of the CLI.
# The home folder is a throwaway one, given through a fake perl (the script reads the home from perl's getpwuid), and
# the app is a throwaway sh.treelab.app bundle whose CLI only records its calls: no real socket is touched.
# Usage: scripts/treelab/test-app-access-check.sh   (exit 0 = all pass)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${APP_ACCESS_CHECK_SCRIPT:-$HERE/app-access-check.sh}" # override: red check
PROBE_SRC="$HERE/probe/launcher-app.swift"
# Physical path: the fake engine's command line must read as the bench's normalized --app path (no `//`, no symlink).
WORK="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/treelab-app-access-check-test.XXXXXX")" && pwd -P)"
trap 'rm -rf "$WORK"' EXIT

failures=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

# A throwaway home whose Treelab state names the user's cmux socket.
mkdir -p "$WORK/home/.local/state/treelab" "$WORK/bin"
echo "$WORK/home/.local/state/cmux/cmux.sock" >"$WORK/home/.local/state/treelab/last-socket-path"
printf '#!/bin/sh\nprintf %%s "%s"\n' "$WORK/home" >"$WORK/bin/perl"
chmod +x "$WORK/bin/perl"

fake_app() { # <path> <bundle id>: a bundle whose CLI records every call
  mkdir -p "$1/Contents/Resources/bin"
  cat >"$1/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>$2</string></dict></plist>
PLIST
  printf '#!/bin/sh\necho "socket=[$CMUX_SOCKET_PATH] args=$*" >>"%s"\n' "$WORK/cli-calls" >"$1/Contents/Resources/bin/cmux"
  chmod +x "$1/Contents/Resources/bin/cmux"
}
fake_app "$WORK/Treelab.app" sh.treelab.app
fake_app "$WORK/Other.app" com.cmuxterm.app

run() { # <expected rc> <expected message, regex or empty> <label> <arguments...>
  local expected="$1" message="$2" label="$3" rc=0; shift 3
  PATH="$WORK/bin:$PATH" bash "$SCRIPT" "$@" >"$WORK/out" 2>&1 || rc=$?
  if [[ "$rc" == "$expected" ]]; then pass "$label: rc $rc"; else fail "$label: rc $rc, expected $expected ($(head -2 "$WORK/out"))"; fi
  if [[ -n "$message" ]]; then
    if grep -qE "$message" "$WORK/out"; then pass "$label: says '$message'"; else fail "$label: no '$message' ($(head -2 "$WORK/out"))"; fi
  fi
}

run 2 "name a phase" "no phase" --app "$WORK/Treelab.app"
run 2 "unknown argument" "unknown phase" --app "$WORK/Treelab.app" ping
run 1 "no app at" "missing app" --app "$WORK/Missing.app" check
run 1 "refusing: .* not sh\\.treelab\\.app" "another app id" --app "$WORK/Other.app" stop
for phase in start check stop red; do
  run 1 "refusing: .*cmux socket" "cmux socket, $phase" --app "$WORK/Treelab.app" "$phase"
done
if [[ ! -e "$WORK/cli-calls" ]]; then
  pass "the bundled CLI never ran"
else
  fail "the bundled CLI ran despite a refusal: $(head -1 "$WORK/cli-calls")"
fi

# Aim: check and stop talk only to the engine the start phase launched. A throwaway home whose socket is Treelab's,
# a fake engine process run from the app (a copy of sleep), a fake presence probe and a CLI that answers engine.status.
mkdir -p "$WORK/home2/.local/state/treelab" "$WORK/bin2" "$WORK/tmp/treelab-app-access-check"
echo "$WORK/home2/.local/state/treelab/treelab.sock" >"$WORK/home2/.local/state/treelab/last-socket-path"
printf '#!/bin/sh\nprintf %%s "%s"\n' "$WORK/home2" >"$WORK/bin2/perl"
chmod +x "$WORK/bin2/perl"
ENGINE_APP="$WORK/Engine.app"
fake_app "$ENGINE_APP" sh.treelab.app
cat >"$ENGINE_APP/Contents/Resources/bin/cmux" <<CLI
#!/bin/sh
echo "args=\$*" >>"$WORK/engine-calls"
case "\$*" in
  "rpc engine.status") printf '{"pid": %s}\n' "\$(cat "$WORK/status-pid")" ;;
  "rpc engine.stop") echo '{"stopping": true}' ;;
esac
CLI
# sleep under the engine's name (a copied system binary would be killed by macOS): ps shows the engine's command line.
bash -c 'exec -a "$0" /bin/sleep 600' "$ENGINE_APP/Contents/MacOS/Treelab" &
ENGINE_PID=$!
trap 'kill "$ENGINE_PID" 2>/dev/null || true; rm -rf "$WORK"' EXIT
cat >"$WORK/presence" <<PRESENCE
#!/bin/sh
if grep -q "engine.stop" "$WORK/engine-calls" 2>/dev/null; then echo running=0; else cat "$WORK/presence-lines"; fi
PRESENCE
chmod +x "$WORK/presence"
line() { echo "pid=$1 policy=accessory hidden=0 active=0 windows=0 statusitems=0"; }

aim() { # <presence pids> <recorded pid> <engine.status pid> <expected rc> <message> <label> <phase>
  local pid
  : >"$WORK/presence-lines"
  for pid in $1; do line "$pid" >>"$WORK/presence-lines"; done
  echo "$2" >"$WORK/tmp/treelab-app-access-check/pid"
  echo "$3" >"$WORK/status-pid"
  rm -f "$WORK/engine-calls"
  local expected="$4" message="$5" label="$6" rc=0
  PATH="$WORK/bin2:$PATH" TMPDIR="$WORK/tmp" APP_ACCESS_CHECK_PRESENCE="$WORK/presence" \
    bash "$SCRIPT" --app "$ENGINE_APP" "$7" >"$WORK/out" 2>&1 || rc=$?
  if [[ "$rc" == "$expected" ]]; then pass "$label: rc $rc"; else fail "$label: rc $rc, expected $expected ($(tail -2 "$WORK/out"))"; fi
  if grep -qE "$message" "$WORK/out"; then pass "$label: says '$message'"; else fail "$label: no '$message' ($(tail -2 "$WORK/out"))"; fi
}
no_stop_sent() { # <label>
  if grep -q "engine.stop" "$WORK/engine-calls" 2>/dev/null; then fail "$1: engine.stop was sent"; else pass "$1: no engine.stop sent"; fi
}

aim "$ENGINE_PID 99999" "$ENGINE_PID" "$ENGINE_PID" 1 "refusing: the running engine is not the one" "two engines, stop" stop
no_stop_sent "two engines, stop"
aim "$ENGINE_PID 99999" "$ENGINE_PID" "$ENGINE_PID" 1 "refusing: the running engine is not the one" "two engines, check" check
[[ ! -e "$WORK/engine-calls" ]] && pass "two engines, check: the CLI never ran" || fail "two engines, check: the CLI ran"
aim "$ENGINE_PID" 12345 "$ENGINE_PID" 1 "refusing: the running engine is not the one" "not the recorded pid, stop" stop
no_stop_sent "not the recorded pid, stop"
aim "$ENGINE_PID" "$ENGINE_PID" 777 1 "leads to engine pid '777'" "socket leads to another engine, stop" stop
no_stop_sent "socket leads to another engine, stop"
aim "$ENGINE_PID" "$ENGINE_PID" "$ENGINE_PID" 0 "PASS: stop" "the bench's own engine, stop" stop
grep -q "engine.stop" "$WORK/engine-calls" 2>/dev/null && pass "the bench's own engine: engine.stop sent" \
  || fail "the bench's own engine: engine.stop not sent"

# The stand-in app's probe, built for real.
PROBE="$WORK/launcher-app"
if ! env -i HOME="$HOME" PATH="/usr/bin:/bin" xcrun swiftc -O "$PROBE_SRC" -o "$PROBE" >"$WORK/build" 2>&1; then
  fail "the probe does not build: $(head -3 "$WORK/build")"
else
  probe_rc() { local rc=0; "$PROBE" "$@" >/dev/null 2>&1 || rc=$?; echo "$rc"; }
  [[ "$(probe_rc /usr/bin/true)" == "0" ]] && pass "probe: child rc 0 -> 0" || fail "probe: child rc 0 not passed on"
  [[ "$(probe_rc sh -c 'exit 7')" == "7" ]] && pass "probe: child rc 7 -> 7 (PATH lookup)" || fail "probe: child rc 7 not passed on"
  [[ "$(probe_rc /no/such/program)" == "127" ]] && pass "probe: unknown program -> 127" || fail "probe: unknown program not 127"
  [[ "$(probe_rc /bin/sh -c 'kill -TERM $$')" == "143" ]] && pass "probe: child killed by SIGTERM -> 143" \
    || fail "probe: signal not reported as 128+n"
  [[ "$(probe_rc)" == "2" ]] && pass "probe: no argument -> 2" || fail "probe: no argument not 2"
  [[ "$(echo hello | "$PROBE" /bin/cat)" == "hello" ]] && pass "probe: child shares stdin and stdout" \
    || fail "probe: stdin/stdout not shared"
  "$PROBE" /bin/sh -c 'echo $PPID' >"$WORK/ppid" &
  probe_pid=$!
  wait "$probe_pid"
  [[ "$(cat "$WORK/ppid")" == "$probe_pid" ]] && pass "probe: the program's parent is the probe" \
    || fail "probe: the program's parent is $(cat "$WORK/ppid"), not the probe $probe_pid"
fi

if ((failures > 0)); then echo "FAILED: $failures" >&2; exit 1; fi
echo "PASS: app-access-check guards and stand-in probe"
