#!/usr/bin/env python3
"""Tests scripts/treelab/engine-perf.py offline: no Treelab is launched, no real session file is read or moved.

  A. statistics: median (odd and even counts), p95 by nearest rank, verdict at the exact budget bounds, for a ceiling
     (launch, latency, tab, memory) and for a floor (throughput);
  B. typing latencies: posts, the terminal program's arrival times and screen frames joined key by key; a key that
     never arrived or never changed the screen is counted as lost, never as fast;
  C. summarize on a frozen run folder: KEY=value per measure with its budget and verdict, rc 0 when every measure is
     within its budget, rc 1 when one is over or missing; the first launch (cold) is kept apart from the median;
     a key never seen counts as slower than any budget; a launch whose socket only accepted a connection is named;
     a footprint is never rounded down onto its budget;
  D. files: a file changed after the start mark is listed, one changed before is not, an excluded folder is skipped,
     a folder that cannot be read is named instead of failing; --maxdepth 1 lists the root's own files only;
  E. refusals (rc 2, nothing on stdout, nothing moved): no app, the user's cmux, another app, a Treelab without its
     bundled CLI, a session backup left by an interrupted run (in a throwaway home);
  F. running engines read from a frozen process list: a Treelab bundle counts, the user's cmux and other apps do not;
  G. the screen probe compiles and refuses, rc 2 before doing anything, keys to a process and a launch of an app that
     are not a Treelab;
  H. the rusage reader is loaded once, so a tree read mixing two calls of load_rusage() works (the usage measure);
  I. typing: the probe posts only a key that types the same character on every keyboard layout (space); the driver
     stops the terminal's reader with text sent to the terminal, stops the run when the reader did not end, and
     gives the probe the scrubbed environment (no CMUX_*);
  J. the terminal reader, run in a pseudo-terminal: hides the cursor, records each byte but the stop, writes DONE;
  K. SIGTERM, SIGHUP and SIGINT leave through the cleanup (engine stopped, session put back) with rc 128 + signal;
     a stop signal sent again during the cleanup (one ^C can arrive twice under the stand-in) does not cut it;
  L. cleanup: a process gone between two looks does not break it; the helpers it started are ended and waited for.
  M. a run drives the engine as the private app does: it goes on under the team's stand-in (probe/team-standin.sh
     --under), so without the team's identity it is refused (rc 2) before any other refusal, nothing moved; the only
     socket mode the tool and its probe launch the engine with is cmuxOnly.
Runs of the tool other than M's go as if under the stand-in already (TEAM_STANDIN_UNDER=1): they test what follows it.
Usage: python3 scripts/treelab/test-engine-perf.py   (exit 0 = all pass)
"""
import importlib.util
import inspect
import os
import plistlib
import pty
import re
import select
import shutil
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.join(HERE, "engine-perf.py")
PROBE = os.path.join(HERE, "probe", "perf-probe.swift")
FAILS = []


def check(name, cond, detail=""):
    if cond:
        print(f"ok   {name}")
    else:
        print(f"FAIL {name} {detail}")
        FAILS.append(name)


def load_tool():
    spec = importlib.util.spec_from_file_location("engine_perf", TOOL)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def run_tool(args, home, under=True, extra=None):
    env = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": home, "ENGINE_PERF_TEST_HOME": home,
           "TMPDIR": os.environ.get("TMPDIR", "/tmp")}
    if under:
        env["TEAM_STANDIN_UNDER"] = "1"
    env.update(extra or {})
    return subprocess.run([sys.executable, "-I", TOOL] + args, capture_output=True, text=True, env=env)


def make_app(root, name, bundle_id, with_cli=True):
    app = os.path.join(root, name)
    os.makedirs(os.path.join(app, "Contents", "MacOS"))
    with open(os.path.join(app, "Contents", "Info.plist"), "wb") as f:
        plistlib.dump({"CFBundleIdentifier": bundle_id}, f)
    if with_cli:
        cli = os.path.join(app, "Contents", "Resources", "bin", "cmux")
        os.makedirs(os.path.dirname(cli))
        with open(cli, "w") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(cli, 0o755)
    return app


def typing_run(ep, tmp, reader_ends):
    """A Run whose engine calls are fakes: the terminal is a function that writes what the reader would write."""
    run = ep.Run.__new__(ep.Run)
    run.out, run.pid, run.servers = tmp, os.getpid(), []
    run.app = os.path.join(tmp, "missing", "Treelab.app")
    run.env = {"PATH": "/usr/bin:/bin", "HOME": tmp}
    run.probe = os.path.join(tmp, "fake-probe")
    with open(run.probe, "w") as f:
        f.write(f"#!/bin/sh\n/usr/bin/env > {tmp}/probe-env.txt\nprintf 'post\\t0\\t1000\\npost\\t1\\t2000\\n'\n")
    os.chmod(run.probe, 0o755)
    sent = []
    arrivals = os.path.join(tmp, "typing-arrivals.txt")

    def type_into(surface, text):
        sent.append(text)
        if text.startswith("python3 -I"):
            with open(arrivals, "w") as f:
                f.write("READY\n")
        elif text == "q" and reader_ends:
            with open(arrivals, "a") as f:
                f.write("DONE\n")

    run.ensure_engine = lambda: None
    run.focused_surface = lambda: "surface-1"
    run.type_into = type_into
    run.front = lambda: None
    run.wait = lambda seconds, predicate, step=0.1: predicate()
    return run, sent


def run_reader(source, tmp, data_steps):
    """Runs the reader in a pseudo-terminal; each step writes bytes, then waits for the arrivals file to hold a line
    count. Returns (arrivals text, terminal output, exit code)."""
    script, arrivals = os.path.join(tmp, "reader.py"), os.path.join(tmp, "arrivals.txt")
    with open(script, "w") as f:
        f.write(source)
    master, slave = pty.openpty()
    proc = subprocess.Popen([sys.executable, "-I", script, arrivals], stdin=slave, stdout=slave, stderr=slave)
    os.close(slave)
    screen = b""

    def pump(until, seconds=5):
        nonlocal screen
        end = time.monotonic() + seconds
        while time.monotonic() < end and not until():
            ready, _, _ = select.select([master], [], [], 0.05)
            if ready:
                try:
                    screen += os.read(master, 65536)
                except OSError:
                    break

    def lines():
        return open(arrivals).read().splitlines() if os.path.exists(arrivals) else []

    pump(lambda: "READY" in lines())
    for data, count in data_steps:
        os.write(master, data)
        pump(lambda: len(lines()) >= count or proc.poll() is not None)
    pump(lambda: proc.poll() is not None)
    if proc.poll() is None:
        proc.kill()
    rc = proc.wait()
    pump(lambda: False, seconds=0.2)
    os.close(master)
    return "\n".join(lines()), screen, rc


def main():
    if not os.path.exists(TOOL):
        print(f"FAIL tool missing: {TOOL}")
        return 1
    ep = load_tool()

    # A. statistics
    check("A median odd", ep.median([3, 1, 2]) == 2)
    check("A median even", ep.median([4, 1, 3, 2]) == 2.5)
    check("A p95 nearest rank", ep.p95(list(range(1, 21))) == 19)
    check("A p95 small set", ep.p95([5, 1]) == 5)
    check("A ceiling at bound", ep.verdict(1000, "max", 1000) == "within")
    check("A ceiling over", ep.verdict(1000.1, "max", 1000) == "over")
    check("A floor at bound", ep.verdict(50, "min", 50) == "within")
    check("A floor under", ep.verdict(49.9, "min", 50) == "over")
    check("A missing value", ep.verdict(None, "max", 5) == "missing")

    # B. typing latencies (nanoseconds on one clock)
    posts = [(0, 1_000_000_000), (1, 2_000_000_000), (2, 3_000_000_000)]
    arrivals = [1_002_000_000, 2_003_000_000]                 # key 2 never reached the program
    frames = [(0, 1_020_000_000), (2, 3_030_000_000)]         # key 1 never changed the screen
    joined = ep.join_typing(posts, arrivals, frames)
    check("B input latencies", joined["input_ms"] == [2.0, 3.0], joined)
    check("B pixel latencies", joined["pixel_ms"] == [20.0, 30.0], joined)
    check("B lost keys counted", joined["input_lost"] == 1 and joined["pixel_lost"] == 1, joined)

    with tempfile.TemporaryDirectory() as tmp:
        home = os.path.join(tmp, "home")
        os.makedirs(home)

        # C. summarize a frozen run
        run = os.path.join(tmp, "run")
        os.makedirs(run)
        with open(os.path.join(run, "launch.tsv"), "w") as f:
            f.write("run\twindow_ms\tsocket_ms\n1\t2500\t2400\n2\t700\t650\n3\t800\t600\n4\t900\t950\n5\t600\t500\n6\t750\t700\n")
        with open(os.path.join(run, "memory.env"), "w") as f:
            f.write("MEM_TERMINAL_MIB=280.5\nMEM_BROWSER_MIB=520.0\n")
        with open(os.path.join(run, "typing.tsv"), "w") as f:
            f.write("kind\tms\n" + "".join(f"input\t{v}\n" for v in [1, 2, 3, 4]) +
                    "".join(f"pixel\t{v}\n" for v in [10, 20, 30, 34]))
        with open(os.path.join(run, "throughput.tsv"), "w") as f:
            f.write("run\tbytes\tseconds\n1\t67108864\t1.0\n2\t67108864\t2.0\n3\t67108864\t1.0\n")
        with open(os.path.join(run, "tab.tsv"), "w") as f:
            f.write("run\tms\n" + "".join(f"{i}\t{v}\n" for i, v in enumerate([100, 150, 120], 1)))
        out = run_tool(["summarize", run], home)
        keys = dict(line.split("=", 1) for line in out.stdout.splitlines() if "=" in line)
        check("C launch cold kept apart", keys.get("B1_COLD_MS") == "2500", keys)
        check("C launch median of warm runs", keys.get("B1_MEDIAN_MS") == "750", keys)
        check("C launch within", keys.get("B1_VERDICT") == "within", keys)
        check("C memory over with a browser page", keys.get("B2_BROWSER_VERDICT") == "over", keys)
        check("C memory within with a terminal", keys.get("B2_VERDICT") == "within", keys)
        check("C typing input median", keys.get("B4_INPUT_MEDIAN_MS") == "2.5", keys)
        check("C typing pixel p95", keys.get("B4_PIXEL_P95_MS") == "34", keys)
        check("C throughput median MiB/s", keys.get("B5_MEDIAN_MIBS") == "64", keys)
        check("C tab median", keys.get("B6_MEDIAN_MS") == "120", keys)
        check("C missing idle CPU named", keys.get("B3_VERDICT") == "missing", keys)
        check("C rc 1 when one is over or missing", out.returncode == 1, out.returncode)
        with open(os.path.join(run, "memory.env"), "w") as f:
            f.write("MEM_TERMINAL_MIB=280.5\nMEM_BROWSER_MIB=400\n")
        with open(os.path.join(run, "idle.env"), "w") as f:
            f.write("ENGINE_CPU_PCT=1.5\n")
        out = run_tool(["summarize", run], home)
        check("C rc 0 when all within", out.returncode == 0, out.stdout + out.stderr)

        # D. files changed after a mark
        tree = os.path.join(tmp, "tree")
        for sub in ("a", "skip", "b"):
            os.makedirs(os.path.join(tree, sub))
        old = os.path.join(tree, "a", "old.txt")
        new = os.path.join(tree, "a", "new.txt")
        skipped = os.path.join(tree, "skip", "new.txt")
        for path in (old, new, skipped):
            with open(path, "w") as f:
                f.write("x")
        mark = time.time()
        os.utime(old, (mark - 100, mark - 100))
        os.utime(new, (mark + 5, mark + 5))
        os.utime(skipped, (mark + 5, mark + 5))
        locked = os.path.join(tree, "b")
        os.chmod(locked, 0)
        try:
            out = run_tool(["files", "--since", str(mark), "--root", tree, "--exclude", os.path.join(tree, "skip")], home)
        finally:
            os.chmod(locked, 0o755)
        check("D file changed after the mark listed", new in out.stdout, out.stdout)
        check("D file changed before not listed", old not in out.stdout, out.stdout)
        check("D excluded folder skipped", skipped not in out.stdout, out.stdout)
        check("D unreadable folder named", f"UNREADABLE={locked}" in out.stdout, out.stdout)
        check("D files rc 0", out.returncode == 0, out.stderr)
        flat = os.path.join(tmp, "flat")
        os.makedirs(os.path.join(flat, "sub"))
        top_file, deep_file = os.path.join(flat, "top.txt"), os.path.join(flat, "sub", "deep.txt")
        for path in (top_file, deep_file):
            with open(path, "w") as f:
                f.write("x")
            os.utime(path, (mark + 5, mark + 5))
        out = run_tool(["files", "--since", str(mark), "--root", flat, "--maxdepth", "1"], home)
        check("D maxdepth 1 lists the root's own files", top_file in out.stdout, out.stdout)
        check("D maxdepth 1 stays out of subfolders", deep_file not in out.stdout, out.stdout)

        # C2. lost keys count as slow (46 keys at 20 ms + 4 never shown: p95 over; 1 key + 49 lost: median over);
        # a warm launch whose socket only accepted a connection is named; a footprint just over 300 MiB stays over
        run2 = os.path.join(tmp, "run2")
        os.makedirs(run2)
        with open(os.path.join(run2, "launch.tsv"), "w") as f:
            f.write("run\twindow_ms\tsocket_ms\tsocket_kind\n1\t900\t500\tpong\n2\t700\t650\tconnect\n3\t800\t600\tpong\n")
        with open(os.path.join(run2, "typing.tsv"), "w") as f:
            f.write("kind\tms\ninput\t2\n" + "".join("pixel\t20\n" for _ in range(46)))
        with open(os.path.join(run2, "typing.env"), "w") as f:
            f.write("B4_KEYS=50\nB4_INPUT_LOST=49\nB4_PIXEL_LOST=4\n")
        memory_env = getattr(ep, "memory_env", None)
        check("C2 memory written by one function", memory_env is not None)
        if memory_env:
            with open(os.path.join(run2, "memory.env"), "w") as f:
                f.write(memory_env(300.0004, 3, 400.0, 8, "http://127.0.0.1:1/"))
        out = run_tool(["summarize", run2], home)
        keys = dict(line.split("=", 1) for line in out.stdout.splitlines() if "=" in line)
        check("C2 a lost input key counts as slow", keys.get("B4_INPUT_MEDIAN_VERDICT") == "over", keys)
        check("C2 lost pixel keys count as slow", keys.get("B4_PIXEL_P95_VERDICT") == "over", keys)
        check("C2 pixel median of the keys seen", keys.get("B4_PIXEL_MEDIAN_VERDICT") == "within", keys)
        check("C2 socket that only accepted a connection named", keys.get("B1_SOCKET_CONNECT_ONLY") == "1", keys)
        check("C2 footprint never rounded down onto its budget", keys.get("B2_VERDICT") == "over", keys)

        # E. refusals
        apps = os.path.join(tmp, "apps")
        os.makedirs(apps)
        cmux = make_app(apps, "cmux.app", "com.cmuxterm.app")
        other = make_app(apps, "Other.app", "com.example.other")
        no_cli = make_app(apps, "NoCli.app", "sh.treelab.app", with_cli=False)
        good = make_app(apps, "Treelab.app", "sh.treelab.app")
        session_dir = os.path.join(home, "Library", "Application Support", "sh.treelab.app")
        os.makedirs(session_dir)
        session = os.path.join(session_dir, "session-sh.treelab.app.json")
        with open(session, "w") as f:
            f.write("{}")
        out_dir = os.path.join(tmp, "out")
        cases = [("no app", os.path.join(apps, "missing.app")), ("user's cmux", cmux), ("another app", other),
                 ("no bundled CLI", no_cli)]
        for name, app in cases:
            r = run_tool(["run", "--app", app, "--out", out_dir], home)
            check(f"E refuses {name}", r.returncode == 2 and r.stdout == "" and "REFUSED" in r.stderr,
                  (r.returncode, r.stdout, r.stderr))
        backup = os.path.join(home, ".local", "state", "treelab", "engine-perf-session-backup")
        os.makedirs(backup)
        r = run_tool(["run", "--app", good, "--out", out_dir], home)
        check("E refuses a leftover session backup", r.returncode == 2 and "backup" in r.stderr, r.stderr)
        check("E session untouched", os.path.exists(session) and not os.listdir(backup))
        check("E nothing written to the out folder", not os.path.exists(out_dir))

        # F. running engines from a frozen process list
        def bundle_reader(app_path):
            return {"/Apps/Treelab.app": "sh.treelab.app", "/Applications/cmux.app": "com.cmuxterm.app"}.get(app_path)
        rows = ["101 /Apps/Treelab.app/Contents/MacOS/Treelab", "102 /Applications/cmux.app/Contents/MacOS/cmux",
                "103 /bin/zsh", "104 /Apps/Treelab.app/Contents/Resources/bin/cmux"]
        found = ep.running_engines(rows, "sh.treelab.app", bundle_reader)
        check("F only the Treelab main process", found == [(101, "/Apps/Treelab.app")], found)

    # H. the rusage reader is loaded once: the usage measure reads the engine's tree with the functions of one load and
    # the ctypes types of another (seen 2026-12-02: ArgumentError, expected LP_RusageInfoV2 instance)
    tool = load_tool()
    check("H rusage reader loaded once", tool.load_rusage() is tool.load_rusage())
    try:
        tool.load_rusage().read_tree(tool.load_rusage()._libs(), os.getpid(), "/nonexistent/Treelab.app")
        check("H tree read across two loads", True)
    except Exception as error:  # the crash of the usage measure
        check("H tree read across two loads", False, f"{type(error).__name__}: {error}")

    # I. typing. The key code of "a" types "q" on an AZERTY layout (this Mac's): the reader then quit on the first key
    # and the other keys went to the shell. Only space is the same character on every layout.
    with open(PROBE) as f:
        source = f.read()
    posted = re.findall(r"(?<!func )\bpost\(([^,)]+),", source)
    check("I probe posts only the measured key", bool(posted) and set(posted) == {"measuredKey"}, posted)
    check("I measured key is space", re.search(r"let measuredKey: CGKeyCode = 49\b", source) is not None)
    # The probe is a command-line tool: ScreenCaptureKit aborts it when it creates the capture stream (assertion
    # CGS_REQUIRE_INIT, seen 2026-12-02 in the first live typing run) unless it opened its window-server connection.
    keys_body = source[source.find("func keys("):]
    keys_body = keys_body[:keys_body.find("\n}\n")]
    connect, stream = keys_body.find("CGMainDisplayID()"), keys_body.find("SCStream(")
    check("I probe connects to the window server before its capture stream", 0 <= connect < stream, (connect, stream))
    with tempfile.TemporaryDirectory() as tmp:
        run, sent = typing_run(ep, tmp, reader_ends=True)
        os.environ["CMUX_ENGINE_PERF_TEST"] = "1"
        try:
            run.typing(keys=2)
            error = None
        except Exception as caught:
            error = caught
        finally:
            del os.environ["CMUX_ENGINE_PERF_TEST"]
        check("I typing goes on when the reader ended", error is None, repr(error))
        check("I reader stopped by text sent after the keys", sent[-1:] == ["q"], sent)
        probe_env = os.path.join(tmp, "probe-env.txt")
        env_text = open(probe_env).read() if os.path.exists(probe_env) else ""
        names = [line.split("=", 1)[0] for line in env_text.splitlines() if "=" in line]
        check("I probe gets the scrubbed environment", bool(env_text) and "CMUX_" not in env_text,
              [n for n in names if n.startswith("CMUX_")])    # names only: values may be secrets
    with tempfile.TemporaryDirectory() as tmp:
        run, sent = typing_run(ep, tmp, reader_ends=False)
        try:
            run.typing(keys=2)
            error = None
        except RuntimeError as caught:
            error = caught
        check("I typing stops the run when the reader still runs", error is not None and "reader" in str(error),
              repr(error))

    # J. the terminal reader in a pseudo-terminal: two spaces are two arrivals, "q" ends it with DONE
    with tempfile.TemporaryDirectory() as tmp:
        text, screen, rc = run_reader(ep.READER, tmp, [(b"  ", 3), (b"q", 4)])
        arrivals = [line for line in text.splitlines() if line.isdigit()]
        check("J each space recorded", len(arrivals) == 2, text)
        check("J reader says DONE when it ends", text.splitlines()[-1:] == ["DONE"], text)
        check("J reader exits 0", rc == 0, rc)
        check("J cursor hidden while measuring", b"\x1b[?25l" in screen, screen[:120])

    # K. stop signals leave through the cleanup
    code = ("import importlib.util, os, signal, sys, time\n"
            f"spec = importlib.util.spec_from_file_location('ep', {TOOL!r})\n"
            "ep = importlib.util.module_from_spec(spec)\nspec.loader.exec_module(ep)\n"
            "ep.exit_on_signals()\n"
            "try:\n    os.kill(os.getpid(), signal.SIG%s)\n    time.sleep(5)\n"
            "finally:\n    open(sys.argv[1], 'w').write('cleaned')\n")
    with tempfile.TemporaryDirectory() as tmp:
        for name, rc in (("TERM", 143), ("HUP", 129), ("INT", 130)):
            marker = os.path.join(tmp, f"cleaned-{name}")
            r = subprocess.run([sys.executable, "-I", "-c", code % name, marker], capture_output=True, text=True,
                               timeout=30)
            check(f"K SIG{name} goes through the cleanup", r.returncode == rc and os.path.exists(marker),
                  (r.returncode, r.stderr[-300:]))
        again = code.replace("finally:\n", "finally:\n    os.kill(os.getpid(), signal.SIGTERM)\n"
                             "    os.kill(os.getpid(), signal.SIGINT)\n    time.sleep(0.2)\n")
        marker = os.path.join(tmp, "cleaned-again")
        r = subprocess.run([sys.executable, "-I", "-c", again % "TERM", marker], capture_output=True, text=True,
                           timeout=30)
        check("K a stop signal sent again during the cleanup does not cut it",
              r.returncode == 143 and os.path.exists(marker), (r.returncode, r.stderr[-300:]))
        # A run that ends on its own goes through the same cleanup: a first stop signal that arrives while it runs does
        # not cut it either (ep.measured: the run's measures, then its cleanup).
        ended = ("import importlib.util, os, signal, sys, time\n"
                 f"spec = importlib.util.spec_from_file_location('ep', {TOOL!r})\n"
                 "ep = importlib.util.module_from_spec(spec)\nspec.loader.exec_module(ep)\n"
                 "ep.exit_on_signals()\n"
                 "def cleanup():\n    os.kill(os.getpid(), signal.SIG%s)\n    time.sleep(0.2)\n"
                 "    open(sys.argv[1], 'w').write('cleaned')\n"
                 "sys.exit(ep.measured(lambda: 7, cleanup))\n")
        for name in ("TERM", "INT", "HUP"):
            marker = os.path.join(tmp, f"ended-{name}")
            r = subprocess.run([sys.executable, "-I", "-c", ended % name, marker], capture_output=True, text=True,
                               timeout=30)
            check(f"K SIG{name} during the cleanup of a run that ended does not cut it",
                  r.returncode == 7 and os.path.exists(marker), (r.returncode, r.stderr[-300:]))
        # A stop that arrives just as the measures end is handled by CPython inside the call that blocks the stop
        # signals: the cleanup still runs, then the run leaves with that stop's code.
        late = ended.replace("def cleanup():\n    os.kill(os.getpid(), signal.SIG%s)\n    time.sleep(0.2)\n",
                             "real = signal.pthread_sigmask\n"
                             "def handled_now(how, mask):\n    previous = real(how, mask)\n"
                             "    if how == signal.SIG_BLOCK:\n        raise SystemExit(143)\n    return previous\n"
                             "ep.signal.pthread_sigmask = handled_now\n"
                             "def cleanup():\n")
        marker = os.path.join(tmp, "ended-late")
        r = subprocess.run([sys.executable, "-I", "-c", late, marker], capture_output=True, text=True, timeout=30)
        check("K a stop handled as the cleanup starts does not skip it",
              r.returncode == 143 and os.path.exists(marker), (r.returncode, r.stderr[-300:]))
    check("K a run goes through measured (its cleanup cannot be cut)", "measured(" in inspect.getsource(ep.cmd_run))

    # L. cleanup
    run = ep.Run.__new__(ep.Run)
    run.engine_pid = lambda: 999999             # above macOS's highest pid (99999): never a real process
    run.cli_call = lambda *args, **kwargs: (_ for _ in ()).throw(RuntimeError("no socket"))
    run.wait = lambda seconds, predicate, step=0.1: False
    try:
        run.stop_engine()
        error = None
    except Exception as caught:
        error = caught
    check("L stop survives a process gone between two looks", error is None, repr(error))
    with tempfile.TemporaryDirectory() as tmp:
        run = ep.Run.__new__(ep.Run)
        run.out, run.restored = tmp, "yes"       # "yes": the real saved session is never looked at
        child = subprocess.Popen(["/bin/sleep", "30"])
        run.servers = [child]
        run.stop_engine = lambda: None
        run.cleanup()
        check("L helpers ended and waited for", child.returncode is not None, child.returncode)
        if child.returncode is None:
            child.kill()
            child.wait()

    # M. under the team's stand-in, in cmuxOnly only. No team identity (an empty keychain listing) and a session backup
    # left by an interrupted run: refused for the identity first, so neither this tool nor one without the stand-in
    # (stopped by the backup) ever launches anything.
    with tempfile.TemporaryDirectory() as tmp:
        home = os.path.join(tmp, "home")
        backup = os.path.join(home, ".local", "state", "treelab", "engine-perf-session-backup")
        os.makedirs(backup)
        saved = os.path.join(backup, "session-sh.treelab.app.json")
        with open(saved, "w") as f:
            f.write("saved")
        listing = os.path.join(tmp, "no-identities")
        with open(listing, "w") as f:
            f.write("     0 valid identities found\n")
        app = make_app(tmp, "Treelab.app", "sh.treelab.app")
        out_dir = os.path.join(tmp, "out")
        r = run_tool(["run", "--app", app, "--out", out_dir], home, under=False,
                     extra={"TEAM_STANDIN_TEST_IDENTITIES": listing, "TMPDIR": tmp})
        check("M no team identity: rc 2, nothing on stdout", r.returncode == 2 and r.stdout == "",
              (r.returncode, r.stdout[-300:]))
        check("M says the team's identity is missing",
              "no Apple Development identity of team G7Z5T23RVC" in r.stderr, r.stderr[-300:])
        check("M checked before the session backup refusal", "interrupted run" not in r.stderr, r.stderr[-300:])
        check("M backup untouched, no out folder", open(saved).read() == "saved" and not os.path.exists(out_dir))
        # Under a stand-in signed ad hoc (the engine would refuse it): the tool runs again under it with all its
        # arguments, so it reaches the session backup refusal, and launches nothing.
        r = run_tool(["run", "--app", app, "--out", out_dir], home, under=False,
                     extra={"TEAM_STANDIN_TEST_ADHOC": "1", "TMPDIR": tmp})
        check("M under the stand-in, with its arguments: stops at the session backup refusal (rc 2)",
              r.returncode == 2 and "interrupted run" in r.stderr, (r.returncode, r.stderr[-300:]))
        check("M under the stand-in: backup untouched, no out folder",
              open(saved).read() == "saved" and not os.path.exists(out_dir))
    with open(TOOL) as tool, open(PROBE) as probe:
        tool_text = tool.read()
        modes = set(re.findall(r"CMUX_SOCKET_MODE=[A-Za-z]*", tool_text + probe.read()))
    check("M the engine is launched in cmuxOnly only", modes == {"CMUX_SOCKET_MODE=cmuxOnly"}, sorted(modes))
    # `open` launches the engine when it is not running: every call of it sets cmuxOnly, even one meant to bring a
    # running engine to the front (it may have died meanwhile).
    opens = re.findall(r"\[\"/usr/bin/open\"[^\]]*\]", tool_text)
    check("M every open of the engine sets cmuxOnly",
          bool(opens) and all('"CMUX_SOCKET_MODE=cmuxOnly"' in call for call in opens), opens)

    # G. the screen probe compiles and refuses what is not a Treelab before doing anything
    if shutil.which("xcrun"):
        with tempfile.TemporaryDirectory() as tmp:
            binary = os.path.join(tmp, "perf-probe")
            r = subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-o", binary, PROBE], capture_output=True,
                               text=True)
            check("G probe compiles", r.returncode == 0, r.stderr[-800:])
            if r.returncode == 0:
                r = subprocess.run([binary, "keys", str(os.getpid()), "1"], capture_output=True, text=True, timeout=30)
                check("G probe refuses keys to a process that is not a Treelab",
                      r.returncode == 2 and "REFUSED" in r.stderr, (r.returncode, r.stderr[-300:]))
                missing = os.path.join(tmp, "missing", "Other.app")
                r = subprocess.run([binary, "launch", missing, tmp, "1000"], capture_output=True, text=True, timeout=30)
                check("G probe refuses to launch an app that is not a Treelab",
                      r.returncode == 2 and "REFUSED" in r.stderr, (r.returncode, r.stderr[-300:]))
    else:
        check("G xcrun present", False)

    print(f"{'FAILED' if FAILS else 'PASSED'}: {len(FAILS)} failure(s)")
    return 1 if FAILS else 0


if __name__ == "__main__":
    sys.exit(main())
