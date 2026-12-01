#!/usr/bin/env python3
"""Treelab's shell integrations keep a pane's command shims in CMUX_USER_STATE_DIR, never in ~/.cmuxterm.

When the inherited shim root is gone (macOS reaped $TMPDIR), the bash, zsh and fish integrations
make a durable one. With CMUX_USER_STATE_DIR (Treelab: ~/.local/state/treelab) it must live there,
and $HOME/.cmuxterm, the folder of a cmux running beside Treelab, must not be created. Without the
variable, upstream's tests/test_issue_7028_claude_shim_persistence.py covers the ~/.cmuxterm fallback.

Usage: scripts/treelab/test-shell-state-dir.py [shell-integration dir]   (default: Resources/shell-integration)
Exit 0 = pass (a shell that is not installed is skipped and named).
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SURFACE_ID = "11111111-2222-3333-4444-555555555555"
INTEGRATIONS = {
    "bash": ("cmux-bash-integration.bash", ["--norc", "--noprofile", "-c"]),
    "zsh": ("cmux-zsh-integration.zsh", ["-f", "-c"]),
    "fish": ("fish/config.fish", ["--no-config", "-c"]),
}


def run_shell(shell: str, executable: str, integration: Path, arguments: list[str]) -> list[str]:
    failures: list[str] = []
    with tempfile.TemporaryDirectory(prefix=f"treelab-shell-state-{shell}-") as td:
        root = Path(td)
        home = root / "home"
        state_dir = home / ".local" / "state" / "treelab"
        tmpdir = root / "tmp"
        bundle_bin = root / "bin"
        user_bin = root / "user-bin"
        home.mkdir(mode=0o700)
        for directory in (tmpdir, bundle_bin, user_bin):
            directory.mkdir()
        wrapper = bundle_bin / "cmux-claude-wrapper"
        wrapper.write_text('#!/bin/sh\nprintf "wrapped:%s\\n" "$*"\n', encoding="utf-8")
        wrapper.chmod(0o700)
        (user_bin / "claude").write_text("#!/bin/sh\necho UNWRAPPED\n", encoding="utf-8")
        (user_bin / "claude").chmod(0o700)
        legacy_root = tmpdir / "cmux-cli-shims" / SURFACE_ID
        legacy_root.mkdir(parents=True)
        expected_root = state_dir / "cmux-cli-shims" / SURFACE_ID
        env = {key: value for key, value in os.environ.items() if not key.startswith("CMUX")}
        env.update({
            "HOME": str(home), "TMPDIR": str(tmpdir) + "/",
            "PATH": f"{legacy_root}:{user_bin}:/usr/bin:/bin",
            "CMUX_TEST_INTEGRATION": str(integration),
            "CMUX_TEST_WRAPPER": str(wrapper),
            "CMUX_SURFACE_ID": SURFACE_ID,
            "CMUX_SOCKET_PATH": "", "CMUX_SHELL_INTEGRATION_DIR": "",
            "CMUX_LOAD_GHOSTTY_BASH_INTEGRATION": "0",
            "CMUX_LOAD_GHOSTTY_ZSH_INTEGRATION": "0",
            "GHOSTTY_RESOURCES_DIR": "",
            "CMUX_USER_STATE_DIR": str(state_dir),
            "CMUX_CLAUDE_WRAPPER_SHIM_ROOT": str(legacy_root) + "/",
        })
        driver = "\n".join([
            'source "$CMUX_TEST_INTEGRATION"',
            '_cmux_install_cli_command_shim claude "$CMUX_TEST_WRAPPER"',
            'command claude before',
            '/bin/rm -rf -- "$TMPDIR/cmux-cli-shims"',
            'command claude after',
            'printf "%s\\n" "$CMUX_CLAUDE_WRAPPER_SHIM_ROOT"',
        ])
        # ~/.local/state is made by the app (socket folder); the integration makes the rest.
        state_dir.mkdir(parents=True, mode=0o700)
        result = subprocess.run(
            [executable, *arguments, driver], env=env, capture_output=True, text=True, timeout=30, check=False
        )
        lines = result.stdout.splitlines()
        if result.returncode != 0:
            failures.append(f"{shell}: exit {result.returncode}: {result.stderr.strip()[:300]}")
        if lines[-1:] != [str(expected_root)]:
            failures.append(f"{shell}: shim root is not under CMUX_USER_STATE_DIR: {lines[-1:]}")
        if not os.access(expected_root / "claude", os.X_OK):
            failures.append(f"{shell}: no executable claude shim in {expected_root}")
        if (home / ".cmuxterm").exists():
            failures.append(f"{shell}: the integration created {home / '.cmuxterm'}")
    return failures


def main() -> int:
    directory = Path(sys.argv[1]) if len(sys.argv) > 1 else REPO / "Resources" / "shell-integration"
    failures: list[str] = []
    for shell, (filename, arguments) in INTEGRATIONS.items():
        executable = shutil.which(shell)
        if executable is None:
            print(f"SKIP: {shell} is not installed")
            continue
        shell_failures = run_shell(shell, executable, directory / filename, arguments)
        failures += shell_failures
        if not shell_failures:
            print(f"PASS: {shell} keeps its shims in CMUX_USER_STATE_DIR")
    for failure in failures:
        print(f"FAIL: {failure}")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
