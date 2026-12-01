#!/usr/bin/env python3
"""Fixture test for scripts/treelab/check-displayed-folders.py.

Each case builds a small tree (Swift, a translation catalog, resources, an allow list) in one
temporary folder, removed before the test exits, and runs the check on it; the last case runs it on
the base of lot 05 (cc1af23952), taken with `git archive`, which shows the texts that named cmux's
folders before this batch.

  A. a clean tree passes;
  B. a one-line text naming ~/.config/cmux fails, with path:line;
  C. the same text inside withOwnFolders( passes;
  D. a String(localized:defaultValue:) spread over lines, wrapped on its first line, passes;
  E. a multi-line literal returned by a function never passed through the brand fails;
  F. that function passes when one line hands its result to the brand (call or .map);
  G. a wrapper closed before the text, in the same function, does not cover it;
  H. comments (line, doc, trailing, block) and look-alike paths pass;
  I. a key whose French translation alone names a cmux folder fails at its Swift line, unwrapped;
  J. a shipped resource naming a cmux folder fails unless listed in the allow file;
  K. an allowed Swift line passes; a listed line that no longer exists fails;
  L. a URL's `//` inside a multi-line literal is text, not a comment;
  M. a wrapper in a sibling function does not cover its neighbour; a local constant handed to the
     brand in its function passes; a sibling constant of the same name in another function fails;
  N. every cmux folder form is caught (state, cache, Logs and its flat logs, Caches, App Support);
  O. a sibling declaration just above, whose name goes through the brand, does not cover the line;
  P. a name on a wrapper line but outside its parentheses is not covered; P2. upstream data mapped
     through the brand (`.map(…withOwnFolders)`, `.map { $0.mapTexts(…withOwnFolders) }`) is;
  Q. Shared and iOS packages linked by the app are read too;
  R. a trailing comment after a multi-line literal closes is a comment;
  T. the base cc1af23952 fails, naming the reload-config help, the settings alert and Chief's prompt.

Usage: scripts/treelab/test-check-displayed-folders.py   Exit 0 = pass.
"""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
WORK = tempfile.TemporaryDirectory(prefix="displayed-folders-")
CHECK = REPO / "scripts" / "treelab" / "check-displayed-folders.py"
BASE = "cc1af23952"
failures: list[str] = []


def tree(files: dict[str, str]) -> Path:
    root = Path(tempfile.mkdtemp(prefix="case-", dir=WORK.name))
    for rel, text in files.items():
        path = root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
    return root


def run(root: Path) -> tuple[int, str]:
    done = subprocess.run(
        [sys.executable, "-I", str(CHECK), str(root)], capture_output=True, text=True, check=False
    )
    return done.returncode, done.stdout + done.stderr


def expect(name: str, files: dict[str, str] | Path, code: int, *needles: str, absent: tuple[str, ...] = ()) -> None:
    root = files if isinstance(files, Path) else tree(files)
    got, output = run(root)
    problems = []
    if got != code:
        problems.append(f"exit {got}, want {code}")
    problems += [f"missing {n!r}" for n in needles if n not in output]
    problems += [f"unexpected {n!r}" for n in absent if n in output]
    if problems:
        failures.append(f"{name}: {'; '.join(problems)}\n{output}")
    else:
        print(f"ok   {name}")


VIEW = "Packages/macOS/Pkg/Sources/Pkg/View.swift"
CLI = "CLI/Help.swift"
ALLOW = "scripts/treelab/check-displayed-folders.allow"

expect("A clean tree", {VIEW: 'let title = "Settings"\n'}, 0)

expect(
    "B one-line text",
    {VIEW: 'struct V {\n    var body: some View {\n        Text("Files in ~/.config/cmux/sidebars")\n    }\n}\n'},
    1,
    f"{VIEW}:3:",
)

expect(
    "C one-line text through the brand",
    {VIEW: 'struct V {\n    var body: some View {\n'
           '        Text(AppBranding.current.withOwnFolders("Files in ~/.config/cmux/sidebars"))\n    }\n}\n'},
    0,
)

expect(
    "D localized text over lines, wrapped on its first line",
    {VIEW: '''struct V {
    var note: String {
        AppBranding.current.withOwnFolders(String(
            localized: "settings.rules.note",
            defaultValue: "Rules live in ~/.cmuxterm/automations.json (see \\(name)).",
            bundle: .module
        ))
    }
}
'''},
    0,
)

USAGE = '''extension CLI {
    func usage() -> String {
        return """
        Usage: cmux reload-config
        This re-reads ~/.config/cmux/cmux.json, and refreshes terminals.
        """
    }
%s}
'''

expect("E multi-line literal never through the brand", {CLI: USAGE % ""}, 1, f"{CLI}:5:")

expect(
    "F function result handed to the brand",
    {CLI: USAGE % "\n    func show() {\n        print(AppBranding.current.withOwnFolders(usage()))\n    }\n"},
    0,
)

expect(
    "F2 upstream function mapped through the brand",
    {CLI: '''extension CLI {
    func subcommandUsage(_ command: String) -> String? {
        upstreamSubcommandUsage(command).map(AppBranding.current.withOwnFolders)
    }

    fileprivate func upstreamSubcommandUsage(_ command: String) -> String? {
        switch command {
        case "events":
            return """
            Usage: cmux events
              cmux events --cursor-file ~/.cache/cmux/events.seq --reconnect
            """
        default:
            return nil
        }
    }
}
'''},
    0,
)

expect(
    "G wrapper closed before the text",
    {CLI: '''extension CLI {
    func message() -> String {
        let first = AppBranding.current.withOwnFolders(other)
        let second = "See ~/.config/cmux/cmux.json"
        return first + second
    }
}
'''},
    1,
    f"{CLI}:4:",
)

expect(
    "H comments and look-alikes",
    {VIEW: '''// Upstream keeps ~/.config/cmux/cmux.json.
/// Treelab: ~/.local/state/treelab; upstream ~/.cmuxterm.
/* block
   ~/Library/Logs/cmux/hangs
 */
let suffix: String // e.g. ~/.cmuxterm/cursor-hook-sessions.json
let project = ".cmux/cmux.json"
let lookAlike = "~/.config/cmuxfoo and ~/.cmuxterminal"
'''},
    0,
)

CATALOG = "Packages/macOS/Pkg/Sources/Pkg/Resources/Localizable.xcstrings"
catalog = json.dumps({
    "sourceLanguage": "en",
    "strings": {
        "settings.sidebars.subtitle": {
            "localizations": {
                "en": {"stringUnit": {"state": "translated", "value": "Adds your sidebars to the picker."}},
                "fr": {"stringUnit": {"state": "translated", "value": "Ajoute les barres de ~/.config/cmux/sidebars."}},
            }
        },
        "settings.plain": {"localizations": {"fr": {"stringUnit": {"state": "translated", "value": "Réglages"}}}},
    },
})
SUBTITLE = 'struct V {\n    var subtitle: String {\n        %s\n    }\n}\n'
UNWRAPPED = 'String(localized: "settings.sidebars.subtitle", defaultValue: "Adds your sidebars to the picker.")'
expect("I translation-only folder, unwrapped", {VIEW: SUBTITLE % UNWRAPPED, CATALOG: catalog}, 1, f"{VIEW}:3:")
expect(
    "I2 translation-only folder, wrapped",
    {VIEW: SUBTITLE % f"AppBranding.current.withOwnFolders({UNWRAPPED})", CATALOG: catalog},
    0,
)

SKILL = "Resources/en.lproj/skill.md"
SKILL_LINE = "Values live at `~/.config/cmux/env` on the remote machine."
expect("J resource not listed", {SKILL: f"# Skill\n{SKILL_LINE}\n"}, 1, f"{SKILL}:2:")
expect(
    "J2 resource listed",
    {SKILL: f"# Skill\n{SKILL_LINE}\n", ALLOW: f"# Cloud machine path.\n{SKILL}\t{SKILL_LINE}\n"},
    0,
)
expect("J3 script folders are not resources", {"Resources/bin/tool.md": f"{SKILL_LINE}\n"}, 0)

REMOTE = '    static let envHelp = "Secrets land in ~/.config/cmux/env on the VM."'
expect("K allowed Swift line", {CLI: f"enum H {{\n{REMOTE}\n}}\n", ALLOW: f"{CLI}\t{REMOTE.strip()}\n"}, 0)
expect(
    "K2 stale allowed line",
    {CLI: 'enum H {\n    static let envHelp = "Secrets on the VM."\n}\n', ALLOW: f"{CLI}\t{REMOTE.strip()}\n"},
    1,
    "listed but not found:",
)

expect(
    "L URL inside a multi-line literal",
    {CLI: '''enum H {
    static let dock = """
    Read https://cmux.com/docs/dock, then edit `~/.config/cmux/dock.json`.
    """
}
'''},
    1,
    f"{CLI}:3:",
)

expect(
    "M wrapper in a sibling function",
    {CLI: '''enum H {
    static func a() -> String { AppBranding.current.withOwnFolders("x") }
    static func b() -> String { "see ~/.config/cmux/cmux.json" }
}
'''},
    1,
    f"{CLI}:3:",
)
expect(
    "M2 local constant handed to the brand",
    {CLI: '''enum H {
    static func prompt() -> String {
        let text = """
            Settings live in `~/.config/cmux/cmux.json`.
            """
        return AppBranding.current.withOwnFolders(text)
    }
}
'''},
    0,
)
expect(
    "M3 same name, other function",
    {CLI: '''enum H {
    static func one() -> String {
        let text = "Settings in ~/.config/cmux/cmux.json"
        return text
    }

    static func two(text: String) -> String {
        AppBranding.current.withOwnFolders(text)
    }
}
'''},
    1,
    f"{CLI}:3:",
)

forms = [
    "~/.local/state/cmux/cmux.sock",
    "~/.cache/cmux/events.seq",
    "~/Library/Logs/cmux/hangs",
    "~/Library/Logs/cmux-update.log",
    "~/Library/Caches/cmux",
    "~/Library/Application Support/cmux/session.json",
]
expect(
    "N every folder form",
    {CLI: "enum H {\n" + "".join(f'    static let f{i} = "{form}"\n' for i, form in enumerate(forms)) + "}\n"},
    1,
    *[f"{CLI}:{i + 2}:" for i in range(len(forms))],
)

expect(
    "O sibling declaration above",
    {CLI: '''enum H {
    static func help() -> String {
        let intro = "Intro"
        let body = "See ~/.config/cmux/cmux.json"
        print(AppBranding.current.withOwnFolders(intro))
        return body
    }
}
'''},
    1,
    f"{CLI}:4:",
)
expect(
    "P name outside the wrapper's parentheses",
    {CLI: '''enum H {
    static func help() -> String {
        let intro = "Intro"
        let body = "See ~/.config/cmux/cmux.json"
        return AppBranding.current.withOwnFolders(intro) + body
    }
}
'''},
    1,
    f"{CLI}:4:",
)
expect(
    "P2 upstream data mapped through the brand",
    {CLI: '''enum H {
    private static let steps = upstreamSteps.map(AppBranding.current.withOwnFolders)
    private static let upstreamSteps = [
        "Copy keys into ~/.config/cmux/cmux.json.",
    ]
    private static let examples = upstreamExamples.map { $0.mapTexts(AppBranding.current.withOwnFolders) }
    private static let upstreamExamples: [Example] = [
        Example(configFiles: ["~/.config/cmux/cmux.json"]),
    ]
}
'''},
    0,
)
SHARED = "Packages/Shared/Chat/Sources/Chat/View.swift"
MOBILE = "Packages/iOS/Pairing/Sources/Pairing/View.swift"
expect(
    "Q Shared and iOS packages",
    {SHARED: 'let a = "Files in ~/.config/cmux/sidebars"\n', MOBILE: 'let b = "Paired in ~/.local/state/cmux"\n'},
    1,
    f"{SHARED}:1:",
    f"{MOBILE}:1:",
)
expect(
    "R trailing comment after a literal closes",
    {CLI: '''enum H {
    static let help = """
    Plain text.
    """ // upstream named ~/.config/cmux/cmux.json here
}
'''},
    0,
)

base = Path(tempfile.mkdtemp(prefix="base-", dir=WORK.name))
archive = subprocess.run(
    ["git", "-C", str(REPO), "archive", BASE, "--", "Sources", "CLI", "Packages", "Resources"],
    capture_output=True, check=False,
)
if archive.returncode != 0:
    failures.append(f"T git archive {BASE}: {archive.stderr.decode(errors='replace')}")
else:
    subprocess.run(["tar", "-x", "-C", str(base)], input=archive.stdout, check=True)
    expect(
        f"T base {BASE} fails",
        base,
        1,
        "CLI/cmux.swift:22724:",
        "Sources/CmuxSettingActionRunner.swift:156:",
        "Packages/macOS/CmuxChief/Sources/CmuxChief/Prompt/ChiefSystemPrompt.swift:305:",
        "Sources/DockEmptyView.swift:110:",
        "60 text(s)",
    )

WORK.cleanup()
if failures:
    print("\n".join(f"FAIL {f}" for f in failures))
    print(f"test-check-displayed-folders: {len(failures)} failure(s)", file=sys.stderr)
    sys.exit(1)
print("test-check-displayed-folders: all cases pass")
