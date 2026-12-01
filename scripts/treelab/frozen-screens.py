#!/usr/bin/env python3
"""Counts what is left of the six consumer screens frozen in the engine (lane retrait-ecrans).

Since 2026-11-30 the fork is the engine only (the terminal); its consumer screens leave it one by one, each when the
private Treelab app delivers its replacement. A reference is a line of a text file that names a screen's own types,
views, demo options or text keys; comments count too. A screen's own files (theme files) count once each by their
name, shown as <path>:0: (theme file). Scanned folders: Sources, Packages/macOS, CLI, Resources,
cmuxTests and scripts, tracked and new files alike (git grep --untracked); ignored folders (.build, build,
DerivedData) and this script's own files are skipped.

Usage: scripts/treelab/frozen-screens.py [--root DIR] [--zero SCREEN]... [--show SCREEN]
  (no option)   one line per screen, SCREEN=<name> REFS=<lines> FILES=<files>, then its files with their count.
  --zero S      exits 1 while screen S still has a reference (ZERO=no <screens>), 0 once every one given is gone
                (ZERO=yes <screens>).
  --show S      prints every reference of S as <path>:<line>: <text> (not combined with --zero).
Screens: apparence, file, ginkgo, accueil, compte, confidentialite. Exit 2: unknown screen, bad option or a git error.
"""
import argparse
import subprocess
import sys
from pathlib import Path

SCANNED = ("Sources", "Packages/macOS", "CLI", "Resources", "cmuxTests", "scripts")
OWN_FILES = ("scripts/treelab/frozen-screens.py", "scripts/treelab/test-frozen-screens.sh")

# Each screen's own names (Perl regular expressions): types and views, app hooks, demo launch options, text keys of
# the Treelab catalogue. A Treelab type name counts inside a longer name too (isTreelabFeedPresented,
# openTreelabGinkgo), except upstream's feedback names (TreelabFeedbackBridge).
SCREENS = {
    "apparence": [
        r"\bTreelabTheme(?:Center|Tests)?\b", r"treelabtheme", r"\bThemePicker\b", r"\bThemeInstallCard\b",
        r"\bThemeText\b", r"\bThemeChoice(?:Store)?\b", r"\bThemeLibrary\b", r"\bThemeReader\b", r"\bThemeResolver\b",
        r"\bThemeModeChoice\b", r"\bThemeWindowFollower\b", r"\bAppearanceSettingsSection\b",
        r"TreelabAccountDemoTheme", r"treelab\.theme\.", r"treelab\.appearance\.", r"treelab\.settings\.appearance",
    ],
    "file": [
        r"\w*TreelabFeed(?!back)\w*", r"\btreelabFeed(?!back)\w*", r"\bFeed(?:QueueColumn|RequestDetail|SideColumn)\b",
        r"\bisFeedPresented\b", r"\bopenFeed\b", r"\brequestFeed\b", r"\bLaneCounterCard\b", r"treelab\.feed\.",
        r"treelab\.lanes\.counter", r"treelab\.lanes\.kind\.",
        # The Feed's model: keys 1-9, selection, question, answers, relaunch and opening.
        r"\bchoiceDigit\b", r"\bpressDigit\b", r"\bselectedRequest(?:ID)?\b", r"\bLabQuestion(?:ID)?\b",
        r"\bLanesNotice\b", r"\bRequestKind\b", r"\bsetOpenInApp\b", r"\brelaunchAll\b", r"\bdraftAnswer\b",
    ],
    # Code names only: the word Ginkgo also appears in other screens' sentences (privacy, welcome). Ginkgo's settings
    # (listening, speech, quiet hours, the OpenAI key) live in Privacy and the welcome and leave with them (lot 04,
    # Alex's choice of 2026-12-01): their names count there, never here.
    "ginkgo": [
        r"\bGinkgo(?!(?:Listening|Speech|Preferences|Step|SettingsV11Tests)\b)[A-Z]\w*", r"\w*TreelabGinkgo\w*",
        r"\btreelabGinkgo\w*", r"\bginkgo(?!(?:Settings|Status|Values|SettingsWritten|Text)\b)[A-Z]\w*",
        r"(?<!\bAccountContract)(?<!\bmodel)(?<!\baccount)(?<!\bwelcome)(?<!\boverview)\.ginkgo\b", r"treelab\.ginkgo\.",
    ],
    "accueil": [
        r"\w*TreelabWelcome\w*", r"\bWelcomeGate\b", r"\bshowWelcome\w*", r"\bshowsWelcomeOnFirstLaunch\b",
        r"treelab\.welcome\.", r"\bGinkgoStep\b", r"\bwelcome(?:Overview)?Ginkgo\w*", r"\b(?:welcome|overview)\.ginkgo\b",
    ],
    "compte": [
        r"\w*TreelabAccount\w*", r"\btreelabAccount\w*", r"\bAccount(?:BarEntry|HUD|Presentation|Text|Model|Contract|"
        r"Notice|Snapshot)\b", r"\bDemoAccountLab\b", r"\bLabAccountValues\b", r"\bTreelabSettingsView\b",
        r"treelab\.account\.", r"treelab\.settings\.",
    ],
    "confidentialite": [
        r"\bPrivacySettingsSection\b", r"\bopenPrivacy\b", r"\bwelcomePrivacy\b", r"\bsettingsPrivacy\w*",
        r"treelab\.privacy\.",
        # Ginkgo's settings and the OpenAI key's presence (`lab app ginkgo`, `lab ginkgo status`), shown in Privacy.
        r"\bGinkgo(?:Listening|Speech|Preferences|SettingsV11Tests)\b",
        r"\bginkgo(?:Settings|Status|Values|SettingsWritten|Text)\b", r"\b(?:AccountContract|model|account)\.ginkgo\b",
        r"\bLabGinkgoSetting\b", r"\bsetGinkgo\b",
    ],
}


# Each screen's own files, counted by their name whatever their content.
OWN_FILE_SUFFIXES = {"apparence": (".treelabtheme",)}


def own_files(root: Path, screen: str) -> list:
    """The files of `screen` named by their suffix under the scanned folders, tracked or new, ignored ones skipped."""
    suffixes = OWN_FILE_SUFFIXES.get(screen, ())
    if not suffixes:
        return []
    command = ["git", "-C", str(root), "ls-files", "--cached", "--others", "--exclude-standard", "--", *SCANNED]
    result = subprocess.run(command, capture_output=True, text=True, errors="replace")
    if result.returncode != 0:
        raise RuntimeError(result.stderr.strip() or f"git ls-files exited {result.returncode}")
    paths = sorted({path for path in result.stdout.splitlines() if path.endswith(suffixes) and (root / path).is_file()})
    return [(path, 0, "(theme file)") for path in paths]


def references(root: Path, screen: str) -> list:
    """The references of `screen` under `root`: a list of (path, line number, line text)."""
    command = ["git", "-C", str(root), "grep", "-n", "-I", "-P", "--untracked", "--no-color"]
    for pattern in SCREENS[screen]:
        command += ["-e", pattern]
    command += ["--", *SCANNED, *(f":(exclude){path}" for path in OWN_FILES)]
    result = subprocess.run(command, capture_output=True, text=True, errors="replace")
    if result.returncode not in (0, 1):  # 1: nothing found
        raise RuntimeError(result.stderr.strip() or f"git grep exited {result.returncode}")
    found = []
    for line in result.stdout.splitlines():
        path, number, text = line.split(":", 2)
        found.append((path, int(number), text.strip()))
    return own_files(root, screen) + found


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[2])
    # --show counts one screen only: combined with --zero it would answer for another screen than the one asked.
    choice = parser.add_mutually_exclusive_group()
    choice.add_argument("--zero", action="append", default=[], metavar="SCREEN")
    choice.add_argument("--show", metavar="SCREEN")
    args = parser.parse_args()
    unknown = [s for s in args.zero + ([args.show] if args.show else []) if s not in SCREENS]
    if unknown:
        print(f"error: unknown screen {', '.join(unknown)} (screens: {', '.join(SCREENS)})", file=sys.stderr)
        return 2

    root = args.root.resolve()
    try:
        found = {name: references(root, name) for name in ([args.show] if args.show else SCREENS)}
    except RuntimeError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2
    if args.show:
        for path, number, line in found[args.show]:
            print(f"{path}:{number}: {line}")
        return 0

    for name, refs in found.items():
        per_file = {}
        for path, _, _ in refs:
            per_file[path] = per_file.get(path, 0) + 1
        print(f"SCREEN={name} REFS={len(refs)} FILES={len(per_file)}")
        for path, count in sorted(per_file.items(), key=lambda item: (-item[1], item[0])):
            print(f"  {path}: {count}")

    if args.zero:
        left = [s for s in args.zero if found[s]]
        if left:
            print(f"ZERO=no {' '.join(left)}")
            return 1
        print(f"ZERO=yes {' '.join(args.zero)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
