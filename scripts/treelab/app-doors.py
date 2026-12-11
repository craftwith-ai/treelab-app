#!/usr/bin/env python3
"""Closes, or checks, the doors through which macOS offers a built Treelab.app: browser and link
handler, "Open With", the Services menu, AppleScript, Handoff, extensions and Shortcuts.

Usage:
  python3 -I scripts/treelab/app-doors.py close <path/to/Treelab.app>
  python3 -I scripts/treelab/app-doors.py check <path/to/Treelab.app>

Treelab's terminal is reached from Treelab only (lane portes-moteur, 2026-12-11). Upstream cmux
declares these doors in Resources/Info.plist, which stays untouched so upstream merges stay free
of conflicts: build.sh closes them on the built copy.

close removes the doors of the app's own Info.plist (Services, URL and document types, AppleScript)
and every .sdef and extension point of the bundle. What it does not know how to remove, check refuses.
check reads every Info.plist of the bundle, nested apps and extensions included, and lists every
door; it exits 1 when there is one, so a door an upstream merge adds never ships unnoticed.
Both exit 2 on a usage or read error, never 0.
"""

from __future__ import annotations

import os
import plistlib
import re
import sys

# Info.plist keys upstream declares: closed on the built app.
CLOSED_KEYS = ("NSServices", "CFBundleURLTypes", "CFBundleDocumentTypes", "NSAppleScriptEnabled", "OSAScriptingDefinition")
# Doors upstream does not open today: refused, a person decides.
REFUSED_KEYS = CLOSED_KEYS + ("NSUserActivityTypes", "NSExtension", "EXAppExtensionAttributes")
# Files upstream ships: the AppleScript dictionary, and the public point other apps' sidebar extensions attach to.
CLOSED_SUFFIXES = (".sdef", ".appextensionpoint")
REFUSED_NAMES = re.compile(r"(\.sdef|\.appextensionpoint|\.appex|^Metadata\.appintents)$", re.IGNORECASE)


class ReadError(Exception):
    pass


def load(path: str):
    try:
        with open(path, "rb") as handle:
            raw = handle.read()
        data = plistlib.loads(raw)
    except Exception as error:  # plistlib raises many kinds on a broken file
        raise ReadError(f"{path}: unreadable ({error})") from error
    if not isinstance(data, dict):
        raise ReadError(f"{path}: not a dictionary")
    return data, plistlib.FMT_BINARY if raw.startswith(b"bplist") else plistlib.FMT_XML


def base_key(key: str) -> str:
    """CFBundle reads `NSServices-macos` or `NSServices~mac` as `NSServices`."""
    return re.split(r"[-~]", key, maxsplit=1)[0]


def entries(app: str):
    """(path relative to the app, name) of every file and folder of the bundle."""
    def stop(error: OSError):
        raise ReadError(f"{error.filename}: unreadable ({error})")

    for root, dirs, files in os.walk(app, onerror=stop):
        dirs.sort()
        for name in sorted(dirs + files):
            yield os.path.relpath(os.path.join(root, name), app), name


def close(app: str) -> int:
    path = os.path.join(app, "Contents", "Info.plist")
    data, form = load(path)
    doors = [key for key in data if base_key(key) in CLOSED_KEYS]
    if doors:
        for key in doors:
            del data[key]
        with open(path, "wb") as handle:
            plistlib.dump(data, handle, fmt=form, sort_keys=False)
    files = [rel for rel, name in entries(app) if name.lower().endswith(CLOSED_SUFFIXES)]
    for rel in files:
        os.unlink(os.path.join(app, rel))
    print(f"CLOSED={len(doors) + len(files)} {' '.join(doors + files)}".rstrip())
    return 0


def check(app: str) -> int:
    load(os.path.join(app, "Contents", "Info.plist"))  # an app without one is an error
    doors, read = [], 0
    for rel, name in entries(app):
        if REFUSED_NAMES.search(name):
            doors.append(rel)
        elif name.lower() == "info.plist":
            read += 1
            data, _ = load(os.path.join(app, rel))
            doors += [f"{rel}: {key}" for key in data if base_key(key) in REFUSED_KEYS]
    if doors:
        for door in doors:
            print(f"DOOR {door}")
        print(f"error: {len(doors)} door(s) open to macOS; scripts/treelab/app-doors.py closes or refuses them", file=sys.stderr)
        return 1
    print(f"ok: no door open to macOS ({read} Info.plist read)")
    return 0


def main(argv: list[str]) -> int:
    if len(argv) != 2 or argv[0] not in ("close", "check"):
        print("error: usage: app-doors.py close|check <app>", file=sys.stderr)
        return 2
    try:
        return (close if argv[0] == "close" else check)(argv[1])
    except (ReadError, OSError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
