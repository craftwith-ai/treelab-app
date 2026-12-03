#!/usr/bin/env bash
# Tests scripts/treelab/app-access-check.sh without an engine: bad usage exits 2 (--widen only with start or all; the
# help says what it asks); a missing app, an app that is not sh.treelab.app, and a last-socket-path naming the user's
# cmux socket each exit 1 with a refusal before the bundled CLI ever runs. Then the stand-in app's probe
# (probe/launcher-app.swift), built for real: it exits with its child's code (127 when the program cannot start, 128+n
# when the child dies of signal n, 2 without arguments), is the parent of the program it runs, as the private app is the
# parent of the CLI, and passes a stop signal on to it. Then the team stand-in helper (probe/team-standin.sh): bad usage
# and a keychain without the team's identity exit 2 before anything runs; through its ad hoc test seam (no team identity
# needed), the command gets a stand-in signed with the app's identifier in a private folder, its exit code is passed on
# and the folder is gone afterwards; with --under the command runs as the stand-in's child (TEAM_STANDIN_UNDER=1), as
# lab runs under the private app, and a stop signal sent to the helper reaches it through the stand-in; with
# --yield-open it also gets a yield-open bundle (probe/yield-open.swift) signed the same way in the same folder, gone
# afterwards too. The home folder is a throwaway one, given through a fake perl (the script reads the home from perl's
# getpwuid), and the app is a throwaway sh.treelab.app bundle whose CLI only records its calls: no real socket is
# touched.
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
run 2 "error: --widen goes with start or all only" "--widen with check" --app "$WORK/Treelab.app" --widen check
run 2 "error: --widen goes with start or all only" "--widen with red" --app "$WORK/Treelab.app" red --widen
run 0 "With --widen, the launch asks for full open access" "help says what --widen asks" --help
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
  PATH="$WORK/bin2:$PATH" TMPDIR="$WORK/tmp" APP_ACCESS_CHECK_PRESENCE="$WORK/presence" TEAM_STANDIN_TEST_ADHOC=1 \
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
  # A stop signal sent to the probe goes on to its child, whose own cleanup runs while the probe waits for it; the probe
  # then exits with the child's code. Started in the background here, the probe inherits an ignored SIGINT: its child
  # still gets the default handling, so it can catch the signal.
  for signal in TERM INT; do
    rm -f "$WORK/stopped" "$WORK/stop-ready"
    # shellcheck disable=SC2016 # expanded by the child
    "$PROBE" /bin/bash -c 'trap "echo stopped >\"$1\"; exit 9" '"$signal"'; : >"$2"; for _ in $(seq 1 100); do sleep 0.1; done' \
      _ "$WORK/stopped" "$WORK/stop-ready" &
    probe_pid=$!
    for _ in $(seq 1 100); do [[ -e "$WORK/stop-ready" ]] && break; sleep 0.1; done
    kill "-$signal" "$probe_pid" 2>/dev/null || true
    rc=0; wait "$probe_pid" || rc=$?
    [[ "$rc" == 9 && "$(cat "$WORK/stopped" 2>/dev/null)" == stopped ]] \
      && pass "probe: SIG$signal goes on to the child, its rc 9 passed on" \
      || fail "probe: SIG$signal not passed on to the child (rc $rc, $(cat "$WORK/stopped" 2>/dev/null || echo 'child not stopped'))"
  done
  # A caller that ignores SIGHUP or SIGTERM (nohup, a closed terminal's job) keeps them ignored for the probe and its
  # child: the signal sent to both, as a closed terminal sends it to the whole job, stops neither.
  for signal in HUP TERM; do
    rm -f "$WORK/kept" "$WORK/keep-ready"
    # shellcheck disable=SC2016 # expanded by the child
    ( trap '' "$signal"; exec "$PROBE" /bin/bash -c ': >"$2"; sleep 1; echo finished >"$1"' _ "$WORK/kept" "$WORK/keep-ready" ) &
    probe_pid=$!
    for _ in $(seq 1 100); do [[ -e "$WORK/keep-ready" ]] && break; sleep 0.1; done
    kill "-$signal" "$probe_pid" $(pgrep -P "$probe_pid") 2>/dev/null || true
    rc=0; wait "$probe_pid" || rc=$?
    [[ "$rc" == 0 && "$(cat "$WORK/kept" 2>/dev/null)" == finished ]] \
      && pass "probe: SIG$signal ignored by the caller stays ignored for the probe and its child (rc 0, finished)" \
      || fail "probe: SIG$signal ignored by the caller stopped the run (rc $rc, $(cat "$WORK/kept" 2>/dev/null || echo 'not finished'))"
  done
fi

# The team stand-in helper. Its stand-in is signed ad hoc here (TEAM_STANDIN_TEST_ADHOC=1): the engine refuses it.
HELPER="$HERE/probe/team-standin.sh"
helper() { # <expected rc> <expected message, regex or empty> <label> <arguments...>: output in $WORK/helper-out
  local expected="$1" message="$2" label="$3" rc=0; shift 3
  TMPDIR="$WORK/tmp" bash "$HELPER" "$@" >"$WORK/helper-out" 2>&1 || rc=$?
  if [[ "$rc" == "$expected" ]]; then pass "$label: rc $rc"; else fail "$label: rc $rc, expected $expected ($(head -2 "$WORK/helper-out"))"; fi
  if [[ -n "$message" ]]; then
    if grep -qE "$message" "$WORK/helper-out"; then pass "$label: says '$message'"; else fail "$label: no '$message' ($(head -2 "$WORK/helper-out"))"; fi
  fi
}
helper 2 "name the command" "helper without a command"
helper 2 "outside \\[A-Za-z0-9.-\\]" "helper, identifier that could add a clause" --identifier 'dev.treelab.app" or anchor apple' -- /usr/bin/true
helper 2 "unknown argument" "helper, unknown argument" --team X -- /usr/bin/true
# No team identity: an empty keychain, then one whose only Apple Development identity is not the team's certificate.
printf '     0 valid identities found\n' >"$WORK/no-identities"
printf '  1) %s "Apple Development: Nobody (AAAAAAAAAA)"\n     1 valid identities found\n' \
  "$(printf '0%.0s' {1..40})" >"$WORK/other-identity"
for listing in no-identities other-identity; do
  rm -f "$WORK/helper-ran"
  TEAM_STANDIN_TEST_IDENTITIES="$WORK/$listing" helper 2 "no Apple Development identity of team G7Z5T23RVC" \
    "helper, keychain with $listing" -- /usr/bin/touch "$WORK/helper-ran"
  [[ ! -e "$WORK/helper-ran" ]] && pass "helper, keychain with $listing: the command never ran" \
    || fail "helper, keychain with $listing: the command ran"
done
cat >"$WORK/standin-probe" <<'PROBE'
#!/bin/bash
folder="$(dirname "$TEAM_STANDIN_APP")"
echo "$folder" >"$1/standin-folder"
stat -f %Lp "$folder" >"$1/standin-mode"
/usr/bin/codesign -dv "$TEAM_STANDIN_APP" 2>&1 | grep '^Identifier=' >"$1/standin-identifier"
"$TEAM_STANDIN" /bin/sh -c 'exit 7'
PROBE
chmod +x "$WORK/standin-probe"
TEAM_STANDIN_TEST_ADHOC=1 helper 7 "" "helper (ad hoc seam): the command's rc 7 passed on" -- "$WORK/standin-probe" "$WORK"
[[ "$(cat "$WORK/standin-mode" 2>/dev/null)" == "700" ]] && pass "helper: the stand-in's folder is 0700" \
  || fail "helper: the stand-in's folder is $(cat "$WORK/standin-mode" 2>/dev/null || echo missing), not 0700"
[[ "$(cat "$WORK/standin-identifier" 2>/dev/null)" == "Identifier=dev.treelab.app" ]] \
  && pass "helper: the stand-in is signed dev.treelab.app" \
  || fail "helper: the stand-in is $(cat "$WORK/standin-identifier" 2>/dev/null || echo unsigned)"
folder="$(cat "$WORK/standin-folder" 2>/dev/null || true)"
[[ -n "$folder" && ! -e "$folder" ]] && pass "helper: the stand-in's folder is erased at exit" \
  || fail "helper: the stand-in's folder '$folder' is still there"

# --under: the command is the stand-in's child, told so by TEAM_STANDIN_UNDER; without it, it is not.
cat >"$WORK/under-probe" <<'PROBE'
#!/bin/bash
echo "parent=$(ps -o comm= -p "$PPID") standin=$TEAM_STANDIN under=${TEAM_STANDIN_UNDER:-} yield=${TEAM_STANDIN_YIELD_APP:-}" >"$1"
exit 5
PROBE
chmod +x "$WORK/under-probe"
TEAM_STANDIN_TEST_ADHOC=1 helper 5 "" "helper --under: the command's rc 5 passed on" --under -- "$WORK/under-probe" "$WORK/under"
under="$(cat "$WORK/under" 2>/dev/null || true)"
standin="$(sed -nE 's/.* standin=([^ ]+) .*/\1/p' <<<"$under")"
[[ -n "$standin" && "$under" == "parent=$standin "* && "$standin" == */Contents/MacOS/launcher-app ]] \
  && pass "helper --under: the command's parent is the stand-in" || fail "helper --under: not the stand-in's child ($under)"
[[ "$under" == *" under=1 "* ]] && pass "helper --under: TEAM_STANDIN_UNDER=1" || fail "helper --under: no TEAM_STANDIN_UNDER ($under)"
[[ "$under" == *" yield=" ]] && pass "helper --under: no yield-open bundle unless asked" \
  || fail "helper --under: a yield-open bundle without --yield-open ($under)"
TEAM_STANDIN_TEST_ADHOC=1 helper 5 "" "helper without --under" -- "$WORK/under-probe" "$WORK/not-under"
[[ "$(cat "$WORK/not-under" 2>/dev/null)" == *" under= "* ]] && pass "helper without --under: TEAM_STANDIN_UNDER unset" \
  || fail "helper without --under: $(cat "$WORK/not-under" 2>/dev/null || echo 'no output')"

# --under, stopped: SIGTERM sent to the helper (a caller's timeout) reaches the command through the stand-in, whose
# own cleanup runs still under it; the helper exits with the command's code and erases the folder only afterwards.
cat >"$WORK/stop-probe" <<'PROBE'
#!/bin/bash
trap 'echo "stopped parent=$(ps -o comm= -p "$PPID") folder=$([[ -d "$TEAM_STANDIN_APP" ]] && echo there)" >"$1"; exit 9' TERM
echo "$TEAM_STANDIN_APP" >"$1.ready"
for _ in $(seq 1 600); do sleep 0.1; done
PROBE
chmod +x "$WORK/stop-probe"
TEAM_STANDIN_TEST_ADHOC=1 TMPDIR="$WORK/tmp" bash "$HELPER" --under -- "$WORK/stop-probe" "$WORK/stopped" \
  >"$WORK/helper-out" 2>&1 &
helper_pid=$!
while kill -0 "$helper_pid" 2>/dev/null && [[ ! -s "$WORK/stopped.ready" ]]; do sleep 0.1; done
kill -TERM "$helper_pid" 2>/dev/null || true
rc=0; wait "$helper_pid" || rc=$?
stopped="$(cat "$WORK/stopped" 2>/dev/null || true)"
[[ "$rc" == 9 && "$stopped" == "stopped parent="*"/Contents/MacOS/launcher-app folder=there" ]] \
  && pass "helper --under: SIGTERM to the helper reaches the command under the stand-in, rc 9 passed on" \
  || fail "helper --under: SIGTERM not passed on (rc $rc, ${stopped:-command not stopped}, $(head -2 "$WORK/helper-out"))"
stop_app="$(cat "$WORK/stopped.ready" 2>/dev/null || true)"
[[ -n "$stop_app" && ! -e "$(dirname "$stop_app")" ]] && pass "helper --under, stopped: the folder is erased at exit" \
  || fail "helper --under, stopped: the folder of '$stop_app' is still there"
# --under, interrupted: SIGINT sent to the helper goes on as SIGTERM, which the stand-in cannot ignore at any instant
# (started in the background, it ignores SIGINT until its own handler is set, and a SIGINT sent meanwhile is lost); a
# caller that ignores SIGTERM keeps it ignored down to the command, and SIGINT then goes on as such. The helper is
# started with SIGINT handled by default, as from a terminal (a background job of this script would ignore it).
cat >"$WORK/int-probe" <<'PROBE'
#!/bin/bash
trap 'echo TERM >"$1"; exit 9' TERM
trap 'echo INT >"$1"; exit 9' INT
echo ready >"$1.ready"
for _ in $(seq 1 600); do sleep 0.1; done
PROBE
chmod +x "$WORK/int-probe"
for caller in handles-term ignores-term; do
  term=DEFAULT expected=TERM
  [[ "$caller" == ignores-term ]] && term=IGNORE expected=INT
  TEAM_STANDIN_TEST_ADHOC=1 TMPDIR="$WORK/tmp" perl -e "\$SIG{INT}='DEFAULT'; \$SIG{TERM}='$term'; exec @ARGV" \
    bash "$HELPER" --under -- "$WORK/int-probe" "$WORK/int-$caller" >"$WORK/helper-out" 2>&1 &
  helper_pid=$!
  while kill -0 "$helper_pid" 2>/dev/null && [[ ! -s "$WORK/int-$caller.ready" ]]; do sleep 0.1; done
  kill -INT "$helper_pid" 2>/dev/null || true
  rc=0; wait "$helper_pid" || rc=$?
  got="$(cat "$WORK/int-$caller" 2>/dev/null || true)"
  [[ "$rc" == 9 && "$got" == "$expected" ]] \
    && pass "helper --under: SIGINT to the helper reaches the command as SIG$expected (caller $caller), rc 9 passed on" \
    || fail "helper --under: SIGINT, caller $caller: the command got '${got:-nothing}', expected $expected (rc $rc)"
done
# The helper's help says what the command gets for each stop signal.
if bash "$HELPER" --help | grep -q "INT goes on as TERM"; then
  pass "helper --help: INT goes on as TERM"
else
  fail "helper --help: does not say that INT goes on as TERM"
fi
# The command's own code is passed on after a stop even when it is 127 (bash 4+ answers 127 to a second wait on a code
# already read: the helper tells the two apart).
cat >"$WORK/exit127-probe" <<'PROBE'
#!/bin/bash
trap 'exit 127' TERM
echo ready >"$1.ready"
for _ in $(seq 1 600); do sleep 0.1; done
PROBE
chmod +x "$WORK/exit127-probe"
TEAM_STANDIN_TEST_ADHOC=1 TMPDIR="$WORK/tmp" bash "$HELPER" --under -- "$WORK/exit127-probe" "$WORK/e127" \
  >"$WORK/helper-out" 2>&1 &
helper_pid=$!
while kill -0 "$helper_pid" 2>/dev/null && [[ ! -s "$WORK/e127.ready" ]]; do sleep 0.1; done
kill -TERM "$helper_pid" 2>/dev/null || true
rc=0; wait "$helper_pid" || rc=$?
[[ "$rc" == 127 ]] && pass "helper --under: after SIGTERM, the command's own rc 127 is passed on" \
  || fail "helper --under: the command's rc 127 after SIGTERM became rc $rc"

# SIGQUIT (^\) stops like SIGTERM, through the command's cleanup, and never leaves the team-signed stand-in behind:
# under the stand-in it reaches the command as SIGTERM; a command run directly ends first, then the helper exits 131.
# A background job of this script starts with SIGQUIT ignored, which bash can then not trap: the helper is started with
# it handled by default, as a terminal's foreground job is (perl execs it with $SIG{QUIT} = "DEFAULT").
# exec: the background job's pid stays the helper's (a function would run it in a subshell of another pid).
with_quit() { exec /usr/bin/perl -e '$SIG{QUIT} = "DEFAULT"; exec @ARGV or die "exec: $!"' "$@"; }
rm -f "$WORK/stopped" "$WORK/stopped.ready"
TEAM_STANDIN_TEST_ADHOC=1 TMPDIR="$WORK/tmp" with_quit bash "$HELPER" --under -- "$WORK/stop-probe" "$WORK/stopped" \
  >"$WORK/helper-out" 2>&1 &
helper_pid=$!
while kill -0 "$helper_pid" 2>/dev/null && [[ ! -s "$WORK/stopped.ready" ]]; do sleep 0.1; done
kill -QUIT "$helper_pid" 2>/dev/null || true
rc=0; wait "$helper_pid" || rc=$?
stopped="$(cat "$WORK/stopped" 2>/dev/null || true)"
[[ "$rc" == 9 && "$stopped" == "stopped parent="*"/Contents/MacOS/launcher-app folder=there" ]] \
  && pass "helper --under: SIGQUIT to the helper reaches the command as SIGTERM, rc 9 passed on" \
  || fail "helper --under: SIGQUIT not passed on (rc $rc, ${stopped:-command not stopped}, $(head -2 "$WORK/helper-out"))"
stop_app="$(cat "$WORK/stopped.ready" 2>/dev/null || true)"
[[ -n "$stop_app" && ! -e "$(dirname "$stop_app")" ]] && pass "helper --under, SIGQUIT: the folder is erased at exit" \
  || fail "helper --under, SIGQUIT: the folder of '$stop_app' is still there"
cat >"$WORK/quit-probe" <<'PROBE'
#!/bin/bash
echo "$TEAM_STANDIN_APP" >"$1.ready"
sleep 1
echo finished >"$1"
PROBE
chmod +x "$WORK/quit-probe"
rm -f "$WORK/quit" "$WORK/quit.ready"
TEAM_STANDIN_TEST_ADHOC=1 TMPDIR="$WORK/tmp" with_quit bash "$HELPER" -- "$WORK/quit-probe" "$WORK/quit" >"$WORK/helper-out" 2>&1 &
helper_pid=$!
while kill -0 "$helper_pid" 2>/dev/null && [[ ! -s "$WORK/quit.ready" ]]; do sleep 0.1; done
kill -QUIT "$helper_pid" 2>/dev/null || true
rc=0; wait "$helper_pid" || rc=$?
quit_app="$(cat "$WORK/quit.ready" 2>/dev/null || true)"
[[ "$rc" == 131 && "$(cat "$WORK/quit" 2>/dev/null)" == finished && -n "$quit_app" && ! -e "$(dirname "$quit_app")" ]] \
  && pass "helper: SIGQUIT lets the command end, then the helper exits 131 and erases the folder" \
  || fail "helper: SIGQUIT (rc $rc, $(cat "$WORK/quit" 2>/dev/null || echo 'command cut'), folder of '${quit_app:-?}')"

# A stand-in whose helper was killed outright (SIGKILL: no trap runs) is swept by the next helper: a private folder of
# this user whose recorded owner process is gone. The owner is its pid and start time: a pid reused by another process
# is not the owner. A folder whose owner still runs, one that names none, or one whose stand-in still runs (its helper
# was killed, not the stand-in) is left alone.
for name in gone reused alive unnamed running; do
  mkdir -p "$WORK/tmp/team-standin.$name/launcher-dev.treelab.app.app/Contents/MacOS"
  chmod 700 "$WORK/tmp/team-standin.$name"
done
echo 999999 >"$WORK/tmp/team-standin.gone/owner"   # above macOS's highest pid (99999): never a running process
echo "$$ Thu Jan  1 00:00:00 1970" >"$WORK/tmp/team-standin.reused/owner"
echo "$$ $(LC_ALL=C ps -o lstart= -p $$ | sed 's/^ *//; s/ *$//')" >"$WORK/tmp/team-standin.alive/owner"
echo 999999 >"$WORK/tmp/team-standin.running/owner"
# A copy of a system binary loses its platform trust and is killed at launch: signed ad hoc again, it runs.
cp /bin/sleep "$WORK/tmp/team-standin.running/launcher-dev.treelab.app.app/Contents/MacOS/launcher-app"
codesign -f -s - "$WORK/tmp/team-standin.running/launcher-dev.treelab.app.app/Contents/MacOS/launcher-app" 2>/dev/null
# Started through the path macOS gives it: TMPDIR ends with "/", so the stand-in's path holds "//", which the next
# helper (TMPDIR written without it) does not: the folder is known by its name.
"$WORK/tmp//team-standin.running/launcher-dev.treelab.app.app/Contents/MacOS/launcher-app" 60 &
orphan=$!
for _ in $(seq 1 50); do   # until it runs as the stand-in's executable, not yet as the forking shell
  ps -o comm= -p "$orphan" 2>/dev/null | grep -qF "team-standin.running/" && break
  sleep 0.1
done
TEAM_STANDIN_TEST_ADHOC=1 helper 0 "" "helper next to leftover stand-ins" -- /usr/bin/true
[[ ! -e "$WORK/tmp/team-standin.gone" ]] && pass "helper: a stand-in left by a killed helper is swept" \
  || fail "helper: the stand-in of a gone helper is still there"
[[ ! -e "$WORK/tmp/team-standin.reused" ]] && pass "helper: a stand-in whose owner's pid now names another process is swept" \
  || fail "helper: a stand-in whose owner's pid was reused is still there"
[[ -d "$WORK/tmp/team-standin.alive" && -d "$WORK/tmp/team-standin.unnamed" ]] \
  && pass "helper: a running helper's folder, or one naming no owner, is left alone" \
  || fail "helper: swept a folder whose owner runs or that names none"
[[ -d "$WORK/tmp/team-standin.running" ]] && pass "helper: a stand-in that still runs is left alone, its helper gone" \
  || fail "helper: swept the folder of a stand-in that still runs"
kill "$orphan" 2>/dev/null || true
wait "$orphan" 2>/dev/null || true
rm -rf "$WORK/tmp/team-standin.alive" "$WORK/tmp/team-standin.unnamed" "$WORK/tmp/team-standin.running"

# --yield-open: a second bundle, signed with the app's identifier, in the stand-in's private folder, erased with it.
cat >"$WORK/yield-probe" <<'PROBE'
#!/bin/bash
app="$TEAM_STANDIN_YIELD_APP"
{
  echo "app=$app"
  echo "same-folder=$([[ -n "$app" && "$(dirname "$app")" == "$(dirname "$TEAM_STANDIN_APP")" ]] && echo yes || echo no)"
  echo "executable=$([[ -x "$app/Contents/MacOS/yield-open" ]] && echo yes || echo no)"
  /usr/bin/codesign -dv "$app" 2>&1 | grep '^Identifier='
  /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist"
} >"$1"
PROBE
chmod +x "$WORK/yield-probe"
TEAM_STANDIN_TEST_ADHOC=1 helper 0 "" "helper --yield-open" --under --yield-open -- "$WORK/yield-probe" "$WORK/yield"
yield_app="$(sed -n 's/^app=//p' "$WORK/yield" 2>/dev/null || true)"
grep -qx "same-folder=yes" "$WORK/yield" 2>/dev/null && pass "helper --yield-open: the bundle is in the stand-in's folder" \
  || fail "helper --yield-open: bundle '$yield_app' not in the stand-in's folder"
grep -qx "executable=yes" "$WORK/yield" 2>/dev/null && pass "helper --yield-open: the bundle runs yield-open" \
  || fail "helper --yield-open: no yield-open executable in '$yield_app'"
[[ "$(grep -c 'dev.treelab.app' "$WORK/yield" 2>/dev/null)" == "2" ]] \
  && pass "helper --yield-open: signed and named dev.treelab.app" || fail "helper --yield-open: $(tr '\n' ' ' <"$WORK/yield" 2>/dev/null)"
[[ -n "$yield_app" && ! -e "$yield_app" ]] && pass "helper --yield-open: the bundle is erased at exit" \
  || fail "helper --yield-open: '$yield_app' is still there"

if ((failures > 0)); then echo "FAILED: $failures" >&2; exit 1; fi
echo "PASS: app-access-check guards, stand-in probe and team stand-in helper"
