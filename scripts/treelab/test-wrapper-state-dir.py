#!/usr/bin/env python3
"""Treelab's Claude wrapper writes its durable files in CMUX_USER_STATE_DIR, never in ~/.cmuxterm.

The app gives every terminal CMUX_USER_STATE_DIR (Treelab: ~/.local/state/treelab). With it, the
wrapper puts the NODE_OPTIONS restore preload and the durable --settings file there and creates
nothing under $HOME/.cmuxterm, the folder of a cmux running beside Treelab. Without it (upstream
cmux), the wrapper keeps ~/.cmuxterm: tests/test_claude_wrapper_node_options_survives_tmpdir_purge.py
covers that fallback.

Usage: scripts/treelab/test-wrapper-state-dir.py [wrapper]   (default: Resources/bin/cmux-claude-wrapper)
Exit 0 = pass.
"""

from __future__ import annotations

import os
import shutil
import socket
import subprocess
import sys
import tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]


def make_executable(path: Path, text: str) -> None:
    path.write_text(text, encoding="utf-8")
    path.chmod(0o755)


def main() -> int:
    source = Path(sys.argv[1]) if len(sys.argv) > 1 else REPO / "Resources" / "bin" / "cmux-claude-wrapper"
    with tempfile.TemporaryDirectory(prefix="treelab-wrapper-state-") as td:
        root = Path(td)
        wrapper_dir = root / "Treelab.app" / "Contents" / "Resources" / "bin"
        real_dir = root / "real-bin"
        home_dir = root / "home"
        state_dir = home_dir / ".local" / "state" / "treelab"
        session_tmpdir = root / "session-tmp"
        for directory in (wrapper_dir, real_dir, home_dir, session_tmpdir):
            directory.mkdir(parents=True)

        wrapper = wrapper_dir / "cmux-claude-wrapper"
        shutil.copy2(source, wrapper)
        wrapper.chmod(0o755)
        args_path = root / "claude-args"
        make_executable(
            real_dir / "claude",
            """#!/usr/bin/env bash
if [[ "${1:-}" == "--help" ]]; then exit 0; fi
{ printf 'NODE_OPTIONS=%s\\n' "${NODE_OPTIONS-}"; printf '%s\\n' "$@"; } > "$FAKE_ARGS_PATH"
""",
        )
        make_executable(wrapper_dir / "cmux", "#!/usr/bin/env bash\nexit 0\n")

        socket_path = root / "treelab.sock"
        listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        listener.bind(str(socket_path))
        try:
            environment = {k: v for k, v in os.environ.items() if not k.startswith("CMUX_") and k != "NODE_OPTIONS"}
            environment.update(
                {
                    "PATH": f"{wrapper_dir}:{real_dir}:/usr/bin:/bin",
                    "HOME": str(home_dir),
                    "TMPDIR": str(session_tmpdir),
                    "CMUX_SURFACE_ID": "surface:treelab-test",
                    "CMUX_SOCKET_PATH": str(socket_path),
                    "CMUX_BUNDLED_CLI_PATH": str(wrapper_dir / "cmux"),
                    "CMUX_CUSTOM_CLAUDE_PATH": str(real_dir / "claude"),
                    "CMUX_USER_STATE_DIR": str(state_dir),
                    "FAKE_ARGS_PATH": str(args_path),
                }
            )
            result = subprocess.run(
                [str(wrapper), "hello"], cwd=root, env=environment, capture_output=True, text=True, timeout=60
            )
        finally:
            listener.close()

        failures = []
        if result.returncode != 0:
            failures.append(f"wrapper exit {result.returncode}: {result.stderr.strip()[:400]}")
        received = args_path.read_text(encoding="utf-8") if args_path.exists() else ""
        if not received:
            failures.append("the real claude was not launched")
        preload = state_dir / "cmux-claude-node-options" / "restore-node-options.cjs"
        if str(preload) not in received or not preload.is_file():
            failures.append(f"restore preload is not under CMUX_USER_STATE_DIR: {received.splitlines()[:1]}")
        settings = [line for line in received.splitlines() if "/claude-settings/" in line]
        if settings and not all(line.startswith(str(state_dir / "claude-settings") + "/") for line in settings):
            failures.append(f"--settings file is not under CMUX_USER_STATE_DIR: {settings}")
        if not settings:
            failures.append("the wrapper passed no durable --settings file")
        legacy = home_dir / ".cmuxterm"
        if legacy.exists():
            failures.append(f"the wrapper created {legacy}: {sorted(p.name for p in legacy.iterdir())}")

        for failure in failures:
            print(f"FAIL: {failure}")
        if failures:
            return 1
    print("PASS: the Claude wrapper writes in CMUX_USER_STATE_DIR and leaves ~/.cmuxterm alone")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
