#!/usr/bin/env python3
"""Checks that the third-party code built into Treelab is what scripts/treelab/third-party.json says.

- files: a copy of a published file (name, version, origin URL), byte for byte: its sha256;
- trees: a vendored package (origin, version, edits made since): the sha256 of its files, so any change is seen;
- every *.min.js under Resources/ and every folder of vendor/ that is not a git submodule has an entry;
- rust: each crate built into the app names one exact Rust version in its rust-toolchain.toml, and each
  `cargo build` of its build script has --locked (the crate versions of its Cargo.lock, never newer ones);
- required: build settings that must stay (a text each build file must hold).

A change that is meant (an upstream merge, a new version) is read first, then its new sha256, printed here,
goes into the manifest. --online downloads every file entry again and compares it with the published one.
Usage: check-third-party.py [--repo DIR] [--online]   (exit 0 = all match)
"""
import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import urllib.request

MANIFEST = "scripts/treelab/third-party.json"
IGNORED_DIRS = {".git", "node_modules"}
CARGO_BUILD = re.compile(r"\bcargo\s+(\+\S+\s+)?(build|b)\b")


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


def sha256_file(path):
    with open(path, "rb") as f:
        return sha256_bytes(f.read())


def tree_files(repo, rel):
    """The files git would commit under rel: tracked ones and new ones it does not ignore (never build outputs)."""
    listed = subprocess.run(["git", "-C", repo, "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", rel],
                            capture_output=True, check=True).stdout.decode()
    for path in sorted(set(filter(None, listed.split("\0")))):
        full = os.path.join(repo, path)
        if os.path.isfile(full):  # a tracked file deleted on disk is left out, so the digest changes
            yield os.path.relpath(full, os.path.join(repo, rel)), full


def tree_digest(repo, rel):
    """sha256 of the lines "<sha256 of a file>  <its path>", sorted: content and names both count."""
    lines = sorted(f"{sha256_file(path)}  {name}\n" for name, path in tree_files(repo, rel))
    return sha256_bytes("".join(lines).encode())


def submodules(repo):
    path = os.path.join(repo, ".gitmodules")
    if not os.path.exists(path):
        return set()
    with open(path) as f:
        return set(re.findall(r"^\s*path\s*=\s*(\S+)\s*$", f.read(), re.M))


def commands(path):
    """The shell lines of a script, line continuations joined and comments dropped."""
    with open(path) as f:
        text = f.read().replace("\\\n", " ")
    lines = []
    for line in text.splitlines():
        line = re.sub(r"(^|\s)#.*$", "", line).strip()
        if line:
            lines.append(line)
    return lines


def check(repo, online):
    with open(os.path.join(repo, MANIFEST)) as f:
        manifest = json.load(f)
    errors = []

    listed = set()
    for entry in manifest.get("files", []):
        rel = entry["path"]
        listed.add(rel)
        path = os.path.join(repo, rel)
        if not os.path.isfile(path):
            errors.append(f"{rel}: missing ({entry['name']} {entry['version']})")
            continue
        actual = sha256_file(path)
        if actual != entry["sha256"]:
            errors.append(f"{rel}: sha256 {actual}, manifest {entry['sha256']} ({entry['name']} {entry['version']}, "
                          f"{entry['url']})")
        if online:
            with urllib.request.urlopen(entry["url"], timeout=60) as response:
                published = sha256_bytes(response.read())
            if published != entry["sha256"]:
                errors.append(f"{rel}: published file {entry['url']} has sha256 {published}, manifest {entry['sha256']}")
            else:
                print(f"online: {rel} = {entry['url']}")

    for folder, dirs, files in os.walk(os.path.join(repo, "Resources")):
        dirs[:] = [d for d in dirs if d not in IGNORED_DIRS]
        for name in files:
            rel = os.path.relpath(os.path.join(folder, name), repo)
            if name.endswith(".min.js") and rel not in listed:
                errors.append(f"{rel}: third-party library not in {MANIFEST} (name, version, url, sha256)")

    trees = set()
    for entry in manifest.get("trees", []):
        rel = entry["path"]
        trees.add(rel)
        path = os.path.join(repo, rel)
        if not os.path.isdir(path):
            errors.append(f"{rel}: missing ({entry['name']})")
            continue
        actual = tree_digest(repo, rel)
        if actual != entry["sha256"]:
            errors.append(f"{rel}: content changed, sha256 {actual}, manifest {entry['sha256']} ({entry['name']} "
                          f"{entry['version']}): read the change, then record the new sha256")

    vendor = os.path.join(repo, "vendor")
    pinned = submodules(repo)
    if os.path.isdir(vendor):
        for name in sorted(os.listdir(vendor)):
            rel = f"vendor/{name}"
            if os.path.isdir(os.path.join(vendor, name)) and rel not in trees and rel not in pinned:
                errors.append(f"{rel}: vendored package not in {MANIFEST} (name, version, url, sha256)")

    for entry in manifest.get("rust", []):
        crate, build = entry["crate"], entry["build"]
        toolchain = os.path.join(repo, crate, "rust-toolchain.toml")
        channel = None
        if os.path.isfile(toolchain):
            with open(toolchain) as f:
                found = re.search(r'^\s*channel\s*=\s*"([^"]*)"', f.read(), re.M)
            channel = found.group(1) if found else None
        if not channel or not re.fullmatch(r"\d+\.\d+\.\d+", channel):
            errors.append(f"{crate}: rust-toolchain.toml must name one exact Rust version (found {channel!r})")
        build_path = os.path.join(repo, build)
        builds = [line for line in commands(build_path) if CARGO_BUILD.search(line)] if os.path.isfile(build_path) else []
        if not builds:
            errors.append(f"{build}: no cargo build found for {crate}")
        for command in builds:
            if "--locked" not in command.split():
                errors.append(f"{build}: cargo build without --locked: {command}")

    for entry in manifest.get("required", []):
        path = os.path.join(repo, entry["file"])
        if not any(entry["text"] in line for line in (commands(path) if os.path.isfile(path) else [])):
            errors.append(f"{entry['file']}: must hold {entry['text']}")

    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--repo", default=os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
    parser.add_argument("--online", action="store_true", help="download every file entry and compare it too")
    args = parser.parse_args()
    errors = check(os.path.abspath(args.repo), args.online)
    for error in errors:
        print(f"third-party: {error}", file=sys.stderr)
    if errors:
        print(f"THIRD_PARTY=red ({len(errors)})", file=sys.stderr)
        return 1
    print("THIRD_PARTY=green")
    return 0


if __name__ == "__main__":
    sys.exit(main())
