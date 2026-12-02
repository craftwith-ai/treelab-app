#!/usr/bin/env python3
"""Fixture test of scripts/treelab/check-entitlements.py: the macOS entitlements Treelab signs with
must match check-entitlements.allow exactly, so an upstream merge that adds, drops or changes one
turns verify.sh red until the allow-list says so.

Usage: python3 scripts/treelab/test-check-entitlements.py
Exit 0 when every case passes, 1 otherwise.
"""

from __future__ import annotations

import os
import plistlib
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
CHECK = os.path.join(HERE, "check-entitlements.py")

APP = "app.entitlements"
HELPER = "sub/helper.entitlements"
ALLOW = "\n".join([
    "# fixture allow-list",
    f"{APP} com.apple.security.cs.allow-jit=true",
    f"{APP} com.apple.security.device.camera=true",
    "",
    f"{HELPER} keychain-access-groups=[\"G1.sh.example\"]",
    "",
])

failures = 0


def write_plist(root: str, rel: str, value: dict) -> None:
    path = os.path.join(root, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as handle:
        plistlib.dump(value, handle)


def fixture(app: dict | None = None, helper: dict | None = None, allow: str | None = ALLOW) -> str:
    root = tempfile.mkdtemp(prefix="check-entitlements-")
    write_plist(root, APP, app if app is not None else {
        "com.apple.security.cs.allow-jit": True,
        "com.apple.security.device.camera": True,
    })
    if helper is not False:
        write_plist(root, HELPER, helper if helper is not None else {
            "keychain-access-groups": ["G1.sh.example"],
        })
    if allow is not None:
        with open(os.path.join(root, "allow.txt"), "w", encoding="utf-8") as handle:
            handle.write(allow)
    return root


def run(root: str, *extra: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, CHECK, "--root", root, "--allow", os.path.join(root, "allow.txt"), *extra],
        capture_output=True, text=True, check=False,
    )


def expect(name: str, result: subprocess.CompletedProcess[str], code: int, *needles: str) -> None:
    global failures
    out = result.stdout + result.stderr
    missing = [needle for needle in needles if needle not in out]
    if result.returncode == code and not missing:
        print(f"ok: {name}")
        return
    failures += 1
    print(f"FAIL: {name}: rc {result.returncode} (expected {code}), missing {missing}\n{out}")


expect("A exact allow-list passes", run(fixture()), 0, "ok:")

expect(
    "B an added entitlement fails and is named",
    run(fixture(app={
        "com.apple.security.cs.allow-jit": True,
        "com.apple.security.device.camera": True,
        "com.apple.security.personal-information.location": True,
    })),
    1, "+ app.entitlements com.apple.security.personal-information.location=true",
)

expect(
    "C a dropped entitlement fails and is named",
    run(fixture(app={"com.apple.security.cs.allow-jit": True})),
    1, "- app.entitlements com.apple.security.device.camera=true",
)

expect(
    "D a changed value fails",
    run(fixture(app={
        "com.apple.security.cs.allow-jit": True,
        "com.apple.security.device.camera": False,
    })),
    1, "+ app.entitlements com.apple.security.device.camera=false",
    "- app.entitlements com.apple.security.device.camera=true",
)

expect(
    "E an array value is compared whole",
    run(fixture(helper={"keychain-access-groups": ["G1.sh.example", "G1.other"]})),
    1, '+ sub/helper.entitlements keychain-access-groups=["G1.sh.example","G1.other"]',
)

expect("F a listed file that is gone fails", run(fixture(helper=False)), 1, "sub/helper.entitlements: missing")

expect("G a missing allow-list is a usage error", run(fixture(allow=None)), 2)

expect("H a malformed allow-list line is a usage error", run(fixture(allow="just-one-field\n")), 2, "line 1")

listed = run(fixture(), "--list", APP)
expect("I --list prints a file's entitlements in allow-list form", listed, 0,
       "app.entitlements com.apple.security.cs.allow-jit=true")

expect(
    "J a value JSON cannot hold (data, date) is a usage error that names it, not a crash",
    run(fixture(app={"com.apple.security.cs.allow-jit": True, "com.apple.security.device.camera": b"\x01"})),
    2, "app.entitlements", "com.apple.security.device.camera",
)

sys.exit(1 if failures else 0)
