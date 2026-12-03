#!/usr/bin/env python3
"""Measures how fast a built Treelab engine answers the person using it, against budgets fixed before measuring.

Usage:
  engine-perf.py run --app path/to/Treelab.app --out DIR [--only launch,memory,typing,throughput,tab,usage]
      Launches the engine (sh.treelab.app only) in a scrubbed environment in cmuxOnly, the engine's default mode, set
      for that process only (no stored setting widens the socket), measures, stops it and puts the saved session back.
      Drives the engine as the private app does: the run goes on under the team's stand-in (probe/team-standin.sh
      --under), which every CLI call and probe descends from. Needs the screen unlocked and untouched. A stop signal
      (INT, TERM, HUP; sent to this process, it reaches the run through the stand-in) goes through the cleanup.
        launch      6 launches with `open -g`: the time until the first engine window is on screen and the socket
                    answers ping (the later of the two); run 1 is the cold launch, kept apart from the median.
        memory      footprint of the engine and its helpers (not the programs run in its terminals), 120 s after the
                    launch with one window and one terminal, then 30 s after a local page opens in the built-in browser.
        typing      50 spaces (the same character on every keyboard layout) posted to the engine in front: time until
                    the terminal's program reads the key, and until the screen shows its answer (probe/perf-probe.swift,
                    ScreenCaptureKit frame display times); the program is then stopped by text and must have ended.
                    A key never seen counts as slower than any budget.
        throughput  64 MiB of text written through a visible terminal, 3 runs.
        tab         10 terminals opened through the socket: time until their first command runs.
        usage       6 minutes of scripted use (terminals, commands, a local page, typing): files the engine keeps open
                    for writing (lsof every 5 s) and files changed under the folders an app writes to; network with
                    idle-net.sh.
  engine-perf.py summarize DIR
      Prints KEY=value per measure with its budget and verdict; rc 0 when all are within, 1 otherwise. idle.env, when
      present, holds ENGINE_CPU_PCT from idle-cpu.sh (B3).
  engine-perf.py files --since EPOCH --root DIR [--root DIR]... [--exclude DIR]... [--maxdepth N]
      Lists the files changed after EPOCH (FILE=path), then FILES=n; a folder that cannot be read is named
      (UNREADABLE=path).
Refusals (rc 2, nothing launched, nothing moved): a keychain without the team's Apple Development identity (right after
the arguments, before any other), no app, the user's cmux, another app, a Treelab without its bundled CLI, a session
backup left by an interrupted run, a Treelab already running, a locked screen.
"""
import argparse
import importlib.util
import json
import math
import os
import plistlib
import pwd
import re
import shutil
import signal
import socket
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
PROBE_SRC = os.path.join(HERE, "probe", "perf-probe.swift")
RUSAGE_SRC = os.path.join(HERE, "probe", "idle-rusage.py")
IDLE_NET = os.path.join(HERE, "idle-net.sh")
TEAM_STANDIN = os.path.join(HERE, "probe", "team-standin.sh")
BUNDLE_ID = "sh.treelab.app"
HOME_DIR = os.environ.get("ENGINE_PERF_TEST_HOME") or pwd.getpwuid(os.getuid()).pw_dir
STATE_DIR = os.path.join(HOME_DIR, ".local", "state", "treelab")
SESSION_DIR = os.path.join(HOME_DIR, "Library", "Application Support", BUNDLE_ID)
BACKUP = os.path.join(STATE_DIR, "engine-perf-session-backup")

# Budgets of audit-moteur lot 02, fixed before any measurement (batch file, Decisions).
BUDGETS = {
    "B1": ("max", 1000), "B2": ("max", 300), "B2_BROWSER": ("max", 500), "B3": ("max", 2),
    "B4_INPUT_MEDIAN": ("max", 5), "B4_INPUT_P95": ("max", 10),
    "B4_PIXEL_MEDIAN": ("max", 25), "B4_PIXEL_P95": ("max", 35),
    "B5": ("min", 50), "B6": ("max", 200),
}
MIB = 1024 * 1024


# --- Statistics --------------------------------------------------------------------------------------------------
def median(values):
    s = sorted(values)
    n = len(s)
    if n == 0:
        return None
    mid = n // 2
    return s[mid] if n % 2 else (s[mid - 1] + s[mid]) / 2


def p95(values):
    s = sorted(values)
    return s[max(0, math.ceil(0.95 * len(s)) - 1)] if s else None


def verdict(value, kind, bound):
    if value is None:
        return "missing"
    return "within" if (value <= bound if kind == "max" else value >= bound) else "over"


def fmt(value):
    if value is None:
        return "-"
    text = f"{value:.3f}".rstrip("0").rstrip(".")
    return text if text not in ("", "-0") else "0"


def join_typing(posts, arrivals, frames, horizon_ns=500_000_000):
    """posts [(key, post ns)], arrivals [ns the program read a byte], frames [(key, display ns)] -> latencies in ms.
    A key matches the first arrival after its post and before the next post (or the horizon); lost otherwise."""
    posts = sorted(posts)
    arrivals = sorted(arrivals)
    frame_of = dict(frames)
    input_ms, pixel_ms, input_lost, pixel_lost = [], [], 0, 0
    for idx, (key, at) in enumerate(posts):
        end = posts[idx + 1][1] if idx + 1 < len(posts) else at + horizon_ns
        got = next((a for a in arrivals if at <= a < end), None)
        if got is None:
            input_lost += 1
        else:
            input_ms.append(round((got - at) / 1e6, 3))
        shown = frame_of.get(key)
        if shown is None or shown < at:
            pixel_lost += 1
        else:
            pixel_ms.append(round((shown - at) / 1e6, 3))
    return {"input_ms": input_ms, "pixel_ms": pixel_ms, "input_lost": input_lost, "pixel_lost": pixel_lost}


# --- Summary -----------------------------------------------------------------------------------------------------
def read_tsv(path):
    if not os.path.exists(path):
        return None
    with open(path) as f:
        rows = [line.rstrip("\n").split("\t") for line in f if line.strip()]
    return rows[1:]


def read_env(path):
    if not os.path.exists(path):
        return {}
    with open(path) as f:
        return dict(line.strip().split("=", 1) for line in f if "=" in line)


def as_float(text):
    try:
        return float(text)
    except (TypeError, ValueError):
        return None


def summarize(folder):
    out, verdicts = [], []

    def put(key, value):
        out.append(f"{key}={value}")

    def judge(prefix, budget, value):
        kind, bound = BUDGETS[budget]
        v = verdict(value, kind, bound)
        put(f"{prefix}_BUDGET", f"{'<=' if kind == 'max' else '>='}{fmt(bound)}")
        put(f"{prefix}_VERDICT", v)
        verdicts.append(v)

    launch = read_tsv(os.path.join(folder, "launch.tsv"))
    ready = [max(float(r[1]), float(r[2])) for r in launch or [] if len(r) >= 3]
    put("B1_COLD_MS", fmt(ready[0]) if ready else "-")
    warm = ready[1:]
    put("B1_N", len(warm))
    put("B1_MEDIAN_MS", fmt(median(warm)))
    put("B1_SOCKET_CONNECT_ONLY", sum(1 for r in (launch or [])[1:] if len(r) >= 4 and r[3] == "connect"))
    judge("B1", "B1", median(warm))

    memory = read_env(os.path.join(folder, "memory.env"))
    terminal_mib, browser_mib = as_float(memory.get("MEM_TERMINAL_MIB")), as_float(memory.get("MEM_BROWSER_MIB"))
    put("B2_MIB", fmt(terminal_mib))
    judge("B2", "B2", terminal_mib)
    put("B2_BROWSER_MIB", fmt(browser_mib))
    judge("B2_BROWSER", "B2_BROWSER", browser_mib)

    idle = as_float(read_env(os.path.join(folder, "idle.env")).get("ENGINE_CPU_PCT"))
    put("B3_PCT", fmt(idle))
    judge("B3", "B3", idle)

    typing = read_tsv(os.path.join(folder, "typing.tsv")) or []
    typing_env = read_env(os.path.join(folder, "typing.env"))
    for kind in ("input", "pixel"):
        values = [float(r[1]) for r in typing if r[0] == kind]
        label = kind.upper()
        lost = int(as_float(typing_env.get(f"B4_{label}_LOST")) or 0)
        judged = values + [math.inf] * lost         # a key never seen is slower than any budget, never left out
        put(f"B4_{label}_N", len(values))
        put(f"B4_{label}_MEDIAN_MS", fmt(median(judged)))
        put(f"B4_{label}_P95_MS", fmt(p95(judged)))
        judge(f"B4_{label}_MEDIAN", f"B4_{label}_MEDIAN", median(judged))
        judge(f"B4_{label}_P95", f"B4_{label}_P95", p95(judged))
    for key, value in typing_env.items():
        put(key, value)

    rates = [float(r[1]) / MIB / float(r[2]) for r in read_tsv(os.path.join(folder, "throughput.tsv")) or []
             if len(r) >= 3 and as_float(r[2])]
    put("B5_N", len(rates))
    put("B5_MEDIAN_MIBS", fmt(median(rates)))
    judge("B5", "B5", median(rates))

    tabs = [float(r[1]) for r in read_tsv(os.path.join(folder, "tab.tsv")) or [] if len(r) >= 2]
    put("B6_N", len(tabs))
    put("B6_MEDIAN_MS", fmt(median(tabs)))
    put("B6_P95_MS", fmt(p95(tabs)))
    judge("B6", "B6", median(tabs))

    put("RESULT", "within" if all(v == "within" for v in verdicts) else "over-or-missing")
    return out, all(v == "within" for v in verdicts)


# --- Files changed -----------------------------------------------------------------------------------------------
def changed_files(since, roots, excludes, maxdepth=None):
    excludes = [os.path.abspath(e).rstrip(os.sep) for e in excludes]
    found, unreadable = [], []

    def excluded(path):
        return any(path == e or path.startswith(e + os.sep) for e in excludes)

    for root in roots:
        root = os.path.abspath(root)
        base_depth = root.rstrip(os.sep).count(os.sep)
        for dirpath, dirnames, filenames in os.walk(root, onerror=lambda e: unreadable.append(e.filename)):
            if maxdepth is not None and dirpath.count(os.sep) - base_depth >= maxdepth - 1:   # as find -maxdepth
                dirnames[:] = []
            dirnames[:] = [d for d in dirnames if not excluded(os.path.join(dirpath, d))]
            for name in filenames:
                path = os.path.join(dirpath, name)
                try:
                    if os.lstat(path).st_mtime > since and not excluded(path):
                        found.append(path)
                except OSError:
                    pass
    return sorted(set(found)), sorted(set(unreadable))


# --- Running engines ---------------------------------------------------------------------------------------------
def bundle_id_of(app):
    try:
        with open(os.path.join(app, "Contents", "Info.plist"), "rb") as f:
            return plistlib.load(f).get("CFBundleIdentifier")
    except (OSError, plistlib.InvalidFileException, ValueError):
        return None


def running_engines(rows, bundle_id, reader=bundle_id_of):
    """rows: 'pid exe' lines of ps. Returns [(pid, app)] for main processes of apps with that bundle id."""
    found = []
    for row in rows:
        pid, _, exe = row.strip().partition(" ")
        match = re.match(r"^(.*\.app)/Contents/MacOS/[^/]+$", exe.strip())
        if pid.isdigit() and match and reader(match.group(1)) == bundle_id:
            found.append((int(pid), match.group(1)))
    return found


def ps_rows():
    return subprocess.run(["ps", "-axo", "pid=,comm="], capture_output=True, text=True).stdout.splitlines()


# --- Live run ----------------------------------------------------------------------------------------------------
def refuse(message):
    print(f"REFUSED: {message}", file=sys.stderr)
    sys.exit(2)


STOP_SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)


def exit_on_signals():
    """A stop signal (a caller's timeout, a closed terminal, ^C) leaves through the run's cleanup: engine stopped, saved
    session put back; rc 128 + signal. One sent again is ignored, so it never cuts the cleanup short: under the team's
    stand-in, one ^C reaches the run both from the terminal and through the stand-in."""
    def leave(signum, _frame):
        for sig in STOP_SIGNALS:
            signal.signal(sig, signal.SIG_IGN)
        raise SystemExit(128 + signum)
    for sig in STOP_SIGNALS:
        signal.signal(sig, leave)


def measured(body, cleanup):
    """Runs body, then cleanup, whatever body's outcome, and returns body's result. Stop signals stay blocked from the
    end of body until this process exits: one that arrives then (a run that ended on its own, or a first stop already on
    its way out through here) never cuts the cleanup, nor starts it again. One that arrived just before the block is
    handled by CPython inside the blocking call: it leaves after the cleanup, with its own code."""
    try:
        return body()
    finally:
        stop = None
        try:
            signal.pthread_sigmask(signal.SIG_BLOCK, set(STOP_SIGNALS))
        except SystemExit as handled:
            stop = handled
        cleanup()
        if stop is not None:
            raise stop


def run_under_standin(argv):
    """A run drives the engine as the private app does: unless it already does (TEAM_STANDIN_UNDER=1), this process
    becomes probe/team-standin.sh --under, which runs this tool again as the team-signed stand-in's child. Without the
    team's identity it ends there, rc 2, before any other refusal."""
    if os.environ.get("TEAM_STANDIN_UNDER") == "1":
        return
    sys.stdout.flush()
    sys.stderr.flush()
    os.execv("/bin/bash", ["/bin/bash", TEAM_STANDIN, "--under", "--", sys.executable, "-I", os.path.abspath(__file__)]
             + list(argv))


def memory_env(terminal, procs, browser, browser_procs, url):
    """Footprints rounded up to 0.001 MiB: a value just over a budget is never written onto it."""
    def up(mib):
        return f"{math.ceil(mib * 1000) / 1000:.3f}"
    return (f"MEM_TERMINAL_MIB={up(terminal)}\nMEM_TERMINAL_PROCS={procs}\n"
            f"MEM_BROWSER_MIB={up(browser)}\nMEM_BROWSER_PROCS={browser_procs}\nMEM_PAGE={url}\n")


def note(message):
    print(f"engine-perf: {message}", file=sys.stderr, flush=True)


def uptime_ns():
    return time.clock_gettime_ns(time.CLOCK_UPTIME_RAW)


_RUSAGE = None


def load_rusage():
    """probe/idle-rusage.py, loaded once: its ctypes types must be those its functions were declared with."""
    global _RUSAGE
    if _RUSAGE is None:
        spec = importlib.util.spec_from_file_location("idle_rusage", RUSAGE_SRC)
        _RUSAGE = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(_RUSAGE)
    return _RUSAGE


class Run:
    def __init__(self, app, out):
        self.app, self.out = app, out
        self.cli = os.path.join(app, "Contents", "Resources", "bin", "cmux")
        self.probe = os.path.join(out, "perf-probe")
        self.env = {"HOME": HOME_DIR, "USER": pwd.getpwuid(os.getuid()).pw_name,
                    "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": os.environ.get("TMPDIR", "/tmp"),
                    "LANG": os.environ.get("LANG", "en_US.UTF-8")}
        self.pid = None
        self.restored = None
        self.servers = []

    # engine control
    def socket_path(self):
        try:
            with open(os.path.join(STATE_DIR, "last-socket-path")) as f:
                path = f.readline().strip()
        except OSError:
            path = os.path.join(STATE_DIR, "treelab.sock")
        if re.search(r"/\.local/state/cmux/|^/(private/)?tmp/cmux|/Application Support/cmux/", path):
            raise RuntimeError(f"{path} is a cmux socket path")
        return path

    def cli_call(self, *args, timeout=20):
        env = dict(self.env, CMUX_SOCKET_PATH=self.socket_path())
        return subprocess.run([self.cli, *args], capture_output=True, text=True, env=env, timeout=timeout)

    def rpc(self, method, params=None):
        r = self.cli_call("rpc", method, json.dumps(params or {}))
        if r.returncode != 0:
            raise RuntimeError(f"rpc {method}: rc {r.returncode} {r.stderr.strip()[:300]}")
        try:
            return json.loads(r.stdout or "{}")
        except json.JSONDecodeError:
            return {"raw": r.stdout}

    def engine_pid(self):
        for pid, app in running_engines(ps_rows(), BUNDLE_ID):
            if os.path.realpath(app) == self.app:
                return pid
        return None

    def wait(self, seconds, predicate, step=0.1):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if predicate():
                return True
            time.sleep(step)
        return predicate()

    def stop_engine(self):
        pid = self.engine_pid()
        if pid is None:
            return
        try:
            self.cli_call("rpc", "engine.stop", "{}", timeout=10)
        except (RuntimeError, subprocess.TimeoutExpired):
            pass
        if self.wait(15, lambda: self.engine_pid() is None):
            return
        for sig in (signal.SIGTERM, signal.SIGKILL):
            pid = self.engine_pid()
            if pid is None:
                return
            try:
                os.kill(pid, sig)
            except ProcessLookupError:                  # it ended between the look and the signal
                return
            if self.wait(10, lambda: self.engine_pid() is None):
                return
        note(f"engine {pid} still runs after SIGKILL")

    # saved session
    def session_files(self):
        if not os.path.isdir(SESSION_DIR):
            return []
        return sorted(os.path.join(SESSION_DIR, n) for n in os.listdir(SESSION_DIR) if n.startswith(f"session-{BUNDLE_ID}"))

    def session_sums(self):
        sums = []
        for path in self.session_files():
            files = [path] if os.path.isfile(path) else [os.path.join(d, n) for d, _, ns in os.walk(path) for n in ns]
            for f in sorted(files):
                r = subprocess.run(["shasum", "-a", "256", f], capture_output=True, text=True)
                sums.append(r.stdout.strip())
        return sorted(sums)

    def save_session(self):
        self.before = self.session_sums()
        os.makedirs(BACKUP)
        for path in self.session_files():
            shutil.move(path, BACKUP)
        note(f"saved session moved to {BACKUP} (put back at the end)")

    def restore_session(self):
        if self.engine_pid() is not None:
            self.restored = "no"
            note(f"a Treelab still runs: the saved session stays in {BACKUP}")
            return
        for path in self.session_files():          # written by this run's engines
            if os.path.isdir(path):
                shutil.rmtree(path)
            else:
                os.remove(path)
        os.makedirs(SESSION_DIR, exist_ok=True)
        for name in os.listdir(BACKUP):
            shutil.move(os.path.join(BACKUP, name), SESSION_DIR)
        os.rmdir(BACKUP)
        self.restored = "yes" if self.session_sums() == self.before else "no"

    def cleanup(self):
        for child in self.servers:                      # page servers and idle-net.sh
            if child.poll() is None:
                child.terminate()
            try:
                child.wait(timeout=10)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()
        self.stop_engine()
        if self.restored is None and os.path.isdir(BACKUP):
            self.restore_session()
        with open(os.path.join(self.out, "run.env"), "a") as f:
            f.write(f"SESSION_RESTORED={self.restored}\n")
        note(f"SESSION_RESTORED={self.restored}")

    # measures
    def launch(self, runs=6):
        rows = ["run\twindow_ms\tsocket_ms\tsocket_kind"]
        for i in range(1, runs + 1):
            if i > 1:
                self.stop_engine()
                time.sleep(3)
            r = subprocess.run([self.probe, "launch", self.app, STATE_DIR, "30000"], capture_output=True,
                               text=True, env=self.env, timeout=60)
            keys = dict(line.split("=", 1) for line in r.stdout.splitlines() if "=" in line)
            if r.returncode != 0 or "WINDOW_MS" not in keys:
                raise RuntimeError(f"launch {i}: rc {r.returncode} {r.stdout.strip()} {r.stderr.strip()[:300]}")
            rows.append(f"{i}\t{keys['WINDOW_MS']}\t{keys['SOCKET_MS']}\t{keys.get('SOCKET_KIND', '-')}")
            note(f"launch {i}: window {keys['WINDOW_MS']} ms, socket {keys['SOCKET_MS']} ms")
        self.pid = self.engine_pid()
        self.launched_at = time.monotonic()
        write(os.path.join(self.out, "launch.tsv"), "\n".join(rows) + "\n")

    def ensure_engine(self):
        if self.engine_pid() is None:
            subprocess.run([self.probe, "launch", self.app, STATE_DIR, "30000"], capture_output=True,
                           env=self.env, timeout=60)
            self.launched_at = time.monotonic()
        self.pid = self.engine_pid()
        if self.pid is None:
            raise RuntimeError("no engine running")

    def footprint_mib(self):
        rusage = load_rusage()
        system = rusage._libs()
        reading = rusage.read_tree(system, self.pid, self.app)
        total = 0
        for proc in reading["procs"]:
            if proc["kind"] != "engine":
                continue
            info = rusage.RusageInfoV2()
            if system.proc_pid_rusage(proc["pid"], rusage.RUSAGE_INFO_V2, rusage.ctypes.byref(info)) == 0:
                total += info.ri_phys_footprint
        return total / MIB, len([p for p in reading["procs"] if p["kind"] == "engine"])

    def workspace_id(self):
        listing = self.rpc("workspace.list")
        items = listing.get("workspaces") or listing.get("items") or []
        if not items:
            raise RuntimeError(f"no workspace: {str(listing)[:200]}")
        return items[0].get("id") or items[0].get("workspace_id")

    def serve_page(self):
        page_dir = os.path.join(self.out, "page")
        os.makedirs(page_dir, exist_ok=True)
        write(os.path.join(page_dir, "index.html"), "<!doctype html><title>perf</title><h1>engine-perf</h1>\n")
        sock = socket.socket()
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
        sock.close()
        server = subprocess.Popen([sys.executable, "-I", "-m", "http.server", str(port), "--bind", "127.0.0.1",
                                   "--directory", page_dir], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.servers.append(server)
        time.sleep(0.5)
        return f"http://127.0.0.1:{port}/"

    def memory(self):
        self.ensure_engine()
        remaining = 120 - (time.monotonic() - self.launched_at)
        if remaining > 0:
            note(f"memory: waiting {remaining:.0f} s (120 s after the launch)")
            time.sleep(remaining)
        terminal, procs = self.footprint_mib()
        url = self.serve_page()
        self.rpc("browser.open_split", {"url": url, "workspace_id": self.workspace_id()})
        time.sleep(30)
        browser, browser_procs = self.footprint_mib()
        write(os.path.join(self.out, "memory.env"), memory_env(terminal, procs, browser, browser_procs, url))
        note(f"memory: {terminal:.1f} MiB with a terminal, {browser:.1f} MiB with a page")

    def focused_surface(self):
        listing = self.rpc("surface.list", {"workspace_id": self.workspace_id()})
        items = listing.get("surfaces") or listing.get("items") or []
        terminals = [s for s in items if (s.get("type") or s.get("kind") or "terminal") == "terminal"]
        focused = [s for s in terminals if s.get("focused") or s.get("is_focused")]
        chosen = (focused or terminals or [{}])[0]
        surface = chosen.get("id") or chosen.get("surface_id")
        if not surface:
            raise RuntimeError(f"no terminal surface: {str(listing)[:200]}")
        return surface

    def type_into(self, surface, text):
        self.rpc("surface.send_text", {"surface_id": surface, "text": text})

    def front(self):
        # Brings the engine to the front; launches it, in cmuxOnly, if it died meanwhile (`open` passes no environment).
        subprocess.run(["/usr/bin/open", "--env", "CMUX_SOCKET_MODE=cmuxOnly", self.app], env=self.env)

    def typing(self, keys=50):
        self.ensure_engine()
        surface = self.focused_surface()
        arrivals = os.path.join(self.out, "typing-arrivals.txt")
        reader = os.path.join(self.out, "typing-reader.py")
        write(reader, READER)
        self.type_into(surface, f"python3 -I {reader} {arrivals}\n")
        if not self.wait(15, lambda: os.path.exists(arrivals) and "READY" in open(arrivals).read()):
            raise RuntimeError("the terminal program never started")
        self.front()
        time.sleep(1.5)
        r = subprocess.run([self.probe, "keys", str(self.pid), str(keys)], capture_output=True, text=True, timeout=120,
                           env=self.env)
        write(os.path.join(self.out, "typing-probe.txt"), r.stdout + r.stderr)
        self.type_into(surface, "q")                    # text, not a key: the same byte on every keyboard layout
        ended = self.wait(5, lambda: "DONE" in open(arrivals).read())
        if r.returncode != 0:
            raise RuntimeError(f"keys probe rc {r.returncode}: {r.stderr.strip()[:300]}")
        if not ended:
            raise RuntimeError("the terminal reader did not end: the next measures would type into it")
        posts = [(int(p[1]), int(p[2])) for p in (l.split("\t") for l in r.stdout.splitlines()) if p[0] == "post"]
        frames = [(int(p[1]), int(p[2])) for p in (l.split("\t") for l in r.stdout.splitlines()) if p[0] == "frame"]
        with open(arrivals) as f:
            times = [int(l) for l in f.read().split() if l.isdigit()]
        joined = join_typing(posts, times, frames)
        write(os.path.join(self.out, "typing.tsv"), "kind\tms\n" +
              "".join(f"input\t{v}\n" for v in joined["input_ms"]) + "".join(f"pixel\t{v}\n" for v in joined["pixel_ms"]))
        write(os.path.join(self.out, "typing.env"),
              f"B4_KEYS={len(posts)}\nB4_INPUT_LOST={joined['input_lost']}\nB4_PIXEL_LOST={joined['pixel_lost']}\n")
        note(f"typing: {len(posts)} keys, input lost {joined['input_lost']}, pixel lost {joined['pixel_lost']}")

    def throughput(self, runs=3, size=64 * MIB):
        self.ensure_engine()
        surface = self.focused_surface()
        payload = os.path.join(self.out, "throughput-payload.txt")
        line = (("0123456789abcdefghijklmnopqrstuvwxyz" * 3)[:79] + "\n").encode()
        with open(payload, "wb") as f:
            f.write(line * (size // len(line)))
        writer = os.path.join(self.out, "throughput-writer.py")
        write(writer, WRITER)
        rows = ["run\tbytes\tseconds"]
        for i in range(1, runs + 1):
            result = os.path.join(self.out, f"throughput-{i}.txt")
            self.type_into(surface, f"python3 -I {writer} {payload} {result}\n")
            if not self.wait(180, lambda: os.path.exists(result) and open(result).read().endswith("\n"), step=0.5):
                raise RuntimeError(f"throughput run {i} never finished")
            rows.append(f"{i}\t{open(result).read().strip()}")
            time.sleep(2)
        write(os.path.join(self.out, "throughput.tsv"), "\n".join(rows) + "\n")
        os.remove(payload)

    def tab(self, runs=10):
        self.ensure_engine()
        workspace = self.workspace_id()
        rows = ["run\tms"]
        for i in range(1, runs + 1):
            stamp = os.path.join(self.out, f"tab-{i}.txt")
            started = uptime_ns()
            made = self.rpc("surface.create", {"type": "terminal", "workspace_id": workspace, "focus": False,
                                               "initial_command": f"{self.probe} stamp {stamp}"})
            if not self.wait(30, lambda: os.path.exists(stamp) and open(stamp).read().strip().isdigit(), step=0.005):
                raise RuntimeError(f"terminal {i} never ran its command")
            rows.append(f"{i}\t{(int(open(stamp).read()) - started) / 1e6:.3f}")
            surface = made.get("surface_id") or made.get("id") or (made.get("surface") or {}).get("id")
            if surface:
                self.rpc("surface.close", {"surface_id": surface})
            time.sleep(1)
        write(os.path.join(self.out, "tab.tsv"), "\n".join(rows) + "\n")

    def usage(self, minutes=6):
        self.ensure_engine()
        start = time.time()
        net_dir = os.path.join(self.out, "net")
        net = subprocess.Popen(["bash", IDLE_NET, "--minutes", str(minutes), "--interval", "5", "--pid", str(self.pid),
                                "--out", net_dir], stdout=open(os.path.join(self.out, "net.env"), "w"),
                               stderr=open(os.path.join(self.out, "net.log"), "w"), env=self.env)
        self.servers.append(net)                        # ended by the cleanup if the run stops before it does
        workspace = self.workspace_id()
        surface = self.focused_surface()
        open_files, end = set(), time.monotonic() + minutes * 60
        steps = [lambda: self.type_into(surface, "ls -la ~ >/dev/null; git --version; echo engine-perf\n"),
                 lambda: self.rpc("surface.create", {"type": "terminal", "workspace_id": workspace, "focus": False,
                                                    "initial_command": "echo second; sleep 5"}),
                 lambda: self.rpc("browser.open_split", {"url": self.serve_page(), "workspace_id": workspace}),
                 lambda: self.type_into(surface, "printf 'typed text\\n'; history | tail -3\n"),
                 lambda: self.rpc("workspace.create", {"focus": False})]
        while time.monotonic() < end:
            if steps:
                try:
                    steps.pop(0)()
                except RuntimeError as error:
                    note(f"usage step: {error}")
            pids = [str(p["pid"]) for p in load_rusage().read_tree(load_rusage()._libs(), self.pid, self.app)["procs"]
                    if p["kind"] == "engine"]
            r = subprocess.run(["lsof", "-n", "-P", "-F", "an", "-p", ",".join(pids)], capture_output=True, text=True)
            mode = None
            for field in r.stdout.splitlines():
                if field.startswith("a"):
                    mode = field[1:]
                elif field.startswith("n/") and mode in ("w", "u"):
                    open_files.add(field[1:])
            time.sleep(5)
        net.wait(timeout=minutes * 60 + 120)
        write(os.path.join(self.out, "usage-open-for-write.txt"), "\n".join(sorted(open_files)) + "\n")
        tmp_root = os.path.dirname(os.path.realpath(os.environ.get("TMPDIR", "/tmp")).rstrip("/"))
        roots = [os.path.join(HOME_DIR, "Library"), os.path.join(HOME_DIR, ".local"), os.path.join(HOME_DIR, ".config"),
                 os.path.join(HOME_DIR, ".cache"), tmp_root, "/private/tmp"]
        excludes = [self.out] + [os.path.join(HOME_DIR, "Library", d) for d in
                                 ("Developer", "Containers", "Group Containers", "Mail", "Photos", "Mobile Documents")]
        found, unreadable = changed_files(start, roots, excludes)
        top, _ = changed_files(start, [HOME_DIR], [], maxdepth=1)
        files = sorted(set(found + top))
        write(os.path.join(self.out, "usage-files.txt"), "\n".join(files) + "\n")
        write(os.path.join(self.out, "usage.env"), f"USAGE_START={start:.0f}\nUSAGE_MINUTES={minutes}\n"
              f"USAGE_OPEN_FOR_WRITE={len(open_files)}\nUSAGE_FILES={len(files)}\n"
              f"USAGE_UNREADABLE={len(unreadable)}\n")


READER = r'''import os, sys, time, termios, tty
out = open(sys.argv[1], "w", buffering=1)
fd = sys.stdin.fileno()
saved = termios.tcgetattr(fd)
tty.setraw(fd)
full = ("\x1b[H" + ("█" * 60 + "\r\n") * 20).encode()
blank = b"\x1b[H\x1b[2J"
os.write(1, b"\x1b[?25l\x1b[2J\x1b[H")          # cursor hidden: its blink is never taken for a key's answer
out.write("READY\n")
shown = False
try:
    while True:
        b = os.read(fd, 1)
        at = time.clock_gettime_ns(time.CLOCK_UPTIME_RAW)
        if not b or b == b"q":
            break
        out.write(f"{at}\n")
        shown = not shown
        os.write(1, full if shown else blank)
finally:
    termios.tcsetattr(fd, termios.TCSADRAIN, saved)
    os.write(1, b"\x1b[2J\x1b[H\x1b[?25h")
    out.write("DONE\n")
'''

WRITER = r'''import os, sys, time
data = memoryview(open(sys.argv[1], "rb").read())
start, done = time.monotonic(), 0
while done < len(data):
    done += os.write(1, data[done:done + 65536])
elapsed = time.monotonic() - start
os.write(1, b"\x1b[2J\x1b[H")
with open(sys.argv[2] + ".part", "w") as f:
    f.write(f"{len(data)}\t{elapsed:.6f}\n")
os.rename(sys.argv[2] + ".part", sys.argv[2])
'''


def write(path, text):
    with open(path, "w") as f:
        f.write(text)


def screen_locked():
    return load_rusage().screen_locked()


def cmd_run(args):
    app = os.path.abspath(args.app)
    if not os.path.isdir(app):
        refuse(f"no app at {app}")
    app = os.path.realpath(app)
    bundle = bundle_id_of(app) or "no bundle id"
    if bundle.startswith("com.cmuxterm.app"):
        refuse(f"{app} is the user's cmux ({bundle}): engine-perf never launches it")
    if bundle != BUNDLE_ID:
        refuse(f"{app} is '{bundle}', not {BUNDLE_ID}")
    cli = os.path.join(app, "Contents", "Resources", "bin", "cmux")
    if not os.access(cli, os.X_OK):
        refuse(f"no bundled CLI at {cli}")
    if os.path.exists(BACKUP):
        refuse(f"a session backup from an interrupted run remains in {BACKUP}: put it back by hand, then rerun")
    running = running_engines(ps_rows(), BUNDLE_ID)
    if running:
        refuse(f"a Treelab ({BUNDLE_ID}) already runs: {running} - quit it first")
    if screen_locked():
        refuse("the screen is locked: the measures need it unlocked and untouched")
    only = [m for m in args.only.split(",") if m]
    unknown = set(only) - {"launch", "memory", "typing", "throughput", "tab", "usage"}
    if unknown:
        refuse(f"unknown measure(s): {sorted(unknown)}")

    os.makedirs(args.out, exist_ok=True)
    run = Run(app, os.path.abspath(args.out))
    r = subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-O", "-o", run.probe, PROBE_SRC], capture_output=True, text=True)
    if r.returncode != 0:
        refuse(f"the probe did not compile: {r.stderr[-500:]}")
    write(os.path.join(run.out, "run.env"), f"APP={app}\nSTARTED={time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())}\n"
          f"MAC_PROCESSES={len(ps_rows())}\n")
    exit_on_signals()
    stops = set(STOP_SIGNALS)
    signal.pthread_sigmask(signal.SIG_BLOCK, stops)     # the session moves whole: a stop waits for the measures
    run.save_session()

    def measures():
        try:
            signal.pthread_sigmask(signal.SIG_UNBLOCK, stops)
            for measure in only:
                if screen_locked():
                    raise RuntimeError(f"the screen locked before {measure}")
                note(f"--- {measure}")
                getattr(run, measure)()
        except (RuntimeError, subprocess.TimeoutExpired, OSError) as error:
            note(f"ABORTED: {error}")
            with open(os.path.join(run.out, "run.env"), "a") as f:
                f.write(f"ABORTED={error}\n")
            return 1
        return 0
    status = measured(measures, run.cleanup)
    lines, _ = summarize(run.out)
    print("\n".join(lines))
    print(f"OUT={run.out}")
    return status if run.restored == "yes" else 1


def main(argv):
    parser = argparse.ArgumentParser(prog="engine-perf.py")
    sub = parser.add_subparsers(dest="command", required=True)
    p_run = sub.add_parser("run")
    p_run.add_argument("--app", required=True)
    p_run.add_argument("--out", required=True)
    p_run.add_argument("--only", default="launch,memory,typing,throughput,tab,usage")
    p_sum = sub.add_parser("summarize")
    p_sum.add_argument("folder")
    p_files = sub.add_parser("files")
    p_files.add_argument("--since", type=float, required=True)
    p_files.add_argument("--root", action="append", required=True)
    p_files.add_argument("--exclude", action="append", default=[])
    p_files.add_argument("--maxdepth", type=int)
    args = parser.parse_args(argv)
    if args.command == "summarize":
        lines, ok = summarize(args.folder)
        print("\n".join(lines))
        return 0 if ok else 1
    if args.command == "files":
        found, unreadable = changed_files(args.since, args.root, args.exclude, args.maxdepth)
        for path in found:
            print(f"FILE={path}")
        for path in unreadable:
            print(f"UNREADABLE={path}")
        print(f"FILES={len(found)}")
        return 0
    run_under_standin(argv)
    return cmd_run(args)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
