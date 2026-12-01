#!/usr/bin/env python3
"""Measures the CPU a running Treelab engine uses, from the kernel's own counters (proc_pid_rusage).

  idle-rusage.py measure <root pid> <app path> <seconds> <out json> [--step S]
      Reads every process of the engine's tree every S seconds (default 10) for <seconds>, writes the readings to
      <out json>, then prints the summary below.
  idle-rusage.py summarize <readings json>
      Prints the summary of readings already written (the offline tests feed it frozen readings).
  idle-rusage.py calibrate
      Burns CPU in this process and checks the rusage time unit against getrusage (TIMEBASE_OK=yes|no).
  idle-rusage.py locked
      rc 0 when this user's screen is locked (SCREEN_LOCKED=yes|no), the test every reading makes.

Which processes count:
  engine    the root (Treelab's main process), its descendants whose executable lies inside the app bundle (helpers,
            the bundled CLI), the tools it runs itself without a terminal (git, sample, sh…: no pseudo-terminal on
            their chain up to the root), and the processes macOS holds the root responsible for (XPC services such as
            WebKit's).
  terminal  every other descendant: a process on a pseudo-terminal (a terminal's shell) and everything below it, even
            detached from it (a Claude session costs the same in any terminal, so it never counts toward the
            engine's budget).
  orphans   a process re-parented to launchd that macOS holds the root responsible for is the engine's only off any
            terminal and as a helper of the bundle or a system service (an .xpc, under /System/ or /usr/libexec/);
            otherwise (a terminal's `cmux hooks … &`, an agent a shell's startup file left behind) the terminal's.
CPU = user + system time, read in the kernel's time unit and converted with mach_timebase_info (Apple silicon counts
in 1/24 MHz ticks, not nanoseconds). Between two readings a process adds its difference; a process born in between
adds its whole time; a pid reused by another program is a new process (start time compared). A child the root reaps
(waits for) adds its whole time to the root's children counters: the engine gains their growth over the window, less
what the readings already counted of the children gone since (the last time seen of each gone process whose parents
up to the root are gone too), so a helper born and reaped between two readings counts once (ENGINE_REAPED_CPU_PCT).
A process gone before a reading whose parent outlives it loses at most one step; GONE counts the processes gone.
Limit: a terminal's program that ends during the window and is reaped by the root brings its reaped children's time
and its own last step to the engine (none in the three cases measured: no terminal program ends at rest).
Each reading also notes whether this user's screen is locked (LOCKED_READINGS): a hidden window draws nothing.

Summary (KEY=value): WINDOW_S, ENGINE_CPU_PCT (percent of one core), ENGINE_MAIN_CPU_PCT (the root alone),
TREE_CPU_PCT (engine + terminal), WAKEUPS_PER_S (engine: idle-package and interrupt wakeups), ENGINE_PROCS,
TERMINAL_PROCS, GONE, READINGS; ENGINE_REAPED_CPU_PCT and LOCKED_READINGS when the readings carry them (earlier
runs do not: their ENGINE_CPU_PCT is then a lower bound); and one ENGINE_PROC line per engine process: pid, CPU
percent, name.
"""
import ctypes
import json
import os
import plistlib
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
    """(cpu ticks, wakeups, start abstime, reaped children's cpu ticks, their wakeups) or None when the process is
    gone or not readable."""
    info = RusageInfoV2()
    if system.proc_pid_rusage(pid, RUSAGE_INFO_V2, ctypes.byref(info)) != 0:
        return None
    return (info.ri_user_time + info.ri_system_time,
            info.ri_pkg_idle_wkups + info.ri_interrupt_wkups,
            info.ri_proc_start_abstime,
            info.ri_child_user_time + info.ri_child_system_time,
            info.ri_child_pkg_idle_wkups + info.ri_child_interrupt_wkups)


def screen_locked_in(registry, uid):
    """registry: `ioreg -n Root -d1 -a` as a dict. True when a console session of <uid> has its screen locked
    (the key is there only while locked); every session counts when none names its user."""
    users = registry.get("IOConsoleUsers") or []
    mine = [u for u in users if u.get("kCGSSessionUserIDKey") == uid] or users
    return any(u.get("CGSSessionScreenIsLocked") is True for u in mine)


def screen_locked():
    out = subprocess.run(["/usr/sbin/ioreg", "-n", "Root", "-d1", "-a"], capture_output=True).stdout
    try:
        return screen_locked_in(plistlib.loads(out), os.getuid())
    except Exception:
        return False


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
        # ps names the path as launched (/var/…), the bundle is compared by its real path (/private/var/…)
        in_bundle = os.path.realpath(exe).startswith(inside)
        if q == root:
            kinds[pid] = "engine" if in_bundle or not on_terminal else "terminal"
        elif responsible.get(pid) == root:
            own_tty = processes[pid][2] not in NO_TTY
            kinds[pid] = "engine" if not own_tty and (in_bundle or is_system_service(exe)) else "terminal"
    return kinds


def is_system_service(exe):
    return ".xpc/" in exe or exe.startswith(("/System/", "/usr/libexec/"))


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
    procs, children = [], None
    for pid, kind in sorted(kinds.items()):
        usage = rusage(system, pid)
        if usage is not None:
            procs.append({"pid": pid, "ppid": processes[pid][0], "kind": kind,
                          "name": os.path.basename(processes[pid][1]),
                          "ticks": usage[0], "wakeups": usage[1], "start": usage[2]})
            if pid == root:
                children = usage[3:5]
    reading = {"procs": procs, "locked": screen_locked()}
    if children is not None:
        reading["root_child_ticks"], reading["root_child_wakeups"] = children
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
        reading = read_tree(system, root, app)
        reading["t"] = time.monotonic() - started
        readings.append(reading)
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
    parent = {}   # (pid, start) -> ppid at its last reading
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
            if "ppid" in p:
                parent[key] = p["ppid"]
        gone += len(seen_last - present)
        seen_last = present
    reaped = reaped_children(readings, root, last, parent, seen_last)
    to_seconds = lambda ticks: ticks * numer / denom / 1e9
    pct = lambda ticks: 100.0 * to_seconds(ticks) / window if window > 0 else 0.0
    engine = {k: v for k, v in used.items() if v[2] == "engine"}
    terminal = {k: v for k, v in used.items() if v[2] == "terminal"}
    reaped_ticks, reaped_wakeups = reaped or (0, 0)
    engine_ticks = sum(v[0] for v in engine.values()) + reaped_ticks
    main_ticks = sum(v[0] for k, v in engine.items() if k[0] == root)
    tree_ticks = engine_ticks + sum(v[0] for v in terminal.values())
    wakeups = sum(v[1] for v in engine.values()) + reaped_wakeups
    print("READINGS=%d" % len(readings))
    print("WINDOW_S=%.1f" % window)
    print("ENGINE_CPU_PCT=%.2f" % pct(engine_ticks))
    print("ENGINE_MAIN_CPU_PCT=%.2f" % pct(main_ticks))
    if reaped is not None:
        print("ENGINE_REAPED_CPU_PCT=%.2f" % pct(reaped_ticks))
    print("TREE_CPU_PCT=%.2f" % pct(tree_ticks))
    print("WAKEUPS_PER_S=%.1f" % (wakeups / window if window > 0 else 0.0))
    print("ENGINE_PROCS=%d" % len(engine))
    print("TERMINAL_PROCS=%d" % len(terminal))
    print("GONE=%d" % gone)
    if any("locked" in r for r in readings):
        print("LOCKED_READINGS=%d" % sum(1 for r in readings if r.get("locked")))
    for (pid, _), (ticks, _, _, name) in sorted(engine.items(), key=lambda kv: -kv[1][0]):
        print("ENGINE_PROC=%d %.2f %s" % (pid, pct(ticks), name))
    return 0


def reaped_children(readings, root, last, parent, present_at_end):
    """(ticks, wakeups) the root's reaped children used during the window and the readings did not count, or None
    when the readings carry no children counters (earlier runs). The root's counters grow by the whole time of every
    child it reaped (and of what that child reaped); the readings already counted, of each gone process whose parents
    up to the root are gone too, its time up to its last reading."""
    first, final = readings[0], readings[-1]
    if "root_child_ticks" not in first or "root_child_ticks" not in final:
        return None
    gone = {key for key in last if key not in present_at_end}
    gone_pids = {pid for pid, _ in gone}

    def reaped_by_root(key):
        q, chain = parent.get(key), 0
        while q is not None and chain < 64:
            if q == root:
                return True
            if q not in gone_pids:
                return False
            q = next((parent.get(k) for k in gone if k[0] == q), None)
            chain += 1
        return False

    counted = [last[key] for key in gone if reaped_by_root(key)]
    ticks = final["root_child_ticks"] - first["root_child_ticks"] - sum(t for t, _ in counted)
    wakeups = final["root_child_wakeups"] - first["root_child_wakeups"] - sum(w for _, w in counted)
    return max(0, ticks), max(0, wakeups)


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
    if len(argv) == 2 and argv[1] == "locked":
        locked = screen_locked()
        print("SCREEN_LOCKED=%s" % ("yes" if locked else "no"))
        return 0 if locked else 1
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
