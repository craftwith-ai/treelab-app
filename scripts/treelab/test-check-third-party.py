#!/usr/bin/env python3
"""Tests scripts/treelab/check-third-party.py in a throwaway checkout, then on this one.

A clean checkout passes; each of these fails: a listed file altered, a *.min.js not listed, a vendored
folder altered or not listed, a crate without an exact rust-toolchain.toml, a `cargo build` without
--locked, a required build setting gone. A vendored git submodule needs no entry (git pins it).
Usage: scripts/treelab/test-check-third-party.py   (exit 0 = all pass)
"""
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
CHECK = os.path.join(HERE, "check-third-party.py")
failures = 0


def write(root, rel, text):
    path = os.path.join(root, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)


def sha(text):
    return hashlib.sha256(text.encode()).hexdigest()


def tree_digest(files):
    lines = sorted(f"{sha(text)}  {rel}\n" for rel, text in files.items())
    return sha("".join(lines))


def make_repo():
    root = tempfile.mkdtemp(prefix="treelab-third-party.")
    write(root, "Resources/viewer/lib.min.js", "lib 1.0\n")
    sdk = {"Package.swift": "// sdk\n", "Sources/A.swift": "let a = 1\n"}
    for rel, text in sdk.items():
        write(root, f"vendor/sdk/{rel}", text)
    write(root, "vendor/sub/README.md", "a submodule\n")
    write(root, ".gitmodules", '[submodule "vendor/sub"]\n\tpath = vendor/sub\n\turl = https://example.invalid/sub.git\n')
    write(root, "Native/Crate/rust-toolchain.toml", '[toolchain]\nchannel = "1.88.0"\n')
    write(root, "scripts/build-crate.sh", 'cargo build --locked --release --target "$t"\n')
    write(root, "scripts/build.sh", "HELPER_OPTION=off\n")
    manifest = {
        "files": [{"name": "lib", "version": "1.0", "path": "Resources/viewer/lib.min.js",
                   "url": "https://example.invalid/lib@1.0/lib.min.js", "sha256": sha("lib 1.0\n")}],
        "trees": [{"name": "sdk", "version": "v1 with local edits", "path": "vendor/sdk",
                   "url": "https://example.invalid/sdk", "sha256": tree_digest(sdk)}],
        "rust": [{"crate": "Native/Crate", "build": "scripts/build-crate.sh"}],
        "required": [{"file": "scripts/build.sh", "text": "HELPER_OPTION=off"}],
    }
    write(root, "scripts/treelab/third-party.json", json.dumps(manifest, indent=2))
    return root


def run(root):
    return subprocess.run([sys.executable, "-I", CHECK, "--repo", root], capture_output=True, text=True)


def expect(label, root, rc, needle=None):
    global failures
    result = run(root)
    out = result.stdout + result.stderr
    if result.returncode == rc and (needle is None or needle in out):
        print(f"ok: {label}")
    else:
        failures += 1
        print(f"FAIL: {label}: rc {result.returncode}, expected {rc}{' with ' + repr(needle) if needle else ''}\n{out}",
              file=sys.stderr)
    shutil.rmtree(root, ignore_errors=True)


def case(label, change, rc=1, needle=None):
    root = make_repo()
    change(root)
    expect(label, root, rc, needle)


case("a clean checkout passes", lambda r: None, rc=0)
case("SwiftPM's own folders in a vendored package are ignored",
     lambda r: write(r, "vendor/sdk/.build/x.o", "obj"), rc=0)
case("a listed file altered", lambda r: write(r, "Resources/viewer/lib.min.js", "lib 1.0 changed\n"),
     needle="Resources/viewer/lib.min.js")
case("a listed file missing", lambda r: os.remove(os.path.join(r, "Resources/viewer/lib.min.js")),
     needle="Resources/viewer/lib.min.js")
case("a *.min.js not listed", lambda r: write(r, "Resources/other/new.min.js", "x\n"),
     needle="Resources/other/new.min.js")
case("a vendored folder altered", lambda r: write(r, "vendor/sdk/Sources/A.swift", "let a = 2\n"), needle="vendor/sdk")
case("a file added to a vendored folder", lambda r: write(r, "vendor/sdk/Sources/B.swift", "let b = 1\n"),
     needle="vendor/sdk")
case("a vendored folder not listed", lambda r: write(r, "vendor/other/Package.swift", "// other\n"),
     needle="vendor/other")
case("a crate without rust-toolchain.toml", lambda r: os.remove(os.path.join(r, "Native/Crate/rust-toolchain.toml")),
     needle="Native/Crate")
case("a crate on a moving Rust channel", lambda r: write(r, "Native/Crate/rust-toolchain.toml", '[toolchain]\nchannel = "stable"\n'),
     needle="Native/Crate")
case("a cargo build without --locked", lambda r: write(r, "scripts/build-crate.sh", 'cargo build --locked -p a\ncargo build --release\n'),
     needle="scripts/build-crate.sh")
case("a build script with no cargo build", lambda r: write(r, "scripts/build-crate.sh", "echo none\n"),
     needle="scripts/build-crate.sh")
case("a required build setting gone", lambda r: write(r, "scripts/build.sh", "HELPER_OPTION=on\n"),
     needle="HELPER_OPTION=off")

result = subprocess.run([sys.executable, "-I", CHECK], capture_output=True, text=True, cwd=REPO)
if result.returncode == 0:
    print("ok: this checkout passes")
else:
    failures += 1
    print(f"FAIL: this checkout: rc {result.returncode}\n{result.stdout}{result.stderr}", file=sys.stderr)

if failures:
    print(f"{failures} test(s) failed", file=sys.stderr)
    sys.exit(1)
print("all third-party checks passed")
