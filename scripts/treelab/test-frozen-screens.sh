#!/usr/bin/env bash
# Tests scripts/treelab/frozen-screens.py on a throwaway checkout: each frozen screen is counted from its own
# names only, a theme file counts by its file name, build folders and the script's own files are skipped, --zero
# exits 0 only for a screen with no reference left, --show and --zero are not combined, and an unknown screen is
# refused.
# Usage: scripts/treelab/test-frozen-screens.sh   (exit 0 = all pass)
set -euo pipefail

SCRIPT="${FROZEN_SCREENS_SCRIPT:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/frozen-screens.py}" # override: red check
WORK="$(mktemp -d "${TMPDIR:-/tmp}/treelab-frozen-screens-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

failures=0
pass() { echo "ok: $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
run() { # run <args…>: output in $WORK/out, exit code in $rc
  rc=0
  python3 -I "$SCRIPT" --root "$WORK/repo" "$@" >"$WORK/out" 2>&1 || rc=$?
}
line() { grep -E "^SCREEN=$1 " "$WORK/out" || true; }

# A throwaway checkout: two Appearance references in two files and a forgotten theme file (its content names
# nothing), one Feed reference, a Ginkgo one in a comment, names prefixed by another word (isTreelabFeedPresented,
# openTreelabGinkgo, makeTreelabAccountCenter) and a Feed model name (choiceDigit) that count, and decoys that must
# not count (a build folder, the harness's own files, a Ghostty terminal theme, a theme file in a build folder,
# upstream's feedback names).
R="$WORK/repo"
mkdir -p "$R/Packages/macOS/TreelabLanes/Sources/UI" "$R/Packages/macOS/TreelabLanes/.build/debug" "$R/Sources" \
         "$R/scripts/treelab" "$R/build/treelab" "$R/docs" "$R/Packages/macOS/TreelabLanes/Examples"
echo '{"format": 1, "id": "exemple.oubli"}' >"$R/Packages/macOS/TreelabLanes/Examples/oubli.treelabtheme"
echo '{"format": 1}' >"$R/build/treelab/copie.treelabtheme"
cat >"$R/Packages/macOS/TreelabLanes/Sources/UI/Settings.swift" <<'SWIFT'
struct AppearanceSettingsSection {}
let picker = ThemePicker()
SWIFT
echo 'let key = "treelab.theme.install.title"' >"$R/Sources/AppDelegate.swift"
echo 'let feed = TreelabFeedView()' >>"$R/Sources/AppDelegate.swift"
echo '// GinkgoModel listens here; the word Ginkgo alone does not count.' >"$R/Sources/Other.swift"
echo 'ThemePicker()' >"$R/Packages/macOS/TreelabLanes/.build/debug/Generated.swift"
echo 'ThemePicker()' >"$R/build/treelab/Copy.swift"
echo 'ThemePicker() TreelabFeedView' >"$R/scripts/treelab/frozen-screens.py"
echo 'ThemePicker() TreelabFeedView' >"$R/scripts/treelab/test-frozen-screens.sh"
echo 'ThemePicker() in a document' >"$R/docs/notes.md"
echo 'struct ThemePickerRow {} // upstream cmux, not Treelab' >"$R/Sources/Upstream.swift"
echo 'theme = "Treelab Dark"' >"$R/Sources/GhosttyThemes.swift"
cat >>"$R/Sources/Upstream.swift" <<'SWIFT'
struct TreelabFeedbackBridgeTests {} // upstream feedback, not the Feed
let treelabFeedbackURL = ""
SWIFT
cat >"$R/Sources/Prefixed.swift" <<'SWIFT'
private var isTreelabFeedPresented: Bool { false }
func openTreelabGinkgo() {}
let digit = LanesModel.choiceDigit("1", keyCode: 18, withModifiers: false)
let center = makeTreelabAccountCenter()
SWIFT
# A git checkout like the real one: build folders ignored, one file committed and the others new (untracked).
printf '.build/\nbuild/\nDerivedData/\n' >"$R/.gitignore"
git -C "$R" init -q
git -C "$R" add Sources/AppDelegate.swift
git -C "$R" -c user.name=test -c user.email=test@invalid commit -q -m base

run
if [[ "$rc" == "0" ]]; then pass "a plain count exits 0"; else fail "a plain count exited $rc: $(cat "$WORK/out")"; fi
if [[ "$(line apparence)" == "SCREEN=apparence REFS=4 FILES=3" ]]; then
  pass "Appearance: 3 references in 2 files and a theme file by its name, decoys skipped"
else
  fail "Appearance line: '$(line apparence)'"
fi
if [[ "$(line file)" == "SCREEN=file REFS=3 FILES=2" ]]; then
  pass "Feed counted apart, prefixed and model names included, upstream feedback skipped"
else
  fail "Feed line: '$(line file)'"
fi
if [[ "$(line ginkgo)" == "SCREEN=ginkgo REFS=2 FILES=2" ]]; then pass "a comment and a prefixed name count"; else fail "Ginkgo line: '$(line ginkgo)'"; fi
if [[ "$(line compte)" == "SCREEN=compte REFS=1 FILES=1" ]]; then pass "a prefixed account name counts"; else fail "compte line: '$(line compte)'"; fi
for screen in accueil confidentialite; do
  if [[ "$(line "$screen")" == "SCREEN=$screen REFS=0 FILES=0" ]]; then pass "$screen at 0"; else fail "$screen line: '$(line "$screen")'"; fi
done
if grep -q "Packages/macOS/TreelabLanes/Sources/UI/Settings.swift: 2" "$WORK/out"; then
  pass "files are listed with their count"
else
  fail "no file list in: $(cat "$WORK/out")"
fi

# Ginkgo's settings stay in Privacy and the welcome until those screens go (lot 04, Alex's choice of 2026-12-01):
# their names count under confidentialite and accueil, never under ginkgo, so Ginkgo can reach 0 without losing them.
# One name per line, so each exclusion is checked alone; near misses (a voice name that starts like a setting) stay
# under ginkgo.
cat >"$R/Sources/GinkgoSettings.swift" <<'SWIFT'
let listen = GinkgoListening.standard
let speak: GinkgoSpeech = .always
var prefs = GinkgoPreferences()
struct GinkgoSettingsV11Tests {}
case .ginkgoSettings: break
case ginkgoStatus
func ginkgoValues() {}
func ginkgoSettingsWritten() {}
private func ginkgoText() -> String
let read = AccountContract.ginkgo(from: output)
let mode = model.ginkgo.listen
let quiet = account.ginkgo.quiet
let setting = LabGinkgoSetting.listen(mode)
await perform(.setGinkgo(setting))
private struct GinkgoStep {}
let title = "treelab.welcome.ginkgo.title"
var welcomeGinkgoTitle: String
let detail = text.welcomeOverviewGinkgoDetail
GinkgoVoiceScreen(model: voice)
struct GinkgoListeningView {}
let voice = account.ginkgoVoice
let heard = viewmodel.ginkgo
let key = "treelab.ginkgo.title"
SWIFT
run
if [[ "$(line ginkgo)" == "SCREEN=ginkgo REFS=7 FILES=3" ]]; then
  pass "Ginkgo's voice names and near misses count, its settings do not"
else
  fail "Ginkgo line with settings: '$(line ginkgo)'"
fi
if [[ "$(line confidentialite)" == "SCREEN=confidentialite REFS=14 FILES=1" ]]; then
  pass "Ginkgo's settings, their reading and writing count under Privacy"
else
  fail "confidentialite line with settings: '$(line confidentialite)'"
fi
if [[ "$(line accueil)" == "SCREEN=accueil REFS=4 FILES=1" ]]; then
  pass "the welcome's Ginkgo step, keys and texts count under the welcome"
else
  fail "accueil line with settings: '$(line accueil)'"
fi
shown() { # shown <screen>: the line numbers of Sources/GinkgoSettings.swift that --show <screen> names
  run --show "$1"; sed -n 's#^Sources/GinkgoSettings.swift:\([0-9]*\):.*#\1#p' "$WORK/out" | tr '\n' ' '
}
for expected in "ginkgo:19 20 21 22 23 " "confidentialite:1 2 3 4 5 6 7 8 9 10 11 12 13 14 " "accueil:15 16 17 18 "; do
  screen="${expected%%:*}"; got="$(shown "$screen")"
  if [[ "$got" == "${expected#*:}" ]]; then pass "--show $screen names exactly its lines"; else fail "--show $screen: '$got'"; fi
done
rm "$R/Sources/GinkgoSettings.swift"

# The terminal kept after the six screens go (lot 04): the lanes' banner, status dots and row indicators, their Dorée
# palette and the lanes' text keys count under no screen, so the six zeros never ask to remove them; the last
# screens' own names (the welcome, the account entry, Privacy's keys) still count, each under its own screen.
cat >"$R/Sources/KeptTerminal.swift" <<'SWIFT'
struct LaneBanner: View {}
let dots = StatusIndicators(lane: lane)
let row = TreelabRowIndicatorsView(snapshot: snapshot)
let glyph = StatusGlyph.waiting
let gold = DoreePalette.dark
let waiting = "treelab.lanes.status.waiting"
let count = "treelab.lanes.count.working"
let off = "treelab.lanes.status.offCounter"
SWIFT
cat >"$R/Sources/LastScreens.swift" <<'SWIFT'
TreelabWelcomeView(center: center)
AccountBarEntry(center: center)
let title = "treelab.privacy.title"
SWIFT
kept_in() { # kept_in <screen>: the KeptTerminal.swift lines that --show <screen> names
  run --show "$1"; sed -n 's#^Sources/KeptTerminal.swift:\([0-9]*\):.*#\1#p' "$WORK/out" | tr '\n' ' '
}
for screen in apparence file ginkgo accueil compte confidentialite; do
  got="$(kept_in "$screen")"
  if [[ -z "$got" ]]; then pass "the kept terminal counts under no $screen"; else fail "$screen counts kept lines: $got"; fi
done
for expected in "accueil:1" "compte:2" "confidentialite:3"; do
  screen="${expected%%:*}"; run --show "$screen"
  if grep -q "^Sources/LastScreens.swift:${expected#*:}: " "$WORK/out"; then
    pass "the last screens' own name still counts under $screen"
  else
    fail "$screen misses Sources/LastScreens.swift:${expected#*:}: $(cat "$WORK/out")"
  fi
done
rm "$R/Sources/KeptTerminal.swift" "$R/Sources/LastScreens.swift"

run --zero apparence
if [[ "$rc" == "1" ]]; then pass "--zero exits 1 while references remain"; else fail "--zero apparence exited $rc"; fi
if grep -q "^ZERO=no apparence" "$WORK/out"; then pass "--zero names what is left"; else fail "no ZERO=no line: $(cat "$WORK/out")"; fi

run --zero accueil --zero confidentialite
if [[ "$rc" == "0" ]] && grep -q "^ZERO=yes accueil confidentialite$" "$WORK/out"; then
  pass "--zero exits 0 for screens already gone"
else
  fail "--zero accueil confidentialite exited $rc: $(cat "$WORK/out")"
fi

run --show apparence
if [[ "$rc" == "0" ]] && grep -q "^Packages/macOS/TreelabLanes/Sources/UI/Settings.swift:2: let picker = ThemePicker()$" "$WORK/out"; then
  pass "--show prints each reference with its line"
else
  fail "--show apparence: rc $rc, $(cat "$WORK/out")"
fi

if grep -q "^Packages/macOS/TreelabLanes/Examples/oubli.treelabtheme:0: (theme file)$" "$WORK/out"; then
  pass "--show names a theme file by its path"
else
  fail "--show apparence lists no theme file: $(cat "$WORK/out")"
fi

run --show file
if [[ "$rc" == "0" ]] && grep -q "^Sources/Prefixed.swift:1: private var isTreelabFeedPresented" "$WORK/out" \
   && grep -q "^Sources/Prefixed.swift:3: let digit = LanesModel.choiceDigit" "$WORK/out" \
   && ! grep -q "^Sources/Upstream.swift:" "$WORK/out"; then
  pass "--show file names the prefixed and model names, never upstream's feedback"
else
  fail "--show file: rc $rc, $(cat "$WORK/out")"
fi

# --show counts one screen only: combined with --zero it would answer for another screen than the one asked.
run --show apparence --zero file
if [[ "$rc" == "2" ]]; then pass "--show with --zero is refused"; else fail "--show apparence --zero file exited $rc"; fi

run --zero theme
if [[ "$rc" == "2" ]] && grep -qi "unknown screen" "$WORK/out"; then pass "an unknown screen is refused"; else fail "--zero theme exited $rc"; fi

if ((failures > 0)); then echo "FAILED: $failures" >&2; exit 1; fi
echo "PASS: frozen-screens"
