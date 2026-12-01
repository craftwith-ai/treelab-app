#!/usr/bin/env python3
"""Refuses a text shown by Treelab that names a folder of cmux without going through the brand.

Help, settings, messages and agent prompts keep upstream's folder in their source text and in every
translation (`~/.config/cmux/cmux.json`). Treelab shows its own folder through
`AppBranding.withOwnFolders(_:)`, which puts the running brand's folders in when the text is shown;
upstream cmux gets its text unchanged.

A cmux folder written from `~` (~/.cmuxterm, ~/.config/cmux, ~/.cache/cmux, ~/.local/state/cmux,
~/Library/Logs|Caches|Application Support/cmux, a `cmux-…` name included) in Swift code outside
comments (app, bundled CLI, macOS, Shared and iOS packages) is covered when:
  1. it lies inside the parentheses of a `withOwnFolders(` call, opened on its line or above
     (parentheses, strings, interpolations and comments followed character by character); or
  2. it lies in a declaration (func, init, let, var) whose name goes through the brand inside the
     enclosing declaration, or anywhere in the file for a type member: the name sits inside the
     parentheses of a `withOwnFolders(` call, or is the receiver of a `.map(` / `.map {` whose
     argument names the brand: `withOwnFolders(usage())`,
     `upstreamUsage(name).map(AppBranding.current.withOwnFolders)`. A sibling declaration above the
     line does not enclose it, and a name next to a wrapper but outside its parentheses is not covered.
A translation key whose source text or translations (.xcstrings) name a cmux folder counts the same
way at each Swift line that names the key, so a folder present only in a translation is caught too.
A comment after the closing quotes of a multi-line literal is a comment.
Shipped text resources (.md, .js, .json, .txt, .html under Resources/ and the packages' Resources/)
and the remaining Swift lines pass only when listed in scripts/treelab/check-displayed-folders.allow:
path, a tab, the trimmed line (`#` starts a comment there). Each listed line lets one occurrence
through, and a listed line that no longer exists is an error, so the list stays exact.
Terminal scripts (Resources/bin, Resources/shell-integration) are code, guarded by
check-state-dir.sh and check-app-support.sh.

Usage: scripts/treelab/check-displayed-folders.py [root]   (root defaults to this repository)
Exit 0: every such text is covered. Exit 1: each offending line printed as path:line: text.
"""

from __future__ import annotations

import bisect
import json
import os
import re
import sys
from collections import Counter
from pathlib import Path

FOLDER = re.compile(
    r"~/(?:\.cmuxterm|(?:\.config|\.cache|\.local/state|Library/(?:Logs|Caches|Application Support))/cmux)"
    r"(?![A-Za-z0-9_])"
)
WRAPPER = "withOwnFolders"
WRAPPER_CALL = re.compile(WRAPPER + r"\s*\(")
DECLARATION = re.compile(
    r"^\s*(?:@[\w.]+(?:\([^)]*\))?\s+)*"
    r"(?:(?:public|private|fileprivate|internal|open|package|static|class|override|final|nonisolated"
    r"|mutating|nonmutating|lazy|convenience|required|dynamic|weak|unowned)(?:\([^)]*\))?\s+)*"
    r"(?:func\s+`?(\w+)`?|(init)\b|(?:let|var)\s+(\w+))"
)
TOKEN = re.compile(r'"""|"(?:\\.|[^"\\])*"|//|/\*')
MAP_AFTER_NAME = re.compile(r"\s*(?:\((?:[^()]|\([^()]*\))*\))?\s*[?!]?\s*\.map\s*[({]")
RESOURCE_SUFFIXES = {".md", ".js", ".json", ".txt", ".html"}
SCRIPT_FOLDERS = ("Resources/bin/", "Resources/shell-integration/")
LOOKBACK = 400


def walk(root: Path, top: str, keep) -> list[str]:
    found = []
    base = root / top
    if not base.is_dir():
        return found
    for folder, dirs, files in os.walk(base):
        dirs[:] = [d for d in dirs if d not in (".build", "Tests", "node_modules")]
        for name in files:
            rel = os.path.relpath(os.path.join(folder, name), root)
            if keep(rel):
                found.append(rel)
    return found


def collect(root: Path) -> tuple[list[str], list[str], list[str]]:
    swift, resources, catalogs = [], [], []
    tops = ["Sources", "CLI", "Resources"]
    packages = root / "Packages"
    if packages.is_dir():
        for group in sorted(g for g in packages.iterdir() if g.is_dir()):
            tops += [f"Packages/{group.name}/{p.name}/Sources" for p in sorted(group.iterdir()) if p.is_dir()]
    for top in tops:
        for rel in walk(root, top, lambda r: True):
            suffix = os.path.splitext(rel)[1]
            if suffix == ".swift":
                swift.append(rel)
            elif suffix == ".xcstrings":
                catalogs.append(rel)
            elif suffix in RESOURCE_SUFFIXES and "/Resources/" in "/" + rel and not rel.startswith(SCRIPT_FOLDERS):
                resources.append(rel)
    return sorted(swift), sorted(resources), sorted(catalogs)


def catalog_keys(root: Path, catalogs: list[str]) -> set[str]:
    """Keys whose source text or any translation names a cmux folder."""
    keys = set()

    def values(node):
        if isinstance(node, dict):
            for key, value in node.items():
                if key == "value" and isinstance(value, str):
                    yield value
                else:
                    yield from values(value)
        elif isinstance(node, list):
            for item in node:
                yield from values(item)

    for rel in catalogs:
        try:
            strings = json.loads((root / rel).read_text(encoding="utf-8")).get("strings", {})
        except (OSError, ValueError):
            continue
        for key, entry in strings.items():
            if FOLDER.search(key) or any(FOLDER.search(v) for v in values(entry)):
                keys.add(key)
    return keys


class SwiftFile:
    """Per-line lexical facts: where a comment starts, and whether a line starts in a string."""

    def __init__(self, text: str):
        self.lines = text.split("\n")
        self.comment_from: list[int | None] = []
        self.in_literal: list[bool] = []
        state = "code"
        for line in self.lines:
            self.in_literal.append(state == "string")
            comment = None
            position = 0
            if state == "block":
                end = line.find("*/")
                if end < 0:
                    self.comment_from.append(0)
                    continue
                comment, position, state = 0, end + 2, "code"
            while position <= len(line):
                if state == "string":
                    end = line.find('"""', position)
                    while end > 0 and line[end - 1] == "\\":
                        end = line.find('"""', end + 3)
                    if end < 0:
                        break
                    position, state = end + 3, "code"
                    continue
                match = TOKEN.search(line, position)
                if not match:
                    break
                token = match.group(0)
                if token == '"""':
                    position, state = match.end(), "string"
                elif token == "//":
                    comment = match.start() if comment is None else comment
                    break
                elif token == "/*":
                    comment = match.start() if comment is None else comment
                    end = line.find("*/", match.end())
                    if end < 0:
                        state = "block"
                        break
                    position = end + 2
                else:
                    position = match.end()
            self.comment_from.append(comment)
        self.wrapper_lines = [
            index for index, line in enumerate(self.lines)
            if WRAPPER in line and any(self.is_code(index, m.start()) for m in WRAPPER_CALL.finditer(line))
        ]

    def indent(self, index: int) -> int:
        line = self.lines[index]
        return len(line) - len(line.lstrip(" \t"))

    def is_code(self, index: int, column: int) -> bool:
        comment = self.comment_from[index]
        return comment is None or column < comment

    def declaration(self, index: int) -> str | None:
        if self.in_literal[index] or self.comment_from[index] == 0:
            return None
        match = DECLARATION.match(self.lines[index])
        return next((g for g in match.groups() if g), None) if match else None

    def chain(self, index: int) -> list[tuple[int, str]]:
        """The declarations around a line, innermost first (the line itself when it declares)."""
        found = []
        name = self.declaration(index)
        threshold = self.indent(index)
        if name:
            found.append((index, name))
        for previous in range(index - 1, -1, -1):
            if self._skipped(previous):
                continue
            level = self.indent(previous)
            if level > threshold:
                continue
            name = self.declaration(previous)
            # A declaration counts only when it encloses the line, not when it is a sibling above it.
            if name and self.end_of(previous) > index:
                found.append((previous, name))
                threshold = level - 1
                if threshold < 0:
                    break
        return found

    def _skipped(self, index: int) -> bool:
        """Blank lines, string content and compiler directives (`#if` sits at column 0)."""
        stripped = self.lines[index].strip()
        return not stripped or self.in_literal[index] or stripped.startswith("#")

    def end_of(self, start: int) -> int:
        level = self.indent(start)
        for index in range(start + 1, len(self.lines)):
            if self._skipped(index):
                continue
            if self.indent(index) <= level:
                return index
        return len(self.lines)

    def inside_wrapper(self, index: int, column: int) -> bool:
        """Whether (index, column) lies inside the parentheses of a withOwnFolders( call."""
        first = bisect.bisect_left(self.wrapper_lines, index - LOOKBACK + 1)
        last = bisect.bisect_right(self.wrapper_lines, index)
        for start in reversed(self.wrapper_lines[first:last]):
            line = self.lines[start]
            for match in WRAPPER_CALL.finditer(line):
                if start == index and match.end() > column:
                    continue
                if not self.is_code(start, match.start()) or (self.in_literal[start] and start != index):
                    continue
                if self._open_until(start, match.end(), index, column):
                    return True
        return False

    def _open_until(self, line_index: int, column: int, target_line: int, target_column: int) -> bool:
        stack = [["code", 1]]
        index, position = line_index, column
        while index <= target_line:
            line = self.lines[index]
            stop = target_column if index == target_line else len(line)
            while position < stop:
                mode = stack[-1]
                char = line[position]
                if mode[0] == "code":
                    if line.startswith('"""', position):
                        stack.append(["string3", 0])
                        position += 3
                        continue
                    if char == '"':
                        stack.append(["string1", 0])
                    elif line.startswith("//", position):
                        break
                    elif char == "(":
                        mode[1] += 1
                    elif char == ")":
                        mode[1] -= 1
                        if mode[1] == 0:
                            stack.pop()
                            if not stack:
                                return False
                else:
                    if char == "\\":
                        if line.startswith("\\(", position):
                            stack.append(["code", 1])
                            position += 2
                            continue
                        position += 2
                        continue
                    if mode[0] == "string3" and line.startswith('"""', position):
                        stack.pop()
                        position += 3
                        continue
                    if mode[0] == "string1" and char == '"':
                        stack.pop()
                position += 1
            if stack and stack[-1][0] == "string1":
                stack.pop()
            index += 1
            position = 0
        return bool(stack)

    def named_through_wrapper(self, index: int) -> bool:
        chain = self.chain(index)
        for position, (start, name) in enumerate(chain):
            if name == "init":
                continue
            if position + 1 < len(chain):
                parent = chain[position + 1][0]
                region = range(parent, min(self.end_of(parent) + 1, len(self.lines)))
            else:
                region = range(len(self.lines))
            word = re.compile(r"(?<![\w.])(?:Self\.|self\.)?" + re.escape(name) + r"\b")
            for line_index in region:
                if line_index == start or self.in_literal[line_index]:
                    continue
                line = self.lines[line_index]
                if name not in line:
                    continue
                code = line[: self.comment_from[line_index]] if self.comment_from[line_index] is not None else line
                for match in word.finditer(code):
                    if self.inside_wrapper(line_index, match.start()) or self._mapped_through_wrapper(code, match.end()):
                        return True
        return False

    @staticmethod
    def _mapped_through_wrapper(code: str, after: int) -> bool:
        """Whether the name ending at `after` is the receiver of a `.map(` / `.map {` that names the brand."""
        match = MAP_AFTER_NAME.match(code, after)
        if not match:
            return False
        closer = ")" if code[match.end() - 1] == "(" else "}"
        opener = code[match.end() - 1]
        depth, position = 1, match.end()
        while position < len(code) and depth:
            char = code[position]
            if char == opener:
                depth += 1
            elif char == closer:
                depth -= 1
            position += 1
        return WRAPPER in code[match.end(): position]

    def covered(self, index: int, column: int) -> bool:
        return self.inside_wrapper(index, column) or self.named_through_wrapper(index)


def read_allow(root: Path) -> Counter:
    allowed: Counter = Counter()
    path = root / "scripts" / "treelab" / "check-displayed-folders.allow"
    if path.is_file():
        for entry in path.read_text(encoding="utf-8").split("\n"):
            if entry and not entry.startswith("#"):
                allowed[entry] += 1
    return allowed


def main() -> int:
    root = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).resolve().parents[2]).resolve()
    swift, resources, catalogs = collect(root)
    keys = catalog_keys(root, catalogs)
    key_literals = [f'"{key}"' for key in sorted(keys)]
    allowed = read_allow(root)
    offending = []

    def report(rel: str, index: int, line: str) -> None:
        text = line.strip()
        entry = f"{rel}\t{text}"
        if allowed[entry] > 0:
            allowed[entry] -= 1
            return
        offending.append(f"{rel}:{index + 1}: {text}")

    for rel in swift:
        text = (root / rel).read_text(encoding="utf-8", errors="replace")
        if "~/" not in text and not any(literal in text for literal in key_literals):
            continue
        if not FOLDER.search(text) and not any(literal in text for literal in key_literals):
            continue
        source = SwiftFile(text)
        for index, line in enumerate(source.lines):
            columns = [m.start() for m in FOLDER.finditer(line)]
            columns += [line.find(literal) for literal in key_literals if literal in line]
            columns = [c for c in columns if source.is_code(index, c)]
            if columns and not all(source.covered(index, c) for c in columns):
                report(rel, index, line)

    for rel in resources:
        try:
            text = (root / rel).read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError):
            continue
        if "~/" not in text:
            continue
        for index, line in enumerate(text.split("\n")):
            if FOLDER.search(line):
                report(rel, index, line)

    stale = sorted(entry for entry, count in allowed.items() if count > 0)
    for entry in stale:
        offending.append(f"listed but not found: {entry.replace(chr(9), ': ', 1)}")

    if offending:
        print("\n".join(offending))
        print(
            f"check-displayed-folders: {len(offending)} text(s) name a cmux folder without "
            "AppBranding.withOwnFolders (or a stale line in check-displayed-folders.allow)",
            file=sys.stderr,
        )
        return 1
    print("check-displayed-folders: every shown cmux folder goes through the brand")
    return 0


if __name__ == "__main__":
    sys.exit(main())
