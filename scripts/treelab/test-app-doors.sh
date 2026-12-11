#!/usr/bin/env bash
# Tests scripts/treelab/app-doors.py on throwaway app bundles (nothing is built, launched or registered):
#   A. "close" removes every door of the app's own Info.plist and every .sdef and extension point, keeps every other key and file
#      and the plist's format (XML or binary); a second pass changes nothing;
#   B. "check" passes on the closed app, and refuses it as soon as one door is put back, whichever it is and
#      wherever it is in the bundle (nested app, extension), naming it;
#   C. an app without Info.plist, or with an unreadable one, is an error, never a pass;
#   D. build.sh closes the doors and check-identity.sh checks them.
# Usage: scripts/treelab/test-app-doors.sh   (exit 0 = all pass)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${APP_DOORS_SCRIPT:-$HERE/app-doors.py}"   # override: red check
WORK="$(mktemp -d "${TMPDIR:-/tmp}/treelab-doors-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

failures=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
doors() { python3 -I "$SCRIPT" "$@" >"$WORK/out" 2>&1; }

# make_app <app> <xml|binary>: an app with every door upstream cmux declares, and innocent neighbours.
make_app() {
  python3 -I - "$1" "$2" <<'PY'
import os, plistlib, sys
app, kind = sys.argv[1:]
fmt = plistlib.FMT_BINARY if kind == "binary" else plistlib.FMT_XML

def write(rel, data):
    path = os.path.join(app, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as handle:
        plistlib.dump(data, handle, fmt=fmt, sort_keys=False)

write("Contents/Info.plist", {
    "CFBundleIdentifier": "sh.treelab.app",
    "NSServices": [{"NSMessage": "openTab", "NSSendTypes": ["public.plain-text"]}],
    "CFBundleURLTypes": [{"CFBundleURLSchemes": ["http", "https"]}, {"CFBundleURLSchemes": ["ssh"]}],
    "CFBundleDocumentTypes": [{"LSItemContentTypes": ["public.folder"]}],
    "NSAppleScriptEnabled": True,
    "OSAScriptingDefinition": "cmux.sdef",
    "NSAppleEventsUsageDescription": "A program would like to use AppleScript.",
    "UTExportedTypeDeclarations": [{"UTTypeIdentifier": "com.cmux.surface-resource"}],
})
write("Contents/Library/Helper.app/Contents/Info.plist", {"CFBundleIdentifier": "sh.treelab.helper"})
write("Contents/Resources/en.lproj/Localizable.strings", {"quit": "Quit"})
with open(os.path.join(app, "Contents/Resources/cmux.sdef"), "w", encoding="utf-8") as handle:
    handle.write("<dictionary/>\n")
write("Contents/Extensions/com.cmuxterm.app.cmux.sidebar.appextensionpoint",
      {"com.cmuxterm.app.cmux.sidebar": {"EXExtensionPointIsPublic": True}})
PY
}

copies=0
# copy_of <app>: sets COPY to a fresh copy of the app.
copy_of() { copies=$((copies + 1)); COPY="$WORK/copy-$copies.app"; ditto "$1" "$COPY"; }

# refused <label> <app> <text the refusal must name>
refused() {
  local rc=0
  doors check "$2" || rc=$?
  if [[ $rc -eq 1 ]] && grep -qF -- "$3" "$WORK/out"; then pass "$1 refused"; else fail "$1: rc $rc, $(cat "$WORK/out")"; fi
}

# errors <label> <close|check> <app>: an error (rc 2), neither a pass nor a refusal.
errors() {
  local rc=0
  doors "$2" "$3" || rc=$?
  # python3 exits 2 on a missing script too: the message must be the tool's own.
  if [[ $rc -eq 2 ]] && grep -q '^error: ' "$WORK/out"; then pass "$1 is an error"; else fail "$1: rc $rc, $(cat "$WORK/out")"; fi
}

# --- A. close
for kind in xml binary; do
  APP="$WORK/$kind.app"
  make_app "$APP" "$kind"
  refused "$kind: untouched upstream app" "$APP" "NSServices"
  if doors close "$APP"; then pass "$kind: close rc 0"; else fail "$kind: close: $(cat "$WORK/out")"; fi
  keys="$(python3 -I -c 'import plistlib,sys; print(" ".join(plistlib.load(open(sys.argv[1], "rb"))))' "$APP/Contents/Info.plist")"
  if [[ "$keys" == "CFBundleIdentifier NSAppleEventsUsageDescription UTExportedTypeDeclarations" ]]; then
    pass "$kind: only the doors are removed"; else fail "$kind: keys left: $keys"; fi
  if [[ ! -e "$APP/Contents/Resources/cmux.sdef" && -z "$(find "$APP" -name '*.appextensionpoint')" && -f "$APP/Contents/Resources/en.lproj/Localizable.strings" ]]; then
    pass "$kind: .sdef and extension point removed, other files kept"; else fail "$kind: files left: $(find "$APP" -type f | tr '\n' ' ')"; fi
  expected="<?xml "; [[ "$kind" != binary ]] || expected="bplist"
  if [[ "$(head -c 6 "$APP/Contents/Info.plist")" == "$expected" ]]; then pass "$kind: format kept"; else fail "$kind: format changed"; fi
  before="$(shasum "$APP/Contents/Info.plist")"
  doors close "$APP" || fail "$kind: second close: $(cat "$WORK/out")"
  if [[ "$(shasum "$APP/Contents/Info.plist")" == "$before" ]]; then pass "$kind: second pass changes nothing"; else fail "$kind: second pass rewrote"; fi
  if doors check "$APP"; then pass "$kind: closed app passes"; else fail "$kind: closed app refused: $(cat "$WORK/out")"; fi
done

# --- B. every door put back, one at a time
CLOSED="$WORK/xml.app"
HELPER=Contents/Library/Helper.app/Contents/Info.plist
put_back() { # <key> <xml value>: in the app's own Info.plist, then in a nested bundle's
  local where
  for where in Contents/Info.plist "$HELPER"; do
    copy_of "$CLOSED"
    plutil -replace "$1" -xml "$2" "$COPY/$where"
    refused "$1 in $where" "$COPY" "$where: $1"
  done
}
put_back NSServices '<array><dict><key>NSMessage</key><string>openTab</string></dict></array>'
put_back CFBundleURLTypes '<array><dict><key>CFBundleURLSchemes</key><array><string>treelab</string></array></dict></array>'
put_back CFBundleDocumentTypes '<array><dict><key>CFBundleTypeName</key><string>Folder</string></dict></array>'
put_back NSAppleScriptEnabled '<true/>'
put_back OSAScriptingDefinition '<string>cmux.sdef</string>'
put_back NSUserActivityTypes '<array><string>x</string></array>'
put_back NSExtension '<dict><key>NSExtensionPointIdentifier</key><string>com.apple.share-services</string></dict>'
put_back EXAppExtensionAttributes '<dict><key>EXExtensionPointIdentifier</key><string>x</string></dict>'
# CFBundle reads a key with a platform suffix as the key itself.
put_back NSServices-macos '<array/>'
for item in Contents/Resources/Other.SDEF Contents/PlugIns/Share.appex Contents/Resources/Metadata.appintents \
  Contents/Extensions/x.sidebar.appextensionpoint; do
  copy_of "$CLOSED"
  mkdir -p "$COPY/$(dirname "$item")"
  if [[ "$item" == *.SDEF ]]; then echo x > "$COPY/$item"; else mkdir "$COPY/$item"; fi
  refused "$item" "$COPY" "$item"
done
# Every door is listed at once, not the first only.
make_app "$WORK/open.app" xml
refused "untouched app (last door)" "$WORK/open.app" "Contents/Resources/cmux.sdef"
if grep -q 'CFBundleURLTypes' "$WORK/out"; then pass "every door is listed"; else fail "only some doors listed: $(cat "$WORK/out")"; fi

# --- C. errors are never a pass
copy_of "$CLOSED"; echo garbage > "$COPY/Contents/Info.plist"
for action in close check; do
  errors "$action: no app bundle" "$action" "$WORK/missing.app"
  errors "$action: unreadable Info.plist" "$action" "$COPY"
done
copy_of "$CLOSED"; echo garbage > "$COPY/$HELPER"
errors "check: unreadable nested Info.plist" check "$COPY"

# --- D. wired to the build and to the delivery check
wired() { # <script> <action>
  if grep -qE "^python3 -I .*app-doors\\.py\" $2 \"\\\$APP\"" "$HERE/$1"; then pass "$1 runs app-doors.py $2"; else fail "$1 does not run app-doors.py $2"; fi
}
wired build.sh close
wired check-identity.sh check
# The upstream-named copy Xcode builds first keeps its doors: macOS must forget it.
if grep -qE '^"\$LSREGISTER" -u "\$BUILT_APP"' "$HERE/build.sh"; then pass "build.sh unregisters Xcode's copy"; else fail "build.sh leaves Xcode's copy registered"; fi

((failures == 0)) || { echo "FAILED: $failures" >&2; exit 1; }
echo "PASS: app-doors.py"
