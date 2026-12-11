#!/usr/bin/env python3
"""Checks that the macOS entitlements Treelab signs with match check-entitlements.allow exactly.

scripts/treelab/sign-engine.sh gives the app scripts/treelab/treelab.entitlements (treelab-adhoc.entitlements
when signed ad hoc) and nothing to the code it holds; a change must not slip in silently. The
allow-list holds one entitlement per line, `<file relative to the root> <key>=<value>`, the value
in compact JSON (true, false, ["a","b"]); blank lines and # comments are skipped. Every file named
there is read; a key added, dropped or changed in it, or a named file that is gone, is a drift.

Usage: scripts/treelab/check-entitlements.py [--root DIR] [--allow FILE]
       scripts/treelab/check-entitlements.py [--root DIR] --list FILE...
  --root   repository root (default: this checkout)
  --allow  allow-list (default: scripts/treelab/check-entitlements.allow under the root)
  --list   prints the entitlements of the given files in allow-list form, checks nothing

Exit 0: every file matches. Exit 1: each drift printed, `+ <file> <key>=<value>` for one the
allow-list lacks, `- <file> <key>=<value>` for one the file lacks, `<file>: missing`. Exit 2:
allow-list missing or malformed, unreadable entitlements file or one whose value JSON cannot hold
(data, date), or bad usage.
"""

from __future__ import annotations

import argparse
import json
import os
import plistlib
import sys

DEFAULT_ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))


def usage_error(message: str) -> None:
    print(f"error: {message}", file=sys.stderr)
    sys.exit(2)


def entries_of(root: str, rel: str) -> set[str] | None:
    """The file's entitlements as `key=value` strings, or None when the file is gone."""
    path = os.path.join(root, rel)
    if not os.path.isfile(path):
        return None
    try:
        with open(path, "rb") as handle:
            data = plistlib.load(handle)
    except (OSError, plistlib.InvalidFileException, ValueError) as error:
        usage_error(f"cannot read {rel}: {error}")
    if not isinstance(data, dict):
        usage_error(f"{rel} is not a dictionary of entitlements")
    entries: set[str] = set()
    for key, value in data.items():
        try:
            encoded = json.dumps(value, separators=(",", ":"), sort_keys=True)
        except TypeError:
            usage_error(f"{rel}: {key} holds a {type(value).__name__} value, which the allow-list cannot write")
        entries.add(f"{key}={encoded}")
    return entries


def read_allow(path: str) -> dict[str, set[str]]:
    if not os.path.isfile(path):
        usage_error(f"allow-list not found: {path}")
    allowed: dict[str, set[str]] = {}
    with open(path, encoding="utf-8") as handle:
        for number, raw in enumerate(handle, start=1):
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            parts = line.split(None, 1)
            if len(parts) != 2 or "=" not in parts[1]:
                usage_error(f"{path} line {number}: expected '<file> <key>=<value>', got {line!r}")
            key, value = parts[1].split("=", 1)
            try:
                normalized = json.dumps(json.loads(value), separators=(",", ":"), sort_keys=True)
            except json.JSONDecodeError:
                usage_error(f"{path} line {number}: value is not JSON: {value!r}")
            allowed.setdefault(parts[0], set()).add(f"{key}={normalized}")
    if not allowed:
        usage_error(f"{path} lists no entitlement")
    return allowed


def main() -> int:
    parser = argparse.ArgumentParser(add_help=True)
    parser.add_argument("--root", default=DEFAULT_ROOT)
    parser.add_argument("--allow")
    parser.add_argument("--list", nargs="+", metavar="FILE")
    args = parser.parse_args()
    root = os.path.abspath(args.root)

    if args.list:
        for rel in args.list:
            found = entries_of(root, rel)
            if found is None:
                usage_error(f"{rel}: missing")
            for entry in sorted(found):
                print(f"{rel} {entry}")
        return 0

    allowed = read_allow(args.allow or os.path.join(root, "scripts", "treelab", "check-entitlements.allow"))
    drifts: list[str] = []
    total = 0
    for rel in sorted(allowed):
        found = entries_of(root, rel)
        if found is None:
            drifts.append(f"{rel}: missing")
            continue
        total += len(found)
        drifts += [f"+ {rel} {entry}" for entry in sorted(found - allowed[rel])]
        drifts += [f"- {rel} {entry}" for entry in sorted(allowed[rel] - found)]

    if drifts:
        print("\n".join(drifts))
        print(f"error: {len(drifts)} entitlement drift(s); a change of entitlement is reviewed, then written in "
              "scripts/treelab/check-entitlements.allow", file=sys.stderr)
        return 1
    print(f"ok: {total} entitlement(s) in {len(allowed)} file(s) match the allow-list")
    return 0


if __name__ == "__main__":
    sys.exit(main())
