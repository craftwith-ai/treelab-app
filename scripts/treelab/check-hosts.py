#!/usr/bin/env python3
"""Checks that the network hosts named in the code Treelab ships match check-hosts.allow exactly.

Treelab promises that no user data leaves the Mac without the user's gesture and that nothing
talks to cmux's publisher. A host the code can reach is first written in that code as an
http(s):// or ws(s):// URL; an upstream merge that brings a new one turns this red until the
allow-list names it, so every new destination is looked at once. A host that disappears from the
code is a drift too, so the list stays the truth.

Scanned: Sources, Packages/macOS, CLI, Resources, TunnelExtension and daemon, text files only.
Skipped: test folders (Tests, tests, cmuxTests…), test files by their language's convention
(*Tests.swift, *_test.go, *.test.ts, *.spec.js, test_*.py…), build output (.build, build, DerivedData,
node_modules), package manifests (Package.swift, Package.resolved), comments (`//`, `/* */`
lines, and `#` in shell, Python and similar files). localhost and IP addresses are not hosts here.

Usage: scripts/treelab/check-hosts.py [--root DIR] [--allow FILE] [--list]
  --root   repository root (default: this checkout)
  --allow  allow-list, one host per line, # comments (default: scripts/treelab/check-hosts.allow)
  --list   prints every host found, `<host>\t<path>:<line>` of its first place, checks nothing

Exit 0: the hosts match. Exit 1: `+ <host> (<path>:<line>)` for a host the allow-list lacks,
`- <host>` for an allowed host no longer in the code. Exit 2: allow-list missing or bad usage.
"""

from __future__ import annotations

import argparse
import os
import re
import sys

DEFAULT_ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
SCANNED = ("Sources", "Packages/macOS", "CLI", "Resources", "TunnelExtension", "daemon")
SKIPPED_DIRS = {".build", "build", "DerivedData", "node_modules", ".git", "Tests", "tests", "UITests"}
SKIPPED_FILES = {"Package.swift", "Package.resolved"}
TEXT_SUFFIXES = {
    ".swift", ".m", ".mm", ".h", ".c", ".cc", ".cpp", ".zig", ".go", ".rs", ".js", ".mjs", ".ts", ".tsx",
    ".html", ".css", ".json", ".plist", ".strings", ".xcstrings", ".stringsdict", ".sh", ".bash", ".zsh",
    ".fish", ".py", ".rb", ".toml", ".yml", ".yaml", ".txt", ".md", ".xml", ".entitlements",
}
HASH_COMMENT_SUFFIXES = {".sh", ".bash", ".zsh", ".fish", ".py", ".rb", ".toml", ".yml", ".yaml"}
URL = re.compile(r"\b(?:https?|wss?)://([A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,})\b")
SLASH_COMMENT = re.compile(r"(^|\s)//.*$")
HASH_COMMENT = re.compile(r"(^|\s)#.*$")


def usage_error(message: str) -> None:
    print(f"error: {message}", file=sys.stderr)
    sys.exit(2)


TEST_FILE = re.compile(r"(Tests?\.swift|_test\.(go|py)|\.(test|spec)\.(js|mjs|ts|tsx))$|^test_.*\.py$")


def is_test_path(rel: str) -> bool:
    parts = rel.split("/")
    return any(part in SKIPPED_DIRS or part.endswith("Tests") for part in parts[:-1]) or \
        TEST_FILE.search(parts[-1]) is not None


def shipped_files(root: str):
    for top in SCANNED:
        base = os.path.join(root, top)
        if not os.path.isdir(base):
            continue
        for directory, dirs, files in os.walk(base):
            dirs[:] = sorted(d for d in dirs if d not in SKIPPED_DIRS and not d.endswith("Tests"))
            for name in sorted(files):
                suffix = os.path.splitext(name)[1].lower()
                if name in SKIPPED_FILES or suffix not in TEXT_SUFFIXES:
                    continue
                path = os.path.join(directory, name)
                rel = os.path.relpath(path, root).replace(os.sep, "/")
                if not is_test_path(rel):
                    yield path, rel, suffix


def code_of(line: str, suffix: str) -> str:
    stripped = line.lstrip()
    if stripped.startswith(("/*", "*")):
        return ""
    line = SLASH_COMMENT.sub("", line)
    if suffix in HASH_COMMENT_SUFFIXES:
        line = HASH_COMMENT.sub("", line)
    return line


def find_hosts(root: str) -> dict[str, str]:
    hosts: dict[str, str] = {}
    for path, rel, suffix in shipped_files(root):
        try:
            with open(path, encoding="utf-8", errors="strict") as handle:
                text = handle.read()
        except (UnicodeDecodeError, OSError):
            continue
        if "://" not in text:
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
