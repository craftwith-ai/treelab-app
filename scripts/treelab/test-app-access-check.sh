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
WORK="$(mktemp -d "${TMPDIR:-/tmp}/treelab-app-access-check-test.XXXXXX")"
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
