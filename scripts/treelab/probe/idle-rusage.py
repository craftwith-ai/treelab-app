#!/usr/bin/env python3
"""Measures the CPU a running Treelab engine uses, from the kernel's own counters (proc_pid_rusage).

  idle-rusage.py measure <root pid> <app path> <seconds> <out json> [--step S]
      Reads every process of the engine's tree every S seconds (default 10) for <seconds>, writes the readings to
      <out json>, then prints the summary below.
  idle-rusage.py summarize <readings json>
      Prints the summary of readings already written (the offline tests feed it frozen readings).
  idle-rusage.py calibrate
      Burns CPU in this process and checks the rusage time unit against getrusage (TIMEBASE_OK=yes|no).

Which processes count:
  engine    the root (Treelab's main process), its descendants whose executable lies inside the app bundle (helpers,
            the bundled CLI), the tools it runs itself without a terminal (git, sample, sh…: no pseudo-terminal on
            their chain up to the root), and the processes macOS holds the root responsible for (XPC services such as
            WebKit's).
  terminal  every other descendant: a process on a pseudo-terminal (a terminal's shell) and everything below it, even
            detached from it (a Claude session costs the same in any terminal, so it never counts toward the
            engine's budget).
CPU = user + system time, read in the kernel's time unit and converted with mach_timebase_info (Apple silicon counts
in 1/24 MHz ticks, not nanoseconds). Between two readings a process adds its difference; a process born in between
adds its whole time; a pid reused by another program is a new process (start time compared); a process gone before a
reading loses at most one step, and is counted in GONE.

Summary (KEY=value): WINDOW_S, ENGINE_CPU_PCT (percent of one core), ENGINE_MAIN_CPU_PCT (the root alone),
TREE_CPU_PCT (engine + terminal), WAKEUPS_PER_S (engine: idle-package and interrupt wakeups), ENGINE_PROCS,
TERMINAL_PROCS, GONE, READINGS; and one ENGINE_PROC line per engine process: pid, CPU percent, name.
"""
import ctypes
import json
import os
import subprocess
import sys
import time

RUSAGE_INFO_V2 = 2


class RusageInfoV2(ctypes.Structure):
    _fields_ = [
        ("ri_uuid", ctypes.c_uint8 * 16),
        ("ri_user_time", ctypes.c_uint64),
        ("ri_system_time", ctypes.c_uint64),
        ("ri_pkg_idle_wkups", ctypes.c_uint64),
        ("ri_interrupt_wkups", ctypes.c_uint64),
        ("ri_pageins", ctypes.c_uint64),
        ("ri_wired_size", ctypes.c_uint64),
        ("ri_resident_size", ctypes.c_uint64),
        ("ri_phys_footprint", ctypes.c_uint64),
        ("ri_proc_start_abstime", ctypes.c_uint64),
        ("ri_proc_exit_abstime", ctypes.c_uint64),
        ("ri_child_user_time", ctypes.c_uint64),
        ("ri_child_system_time", ctypes.c_uint64),
        ("ri_child_pkg_idle_wkups", ctypes.c_uint64),
        ("ri_child_interrupt_wkups", ctypes.c_uint64),
        ("ri_child_pageins", ctypes.c_uint64),
        ("ri_child_elapsed_abstime", ctypes.c_uint64),
        ("ri_diskio_bytesread", ctypes.c_uint64),
        ("ri_diskio_byteswritten", ctypes.c_uint64),
    ]


class TimebaseInfo(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]


def _libs():
    system = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
    system.proc_pid_rusage.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.POINTER(RusageInfoV2)]
    system.proc_pid_rusage.restype = ctypes.c_int
    system.responsibility_get_pid_responsible_for_pid.argtypes = [ctypes.c_int]
    system.responsibility_get_pid_responsible_for_pid.restype = ctypes.c_int
    system.mach_timebase_info.argtypes = [ctypes.POINTER(TimebaseInfo)]
    system.mach_timebase_info.restype = ctypes.c_int
    return system


def timebase(system):
    info = TimebaseInfo()
    system.mach_timebase_info(ctypes.byref(info))
    return info.numer, info.denom


def rusage(system, pid):
    """(cpu ticks, wakeups, start abstime) or None when the process is gone or not readable."""
    info = RusageInfoV2()
    if system.proc_pid_rusage(pid, RUSAGE_INFO_V2, ctypes.byref(info)) != 0:
        return None
    return (info.ri_user_time + info.ri_system_time,
            info.ri_pkg_idle_wkups + info.ri_interrupt_wkups,
            info.ri_proc_start_abstime)


def bundle_of(app):
    return os.path.realpath(app).rstrip("/") + "/"


NO_TTY = ("??", "-", "")


def classify(processes, root, app, responsible):
    """processes: {pid: (ppid, exe, tty)}; responsible: {pid: responsible pid}. Returns {pid: 'engine'|'terminal'}."""
    inside = bundle_of(app)
    kinds = {}
    for pid in processes:
        if pid == root:
            kinds[pid] = "engine"
            continue
        q, chain, on_terminal = pid, 0, False
        while q in processes and q != root and q > 1 and chain < 64:
            on_terminal = on_terminal or processes[q][2] not in NO_TTY
            q, chain = processes[q][0], chain + 1
        exe = processes[pid][1]
        if q == root:
            # ps names the path as launched (/var/…), the bundle is compared by its real path (/private/var/…)
            in_bundle = os.path.realpath(exe).startswith(inside)
            kinds[pid] = "engine" if in_bundle or not on_terminal else "terminal"
        elif responsible.get(pid) == root:
            kinds[pid] = "engine"
    return kinds


def read_tree(system, root, app):
    rows = subprocess.run(["ps", "-axo", "pid=,ppid=,tty=,comm="], capture_output=True, text=True).stdout.splitlines()
    processes = {}
    for row in rows:
        parts = row.split(None, 3)
        if len(parts) == 4 and parts[0].isdigit() and parts[1].isdigit():
            processes[int(parts[0])] = (int(parts[1]), parts[3], parts[2])
    responsible = {}
    for pid, (ppid, _, _) in processes.items():
        if ppid == 1 and pid != root:
            responsible[pid] = system.responsibility_get_pid_responsible_for_pid(pid)
    kinds = classify(processes, root, app, responsible)
    reading = []
    for pid, kind in sorted(kinds.items()):
        usage = rusage(system, pid)
        if usage is not None:
            reading.append({"pid": pid, "kind": kind, "name": os.path.basename(processes[pid][1]),
                            "ticks": usage[0], "wakeups": usage[1], "start": usage[2]})
    return reading


def measure(root, app, seconds, out, step):
    system = _libs()
    numer, denom = timebase(system)
    readings = []
    # Readings at fixed times (0, step, 2 step…, the last at <seconds>): a slow reading does not shorten the window.
    started = time.monotonic()
    due = 0.0
    while True:
        time.sleep(max(0.0, started + due - time.monotonic()))
        readings.append({"t": time.monotonic() - started, "procs": read_tree(system, root, app)})
        if due >= seconds or rusage(system, root) is None:
            break
        due = min(due + step, seconds)
    document = {"root": root, "numer": numer, "denom": denom, "readings": readings}
    with open(out, "w") as f:
        json.dump(document, f)
    return document


def summarize(document):
    numer, denom = document["numer"], document["denom"]
    readings = document["readings"]
    if len(readings) < 2:
        print("READINGS=%d" % len(readings))
        print("ERROR=fewer than two readings")
        return 1
    window = readings[-1]["t"] - readings[0]["t"]
    root = document["root"]
    used = {}     # (pid, start) -> [ticks, wakeups, kind, name]
    last = {}     # (pid, start) -> (ticks, wakeups)
    seen_last = set()
    gone = 0
    for index, reading in enumerate(readings):
        present = set()
        for p in reading["procs"]:
            key = (p["pid"], p["start"])
            present.add(key)
            entry = used.setdefault(key, [0, 0, p["kind"], p["name"]])
            if key in last:
                entry[0] += p["ticks"] - last[key][0]
                entry[1] += p["wakeups"] - last[key][1]
            elif index > 0:
                entry[0] += p["ticks"]          # born during the window: its whole time
                entry[1] += p["wakeups"]
            last[key] = (p["ticks"], p["wakeups"])
        gone += len(seen_last - present)
        seen_last = present
    to_seconds = lambda ticks: ticks * numer / denom / 1e9
    pct = lambda ticks: 100.0 * to_seconds(ticks) / window if window > 0 else 0.0
    engine = {k: v for k, v in used.items() if v[2] == "engine"}
    terminal = {k: v for k, v in used.items() if v[2] == "terminal"}
    engine_ticks = sum(v[0] for v in engine.values())
    main_ticks = sum(v[0] for k, v in engine.items() if k[0] == root)
    tree_ticks = engine_ticks + sum(v[0] for v in terminal.values())
    wakeups = sum(v[1] for v in engine.values())
    print("READINGS=%d" % len(readings))
    print("WINDOW_S=%.1f" % window)
    print("ENGINE_CPU_PCT=%.2f" % pct(engine_ticks))
    print("ENGINE_MAIN_CPU_PCT=%.2f" % pct(main_ticks))
    print("TREE_CPU_PCT=%.2f" % pct(tree_ticks))
    print("WAKEUPS_PER_S=%.1f" % (wakeups / window if window > 0 else 0.0))
    print("ENGINE_PROCS=%d" % len(engine))
    print("TERMINAL_PROCS=%d" % len(terminal))
    print("GONE=%d" % gone)
    for (pid, _), (ticks, _, _, name) in sorted(engine.items(), key=lambda kv: -kv[1][0]):
        print("ENGINE_PROC=%d %.2f %s" % (pid, pct(ticks), name))
    return 0


def calibrate():
    system = _libs()
    numer, denom = timebase(system)
    import resource
    before_r = resource.getrusage(resource.RUSAGE_SELF)
    before = rusage(system, os.getpid())[0]
    deadline = time.process_time() + 0.4
    while time.process_time() < deadline:
        sum(range(1000))
    after = rusage(system, os.getpid())[0]
    after_r = resource.getrusage(resource.RUSAGE_SELF)
    kernel = (after - before) * numer / denom / 1e9
    reference = (after_r.ru_utime + after_r.ru_stime) - (before_r.ru_utime + before_r.ru_stime)
    ok = reference > 0 and abs(kernel - reference) / reference < 0.05
    print("TIMEBASE=%d/%d" % (numer, denom))
    print("CALIBRATION_S=%.4f %.4f" % (kernel, reference))
    print("TIMEBASE_OK=%s" % ("yes" if ok else "no"))
    return 0 if ok else 1


def main(argv):
    if len(argv) >= 2 and argv[1] == "summarize" and len(argv) == 3:
        with open(argv[2]) as f:
            return summarize(json.load(f))
    if len(argv) >= 2 and argv[1] == "calibrate":
        return calibrate()
    if len(argv) >= 6 and argv[1] == "measure":
        step = 10.0
        if len(argv) == 8 and argv[6] == "--step":
            step = float(argv[7])
        document = measure(int(argv[2]), argv[3], float(argv[4]), argv[5], step)
        return summarize(document)
    sys.stderr.write(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
