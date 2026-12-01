#!/usr/bin/env python3
"""Ranks what keeps an idle Treelab engine busy, from a `/usr/bin/sample` report of its main process.

  sample-causes.py <sample report> [<details out>]

`sample` stops every thread about once a millisecond and records its stack, blocked threads included. A stack whose
innermost frame is a wait (mach_msg2_trap, __psynch_cvwait, kevent, read…) is a thread asleep: not CPU. `read` stays
a wait (a thread reading a pty or a pipe sleeps until bytes come); opening a file (__open) does not: it is work the
engine asks for, path lookups and permission checks included. Every other stack is active, and goes to the first
cause below whose pattern names one of its frames, else to `unknown`.

Summary (KEY=value): TICKS (samples of the busiest thread, about the sampling count), ACTIVE_SAMPLES,
ACTIVE_BUSY_PCT (active samples / ticks), then for each cause with active samples CAUSE_<NAME>_PCT (its share of the
active samples: the ranking) and CAUSE_<NAME>_BUSY_PCT (its active samples / ticks), and CAUSES_NAMED_PCT (100 minus
the unknown share). <details out>, when given, lists the 40 heaviest active leaf frames with their cause.

BUSY is not CPU: an active stack may be blocked inside the kernel (a __sysctl reading another process's memory), and
sampling slows the process it stops. It is an upper bound; the CPU figure is idle-rusage.py's, from the kernel.
"""
import collections
import re
import sys

# Innermost frames of a thread that waits: the kernel parks it, it uses no CPU.
WAITS = {
    "mach_msg2_trap", "mach_msg_trap", "mach_msg_overwrite_trap", "__psynch_cvwait", "__psynch_mutexwait",
    "__psynch_rw_rdlock", "__psynch_rw_wrlock", "__workq_kernreturn", "__semwait_signal", "semaphore_wait_trap",
    "semaphore_timedwait_trap", "__ulock_wait", "__ulock_wait2", "kevent", "kevent64", "kevent_id", "kevent_qos",
    "__select", "__pselect", "poll", "__wait4", "__sigsuspend", "read", "__read_nocancel", "__recvfrom",
    "__recvmsg", "__accept", "__sigwait", "start_wqthread", "thread_start",
}

# Causes, first match wins: (name, regular expression on a frame's function).
CAUSES = [
    ("PROCESS_CENSUS", r"CmuxTopProcess|ProcessSnapshotService|CmuxTopSnapshot|ProcessDetectedResumeIndexes"),
    ("AGENT_INDEX", r"SharedLiveAgentIndex|RestorableAgentSession|SurfaceResumeBinding|AgentChatSessionRegistry|"
                    r"AgentHibernation"),
    ("SESSION_SAVE", r"SessionAutosave|saveSessionSnapshot|SessionPersistence|SessionSnapshot"),
    ("MEMORY_WATCH", r"MemoryPressure|PaneMemoryGuardrail|MemoryResource"),
    ("LANES", r"TreelabLanes|LanesService|LanesModel|SnapshotFolderReader|SnapshotFileGate|KeyValueBlockParser|"
              r"LaneRecord"),
    ("COMPUTER_USE", r"ComputerUse|SocketTransport\.probe"),
    ("TERMINAL", r"[Gg]hostty|^renderer\.|^termio\.|^terminal\.|TerminalSurface|TerminalController"),
    ("DRAWING", r"^CA::|CoreAnimation|^CG|SwiftUI|AttributeGraph|^AG::|NSView|NSWindow|NSDisplayCycle|"
                r"CVDisplayLink|Metal|MTL"),
    ("BROWSER", r"WebKit|WKWebView|JavaScriptCore"),
    ("TIMERS_RUNLOOP", r"__CFRunLoopDoTimer|__CFRunLoopDoBlocks|_dispatch_source_invoke|_dispatch_timer"),
    ("SWIFT_RUNTIME", r"^swift_|^swift::|swift_task|swift_job"),
]
COMPILED = [(name, re.compile(pattern)) for name, pattern in CAUSES]
NODE = re.compile(r"^(\s*[+!:| ]*)(\d+) (.*)$")


def function_of(text):
    """The function name of a frame line: 'name  (in Image) + 12  [0x…]' -> 'name'."""
    text = text.strip()
    for marker in ("  (in ", "  [0x"):
        if marker in text:
            text = text.split(marker, 1)[0]
    return text.strip()


def call_graph(lines):
    """Yields (frames root→leaf, self count) for every node of the 'Call graph:' section."""
    inside = False
    stack = []  # [depth, count, function, children count]

    def pop_to(depth):
        while stack and stack[-1][0] >= depth:
            node_depth, count, function, children = stack.pop()
            own = count - children
            if own > 0:
                yield [n[2] for n in stack] + [function], own

    for line in lines:
        if not inside:
            inside = line.startswith("Call graph:")
            continue
        if not line.strip() or line.startswith("Total number in stack") or line.startswith("Binary Images:"):
            if stack and (line.startswith("Total number") or line.startswith("Binary Images:")):
                break
            continue
        match = NODE.match(line)
        if not match:
            continue
        depth, count, rest = len(match.group(1)), int(match.group(2)), match.group(3)
        yield from pop_to(depth)
        if stack:
            stack[-1][3] += count
        stack.append([depth, count, function_of(rest), 0])
    yield from pop_to(-1)


def cause_of(frames):
    for name, pattern in COMPILED:
        if any(pattern.search(f) for f in frames):
            return name
    return "UNKNOWN"


def leaf_name(function):
    return function.split("(", 1)[0].strip() if not function.startswith("closure") else function


def analyse(lines):
    ticks = 0
    per_cause = collections.Counter()
    per_leaf = collections.Counter()
    active = 0
    thread_totals = []
    in_graph = False
    for line in lines:
        if line.startswith("Call graph:"):
            in_graph = True
            continue
        if in_graph:
            m = re.match(r"^    (\d+) Thread_", line)
            if m:
                thread_totals.append(int(m.group(1)))
            if line.startswith("Total number in stack") or line.startswith("Binary Images:"):
                break
    ticks = max(thread_totals, default=0)
    for frames, own in call_graph(lines):
        if len(frames) < 2:      # a thread line alone: no stack recorded
            continue
        leaf = frames[-1]
        if leaf_name(leaf) in WAITS:
            continue
        cause = cause_of(frames)
        active += own
        per_cause[cause] += own
        per_leaf[(cause, leaf)] += own
    return ticks, active, per_cause, per_leaf


def main(argv):
    if len(argv) not in (2, 3):
        sys.stderr.write(__doc__)
        return 2
    with open(argv[1], errors="replace") as f:
        lines = f.read().splitlines()
    ticks, active, per_cause, per_leaf = analyse(lines)
    print("TICKS=%d" % ticks)
    print("ACTIVE_SAMPLES=%d" % active)
    busy = lambda n: 100.0 * n / ticks if ticks else 0.0
    share = lambda n: 100.0 * n / active if active else 0.0
    print("ACTIVE_BUSY_PCT=%.2f" % busy(active))
    for name, count in per_cause.most_common():
        print("CAUSE_%s_PCT=%.1f" % (name, share(count)))
        print("CAUSE_%s_BUSY_PCT=%.2f" % (name, busy(count)))
    print("CAUSES_NAMED_PCT=%.1f" % (100.0 - share(per_cause["UNKNOWN"]) if active else 0.0))
    if len(argv) == 3:
        with open(argv[2], "w") as out:
            for (cause, leaf), count in per_leaf.most_common(40):
                out.write("%d\t%s\t%s\n" % (count, cause, leaf))
    return 0 if ticks else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
