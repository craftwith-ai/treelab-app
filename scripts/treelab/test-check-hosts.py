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


def write(root: str, rel: str, text: str) -> None:
    path = os.path.join(root, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)


def fixture(allow: str | None, extra: dict[str, str] | None = None) -> str:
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

sys.exit(1 if failures else 0)
