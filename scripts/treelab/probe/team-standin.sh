#!/usr/bin/env bash
# Makes a stand-in for Treelab's private app signed by the team, runs one command while it exists, then erases it.
# The engine admits the private app only when team G7Z5T23RVC signed it (Apple's anchor, the app's identifier and the
# team in the leaf certificate): the repository's tools play the app with this stand-in. It is probe/launcher-app.swift
# built into a .app bundle whose identifier is --identifier (default dev.treelab.app), signed without a timestamp by the
# keychain's Apple Development identity of the team (the one whose certificate OU is G7Z5T23RVC), and it must meet that
# requirement (codesign --verify -R) before the command runs.
# A team-signed stand-in opens the engine's socket to whoever runs it: it lives in a private folder (mktemp -d, 0700)
# erased when this script exits, whatever the command's outcome, and is never kept, committed nor filed as proof.
# The command gets TEAM_STANDIN (the stand-in's executable: it runs its arguments as its child, see launcher-app.swift)
# and TEAM_STANDIN_APP (the bundle).
#
# Usage: scripts/treelab/probe/team-standin.sh [--identifier <id>] -- <command> [arguments...]
# Exits with the command's code; 2 on bad usage or when the keychain holds no Apple Development identity of the team
# (nothing is built, signed nor run); 1 when the stand-in cannot be built, signed or verified.
# Test seams, for scripts/treelab/test-app-access-check.sh only: TEAM_STANDIN_TEST_IDENTITIES=<file> is read instead of
# `security find-identity -v -p codesigning`; TEAM_STANDIN_TEST_ADHOC=1 signs ad hoc and checks the identifier only (an
# ad hoc stand-in is refused by the engine, so this seam opens nothing).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEAM="G7Z5T23RVC"
IDENTIFIER="dev.treelab.app"

usage() { echo "error: $*" >&2; echo "usage: $(basename "$0") [--identifier <id>] -- <command> [arguments...]" >&2; exit 2; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --identifier) IDENTIFIER="${2:-}"; shift 2 || usage "--identifier needs a value" ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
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

DIR="$(mktemp -d "${TMPDIR:-/tmp}/team-standin.XXXXXX")"
trap 'rm -rf "$DIR"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
[[ "$(stat -f %Lp "$DIR")" == "700" && "$(stat -f %u "$DIR")" == "$(id -u)" ]] || fail "$DIR is not a private folder"

APP="$DIR/launcher-$IDENTIFIER.app"
mkdir -p "$APP/Contents/MacOS"
env -i HOME="$HOME" PATH="/usr/bin:/bin" xcrun swiftc -O "$HERE/launcher-app.swift" -o "$APP/Contents/MacOS/launcher-app" \
  >"$DIR/build.log" 2>&1 || fail "cannot build launcher-app.swift ($(head -3 "$DIR/build.log"))"
cat >"$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$IDENTIFIER</string>
  <key>CFBundleExecutable</key><string>launcher-app</string>
  <key>CFBundleName</key><string>launcher-app</string>
  <key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
/usr/bin/codesign --force --timestamp=none --sign "$SIGNER" --identifier "$IDENTIFIER" "$APP" >"$DIR/sign.log" 2>&1 \
  || fail "cannot sign the stand-in ($(head -2 "$DIR/sign.log"))"
/usr/bin/codesign --verify --strict -R="$REQUIREMENT" "$APP" >"$DIR/verify.log" 2>&1 \
  || fail "the signed stand-in does not meet: $REQUIREMENT ($(head -2 "$DIR/verify.log"))"

rc=0
TEAM_STANDIN="$APP/Contents/MacOS/launcher-app" TEAM_STANDIN_APP="$APP" "$@" || rc=$?
exit "$rc"
