#!/usr/bin/env python3
"""Tests scripts/treelab/engine-perf.py offline: no Treelab is launched, no real session file is read or moved.

  A. statistics: median (odd and even counts), p95 by nearest rank, verdict at the exact budget bounds, for a ceiling
     (launch, latency, tab, memory) and for a floor (throughput);
  B. typing latencies: posts, the terminal program's arrival times and screen frames joined key by key; a key that
     never arrived or never changed the screen is counted as lost, never as fast;
  C. summarize on a frozen run folder: KEY=value per measure with its budget and verdict, rc 0 when every measure is
     within its budget, rc 1 when one is over or missing; the first launch (cold) is kept apart from the median;
  D. files: a file changed after the start mark is listed, one changed before is not, an excluded folder is skipped,
     a folder that cannot be read is named instead of failing;
  E. refusals (rc 2, nothing on stdout, nothing moved): no app, the user's cmux, another app, a Treelab without its
     bundled CLI, a session backup left by an interrupted run (in a throwaway home);
  F. running engines read from a frozen process list: a Treelab bundle counts, the user's cmux and other apps do not;
  G. the screen probe compiles (swiftc -typecheck);
  H. the rusage reader is loaded once, so a tree read mixing two calls of load_rusage() works (the usage measure).
Usage: python3 scripts/treelab/test-engine-perf.py   (exit 0 = all pass)
"""
import importlib.util
import os
import plistlib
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


def run_tool(args, home):
    env = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": home, "ENGINE_PERF_TEST_HOME": home,
           "TMPDIR": os.environ.get("TMPDIR", "/tmp")}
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

    # G. the screen probe compiles
    if shutil.which("xcrun"):
        r = subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-typecheck", PROBE], capture_output=True, text=True)
        check("G probe typechecks", r.returncode == 0, r.stderr[-800:])
    else:
        check("G xcrun present", False)

    print(f"{'FAILED' if FAILS else 'PASSED'}: {len(FAILS)} failure(s)")
    return 1 if FAILS else 0


if __name__ == "__main__":
    sys.exit(main())
