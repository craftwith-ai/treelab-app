#!/usr/bin/env python3
"""Checks that the network hosts named in the code Treelab ships match check-hosts.allow exactly.

A host the code can reach is first written in that code as an http(s):// or ws(s):// URL. Every
such host is listed, so an upstream merge cannot add or drop a destination silently: a new host
turns this red until the allow-list names it, and a host that disappears from the code is a drift
too, so the list stays the truth.

Read: every text file under Sources, Packages/macOS, CLI, Resources, TunnelExtension and daemon,
and under each local Swift package the app links: the XCLocalSwiftPackageReference paths of
cmux.xcodeproj/project.pbxproj, then the `.package(path:)` of their manifests, recursively. A text
file is one with no NUL byte in its first 8 KiB, or one that starts with a UTF16 byte-order mark;
its name and extension do not matter.
Skipped: git submodules named in .gitmodules (pinned by revision and not always checked out, so
the answer does not depend on the checkout), test folders (Tests, tests, cmuxTests…), test files
by their language's convention (*Tests.swift, *_test.go, *.test.ts, *.spec.js, test_*.py…), build
output (.build, build, DerivedData, node_modules), package manifests (Package.swift,
Package.resolved). Comments skipped: from `//` to the end of the line; a line that starts with
`/*` or `*`, up to its first `*/`, or whole when it has none; from `#` to the end of the line in
shell, Python, Ruby, TOML, YAML, nushell and .conf files and in files with no extension. Other
comment forms (`<!-- -->`, inner lines of a `/* */` block that do not start with `*`) are read: a
host there may be counted, never missed. localhost and IP addresses are not hosts here.

Usage: scripts/treelab/check-hosts.py [--root DIR] [--allow FILE] [--list]
  --root   repository root (default: this checkout)
  --allow  allow-list, one host per line, # comments (default: scripts/treelab/check-hosts.allow)
  --list   prints every host found, `<host>\t<path>:<line>` of its first place, checks nothing

Exit 0: the hosts match. Exit 1: `+ <host> (<path>:<line>)` for a host the allow-list lacks,
`- <host>` for an allowed host no longer in the code. Exit 2: allow-list missing, a file that
cannot be read, or bad usage.
"""

from __future__ import annotations

import argparse
import os
import re
import sys

DEFAULT_ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
SCANNED = ("Sources", "Packages/macOS", "CLI", "Resources", "TunnelExtension", "daemon")
PROJECT = "cmux.xcodeproj/project.pbxproj"
SKIPPED_DIRS = {".build", "build", "DerivedData", "node_modules", ".git", "Tests", "tests", "UITests"}
SKIPPED_FILES = {"Package.swift", "Package.resolved"}
HASH_COMMENT_SUFFIXES = {"", ".sh", ".bash", ".zsh", ".fish", ".nu", ".py", ".rb", ".toml", ".yml", ".yaml", ".conf"}
TEXT_PROBE = 8192
UTF16_MARKS = (b"\xff\xfe", b"\xfe\xff")
URL = re.compile(r"\b(?:https?|wss?)://([A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,})\b")
SLASH_COMMENT = re.compile(r"(^|\s)//.*$")
HASH_COMMENT = re.compile(r"(^|\s)#.*$")
TEST_FILE = re.compile(r"(Tests\.swift|_test\.(go|py)|\.(test|spec)\.(js|mjs|ts|tsx))$|^test_.*\.py$")
LOCAL_PACKAGE_SECTION = re.compile(
    r"/\* Begin XCLocalSwiftPackageReference section \*/(.*?)/\* End XCLocalSwiftPackageReference section \*/", re.S)
RELATIVE_PATH = re.compile(r'relativePath = "?([^";\n]+?)"?;')
PACKAGE_PATH = re.compile(r'\.package\s*\(\s*(?:name\s*:\s*"[^"]*"\s*,\s*)?path\s*:\s*"([^"]+)"')
SUBMODULE_PATH = re.compile(r"^\s*path\s*=\s*(.+?)\s*$", re.M)


def usage_error(message: str) -> None:
    print(f"error: {message}", file=sys.stderr)
    sys.exit(2)


def read_file(path: str) -> str:
    with open(path, encoding="utf-8", errors="replace") as handle:
        return handle.read()


def submodules(root: str) -> set[str]:
    path = os.path.join(root, ".gitmodules")
    return {rel.strip("/") for rel in SUBMODULE_PATH.findall(read_file(path))} if os.path.isfile(path) else set()


def linked_packages(root: str) -> set[str]:
    """Local Swift packages the app links: the project's references, then their manifests' path dependencies."""
    project = os.path.join(root, PROJECT)
    if not os.path.isfile(project):
        return set()
    pending = [rel for section in LOCAL_PACKAGE_SECTION.findall(read_file(project))
               for rel in RELATIVE_PATH.findall(section)]
    seen: set[str] = set()
    while pending:
        rel = os.path.normpath(pending.pop()).replace(os.sep, "/")
        if rel in seen or rel == ".." or rel.startswith("../") or os.path.isabs(rel):
            continue
        seen.add(rel)
        manifest = os.path.join(root, rel, "Package.swift")
        if os.path.isfile(manifest):
            pending += [os.path.join(rel, dep) for dep in PACKAGE_PATH.findall(read_file(manifest))]
    return seen


def inside(rel: str, folders) -> bool:
    return any(rel == folder or rel.startswith(folder + "/") for folder in folders)


def scanned_roots(root: str, skipped: set[str]) -> list[str]:
    roots: list[str] = []
    for rel in sorted(set(SCANNED) | linked_packages(root)):
        if not inside(rel, skipped) and not inside(rel, roots):
            roots.append(rel)
    return roots


def is_test_path(rel: str) -> bool:
    parts = rel.split("/")
    return any(part in SKIPPED_DIRS or part.endswith("Tests") for part in parts[:-1]) or \
        TEST_FILE.search(parts[-1]) is not None


def shipped_files(root: str):
    skipped = submodules(root)
    for top in scanned_roots(root, skipped):
        base = os.path.join(root, top)
        if not os.path.isdir(base):
            continue
        for directory, dirs, files in os.walk(base):
            rel_dir = os.path.relpath(directory, root).replace(os.sep, "/")
            dirs[:] = sorted(d for d in dirs if d not in SKIPPED_DIRS and not d.endswith("Tests")
                             and f"{rel_dir}/{d}" not in skipped)
            for name in sorted(files):
                rel = f"{rel_dir}/{name}"
                if name not in SKIPPED_FILES and not is_test_path(rel):
                    yield os.path.join(directory, name), rel, os.path.splitext(name)[1].lower()


def text_of(path: str, rel: str) -> str | None:
    """The file's text, or None for a binary file (a NUL byte in its first 8 KiB and no UTF16 mark)."""
    try:
        with open(path, "rb") as handle:
            head = handle.read(TEXT_PROBE)
            if head.startswith(UTF16_MARKS):
                return (head + handle.read()).decode("utf_16", errors="replace")
            if b"\x00" in head:
                return None
            return (head + handle.read()).decode("utf-8", errors="replace")
    except OSError as error:
        usage_error(f"cannot read {rel}: {error}")
    return None


def code_of(line: str, suffix: str) -> str:
    stripped = line.lstrip()
    if stripped.startswith(("/*", "*")):
        end = stripped.find("*/")
        if end < 0:
            return ""
        line = stripped[end + 2:]
    line = SLASH_COMMENT.sub("", line)
    if suffix in HASH_COMMENT_SUFFIXES:
        line = HASH_COMMENT.sub("", line)
    return line


def find_hosts(root: str) -> dict[str, str]:
    hosts: dict[str, str] = {}
    for path, rel, suffix in shipped_files(root):
        text = text_of(path, rel)
        if text is None or "://" not in text:
            continue
        for number, line in enumerate(text.splitlines(), start=1):
            if "://" not in line:
                continue
            for match in URL.finditer(code_of(line, suffix)):
                host = match.group(1).lower()
                hosts.setdefault(host, f"{rel}:{number}")
    return hosts


def read_allow(path: str) -> set[str]:
    if not os.path.isfile(path):
        usage_error(f"allow-list not found: {path}")
    with open(path, encoding="utf-8") as handle:
        return {line.strip().lower() for line in handle if line.strip() and not line.lstrip().startswith("#")}


def main() -> int:
    parser = argparse.ArgumentParser(add_help=True)
    parser.add_argument("--root", default=DEFAULT_ROOT)
    parser.add_argument("--allow")
    parser.add_argument("--list", action="store_true")
    args = parser.parse_args()
    root = os.path.abspath(args.root)
    allow_path = args.allow or os.path.join(root, "scripts", "treelab", "check-hosts.allow")

    if args.list:
        for host, place in sorted(find_hosts(root).items()):
            print(f"{host}\t{place}")
        return 0

    allowed = read_allow(allow_path)
    found = find_hosts(root)
    drifts = [f"+ {host} ({found[host]})" for host in sorted(set(found) - allowed)]
    drifts += [f"- {host}" for host in sorted(allowed - set(found))]
    if drifts:
        print("\n".join(drifts))
        print(f"error: {len(drifts)} host drift(s); a new destination is reviewed, then written in "
              "scripts/treelab/check-hosts.allow", file=sys.stderr)
        return 1
    print(f"ok: {len(found)} host(s) in the shipped code match the allow-list")
    return 0


if __name__ == "__main__":
    sys.exit(main())
