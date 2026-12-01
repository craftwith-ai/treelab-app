#!/usr/bin/env python3
"""Fixture test of scripts/treelab/check-hosts.py: the network hosts named in the code Treelab
ships must match check-hosts.allow exactly, so an upstream merge that brings a new host (or drops
one) turns verify.sh red until the allow-list says so.

Usage: python3 scripts/treelab/test-check-hosts.py
Exit 0 when every case passes, 1 otherwise.
"""

from __future__ import annotations

import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
CHECK = os.path.join(HERE, "check-hosts.py")

APP_SWIFT = """import Foundation
// Docs: https://comment-only.example.org/page
/// https://doc-comment.example.org
let api = URL(string: "https://api.example.net/v1")!  // trailing https://trailing.example.org
let socket = "wss://live.example.net/socket"
let local = "http://localhost:8080/x"
let loop = "http://127.0.0.1:9/"
"""

SHELL = """#!/bin/sh
# https://shell-comment.example.org
curl -fsS "https://dl.example.com/tool" # https://shell-trailing.example.org
"""

failures = 0


def write(root: str, rel: str, text: str | bytes) -> None:
    path = os.path.join(root, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as handle:
        handle.write(text if isinstance(text, bytes) else text.encode("utf-8"))


def fixture(allow: str | None, extra: dict[str, str | bytes] | None = None) -> str:
    root = tempfile.mkdtemp(prefix="check-hosts-")
    write(root, "Sources/App.swift", APP_SWIFT)
    write(root, "Resources/shell-integration/hook.sh", SHELL)
    write(root, "Packages/macOS/Kit/Tests/KitTests/KitTests.swift", 'let t = "https://test-only.example.io"\n')
    write(root, "Packages/macOS/Kit/Package.swift", 'url: "https://github.com/someone/dep.git"\n')
    write(root, "Packages/macOS/Kit/.build/checkouts/x.swift", 'let b = "https://build-dir.example.io"\n')
    for rel, text in (extra or {}).items():
        write(root, rel, text)
    if allow is not None:
        write(root, "allow.txt", allow)
    return root


def run(root: str, *extra: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, CHECK, "--root", root, "--allow", os.path.join(root, "allow.txt"), *extra],
        capture_output=True, text=True, check=False,
    )


def expect(name: str, result: subprocess.CompletedProcess[str], code: int, *needles: str,
           absent: tuple[str, ...] = ()) -> None:
    global failures
    out = result.stdout + result.stderr
    missing = [needle for needle in needles if needle not in out]
    present = [needle for needle in absent if needle in out]
    if result.returncode == code and not missing and not present:
        print(f"ok: {name}")
        return
    failures += 1
    print(f"FAIL: {name}: rc {result.returncode} (expected {code}), missing {missing}, unexpected {present}\n{out}")


EXACT = "# fixture\napi.example.net\nlive.example.net\n\ndl.example.com\n"

expect("A exact allow-list passes; comments, tests, build folders and manifests ignored",
       run(fixture(EXACT)), 0, "ok: 3 host(s)")

expect(
    "B a new host in shipped code fails and is named with its place",
    run(fixture(EXACT, {"CLI/Tool.swift": 'let u = "https://new-host.example.com/a"\n'})),
    1, "+ new-host.example.com (CLI/Tool.swift:1)",
)

expect(
    "C an allowed host gone from the code fails",
    run(fixture(EXACT + "gone.example.org\n")),
    1, "- gone.example.org",
)

expect("D a missing allow-list is a usage error", run(fixture(None)), 2)

listed = run(fixture(EXACT), "--list")
expect("E --list prints each host with its first place", listed, 0,
       "api.example.net\tSources/App.swift:4",
       absent=("comment-only.example.org", "doc-comment.example.org", "trailing.example.org",
               "shell-comment.example.org", "shell-trailing.example.org", "test-only.example.io",
               "github.com", "build-dir.example.io", "localhost"))

expect("F hosts are matched without case",
       run(fixture(EXACT, {"Sources/Upper.swift": 'let u = "https://API.Example.NET/x"\n'})), 0)

expect(
    "G hosts only in test files named by their language's convention are ignored",
    run(fixture(EXACT, {
        "daemon/remote/cmd/tool/corpus_test.go": 'const u = "https://go-test.example.test/x"\n',
        "Resources/viewer/render.test.ts": 'const u = "https://ts-test.example.test/x"\n',
        "Resources/viewer/render.spec.js": 'const u = "https://js-spec.example.test/x"\n',
        "Resources/bin/test_hook.py": 'URL = "https://py-test.example.test/x"\n',
        "Resources/bin/hook_test.py": 'URL = "https://py-test2.example.test/x"\n',
    })),
    0, "ok: 3 host(s)",
)

expect(
    "H every shipped text file is read, whatever its name: scripts, shell dotfiles, nushell, themes",
    run(fixture(EXACT, {
        "Resources/bin/cmux-claude-wrapper":
            '#!/usr/bin/env bash\n# https://wrapper-comment.example.org\ncurl -s "https://wrapper-new.example.com/x"\n',
        "Resources/shell-integration/.zshrc": "# https://zshrc-comment.example.org\nexport U=https://zshrc-new.example.com\n",
        "Resources/shell-integration/nushell/hook.nu":
            'http get "https://nu-new.example.com/x" # https://nu-comment.example.org\n',
        "Resources/ghostty/themes/Some Theme": "# https://theme-comment.example.org\npalette = 0=#000000\n",
    })),
    1, "+ wrapper-new.example.com (Resources/bin/cmux-claude-wrapper:3)",
    "+ zshrc-new.example.com (Resources/shell-integration/.zshrc:2)",
    "+ nu-new.example.com (Resources/shell-integration/nushell/hook.nu:1)",
    absent=("wrapper-comment.example.org", "zshrc-comment.example.org", "nu-comment.example.org",
            "theme-comment.example.org"),
)

expect(
    "I a line that starts by closing a block comment is read after the close",
    run(fixture(EXACT, {
        "Resources/markdown-viewer/lib.min.js":
            '/*! license https://license.example.org */\n     */function S(){const u="https://minified-new.example.com/e"}\n',
    })),
    1, "+ minified-new.example.com (Resources/markdown-viewer/lib.min.js:2)",
    absent=("license.example.org",),
)

PBXPROJ = """/* Begin XCLocalSwiftPackageReference section */
\t\tA1 /* XCLocalSwiftPackageReference "Kit" */ = {
\t\t\tisa = XCLocalSwiftPackageReference;
\t\t\trelativePath = Packages/Shared/Kit;
\t\t};
\t\tA2 /* XCLocalSwiftPackageReference "Sub" */ = {
\t\t\tisa = XCLocalSwiftPackageReference;
\t\t\trelativePath = "vendor/sub";
\t\t};
/* End XCLocalSwiftPackageReference section */
"""

expect(
    "J local packages the app links, directly or through another package, are read; submodules are not",
    run(fixture(EXACT, {
        "cmux.xcodeproj/project.pbxproj": PBXPROJ,
        ".gitmodules": '[submodule "vendor/sub"]\n\tpath = vendor/sub\n\turl = https://example.invalid/sub.git\n',
        "Packages/Shared/Kit/Package.swift":
            'dependencies: [.package(path: "../../iOS/Transport"), .package(url: "https://github.com/x/y.git", from: "1.0.0")]\n',
        "Packages/Shared/Kit/Sources/Kit/Client.swift": 'let u = "https://shared-new.example.com/a"\n',
        "Packages/Shared/Kit/Tests/KitTests/ClientTests.swift": 'let u = "https://kit-test.example.org/a"\n',
        "Packages/iOS/Transport/Package.swift": "let package = Package(name: \"Transport\")\n",
        "Packages/iOS/Transport/Sources/Transport/Link.swift": 'let u = "https://transport-new.example.com/a"\n',
        "Packages/iOS/Unlinked/Sources/Unlinked/U.swift": 'let u = "https://unlinked.example.org/a"\n',
        "vendor/sub/Sources/Sub/S.swift": 'let u = "https://submodule.example.org/a"\n',
    })),
    1, "+ shared-new.example.com (Packages/Shared/Kit/Sources/Kit/Client.swift:1)",
    "+ transport-new.example.com (Packages/iOS/Transport/Sources/Transport/Link.swift:1)",
    absent=("kit-test.example.org", "unlinked.example.org", "submodule.example.org", "github.com"),
)

expect(
    "K a shipped Swift file whose name ends in HitTest is read; *Tests.swift is still a test",
    run(fixture(EXACT, {
        "Sources/NSView+WindowPointHitTest.swift": 'let u = URL(string: "https://hittest-new.example.com")\n',
        "Sources/Helpers/ParserTests.swift": 'let u = "https://parser-tests.example.org"\n',
    })),
    1, "+ hittest-new.example.com (Sources/NSView+WindowPointHitTest.swift:1)",
    absent=("parser-tests.example.org",),
)

expect(
    "L a UTF16 text file is read; a binary file is not",
    run(fixture(EXACT, {
        "Resources/en.lproj/Localizable.strings":
            '"k" = "https://utf16-new.example.com/a";\n'.encode("utf_16"),
        "Resources/images/logo.png": b"\x89PNG\r\n\x1a\n\x00\x00\x00\x0dtEXt https://png-meta.example.org/x",
    })),
    1, "+ utf16-new.example.com (Resources/en.lproj/Localizable.strings:1)",
    absent=("png-meta.example.org",),
)

sys.exit(1 if failures else 0)
