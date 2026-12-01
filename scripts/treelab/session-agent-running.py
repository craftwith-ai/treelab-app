#!/usr/bin/env python3
"""Tells whether the engine's saved session records an agent session as running.

The engine saves its session every 8 s, not when an agent starts; a relaunch resumes an agent only when the saved
terminal carries that agent session with wasAgentRunning true. Used by hidden-mode-check.sh's `agent` phase, which
kills the engine only once this holds (lane relance-signature, lot 01).

Usage: session-agent-running.py <session.json> <agent session id>
Exits 0 when a saved terminal names the session (agent or resume binding) with wasAgentRunning true, 1 otherwise
(missing or unreadable file included), 2 on bad usage.
"""
import json
import sys


def terminals(value):
    if isinstance(value, dict):
        terminal = value.get("terminal")
        if isinstance(terminal, dict):
            yield terminal
        for child in value.values():
            yield from terminals(child)
    elif isinstance(value, list):
        for child in value:
            yield from terminals(child)


def records_running(session, session_id):
    for terminal in terminals(session):
        agent = terminal.get("agent") if isinstance(terminal.get("agent"), dict) else {}
        binding = terminal.get("resumeBinding") if isinstance(terminal.get("resumeBinding"), dict) else {}
        named = session_id in (agent.get("sessionId"), binding.get("checkpointId"))
        if named and terminal.get("wasAgentRunning") is True:
            return True
    return False


def main(argv):
    if len(argv) != 3 or not argv[2]:
        print("usage: session-agent-running.py <session.json> <agent session id>", file=sys.stderr)
        return 2
    try:
        with open(argv[1], encoding="utf-8") as handle:
            session = json.load(handle)
    except (OSError, ValueError):
        return 1
    return 0 if records_running(session, argv[2]) else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
