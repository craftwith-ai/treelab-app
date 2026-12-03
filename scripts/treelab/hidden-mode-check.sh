#!/usr/bin/env bash
# Checks the engine's hidden mode (engine contract v1, lots 23 and reglages-caches 01) against a built Treelab, one
# phase at a time, so a person or a computer-use tool can close a window or press ⌘Q between two phases.
# Hidden mode never shows the engine's Dock icon, whatever is on screen (Alex, 2026-12-01: only the private app is in
# the Dock); "Always Visible" and a launch without --hidden are the ordinary app, with its Dock icon.
#
#   hidden        launch with --hidden (open -g -j): no Dock icon, not even for a moment (the activation policy sampled
#                 every 10 ms from before the launch until the checks end), no window on screen, no menu bar icon,
#                 ping -> PONG, rpc engine.status -> mode hidden. Refuses if a Treelab (sh.treelab.app) already runs.
#   reopen        a second open -g -j … --hidden of the running hidden engine: still no Dock icon (sampled every 10 ms),
#                 no window, same pid.
#   reopen-shown  the same second open while an engine window is on screen (the terminal after `open`, or the settings
#                 alone after `settings`): no Dock icon (sampled every 10 ms), the same number of windows on screen,
#                 terminal_shown unchanged (the settings in front do not bring the terminal back), same pid.
#   open          rpc engine.open_terminal sent by a stand-in of the private app that yields it the front
#                 (probe/yield-open.swift, signed by the team: probe/team-standin.sh --yield-open): a window on screen,
#                 the app in front, still no Dock icon; records pid and terminals.
#   settings      rpc engine.open_settings {"target":"app"} sent the same way, with nothing of the engine on screen or
#                 with the terminal alone: one window more on screen, the app in front, no Dock icon, terminal_shown
#                 unchanged (the hidden terminal stays hidden); then an unknown, an empty and a non-text target are each
#                 refused (invalid_params) and open nothing; records pid and terminals.
#   settings-upstream  upstream's `settings open app` (no focus intent) with the engine not in front: a window on
#                 screen, the engine still not in front, no Dock icon; records pid and terminals.
#   hidden-again  after the windows were closed or ⌘Q pressed: no window, no Dock icon, same pid, same terminals,
#                 the front given back (the engine is no longer the active app).
#   always        (engine not in front first) rpc engine.set_always_visible on: Dock icon, window, mode visible,
#                 the front not taken; off: mode hidden again, the Dock icon gone at once while the window stays
#                 (setting restored before any check of the off state).
#   hidden-always with "Always Visible" stored on, launch with --hidden: Dock icon, window, mode visible
#                 (setting restored; then stop it).
#   focus         lab's gesture 2 (select-workspace + focus-panel) on the hidden engine: the window it brings on screen
#                 comes without a Dock icon (engine status agrees); records pid and terminals for hidden-again.
#   close-window  cmux close-window on the shown terminal (a socket close, no close button): no window, no Dock icon,
#                 same pid, engine status terminal_shown and dock_icon false, the front given back.
#   exit-shell    `exit` typed in the only shell of the shown terminal: hidden again (no window, no Dock icon, same pid,
#                 front given back)
#                 and the shell started again: a command sent afterwards prints its output.
#   stop          rpc engine.stop: rc 0, the process gone within 10 s.
#   normal        launch without --hidden: Dock icon, window on screen, mode visible (then stop it yourself).
#   crash         (after hidden) the private app's relaunch after a death: two background workspaces in their own
#                 folders, saved in the session file; kill -9 of the engine's pid (only when it is this app's running
#                 sh.treelab.app); open -g -j … --hidden again: new pid, PONG, same socket, still hidden (no Dock icon,
#                 no window, not in front), both workspaces back in their folders. Ends with the engine hidden: repeat it.
#   agent         (after hidden) a workspace an earlier run left in the agent folder is closed (forced) first; then a
#                 Claude Code session started in a new background terminal (one short prompt to haiku),
#                 waited until the saved session records it as running (8 s autosave); kill -9 and the same relaunch:
#                 the restored terminal runs Claude again on the same session id, still hidden.
#   all           hidden, reopen, open, stop, hidden, always, stop, hidden-always, stop, normal, stop
#                 (stop then hidden, the private app's own relaunch, give back the front that open took, so that always
#                 can measure a focus theft; the session keeps its terminals; no close button nor ⌘Q: done by hand).
#
# Usage: scripts/treelab/hidden-mode-check.sh [--app path/to/Treelab.app] <phase>
# Never aims at the user's cmux (com.cmuxterm.app) nor at another app id: the bundle must be sh.treelab.app.
# Drives the engine as the private app does, in the engine's default cmuxOnly mode: every phase runs under the team's
# stand-in (probe/team-standin.sh --under), which every CLI call and probe descends from; open, settings and all also
# get the team-signed yield-open stand-in, which the engine admits by its own signature (`open` makes launchd its
# parent). Without the team's Apple Development identity, a phase stops first, rc 2, nothing run.
# Exits 0 when every check of the phase holds, 1 at the first failed check, 2 on bad usage or no team identity.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP="$ROOT/build/treelab/Treelab.app"
BUNDLE_ID="sh.treelab.app"
HOME_DIR="$(perl -e 'print((getpwuid($<))[7])')"
STATE_DIR="$HOME_DIR/.local/state/treelab"
WORK="${TMPDIR:-/tmp}/treelab-hidden-mode-check"
# cmuxOnly, the engine's default mode, set for that process only at every launch here: a stored setting that widens the
# socket (defaults, cmux.json) never lets this bench in by another way than the private app's.
ENGINE_ENV=(--env CMUX_SOCKET_MODE=cmuxOnly)
PHASE=""
ARGS=("$@")

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app) APP="${2:?--app needs a value}"; shift 2 ;;
    -h|--help) sed -n '2,58p' "$0"; exit 0 ;;
    hidden|reopen|reopen-shown|open|settings|settings-upstream|hidden-again|focus|close-window|exit-shell|always|hidden-always|stop|normal|crash|agent|all)
      PHASE="$1"; shift ;;
    *) echo "error: unknown argument $1" >&2; exit 2 ;;
  esac
done
[[ -n "$PHASE" ]] || { echo "error: name a phase (see --help)" >&2; exit 2; }

# Under the team's stand-in, as lab under the private app (rc 2 here without the team's identity); with the yield-open
# stand-in for the phases that send a message from the front.
STANDIN_ARGS=(--under)
case "$PHASE" in open|settings|all) STANDIN_ARGS+=(--yield-open) ;; esac
if [[ "${TEAM_STANDIN_UNDER:-}" != "1" || ( "${#STANDIN_ARGS[@]}" -gt 1 && -z "${TEAM_STANDIN_YIELD_APP:-}" ) ]]; then
  exec "$BASH" "$ROOT/scripts/treelab/probe/team-standin.sh" "${STANDIN_ARGS[@]}" -- "$BASH" "$0" "${ARGS[@]}"
fi

fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }

# Absolute and real (links resolved): the yield-open probe runs the bundled CLI from its own working directory, and the
# kill guard compares the running engine's path, which macOS gives with links resolved.
[[ -d "$APP" ]] || fail "no app at $APP"
APP="$(cd "$APP" && pwd -P)"

CLI="$APP/Contents/Resources/bin/cmux"
[[ -x "$CLI" ]] || fail "no bundled CLI at $CLI"
id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null || true)"
[[ "$id" == "$BUNDLE_ID" ]] || fail "refusing: $APP is '$id', not $BUNDLE_ID"
mkdir -p "$WORK"

# The presence probe, built once per source version. HIDDEN_MODE_CHECK_PROBE stands in for it in the offline tests
# (test-hidden-mode-check.sh); the kill guard still reads the process's path from ps.
PROBE_SRC="$ROOT/scripts/treelab/probe/app-presence.swift"
PROBE="${HIDDEN_MODE_CHECK_PROBE:-$WORK/app-presence-$(shasum -a 256 "$PROBE_SRC" | cut -c1-12)}"
if [[ ! -x "$PROBE" ]]; then
  env -i HOME="$HOME" PATH="/usr/bin:/bin" xcrun swiftc -O "$PROBE_SRC" -o "$PROBE" >/dev/null \
    || fail "cannot build the presence probe"
fi

presence() { "$PROBE" "$BUNDLE_ID"; }

# The activation policy sampled every 10 ms in the background (app-presence --watch): a Dock icon shown for a few
# milliseconds (a hidden launch born with the icon, a reopen that gives it back) is caught, not only the state at the end.
DOCK_WATCH_PID=""
dock_watch_start() { # <seconds>: long enough to cover the phase's checks
  "$PROBE" --watch "$1" "$BUNDLE_ID" >"$WORK/dock-watch" &
  DOCK_WATCH_PID=$!
  sleep 0.1 # the sampling has begun
}
dock_watch_end() { # <what>
  local line
  wait "$DOCK_WATCH_PID" || true
  line="$(cat "$WORK/dock-watch")"
  [[ "$(field regular "$line")" == "0" ]] || fail "$1: the Dock icon showed for a moment ($line)"
  ok "$1: no Dock icon in any 10 ms sample ($line)"
}

# The private app's stand-in for "Open the terminal": a tiny app launched in front that yields activation to the
# engine (macOS 14+ only lets an app come to the front when the front app yields), then sends the message. Built and
# signed by the team in the stand-in's private folder (TEAM_STANDIN_YIELD_APP), erased with it.
message_from_front() { # [method [params]]: prints the engine's answer; fails unless the CLI returned 0
  local answer_file="$WORK/open-answer" rc socket
  [[ -n "${TEAM_STANDIN_YIELD_APP:-}" ]] || fail "no yield-open stand-in (probe/team-standin.sh --yield-open)"
  socket="$(socket_path)" || exit 1
  rm -f "$answer_file"
  env -i HOME="$HOME" USER="${USER:-$(id -un)}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    open -W -n "$TEAM_STANDIN_YIELD_APP" --args "$BUNDLE_ID" "$CLI" "$socket" "$answer_file" "$@"
  [[ -s "$answer_file" ]] || fail "the yield-open probe wrote no answer"
  rc="$(tail -1 "$answer_file")"
  [[ "$rc" == "rc=0" ]] || fail "yield-open probe: $rc (90: it never got the front; else the CLI's code)"
  sed '$d' "$answer_file"
}
field() { sed -nE "s/.*(^| )$1=([^ ]+).*/\\2/p" <<<"$2" | head -1; }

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

# The Treelab CLI in a scrubbed environment: nothing inherited from the user's cmux, never run without its socket.
tl() {
  local socket
  socket="$(socket_path)" || return 1
  env -i HOME="$HOME" USER="${USER:-$(id -un)}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    TMPDIR="${TMPDIR:-/tmp}" LANG="${LANG:-en_US.UTF-8}" \
    CMUX_SOCKET_PATH="$socket" "$CLI" "$@"
}

json_field() { python3 -c 'import json,sys; v=json.load(sys.stdin)[sys.argv[1]]; print(str(v).lower() if isinstance(v,bool) else v)' "$1"; }

status_field() { tl rpc engine.status | json_field "$1"; }

terminals() { tl tree --all 2>/dev/null | grep -oE '(workspace|surface):[0-9A-Za-z-]+' | sort | shasum -a 256 | cut -c1-16; }

wait_ready() {
  local _
  for _ in $(seq 1 60); do
    if [[ "$(tl ping 2>/dev/null || true)" == "PONG" ]]; then return 0; fi
    sleep 0.5
  done
  fail "Treelab does not answer ping within 30 s"
}

wait_for() { # <seconds> <command...>: retries until the command succeeds
  local seconds="$1" _; shift
  for _ in $(seq 1 $((seconds * 4))); do
    if "$@"; then return 0; fi
    sleep 0.25
  done
  return 1
}

expect_presence() { # <policy> <windows: 0|some> [active]
  local line policy windows active
  line="$(presence)"
  [[ "$line" != "running=0" ]] || fail "Treelab is not running"
  [[ "$(wc -l <<<"$line" | tr -d ' ')" == "1" ]] || fail "more than one Treelab runs: $line"
  policy="$(field policy "$line")"; windows="$(field windows "$line")"; active="$(field active "$line")"
  [[ "$policy" == "$1" ]] || { echo "  presence: $line" >&2; return 1; }
  if [[ "$2" == "0" ]]; then [[ "$windows" == "0" ]] || { echo "  presence: $line" >&2; return 1; }
  else [[ "$windows" -ge 1 ]] || { echo "  presence: $line" >&2; return 1; }; fi
  if [[ "${3:-}" == "active" ]]; then [[ "$active" == "1" ]] || { echo "  presence: $line" >&2; return 1; }; fi
  return 0
}

pid_now() { field pid "$(presence)"; }

# Conditions for wait_for: functions, so each retry reads the state again.
socket_path_newer_than() { [[ "$(stat -f %m "$STATE_DIR/last-socket-path" 2>/dev/null || echo 0)" -gt "$1" ]]; }
not_running() { [[ "$(presence)" == "running=0" ]]; }
# Hidden with no window, the engine must not stay the active app: the app behind would show but get no keystrokes.
not_in_front() { [[ "$(field active "$(presence)")" == "0" ]]; }

phase_hidden() {
  [[ "$(presence)" == "running=0" ]] || fail "a Treelab ($BUNDLE_ID) already runs: quit it first ($(presence))"
  local before; before="$(stat -f %m "$STATE_DIR/last-socket-path" 2>/dev/null || echo 0)"
  dock_watch_start 10 # from before the launch until past the checks below
  env -i HOME="$HOME" USER="${USER:-$(id -un)}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    open "${ENGINE_ENV[@]}" -g -j "$APP" --args --hidden
  wait_for 30 socket_path_newer_than "$before" \
    || fail "Treelab did not write a new socket path within 30 s"
  wait_ready
  sleep 3 # a late window or Dock icon would show up by now
  expect_presence accessory 0 || fail "hidden launch: expected no Dock icon (accessory) and no window on screen"
  ok "hidden launch: no Dock icon, no window on screen (pid $(pid_now))"
  [[ "$(status_field mode)" == "hidden" ]] || fail "engine status: mode is not hidden"
  [[ "$(status_field menu_bar_icon)" == "false" ]] || fail "engine status: a menu bar icon is shown"
  [[ "$(status_field dock_icon)" == "false" ]] || fail "engine status: dock_icon is not false"
  [[ "$(status_field pid)" == "$(pid_now)" ]] || fail "engine status: pid differs from the running app"
  ok "engine status: mode hidden, no Dock icon, no menu bar icon, same pid"
  dock_watch_end "hidden launch"
}

reopen_hidden() { # the private app's launcher again: open -g -j … --hidden of the running engine
  env -i HOME="$HOME" USER="${USER:-$(id -un)}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    open "${ENGINE_ENV[@]}" -g -j "$APP" --args --hidden
}

phase_reopen() {
  local pid; pid="$(pid_now)"
  [[ -n "$pid" ]] || fail "run the hidden phase first"
  expect_presence accessory 0 || fail "reopen: the engine is not hidden before the second open"
  dock_watch_start 4
  reopen_hidden
  sleep 3 # a window or Dock icon shown by the reopen would be up by now
  expect_presence accessory 0 || fail "reopen: a second hidden open showed a Dock icon or a window"
  [[ "$(pid_now)" == "$pid" ]] || fail "reopen: the engine was restarted (pid $(pid_now), was $pid)"
  [[ "$(status_field mode)" == "hidden" ]] || fail "reopen: mode is not hidden"
  dock_watch_end "reopen"
  ok "reopen: a second hidden open keeps the engine hidden, same pid $pid"
}

phase_reopen_shown() {
  local pid line windows terminal_before
  pid="$(pid_now)"
  [[ -n "$pid" ]] || fail "run the hidden phase first"
  line="$(presence)"
  windows="$(field windows "$line")"
  [[ "$(field policy "$line")" == "accessory" && "$windows" -ge 1 ]] \
    || fail "reopen-shown: needs the hidden engine with a window on screen (open or settings phase first): $line"
  [[ "$(status_field mode)" == "hidden" ]] || fail "reopen-shown: mode is not hidden"
  terminal_before="$(status_field terminal_shown)"
  dock_watch_start 4
  reopen_hidden
  sleep 3 # a window brought by the reopen, or a Dock icon given back, would be up by now
  [[ "$(pid_now)" == "$pid" ]] || fail "reopen-shown: the engine was restarted (pid $(pid_now), was $pid)"
  expect_presence accessory some || fail "reopen-shown: expected no Dock icon and the window still on screen"
  [[ "$(field windows "$(presence)")" == "$windows" ]] \
    || fail "reopen-shown: the windows on screen changed ($(presence); before: $line)"
  [[ "$(status_field terminal_shown)" == "$terminal_before" ]] \
    || fail "reopen-shown: terminal_shown changed ($(status_field terminal_shown), was $terminal_before)"
  [[ "$(status_field dock_icon)" == "false" ]] || fail "reopen-shown: engine status dock_icon is not false"
  dock_watch_end "reopen-shown"
  ok "reopen-shown: same $windows window(s) on screen, terminal_shown still $terminal_before, same pid $pid"
}

phase_open() {
  local answer; answer="$(message_from_front)" || exit 1
  [[ "$(json_field terminal_shown <<<"$answer")" == "true" ]] || fail "open-terminal answer: terminal_shown is not true ($answer)"
  wait_for 10 expect_presence accessory some active \
    || fail "open-terminal: expected a window on screen, the app in front and no Dock icon (accessory)"
  ok "open-terminal: window on screen, app in front, no Dock icon"
  pid_now >"$WORK/pid"
  terminals >"$WORK/terminals"
  [[ "$(status_field dock_icon)" == "false" ]] || fail "engine status: dock_icon is not false while shown"
  ok "recorded pid $(cat "$WORK/pid") and terminals $(cat "$WORK/terminals")"
}

windows_now() { field windows "$(presence)"; }
windows_are() { [[ "$(windows_now)" == "$1" ]]; }

phase_settings() {
  local pid terminal_before windows_before line answer err target; pid="$(pid_now)"
  [[ -n "$pid" ]] || fail "run the hidden phase first"
  [[ "$(status_field mode)" == "hidden" ]] || fail "settings: the engine is not in hidden mode"
  terminal_before="$(status_field terminal_shown)"
  line="$(presence)"
  windows_before="$(field windows "$line")"
  # Nothing of the engine on screen (the settings come forward alone), or the terminal alone: a settings window
  # already open, or a terminal said shown but off screen, would let the checks below pass without the settings.
  if [[ "$terminal_before" == "false" ]]; then
    [[ "$windows_before" == "0" ]] || fail "settings: a window is already on screen with the terminal hidden ($line)"
  else
    [[ "$windows_before" == "1" ]] || fail "settings: expected the terminal alone on screen ($line)"
  fi
  answer="$(message_from_front engine.open_settings '{"target":"app"}')" || exit 1
  [[ "$(json_field dock_icon <<<"$answer")" == "false" ]] || fail "open-settings answer: dock_icon is not false ($answer)"
  wait_for 10 expect_presence accessory some active \
    || fail "open-settings: expected a window on screen, the app in front and no Dock icon (accessory)"
  wait_for 5 windows_are $((windows_before + 1)) \
    || fail "open-settings: expected $((windows_before + 1)) window(s) on screen, the settings one more ($(presence))"
  [[ "$(pid_now)" == "$pid" ]] || fail "open-settings: the engine was restarted (pid $(pid_now), was $pid)"
  [[ "$(status_field terminal_shown)" == "$terminal_before" ]] \
    || fail "open-settings: the terminal changed (terminal_shown $(status_field terminal_shown), was $terminal_before)"
  [[ "$(status_field dock_icon)" == "false" ]] || fail "engine status: dock_icon is not false with the settings shown"
  ok "open-settings: the settings came forward ($((windows_before + 1)) window(s)), no Dock icon, terminal_shown still $terminal_before"
  # A target that names no section (unknown, empty, not text) is refused and opens nothing.
  err="$WORK/settings-err"
  for target in '"no-such-section"' '""' '5'; do
    if tl rpc engine.open_settings "{\"target\":$target}" >/dev/null 2>"$err"; then
      fail "settings: the target $target was accepted"
    fi
    grep -q "invalid_params" "$err" || fail "settings: the target $target failed without invalid_params ($(head -1 "$err"))"
  done
  sleep 1 # a window opened by a refused message would be up by now
  windows_are $((windows_before + 1)) || fail "settings: a refused target changed the windows on screen ($(presence))"
  ok "settings: unknown, empty and non-text targets are refused (invalid_params) and open nothing"
  pid_now >"$WORK/pid"
  terminals >"$WORK/terminals"
  ok "recorded pid $pid and terminals $(cat "$WORK/terminals")"
}

phase_settings_upstream() {
  local pid; pid="$(pid_now)"
  [[ -n "$pid" ]] || fail "run the hidden phase first"
  expect_presence accessory 0 || fail "settings-upstream: the engine is not hidden with no window before the message"
  not_in_front || fail "settings-upstream: the engine is in front before the message, so a focus theft cannot be measured"
  tl settings open app >/dev/null || fail "settings open app failed"
  wait_for 10 expect_presence accessory some || fail "settings-upstream: expected a window on screen and no Dock icon"
  sleep 1 # a late activation would show by now
  not_in_front || fail "settings-upstream: upstream's settings open took the front (no focus intent)"
  [[ "$(status_field dock_icon)" == "false" ]] || fail "engine status: dock_icon is not false with the settings shown"
  pid_now >"$WORK/pid"
  terminals >"$WORK/terminals"
  ok "settings-upstream: settings on screen behind the front app, no Dock icon (pid $pid)"
}

phase_hidden_again() {
  [[ -s "$WORK/pid" ]] || fail "run the open phase first"
  wait_for 10 expect_presence accessory 0 || fail "after close or ⌘Q: expected no Dock icon and no window on screen"
  [[ "$(pid_now)" == "$(cat "$WORK/pid")" ]] || fail "the engine was restarted or quit (pid $(pid_now), was $(cat "$WORK/pid"))"
  [[ "$(terminals)" == "$(cat "$WORK/terminals")" ]] || fail "the terminals changed while hiding"
  [[ "$(status_field terminal_shown)" == "false" ]] || fail "engine status: terminal_shown is not false"
  wait_for 5 not_in_front || fail "hidden again but the engine kept the front: the app behind gets no keystrokes"
  ok "hidden again: same pid, same terminals, no window, no Dock icon, front given back"
}

phase_always() {
  socket_path >/dev/null || fail "always: no Treelab socket to talk to"
  not_in_front || fail "always: the engine is in front before the message, so a focus theft cannot be measured"
  local previous; previous="$(defaults read "$BUNDLE_ID" treelabEngineAlwaysVisible 2>/dev/null || echo absent)"
  local answer; answer="$(tl rpc engine.set_always_visible '{"enabled":true}')" || fail "engine.set_always_visible on failed"
  [[ "$(json_field mode <<<"$answer")" == "visible" ]] || fail "always-visible on: mode is not visible ($answer)"
  wait_for 10 expect_presence regular some || fail "always-visible on: expected a Dock icon and a window"
  [[ "$(field active "$(presence)")" == "0" ]] || fail "always-visible on: the engine took the front (contract: no focus)"
  [[ "$(defaults read "$BUNDLE_ID" treelabEngineAlwaysVisible 2>/dev/null)" == "1" ]] || fail "the setting was not stored"
  ok "always-visible on: mode visible, Dock icon, window, setting stored"
  local off_rc=0
  answer="$(tl rpc engine.set_always_visible '{"enabled":false}')" || off_rc=$?
  # The stored setting is put back before any check of the off state, so a failed check never leaves it changed.
  case "$previous" in
    absent) defaults delete "$BUNDLE_ID" treelabEngineAlwaysVisible 2>/dev/null || true ;;
    1) defaults write "$BUNDLE_ID" treelabEngineAlwaysVisible -bool true ;;
    *) defaults write "$BUNDLE_ID" treelabEngineAlwaysVisible -bool false ;;
  esac
  [[ $off_rc == 0 ]] || fail "engine.set_always_visible off failed"
  [[ "$(json_field mode <<<"$answer")" == "hidden" ]] || fail "always-visible off: mode is not hidden ($answer)"
  # Hidden mode shows no Dock icon whatever is on screen: the window "Always Visible" brought stays, the icon goes.
  wait_for 5 expect_presence accessory some \
    || fail "always-visible off: expected the Dock icon gone (accessory) with the window still on screen"
  [[ "$(status_field dock_icon)" == "false" ]] || fail "always-visible off: engine status dock_icon is not false"
  ok "always-visible off: mode hidden again, Dock icon gone at once, window still on screen"
}

phase_hidden_always() {
  [[ "$(presence)" == "running=0" ]] || fail "a Treelab already runs: quit it first"
  local previous; previous="$(defaults read "$BUNDLE_ID" treelabEngineAlwaysVisible 2>/dev/null || echo absent)"
  defaults write "$BUNDLE_ID" treelabEngineAlwaysVisible -bool true
  local before; before="$(stat -f %m "$STATE_DIR/last-socket-path" 2>/dev/null || echo 0)"
  env -i HOME="$HOME" USER="${USER:-$(id -un)}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    open "${ENGINE_ENV[@]}" -g -j "$APP" --args --hidden
  local rc=0
  if ! wait_for 30 socket_path_newer_than "$before"; then rc=1; echo "FAIL: no new socket path within 30 s" >&2; fi
  if [[ $rc == 0 ]]; then wait_ready; fi
  if [[ $rc == 0 ]] && ! wait_for 15 expect_presence regular some; then
    rc=1; echo "FAIL: hidden launch with Always Visible: expected a Dock icon and a window" >&2
  fi
  if [[ $rc == 0 ]] && [[ "$(status_field mode)" != "visible" || "$(status_field launched_hidden)" != "true" ]]; then
    rc=1; echo "FAIL: hidden launch with Always Visible: expected mode visible, launched_hidden true" >&2
  fi
  case "$previous" in
    absent) defaults delete "$BUNDLE_ID" treelabEngineAlwaysVisible 2>/dev/null || true ;;
    1) defaults write "$BUNDLE_ID" treelabEngineAlwaysVisible -bool true ;;
    *) defaults write "$BUNDLE_ID" treelabEngineAlwaysVisible -bool false ;;
  esac
  [[ $rc == 0 ]] || exit 1
  ok "hidden launch with Always Visible: Dock icon, window, mode visible (setting restored)"
}

only_shell() { # prints "<workspace> <surface>" when the engine has exactly one workspace with one terminal
  local tree; tree="$(tl tree --all)" || return 1
  [[ "$(grep -cE 'workspace workspace:' <<<"$tree")" == "1" && "$(grep -cE 'surface surface:' <<<"$tree")" == "1" ]] \
    || return 1
  echo "$(grep -oE 'workspace:[0-9]+' <<<"$tree" | head -1) $(grep -oE 'surface:[0-9]+' <<<"$tree" | head -1)"
}

phase_focus() {
  expect_presence accessory 0 || fail "focus: the engine is not hidden before lab's gesture"
  local shell workspace surface
  shell="$(only_shell)" || fail "focus: needs the engine's single workspace and terminal (see tree --all)"
  read -r workspace surface <<<"$shell"
  tl select-workspace --workspace "$workspace" >/dev/null || fail "select-workspace failed"
  tl focus-panel --panel "$surface" --workspace "$workspace" >/dev/null || fail "focus-panel failed"
  sleep 2 # a window shown by the gesture is up by now
  if expect_presence accessory 0; then
    fail "focus: lab's gesture showed nothing (the window stays hidden)"
  fi
  wait_for 10 expect_presence accessory some || fail "focus: expected a window on screen and no Dock icon (accessory)"
  [[ "$(status_field terminal_shown)" == "true" && "$(status_field dock_icon)" == "false" ]] \
    || fail "focus: engine status disagrees (terminal_shown $(status_field terminal_shown), dock_icon $(status_field dock_icon))"
  pid_now >"$WORK/pid"
  terminals >"$WORK/terminals"
  ok "focus: lab's gesture shows the window without a Dock icon; recorded pid $(cat "$WORK/pid")"
}

phase_close_window() {
  local pid window; pid="$(pid_now)"
  [[ -n "$pid" ]] || fail "Treelab is not running"
  expect_presence accessory some || fail "close-window: open the terminal first (open phase)"
  window="$(tl list-windows | grep -oE '[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}' | head -1)"
  [[ -n "$window" ]] || fail "close-window: no window listed"
  tl close-window --window "$window" >/dev/null || fail "close-window failed"
  wait_for 10 expect_presence accessory 0 || fail "close-window: expected no window and no Dock icon"
  [[ "$(pid_now)" == "$pid" ]] || fail "close-window: the engine quit or restarted (pid $(pid_now), was $pid)"
  [[ "$(status_field terminal_shown)" == "false" && "$(status_field dock_icon)" == "false" ]] \
    || fail "close-window: engine status disagrees (terminal_shown $(status_field terminal_shown), dock_icon $(status_field dock_icon))"
  wait_for 5 not_in_front || fail "close-window: the engine kept the front without a window"
  ok "close-window: no window, no Dock icon, same pid $pid, front given back"
}

phase_exit_shell() {
  local pid shell workspace surface mark; pid="$(pid_now)"
  [[ -n "$pid" ]] || fail "Treelab is not running"
  expect_presence accessory some || fail "exit-shell: open the terminal first (open phase)"
  shell="$(only_shell)" || fail "exit-shell: needs the engine's single workspace and terminal (see tree --all)"
  read -r workspace surface <<<"$shell"
  tl send --workspace "$workspace" --surface "$surface" "exit" >/dev/null || fail "send exit failed"
  tl send-key --workspace "$workspace" --surface "$surface" Return >/dev/null || fail "send-key Return failed"
  wait_for 10 expect_presence accessory 0 || fail "exit-shell: expected no window and no Dock icon after exit"
  [[ "$(pid_now)" == "$pid" ]] || fail "exit-shell: the engine quit or restarted (pid $(pid_now), was $pid)"
  wait_for 5 not_in_front || fail "exit-shell: the engine kept the front without a window"
  shell="$(only_shell)" || fail "exit-shell: the workspace or its terminal is gone after exit"
  read -r workspace surface <<<"$shell"
  mark="treelab-exit-$$"
  sleep 1
  tl send --workspace "$workspace" --surface "$surface" "echo $mark-\$((6*7))" >/dev/null \
    || fail "exit-shell: cannot send to the terminal after exit (shell not started again)"
  tl send-key --workspace "$workspace" --surface "$surface" Return >/dev/null || true
  local _
  for _ in $(seq 1 50); do
    tl read-screen --workspace "$workspace" --surface "$surface" 2>/dev/null | grep -qx "$mark-42" && break
    sleep 0.2
  done
  tl read-screen --workspace "$workspace" --surface "$surface" 2>/dev/null | grep -qx "$mark-42" \
    || fail "exit-shell: the shell was not started again (no output for a command sent after exit)"
  ok "exit-shell: hidden again (same pid $pid), shell started again ($mark-42)"
}

phase_stop() {
  local pid; pid="$(pid_now)"
  [[ -n "$pid" ]] || fail "Treelab is not running"
  tl rpc engine.stop >/dev/null || fail "engine.stop failed"
  wait_for 10 not_running || fail "the engine still runs 10 s after engine stop"
  ok "engine stop: process $pid gone"
}

phase_normal() {
  [[ "$(presence)" == "running=0" ]] || fail "a Treelab already runs: quit it first"
  env -i HOME="$HOME" USER="${USER:-$(id -un)}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" open "${ENGINE_ENV[@]}" -g "$APP"
  wait_ready
  wait_for 15 expect_presence regular some || fail "normal launch: expected a Dock icon and a window on screen"
  [[ "$(status_field mode)" == "visible" ]] || fail "normal launch: mode is not visible"
  [[ "$(status_field launched_hidden)" == "false" ]] || fail "normal launch: launched_hidden is not false"
  ok "normal launch: Dock icon, window on screen, mode visible"
}

# --- Death and relaunch (lane relance-signature, lot 01; engine contract v2) ---------------------------------------
# The private app watches the engine's pid; when it dies without engine.stop, it relaunches it with the same hidden
# open as the first launch. These phases kill the engine with SIGKILL (no chance to save or clean up), relaunch it
# that way and check what comes back.

# Treelab saves its session in its brand's folder (Application Support/sh.treelab.app), not in upstream's cmux folder.
SESSION_FILE="$HOME_DIR/Library/Application Support/$BUNDLE_ID/session-$BUNDLE_ID.json"
CRASH_DIRS=("$WORK/crash-a" "$WORK/crash-b")
AGENT_DIR="$WORK/agent"

# Refuses (rc 1, the process left alone) unless <pid> is the running sh.treelab.app launched from $APP.
guard_engine_pid() {
  local pid="$1" running exe
  running="$(pid_now)"
  [[ "$pid" =~ ^[0-9]+$ && "$pid" == "$running" ]] \
    || fail "refusing to kill pid ${pid:-none}: not the running $BUNDLE_ID (${running:-none})"
  exe="$(ps -o comm= -p "$pid" 2>/dev/null || true)"
  # ps gives the path the process was started with; compare real paths, as for $APP.
  [[ -n "$exe" ]] && exe="$(cd "$(dirname "$exe")" 2>/dev/null && pwd -P)/$(basename "$exe")"
  [[ "$exe" == "$APP/Contents/MacOS/"* ]] || fail "refusing to kill pid $pid: ${exe:-nothing} is not inside $APP"
}

# Every string of a JSON document on stdin that names one of the given folders (real paths compared), sorted.
dirs_named_in_json() {
  python3 -c '
import json, os, sys
wanted = {os.path.realpath(d): d for d in sys.argv[1:]}
found = set()
def walk(v):
    if isinstance(v, dict):
        for x in v.values(): walk(x)
    elif isinstance(v, list):
        for x in v: walk(x)
    elif isinstance(v, str) and v.startswith("/"):
        real = os.path.realpath(v.rstrip("/") or "/")
        if real in wanted: found.add(wanted[real])
walk(json.load(sys.stdin))
print("\n".join(sorted(found)))
' "$@"
}

engine_dirs() { tl rpc workspace.list | dirs_named_in_json "$@"; }
engine_has_dirs() { [[ "$(engine_dirs "$@" | grep -c .)" == "$#" ]]; }
session_has_dirs() { [[ -f "$SESSION_FILE" && "$(dirs_named_in_json "$@" <"$SESSION_FILE" | grep -c .)" == "$#" ]]; }

workspace_in() { # <dir>: creates a background workspace whose terminal starts in <dir> unless one is there
  mkdir -p "$1"
  engine_has_dirs "$1" && return 0
  tl rpc workspace.create "{\"working_directory\":\"$1\",\"focus\":false}" >/dev/null \
    || fail "cannot create a workspace in $1"
}

kill_engine() { # <pid>: SIGKILL (the guard checked again right before), then waits until no Treelab runs
  guard_engine_pid "$1"
  kill -9 "$1"
  wait_for 10 not_running || fail "pid $1 still runs 10 s after kill -9"
  ok "pid $1 killed (SIGKILL): no Treelab runs"
}

now_s() { perl -MTime::HiRes=time -e 'printf "%.1f", time'; }

relaunch_hidden() { # <old pid>: the private app's relaunch; checks the hidden state, prints the time to PONG
  local before new started ready
  before="$(stat -f %m "$STATE_DIR/last-socket-path" 2>/dev/null || echo 0)"
  sleep 1 # last-socket-path's mtime has a one-second grain
  started="$(now_s)"
  env -i HOME="$HOME" USER="${USER:-$(id -un)}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
    open "${ENGINE_ENV[@]}" -g -j "$APP" --args --hidden
  wait_for 30 socket_path_newer_than "$before" || fail "relaunch: no new socket path within 30 s"
  wait_ready
  ready="$(perl -e 'printf "%.1f", $ARGV[1] - $ARGV[0]' "$started" "$(now_s)")"
  perl -e 'exit($ARGV[0] <= 30 ? 0 : 1)' "$ready" || fail "relaunch: PONG ${ready} s after open, more than 30 s"
  ok "relaunch: PONG ${ready} s after open"
  sleep 3 # a late window or Dock icon would show up by now
  new="$(pid_now)"
  [[ -n "$new" && "$new" != "$1" ]] || fail "relaunch: no new engine process (pid ${new:-none}, was $1)"
  expect_presence accessory 0 || fail "relaunch: the engine shows a Dock icon or a window"
  [[ "$(status_field mode)" == "hidden" ]] || fail "relaunch: mode is not hidden"
  [[ "$(status_field terminal_shown)" == "false" ]] || fail "relaunch: terminal_shown is not false"
  [[ "$(status_field dock_icon)" == "false" ]] || fail "relaunch: dock_icon is not false"
  [[ "$(status_field pid)" == "$new" ]] || fail "relaunch: engine status pid differs from the running app"
  wait_for 5 not_in_front || fail "relaunch: the hidden engine took the front"
  ok "relaunch: hidden, no Dock icon, no window, PONG, new pid $new"
}

phase_crash() {
  socket_path >/dev/null || exit 1
  local pid socket_before
  pid="$(status_field pid)"
  guard_engine_pid "$pid"
  expect_presence accessory 0 || fail "crash: the engine is not hidden (run the hidden phase first)"
  socket_before="$(socket_path)"
  for dir in "${CRASH_DIRS[@]}"; do workspace_in "$dir"; done
  wait_for 20 engine_has_dirs "${CRASH_DIRS[@]}" || fail "crash: the engine does not report both folders"
  wait_for 30 session_has_dirs "${CRASH_DIRS[@]}" || fail "crash: the saved session does not name both folders within 30 s"
  expect_presence accessory 0 || fail "crash: creating the workspaces showed a Dock icon or a window"
  ok "crash: two workspaces in their folders, saved in the session"
  kill_engine "$pid"
  relaunch_hidden "$pid"
  [[ "$(socket_path)" == "$socket_before" ]] || fail "crash: the socket moved to $(socket_path) (was $socket_before)"
  wait_for 20 engine_has_dirs "${CRASH_DIRS[@]}" \
    || fail "crash: a workspace folder did not come back ($(engine_dirs "${CRASH_DIRS[@]}" | tr '\n' ' '))"
  ok "crash: same socket $socket_before, both workspaces back in their folders"
}

# The id of the workspace whose terminal works in <dir> (the innermost object with an id that names the folder).
workspace_id_in() {
  tl rpc workspace.list | python3 -c '
import json, os, sys
want = os.path.realpath(sys.argv[1])
def names(v):
    if isinstance(v, dict): return any(names(x) for x in v.values())
    if isinstance(v, list): return any(names(x) for x in v)
    return isinstance(v, str) and v.startswith("/") and os.path.realpath(v.rstrip("/") or "/") == want
def find(v):
    if isinstance(v, dict):
        for x in v.values():
            hit = find(x)
            if hit: return hit
        if names(v):
            return v.get("id") or v.get("workspace_id")
    elif isinstance(v, list):
        for x in v:
            hit = find(x)
            if hit: return hit
    return None
print(find(json.load(sys.stdin)) or "")
' "$1"
}

# The Claude session id bound to the workspace's terminal (surface.resume.get, binding kind claude), or nothing.
claude_session_of() {
  tl rpc surface.resume.get "{\"workspace_id\":\"$1\"}" 2>/dev/null | python3 -c '
import json, sys
b = (json.load(sys.stdin) or {}).get("resume_binding") or {}
print(b.get("checkpoint_id") or "" if b.get("kind") == "claude" else "")
' 2>/dev/null || true
}

transcript_of() { find "$HOME_DIR/.claude/projects" -name "$1.jsonl" -size +0 2>/dev/null | head -1; }
claude_runs_on() { pgrep -f -- "$1" >/dev/null && ps -axo command= | grep -F -- "$1" | grep -q -i claude; }
session_bound() { [[ -n "$(claude_session_of "$1")" ]]; }

# Claude's folder trust question defaults to "No, exit", and a key sent before it reads input is lost: move to "Yes"
# and press enter only once the pointer is seen on that line.
trust_folder() { # <workspace>
  local _
  sleep 1
  tl send-key --workspace "$1" down >/dev/null || return 1
  for _ in $(seq 1 20); do
    if tl read-screen --workspace "$1" 2>/dev/null | grep -qE '❯ *Yes, I trust this folder'; then
      tl send-key --workspace "$1" enter >/dev/null
      return
    fi
    sleep 0.25
  done
  return 1
}
has_transcript() { [[ -n "$(transcript_of "$1")" ]]; }
session_records_running() { python3 "$ROOT/scripts/treelab/session-agent-running.py" "$SESSION_FILE" "$1"; }

# A workspace left in the agent folder by an earlier run holds the Claude it resumed: typing the command there again would
# go to that Claude. Each run starts from a new workspace.
close_agent_workspaces() {
  local ws _
  for _ in 1 2 3 4 5; do
    ws="$(workspace_id_in "$AGENT_DIR")"
    [[ -n "$ws" ]] || return 0
    tl rpc workspace.close "{\"workspace_id\":\"$ws\",\"force\":true}" >/dev/null \
      || fail "agent: cannot close the earlier agent workspace $ws"
    ok "agent: closed the workspace $ws left in $AGENT_DIR by an earlier run"
  done
  fail "agent: workspaces in $AGENT_DIR remain after five closes"
}

phase_agent() {
  socket_path >/dev/null || exit 1
  local pid ws sid screen _
  pid="$(status_field pid)"
  guard_engine_pid "$pid"
  expect_presence accessory 0 || fail "agent: the engine is not hidden (run the hidden phase first)"
  close_agent_workspaces
  workspace_in "$AGENT_DIR"
  wait_for 20 engine_has_dirs "$AGENT_DIR" || fail "agent: no workspace reports $AGENT_DIR"
  ws="$(workspace_id_in "$AGENT_DIR")"
  [[ -n "$ws" ]] || fail "agent: no workspace id for $AGENT_DIR"
  # One short prompt to the smallest model: Claude writes its transcript only once a message is sent, and a
  # session without a transcript is not resumed (upstream drops it as transcriptless).
  tl send --workspace "$ws" "claude --model haiku 'Reply with the single word ok.'\\n" >/dev/null \
    || fail "agent: cannot type into the agent workspace"
  for _ in $(seq 1 60); do # a fresh folder: accept Claude's trust question once
    screen="$(tl read-screen --workspace "$ws" 2>/dev/null || true)"
    if grep -q "Yes, I trust this folder" <<<"$screen"; then
      trust_folder "$ws" || fail "agent: could not answer Yes to Claude's folder trust question"
      break
    fi
    session_bound "$ws" && break
    sleep 0.5
  done
  wait_for 90 session_bound "$ws" || fail "agent: no Claude session bound to the terminal within 90 s"
  sid="$(claude_session_of "$ws")"
  wait_for 90 has_transcript "$sid" || fail "agent: Claude wrote no transcript for session $sid within 90 s"
  wait_for 30 session_has_dirs "$AGENT_DIR" || fail "agent: the saved session does not name $AGENT_DIR"
  expect_presence accessory 0 || fail "agent: starting Claude showed a Dock icon or a window"
  claude_runs_on "$sid" || ok "agent: (Claude's command line does not name the session; checked after relaunch)"
  ok "agent: Claude session $sid bound to the hidden terminal, transcript written"
  # The engine saves every 8 s, not when an agent starts: killed before that save, it has no agent to resume (contract
  # v2 § 5). The private app's engine dies at any time; this phase checks what a recorded agent becomes.
  wait_for 30 session_records_running "$sid" \
    || fail "agent: the saved session does not record Claude session $sid as running within 30 s"
  ok "agent: the saved session records Claude session $sid as running"
  kill_engine "$pid"
  wait_for 10 not_claude_on "$sid" || fail "agent: Claude session $sid still runs after the engine died"
  relaunch_hidden "$pid"
  wait_for 60 claude_runs_on "$sid" || fail "agent: no Claude process resumed session $sid within 60 s"
  ws="$(workspace_id_in "$AGENT_DIR")"
  [[ "$(claude_session_of "$ws")" == "$sid" ]] || fail "agent: the restored terminal is not bound to session $sid"
  expect_presence accessory 0 || fail "agent: resuming Claude showed a Dock icon or a window"
  ok "agent: Claude resumed on session $sid in the restored terminal, engine still hidden"
}
not_claude_on() { ! claude_runs_on "$1"; }

case "$PHASE" in
  hidden) phase_hidden ;;
  reopen) phase_reopen ;;
  reopen-shown) phase_reopen_shown ;;
  open) phase_open ;;
  settings) phase_settings ;;
  settings-upstream) phase_settings_upstream ;;
  hidden-again) phase_hidden_again ;;
  focus) phase_focus ;;
  close-window) phase_close_window ;;
  exit-shell) phase_exit_shell ;;
  always) phase_always ;;
  hidden-always) phase_hidden_always ;;
  stop) phase_stop ;;
  normal) phase_normal ;;
  crash) phase_crash ;;
  agent) phase_agent ;;
  all) phase_hidden; phase_reopen; phase_open; phase_stop; phase_hidden; phase_always; phase_stop; phase_hidden_always
       phase_stop; phase_normal; phase_stop ;;
esac
echo "PASS: $PHASE"
