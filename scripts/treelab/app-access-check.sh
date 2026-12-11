#!/usr/bin/env bash
# Checks the engine's access rule for Treelab's private app (access addendum of 2026-12-01, lane acces-app): in
# cmuxOnly mode the engine admits, without a terminal token, the app signed dev.treelab.app by team G7Z5T23RVC and what
# it launches, and refuses any other program. The private app is played by a stand-in (probe/launcher-app.swift) that
# probe/team-standin.sh builds, signs with the team's Apple Development identity and erases when this script exits
# (phases check, stop, red and all run under it); a copy signed ad hoc `--identifier dev.treelab.app` plays a program
# that copies the app's identifier, and one signed ad hoc dev.treelab.other plays an impostor.
#
#   start   launch the engine hidden in cmuxOnly (open -g -j --env CMUX_SOCKET_MODE=cmuxOnly … --hidden), as the
#           private app does (engine contract v1); refuses if a Treelab (sh.treelab.app) already runs. Records its pid.
#           With --widen, the launch asks for full open access instead (CMUX_SOCKET_MODE=allowAll, CMUX_SOCKET_ENABLE=1,
#           -socketControlMode allowAll), which Treelab ignores: check then proves the socket stayed in cmuxOnly.
#   check   against the running engine: the CLI of an ordinary shell is refused (the engine's "Access denied" message,
#           in any of its languages); the stand-in app meets the team's requirement (codesign --verify -R) and
#           gets ping -> PONG and rpc engine.status rc 0; stand-in -> bash (lab's role) -> CLI -> PONG; the ad hoc
#           copy signed dev.treelab.app is refused although it meets a bare identifier requirement; the impostor is
#           refused; prints the median time of an admitted ping, of an impostor's refused ping and of a shell's refused
#           ping (cost).
#   stop    rpc engine.stop sent by the stand-in app: rc 0, the process gone within 10 s.
#   red     against an engine built without the rule (--app of a base build): start, then the stand-in app is
#           refused like an ordinary shell, then the engine this phase started is terminated (nothing admits a stop).
#   all     start, check, stop (--widen applies to its start).
#
# Usage: scripts/treelab/app-access-check.sh [--app path/to/Treelab.app] [--widen] <phase>
# Never aims at the user's cmux (com.cmuxterm.app) nor at another app id: the bundle must be sh.treelab.app.
# Exits 0 when every check of the phase holds, 1 at the first failed check, 2 on bad usage or when the keychain holds
# no Apple Development identity of team G7Z5T23RVC (probe/team-standin.sh says so; nothing is run).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP="$ROOT/build/treelab/Treelab.app"
BUNDLE_ID="sh.treelab.app"
LAUNCHER_ID="dev.treelab.app"
IMPOSTOR_ID="dev.treelab.other"
DURABLE_REQUIREMENT='anchor apple generic and identifier "dev.treelab.app" and certificate leaf[subject.OU] = "G7Z5T23RVC"'
STATE_DIR="$(perl -e 'print((getpwuid($<))[7])')/.local/state/treelab"
WORK="${TMPDIR:-/tmp}/treelab-app-access-check"
PHASE=""
WIDEN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app) APP="${2:?--app needs a value}"; shift 2 ;;
    --widen) WIDEN=1; shift ;;
    -h|--help) sed -n '2,27p' "$0"; exit 0 ;;
    start|check|stop|red|all) PHASE="$1"; shift ;;
    *) echo "error: unknown argument $1" >&2; exit 2 ;;
  esac
done
[[ -n "$PHASE" ]] || { echo "error: name a phase (see --help)" >&2; exit 2; }
[[ "$WIDEN" == 0 || "$PHASE" == start || "$PHASE" == all ]] \
  || { echo "error: --widen goes with start or all only" >&2; exit 2; }

fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }

[[ -d "$APP" ]] || fail "no app at $APP"
APP="$(cd "$APP" && pwd)"
CLI="$APP/Contents/Resources/bin/cmux"
[[ -x "$CLI" ]] || fail "no bundled CLI at $CLI"
id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null || true)"
[[ "$id" == "$BUNDLE_ID" ]] || fail "refusing: $APP is '$id', not $BUNDLE_ID"
mkdir -p "$WORK"

# Returns 1 (never prints a path) for a cmux socket: called inside $(...), where a fail would only end the subshell.
socket_path() {
  local socket
  socket="$(head -1 "$STATE_DIR/last-socket-path" 2>/dev/null || echo "$STATE_DIR/treelab.sock")"
  case "$socket" in
    */.local/state/cmux/*|/tmp/cmux*|/private/tmp/cmux*|*"/Application Support/cmux/"*)
      echo "FAIL: refusing: $socket is a cmux socket path" >&2; return 1 ;;
  esac
  echo "$socket"
}

# Every phase talks to the engine: refuse a cmux socket before building or running anything.
SOCKET="$(socket_path)" || exit 1

# The phases that play the private app run again under probe/team-standin.sh, which signs the stand-in with the team's
# identity, hands it over as TEAM_STANDIN and erases it when this script ends (rc 2 when the identity is missing).
if [[ "$PHASE" != start && -z "${TEAM_STANDIN:-}" ]]; then
  exec "$ROOT/scripts/treelab/probe/team-standin.sh" --identifier "$LAUNCHER_ID" -- \
    /bin/bash "${BASH_SOURCE[0]}" --app "$APP" "$PHASE"
fi

# The engine answers a refused peer in the Mac's language: every translation of its access-denied message, read from
# the engine under test (key socket.client.accessDenied of each Localizable.strings), plus upstream's English text.
DENIED_TEXTS="$WORK/access-denied-texts"
python3 -I - "$APP/Contents/Resources" >"$DENIED_TEXTS" <<'PY' || fail "cannot read the engine's access-denied texts"
import glob, plistlib, sys
texts = {"Access denied - only processes started inside cmux can connect"}
for path in glob.glob(sys.argv[1] + "/*.lproj/Localizable.strings"):
    with open(path, "rb") as strings:
        value = plistlib.load(strings).get("socket.client.accessDenied")
    if value:
        texts.add(value)
print("\n".join(sorted(texts)))
PY

build_tool() { # <source> <output>: compiled once per source version
  [[ -x "$2" ]] && return 0
  env -i HOME="$HOME" PATH="/usr/bin:/bin" xcrun swiftc -O "$1" -o "$2" >/dev/null || fail "cannot build $(basename "$1")"
}

# APP_ACCESS_CHECK_PRESENCE: a stand-in for the presence probe, for scripts/treelab/test-app-access-check.sh only.
if [[ -n "${APP_ACCESS_CHECK_PRESENCE:-}" ]]; then
  PRESENCE="$APP_ACCESS_CHECK_PRESENCE"
else
  PRESENCE_SRC="$ROOT/scripts/treelab/probe/app-presence.swift"
  PRESENCE="$WORK/app-presence-$(shasum -a 256 "$PRESENCE_SRC" | cut -c1-12)"
  build_tool "$PRESENCE_SRC" "$PRESENCE"
fi
presence() { "$PRESENCE" "$BUNDLE_ID"; }

# The ad hoc stand-ins: one bundle per signing identifier, signed ad hoc with that identifier (the team-signed one comes
# from probe/team-standin.sh, never from here).
LAUNCHER_SRC="$ROOT/scripts/treelab/probe/launcher-app.swift"
LAUNCHER_HASH="$(shasum -a 256 "$LAUNCHER_SRC" | cut -c1-12)"
LAUNCHER_BIN="$WORK/launcher-app-$LAUNCHER_HASH"
build_tool "$LAUNCHER_SRC" "$LAUNCHER_BIN"
standin_app() { # <signing identifier>: prints the bundle path
  local app="$WORK/launcher-$LAUNCHER_HASH-$1.app"
  if [[ ! -x "$app/Contents/MacOS/launcher-app" ]]; then
    rm -rf "$app"
    mkdir -p "$app/Contents/MacOS"
    cp "$LAUNCHER_BIN" "$app/Contents/MacOS/launcher-app"
    cat >"$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$1</string>
  <key>CFBundleExecutable</key><string>launcher-app</string>
  <key>CFBundleName</key><string>launcher-app</string>
  <key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
    /usr/bin/codesign --force -s - --identifier "$1" "$app" >/dev/null 2>&1 || fail "cannot sign the stand-in app $1"
  fi
  # Read first: with pipefail, `codesign | grep -q` fails whenever grep's early exit sends codesign a SIGPIPE.
  grep -qx "Identifier=$1" <<<"$(/usr/bin/codesign -dv "$app" 2>&1)" || fail "stand-in app is not signed $1"
  echo "$app"
}
STANDIN="${TEAM_STANDIN:-}"
ADHOC="$(standin_app "$LAUNCHER_ID")/Contents/MacOS/launcher-app"
IMPOSTOR="$(standin_app "$IMPOSTOR_ID")/Contents/MacOS/launcher-app"

# A command line in a scrubbed environment: nothing inherited from the user's cmux, the CLI aimed at Treelab's socket.
scrubbed() {
  env -i HOME="$HOME" USER="${USER:-$(id -un)}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    TMPDIR="${TMPDIR:-/tmp}" LANG="${LANG:-en_US.UTF-8}" CMUX_SOCKET_PATH="$SOCKET" "$@"
}
shell_cli() { scrubbed "$CLI" "$@" 2>&1; }                     # the CLI of an ordinary shell
app_cli() { "$STANDIN" /usr/bin/env -i HOME="$HOME" USER="${USER:-$(id -un)}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
  TMPDIR="${TMPDIR:-/tmp}" LANG="${LANG:-en_US.UTF-8}" CMUX_SOCKET_PATH="$SOCKET" "$CLI" "$@" 2>&1; } # app -> CLI
impostor_cli() { "$IMPOSTOR" /usr/bin/env -i HOME="$HOME" PATH="/usr/bin:/bin" CMUX_SOCKET_PATH="$SOCKET" \
  "$CLI" "$@" 2>&1; }                                            # impostor app -> CLI
adhoc_cli() { "$ADHOC" /usr/bin/env -i HOME="$HOME" PATH="/usr/bin:/bin" CMUX_SOCKET_PATH="$SOCKET" \
  "$CLI" "$@" 2>&1; }                                            # ad hoc copy of the app's identifier -> CLI
# app -> bash (lab's role) -> CLI: the CLI runs as a background job, so bash stays its parent (no exec of the last command).
lab_cli() { "$STANDIN" /usr/bin/env -i HOME="$HOME" PATH="/usr/bin:/bin" CMUX_SOCKET_PATH="$SOCKET" CLI="$CLI" \
  /bin/bash -c '"$CLI" "$@" & wait $!' lab "$@" 2>&1; }

wait_for() { # <seconds> <command...>: retries until the command succeeds
  local seconds="$1" _; shift
  for _ in $(seq 1 $((seconds * 4))); do
    if "$@"; then return 0; fi
    sleep 0.25
  done
  return 1
}

denied() { grep -qF -f "$DENIED_TEXTS" <<<"$1"; }
# The engine answers on its socket: PONG for an admitted peer, "Access denied" for a refused one.
socket_answers() { local answer; answer="$(shell_cli ping || true)"; [[ "$answer" == "PONG" ]] || denied "$answer"; }
socket_path_newer_than() { [[ "$(stat -f %m "$STATE_DIR/last-socket-path" 2>/dev/null || echo 0)" -gt "$1" ]]; }
not_running() { [[ "$(presence)" == "running=0" ]]; }
# Another lane's engine shares the bundle id and the socket: aim only at a single running engine, run from $APP.
only_engine_at_app() { # prints its pid, or returns 1
  local line pid
  line="$(presence)"
  [[ "$line" != "running=0" && "$(wc -l <<<"$line" | tr -d ' ')" == "1" ]] || return 1
  pid="$(sed -nE 's/^pid=([0-9]+) .*/\1/p' <<<"$line")"
  [[ -n "$pid" && "$(ps -o command= -p "$pid" 2>/dev/null)" == "$APP/Contents/MacOS/Treelab"* ]] || return 1
  echo "$pid"
}
# ... and, after the start phase, only at the engine it launched (pid recorded in $WORK/pid).
bench_engine() { # prints its pid, or fails
  local pid
  pid="$(only_engine_at_app)" && [[ -s "$WORK/pid" && "$pid" == "$(cat "$WORK/pid")" ]] \
    || fail "refusing: the running engine is not the one the start phase launched from $APP ($(presence))"
  echo "$pid"
}

phase_start() {
  not_running || fail "a Treelab ($BUNDLE_ID) already runs: quit it first ($(presence))"
  rm -f "$WORK/pid"
  local before; before="$(stat -f %m "$STATE_DIR/last-socket-path" 2>/dev/null || echo 0)"
  local launch=(--env CMUX_SOCKET_MODE=cmuxOnly "$APP" --args --hidden) asked="cmuxOnly"
  if [[ "$WIDEN" == 1 ]]; then
    launch=(--env CMUX_SOCKET_MODE=allowAll --env CMUX_SOCKET_ENABLE=1 "$APP" --args --hidden -socketControlMode allowAll)
    asked="allowAll (CMUX_SOCKET_MODE, CMUX_SOCKET_ENABLE=1, -socketControlMode)"
  fi
  env -i HOME="$HOME" USER="${USER:-$(id -un)}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" open -g -j "${launch[@]}"
  wait_for 30 socket_path_newer_than "$before" || fail "Treelab did not write a new socket path within 30 s"
  SOCKET="$(socket_path)" || exit 1
  wait_for 30 socket_answers || fail "Treelab does not answer on $SOCKET within 30 s"
  local pid; pid="$(only_engine_at_app)" || fail "expected a single $BUNDLE_ID, run from $APP ($(presence))"
  echo "$pid" >"$WORK/pid"
  ok "engine launched hidden by open, asked for $asked (pid $pid, socket $SOCKET)"
}

phase_check() {
  local answer
  bench_engine >/dev/null || exit 1
  answer="$(shell_cli ping || true)"
  denied "$answer" || fail "an ordinary shell was not refused (answer: $answer): is the engine in cmuxOnly?"
  ok "ordinary shell -> CLI ping: refused ($answer)"
  /usr/bin/codesign --verify --strict -R="$DURABLE_REQUIREMENT" "$(dirname "$(dirname "$(dirname "$STANDIN")")")" \
    >/dev/null 2>&1 || fail "the stand-in app does not meet the team's requirement: $DURABLE_REQUIREMENT"
  ok "stand-in app signed by team G7Z5T23RVC (meets $DURABLE_REQUIREMENT)"
  answer="$(app_cli ping)" || fail "stand-in app -> CLI ping failed: $answer"
  [[ "$answer" == "PONG" ]] || fail "stand-in app -> CLI ping: expected PONG, got $answer"
  ok "stand-in app ($LAUNCHER_ID, team-signed) -> CLI ping: PONG"
  answer="$(app_cli rpc engine.status)" || fail "stand-in app -> rpc engine.status failed: $answer"
  [[ "$answer" == *'"pid"'* ]] || fail "stand-in app -> rpc engine.status: no status ($answer)"
  ok "stand-in app -> CLI rpc engine.status: rc 0"
  answer="$(lab_cli ping)" || fail "stand-in app -> bash -> CLI ping failed: $answer"
  [[ "$answer" == "PONG" ]] || fail "stand-in app -> bash -> CLI ping: expected PONG, got $answer"
  ok "stand-in app -> bash (lab's role) -> CLI ping: PONG"
  # The ad hoc copy is what any program of the user can make: it carries the app's identifier, not the team's signature.
  /usr/bin/codesign --verify -R="identifier \"$LAUNCHER_ID\"" "$(standin_app "$LAUNCHER_ID")" >/dev/null 2>&1 \
    || fail "the ad hoc copy does not carry the identifier $LAUNCHER_ID: its refusal below would prove nothing"
  if /usr/bin/codesign --verify -R="$DURABLE_REQUIREMENT" "$(standin_app "$LAUNCHER_ID")" >/dev/null 2>&1; then
    fail "the ad hoc copy meets the team's requirement"
  fi
  answer="$(adhoc_cli ping || true)"
  denied "$answer" || fail "the ad hoc copy signed $LAUNCHER_ID was not refused (answer: $answer)"
  ok "ad hoc copy ($LAUNCHER_ID, meets the bare identifier requirement only) -> CLI ping: refused"
  answer="$(impostor_cli ping || true)"
  denied "$answer" || fail "the impostor ($IMPOSTOR_ID) was not refused (answer: $answer)"
  ok "impostor ($IMPOSTOR_ID, ad hoc) -> CLI ping: refused"
  local cost
  cost="$(python3 -I - "$STANDIN" "$IMPOSTOR" "$CLI" "$SOCKET" "$HOME" <<'PY'
import os, statistics, subprocess, sys, time
standin, impostor, cli, socket, home = sys.argv[1:]
env = {"HOME": home, "PATH": "/usr/bin:/bin", "CMUX_SOCKET_PATH": socket}
def median_ms(prefix):
    times = []
    for _ in range(15):
        start = time.perf_counter()
        subprocess.run(prefix + [cli, "ping"], env=env, capture_output=True)
        times.append((time.perf_counter() - start) * 1000)
    return statistics.median(times)
print("admitted %.1f ms, impostor refused %.1f ms, shell refused %.1f ms"
      % (median_ms([standin]), median_ms([impostor]), median_ms([])))
PY
)" || fail "cannot measure the cost of a connection"
  ok "median of 15 pings, one connection each: $cost"
}

phase_stop() {
  local pid answer status_pid
  pid="$(bench_engine)" || exit 1
  # The socket must lead to that engine too (another engine may have rewritten last-socket-path).
  answer="$(app_cli rpc engine.status)" || fail "engine.status sent by the stand-in app failed: $answer"
  status_pid="$(python3 -I -c 'import json,sys; print(json.load(sys.stdin)["pid"])' <<<"$answer" 2>/dev/null || true)"
  [[ "$status_pid" == "$pid" ]] || fail "refusing: $SOCKET leads to engine pid '$status_pid', not the bench's $pid"
  answer="$(app_cli rpc engine.stop)" || fail "engine.stop sent by the stand-in app failed: $answer"
  wait_for 10 not_running || fail "the engine still runs 10 s after engine.stop"
  ok "stand-in app -> rpc engine.stop: rc 0, process $pid gone"
}

phase_red() {
  phase_start
  local pid answer rc=0; pid="$(cat "$WORK/pid")"
  answer="$(app_cli ping || true)"
  if ! denied "$answer"; then rc=1; echo "FAIL: the stand-in app was not refused by $APP (answer: $answer)" >&2; fi
  [[ $rc == 1 ]] || ok "engine without the rule: stand-in app ($LAUNCHER_ID) -> CLI ping refused ($answer)"
  # Nothing reaches this engine in cmuxOnly; end the one this phase launched, by its recorded pid and path only.
  if [[ "$(ps -o command= -p "$pid" 2>/dev/null)" == "$APP/Contents/MacOS/Treelab"* ]]; then kill -TERM "$pid"; fi
  wait_for 10 not_running || { echo "FAIL: the engine $pid still runs 10 s after SIGTERM" >&2; exit 1; }
  ok "engine $pid ended"
  [[ $rc == 0 ]] || exit 1
}

case "$PHASE" in
  start) phase_start ;;
  check) phase_check ;;
  stop) phase_stop ;;
  red) phase_red ;;
  all) phase_start; phase_check; phase_stop ;;
esac
echo "PASS: $PHASE"
