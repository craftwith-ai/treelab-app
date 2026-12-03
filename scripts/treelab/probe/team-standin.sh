#!/usr/bin/env bash
# Makes a stand-in for Treelab's private app signed by the team, runs one command while it exists, then erases it.
# The engine admits the private app only when team G7Z5T23RVC signed it (Apple's anchor, the app's identifier and the
# team in the leaf certificate): the repository's tools play the app with this stand-in. It is probe/launcher-app.swift
# built into a .app bundle whose identifier is --identifier (default dev.treelab.app), signed without a timestamp by the
# keychain's Apple Development identity of the team (the one whose certificate OU is G7Z5T23RVC), and it must meet that
# requirement (codesign --verify -R) before the command runs.
# A team-signed stand-in opens the engine's socket to whoever runs it: it lives in a private folder (mktemp -d, 0700)
# erased when this script exits, whatever the command's outcome (QUIT included), and is never kept, committed nor filed
# as proof. A helper killed outright (SIGKILL) cannot erase it: its folder records the helper's pid and start time
# (owner), and the next helper sweeps this user's stand-in folders whose owner is gone, once no program of the folder
# runs any more.
# The command gets TEAM_STANDIN (the stand-in's executable: it runs its arguments as its child, see launcher-app.swift)
# and TEAM_STANDIN_APP (the bundle).
#   --under       the command runs as the stand-in's child (TEAM_STANDIN_UNDER=1), as lab runs under the private app:
#                 everything it starts descends from the stand-in, so the engine admits it in cmuxOnly. A stop signal
#                 (INT, TERM, HUP) sent to this script goes on to the command through the stand-in, which waits for it:
#                 the command's own cleanup still runs under the stand-in, and the folder is erased after it.
#                 INT goes on as TERM (as INT when this script's caller ignores TERM) and QUIT (^\) as TERM: the
#                 stand-in, a script's background job, starts with INT and QUIT ignored.
#   --yield-open  also probe/yield-open.swift built into a bundle with the same identifier, signed and checked the same
#                 way, in the same folder (TEAM_STANDIN_YIELD_APP): opened by `open`, its parent is launchd, so only its
#                 own signature admits it, as the private app that opens the terminal. Unregistered from LaunchServices
#                 before the folder is erased.
#
# Usage: scripts/treelab/probe/team-standin.sh [--identifier <id>] [--under] [--yield-open] -- <command> [arguments...]
# Exits with the command's code; 2 on bad usage or when the keychain holds no Apple Development identity of the team
# (nothing is built, signed nor run); 1 when a stand-in cannot be built, signed or verified.
# Test seams, for scripts/treelab/test-app-access-check.sh only: TEAM_STANDIN_TEST_IDENTITIES=<file> is read instead of
# `security find-identity -v -p codesigning`; TEAM_STANDIN_TEST_ADHOC=1 signs ad hoc and checks the identifier only (an
# ad hoc stand-in is refused by the engine, so this seam opens nothing).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEAM="G7Z5T23RVC"
IDENTIFIER="dev.treelab.app"
UNDER="" YIELD=""
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

usage() {
  echo "error: $*" >&2
  echo "usage: $(basename "$0") [--identifier <id>] [--under] [--yield-open] -- <command> [arguments...]" >&2
  exit 2
}
while [[ $# -gt 0 ]]; do
  case "$1" in
    --identifier) IDENTIFIER="${2:-}"; shift 2 || usage "--identifier needs a value" ;;
    --under) UNDER=yes; shift ;;
    --yield-open) YIELD=yes; shift ;;
    -h|--help) awk 'NR == 1 {next} /^#/ {sub(/^# ?/, ""); print; next} {exit}' "$0"; exit 0 ;;
    --) shift; break ;;
    *) usage "unknown argument $1" ;;
  esac
done
[[ $# -gt 0 ]] || usage "name the command to run after --"
# The identifier goes into a requirement: letters, digits, dots and dashes only, so it can never add a clause.
[[ "$IDENTIFIER" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || usage "the identifier '$IDENTIFIER' holds a character outside [A-Za-z0-9.-]"

fail() { echo "FAIL: team stand-in: $*" >&2; exit 1; }

if [[ "${TEAM_STANDIN_TEST_ADHOC:-}" == "1" ]]; then
  SIGNER="-"
  REQUIREMENT="identifier \"$IDENTIFIER\""
else
  REQUIREMENT="anchor apple generic and identifier \"$IDENTIFIER\" and certificate leaf[subject.OU] = \"$TEAM\""
  # The SHA-1 of the Apple Development identity whose certificate names the team as its organizational unit.
  SIGNER="$(python3 -I - "$TEAM" "${TEAM_STANDIN_TEST_IDENTITIES:-}" <<'PY'
import re, subprocess, sys
team, listing = sys.argv[1], sys.argv[2]
if listing:
    with open(listing) as handle:
        text = handle.read()
else:
    text = subprocess.run(["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"],
                          capture_output=True, text=True).stdout
for sha1, name in re.findall(r'^\s*\d+\)\s+([0-9A-F]{40})\s+"(Apple Development: [^"]*)"', text, re.M):
    pems = subprocess.run(["/usr/bin/security", "find-certificate", "-a", "-Z", "-p", "-c", name],
                          capture_output=True, text=True).stdout
    for block in pems.split("SHA-1 hash: ")[1:]:
        if not block.startswith(sha1) or "-----BEGIN" not in block:
            continue
        subject = subprocess.run(["/usr/bin/openssl", "x509", "-noout", "-subject", "-nameopt", "RFC2253"],
                                 input=block[block.index("-----BEGIN"):], capture_output=True, text=True).stdout
        if team in [unit.strip() for unit in re.findall(r'OU=([^,/]+)', subject)]:
            print(sha1)
            sys.exit(0)
PY
)" || true
  if [[ -z "$SIGNER" ]]; then
    echo "FAIL: team stand-in: the keychain holds no Apple Development identity of team $TEAM" \
      "(security find-identity -v -p codesigning); add the team's development certificate in Xcode > Settings > Accounts" >&2
    exit 2
  fi
fi

started() { LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null | sed 's/^ *//; s/ *$//'; }
for left in "${TMPDIR:-/tmp}"/team-standin.*; do
  [[ -d "$left" && ! -L "$left" && -O "$left" && -f "$left/owner" ]] || continue
  owner="" since=""
  read -r owner since <"$left/owner" 2>/dev/null || true   # another helper may sweep it meanwhile
  [[ "$owner" =~ ^[0-9]+$ ]] || continue
  if kill -0 "$owner" 2>/dev/null && [[ "$(started "$owner")" == "$since" ]]; then continue; fi
  # Its stand-in still runs: erased once it ends. No `ps | grep -q` here: under pipefail, grep leaving at the first
  # match kills ps (SIGPIPE) and the test reads false; no list of processes, no sweep.
  running="$(ps -axo comm=)" || continue
  # Known by its folder's name: macOS's TMPDIR ends with "/", so the stand-in's path may hold "//" where this one does not.
  if [[ "$running" == *"/${left##*/}/"* ]]; then continue; fi
  if [[ -d "$left/yield-open.app" ]]; then "$LSREGISTER" -u "$left/yield-open.app" >/dev/null 2>&1 || true; fi
  rm -rf "$left"
done

DIR="$(mktemp -d "${TMPDIR:-/tmp}/team-standin.XXXXXX")"
YIELD_APP=""
erase() {
  if [[ -n "$YIELD_APP" ]]; then "$LSREGISTER" -u "$YIELD_APP" >/dev/null 2>&1 || true; fi
  rm -rf "$DIR"
}
trap erase EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 131' QUIT
[[ "$(stat -f %Lp "$DIR")" == "700" && "$(stat -f %u "$DIR")" == "$(id -u)" ]] || fail "$DIR is not a private folder"
echo "$$ $(started $$)" >"$DIR/owner"

# bundle <app> <name> <source>: the bundle <app> running <source> as <name>, signed with the identifier and checked
# against the requirement.
bundle() {
  local app="$1" name="$2" source="$3"
  mkdir -p "$app/Contents/MacOS"
  env -i HOME="$HOME" PATH="/usr/bin:/bin" xcrun swiftc -O "$source" -o "$app/Contents/MacOS/$name" \
    >"$DIR/build.log" 2>&1 || fail "cannot build $(basename "$source") ($(head -3 "$DIR/build.log"))"
  cat >"$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$IDENTIFIER</string>
  <key>CFBundleExecutable</key><string>$name</string>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
  /usr/bin/codesign --force --timestamp=none --sign "$SIGNER" --identifier "$IDENTIFIER" "$app" >"$DIR/sign.log" 2>&1 \
    || fail "cannot sign the $name stand-in ($(head -2 "$DIR/sign.log"))"
  /usr/bin/codesign --verify --strict -R="$REQUIREMENT" "$app" >"$DIR/verify.log" 2>&1 \
    || fail "the signed $name stand-in does not meet: $REQUIREMENT ($(head -2 "$DIR/verify.log"))"
}
APP="$DIR/launcher-$IDENTIFIER.app"
bundle "$APP" launcher-app "$HERE/launcher-app.swift"
export TEAM_STANDIN="$APP/Contents/MacOS/launcher-app" TEAM_STANDIN_APP="$APP"
if [[ -n "$YIELD" ]]; then
  YIELD_APP="$DIR/yield-open.app"
  bundle "$YIELD_APP" yield-open "$HERE/yield-open.swift"
  export TEAM_STANDIN_YIELD_APP="$YIELD_APP"
fi

rc=0
if [[ -z "$UNDER" ]]; then
  "$@" || rc=$?
  exit "$rc"
fi
# Under the stand-in. Started in the background so that a stop signal sent to this script runs its trap at once (a
# foreground child would hold it back until the end) and goes on to the stand-in, which passes it to the command; the
# command keeps this script's standard input (a background job would get /dev/null).
# The traps that pass a stop on are set before the stand-in starts: one that arrives before its pid is known is passed
# on as soon as it is.
child="" stopped="" early=""
forward() { # <signal>: INT goes on as TERM, which the stand-in cannot ignore at any instant (started in the background,
  # it ignores INT until its own handler is set, and an INT sent meanwhile is lost); unless this script's caller ignores
  # TERM (kept ignored down to the command): INT then goes on as such.
  local stop="$1"
  if [[ "$stop" == INT && -n "$term_handled" ]]; then stop=TERM; fi
  stopped=yes
  if [[ -n "$child" ]]; then kill "-$stop" "$child" 2>/dev/null || true; else early="$stop"; fi
}
trap "forward TERM" TERM
# Bash 3.2 prints nothing for a TERM ignored on entry, bash 4+ prints its empty action: only this trap counts.
term_handled=""; [[ "$(trap -p TERM)" == *"forward TERM"* ]] && term_handled=yes
# shellcheck disable=SC2064 # the signal's name is meant to expand now
for stop in INT HUP; do trap "forward $stop" "$stop"; done
trap "forward TERM" QUIT
TEAM_STANDIN_UNDER=1 "$TEAM_STANDIN" "$@" <&0 &
child=$!
if [[ -n "$early" ]]; then kill "-$early" "$child" 2>/dev/null || true; fi
wait "$child" || rc=$?
# A trapped signal ends the wait, not the stand-in: wait again for the stand-in's own code, which bash keeps until it
# is read, even when the stand-in already ended. Once it was read, bash 4+ answers 127 with a message (not a child, in
# the shell's language): the code already in rc is then the stand-in's; wait prints nothing when it gives a real code.
while [[ -n "$stopped" ]]; do
  stopped="" again=0
  wait "$child" 2>"$DIR/wait.err" || again=$?
  if [[ "$again" != 127 || ! -s "$DIR/wait.err" ]]; then rc="$again"; fi
done
exit "$rc"
