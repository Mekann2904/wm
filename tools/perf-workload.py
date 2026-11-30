#!/usr/bin/env python3
from __future__ import annotations

import argparse
import ctypes
import ctypes.util
import json
import os
import resource
import shutil
import subprocess
import sys
import tempfile
import time

USAGE = """CPU time of the running daemon over a scripted workload.

Checks that the CLI is the executable the daemon runs, compiles
tools/perf-workload.swift, puts the focused window, the active workspace, the
visible columns and the pointer back when it ends, runs each phase --repeat
times and prints per phase the daemon CPU milliseconds, the wall seconds, the
number of CLI calls and their p50. The CPU time comes from proc_pid_rusage of
the daemon, so it counts the main thread, the AX lanes and the capture queue
alike. The scratch phase opens kitty windows in a new workspace on the
monitor, pans them and closes them again.

    python3 tools/perf-workload.py --cli PATH --monitor ID --out DIR [--repeat N]
        [--phases status,focus,workspace,columns,scratch,overview,idle] [--idle-secs S] [--self-test]"""

TOOLS_DIR = os.path.dirname(os.path.realpath(__file__))
PACKAGE = os.path.dirname(TOOLS_DIR)
ALL_PHASES = ["status", "focus", "workspace", "columns", "scratch", "overview", "idle"]
TICK_COMMAND = 'while true; do printf "\\r%%s " "$(date +%%T.%%N | cut -c1-12)"; sleep %g; done'
SETTLE = 0.6
QUIET_BEFORE_IDLE = 10.0


class RUsageInfoV2(ctypes.Structure):
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [
        (name, ctypes.c_uint64) for name in (
            "user_time", "system_time", "pkg_idle_wkups", "interrupt_wkups", "pageins", "wired_size",
            "resident_size", "phys_footprint", "proc_start_abstime", "proc_exit_abstime", "child_user_time",
            "child_system_time", "child_pkg_idle_wkups", "child_interrupt_wkups", "child_pageins",
            "child_elapsed_abstime", "diskio_bytesread", "diskio_byteswritten")]


def rusage(pid):
    libc = ctypes.CDLL(ctypes.util.find_library("c"), use_errno=True)
    info = RUsageInfoV2()
    if libc.proc_pid_rusage(pid, 2, ctypes.byref(info)) != 0:
        raise OSError("proc_pid_rusage(%d) failed: %s" % (pid, os.strerror(ctypes.get_errno())))
    return info


class Timebase(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]


TICKS_TO_NS = [1.0]


def calibrate():
    """proc_pid_rusage reports user and system time in mach ticks on Apple Silicon.

    A 133 ms burn reads as 3.19 ms there, the ratio mach_timebase_info names
    (125/3). The factor is measured on this process and checked against the
    timebase, so a fixed macOS keeps factor 1.
    """
    libc = ctypes.CDLL(ctypes.util.find_library("c"), use_errno=True)
    base = Timebase()
    libc.mach_timebase_info(ctypes.byref(base))
    before = rusage(os.getpid())
    started = time.process_time()
    total = 0
    for value in range(1_500_000):
        total += value
    burned = (time.process_time() - started) * 1000.0
    reported = (rusage(os.getpid()).user_time + rusage(os.getpid()).system_time
                - before.user_time - before.system_time) / 1_000_000.0
    factor = burned / reported if reported > 0 else 0.0
    timebase = base.numer / float(base.denom)
    if factor <= 0 or (abs(factor - timebase) > 0.02 * timebase and abs(factor - 1.0) > 0.02):
        raise SystemExit("proc_pid_rusage time unit is neither ticks (%.3f) nor nanoseconds: measured %.3f" % (
            timebase, factor))
    TICKS_TO_NS[0] = timebase if abs(factor - timebase) <= 0.02 * timebase else 1.0
    return factor, timebase, burned


def cpu_ms(info):
    return (info.user_time + info.system_time) * TICKS_TO_NS[0] / 1_000_000.0


def percentile(values, fraction):
    ordered = sorted(values)
    position = (len(ordered) - 1) * fraction
    low = int(position)
    high = min(low + 1, len(ordered) - 1)
    return ordered[low] + (ordered[high] - ordered[low]) * (position - low)


def layout_summary(status):
    monitors = []
    for monitor in status["monitors"]:
        workspaces = [(w["id"], len(w["columns"]), len(w["floating"]), w["active"]) for w in monitor["workspaces"]]
        monitors.append({"id": monitor["id"], "visible": monitor["visibleColumns"], "workArea": monitor["workArea"],
                         "workspaces": workspaces})
    return {"focused": status.get("focusedWindow"), "monitors": monitors, "space": status.get("space")}


def same_layout(a, b):
    return [m["workspaces"] for m in a["monitors"]] == [m["workspaces"] for m in b["monitors"]]


class Workload:
    def __init__(self, cli, monitor, helper, out, kitten):
        self.cli = cli
        self.monitor = monitor
        self.helper = helper
        self.out = out
        self.kitten = kitten
        self.pid = 0
        self.rows = []
        self.errors = 0
        self.opened = []

    def call(self, *args):
        started = time.monotonic()
        done = subprocess.run([self.cli] + [str(a) for a in args], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if done.returncode != 0:
            self.errors += 1
            sys.stderr.write("%s exited %d: %s\n" % (" ".join(str(a) for a in args), done.returncode,
                                                       done.stderr.decode("utf-8", "replace").strip()))
        return (time.monotonic() - started) * 1000.0, done.stdout.decode("utf-8", "replace")

    def status(self):
        _, text = self.call("status")
        return json.loads(text)

    def helper_run(self, *args):
        return subprocess.run([self.helper] + [str(a) for a in args], stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, text=True)

    def phase(self, label, rep, body):
        before = rusage(self.pid)
        started = time.monotonic()
        calls, notes = body()
        time.sleep(SETTLE)
        wall = time.monotonic() - started
        after = rusage(self.pid)
        row = {"phase": label, "rep": rep, "wall_s": round(wall, 3), "cpu_ms": round(cpu_ms(after) - cpu_ms(before), 2),
               "calls": len(calls), "p50_ms": round(percentile(calls, 0.5), 2) if calls else 0.0,
               "p99_ms": round(percentile(calls, 0.99), 2) if calls else 0.0,
               "footprint_mb": round(after.phys_footprint / 1048576.0, 1)}
        row.update(notes)
        self.rows.append(row)
        print("workload %-9s rep=%d wall=%.2fs cpu=%.2fms calls=%d p50=%.2fms p99=%.2fms footprint=%.1fMB %s" % (
            label, rep, row["wall_s"], row["cpu_ms"], row["calls"], row["p50_ms"], row["p99_ms"], row["footprint_mb"],
            " ".join("%s=%s" % (k, v) for k, v in notes.items())), flush=True)

    def monitor_of(self):
        status = self.status()
        for monitor in status["monitors"]:
            if monitor["id"] == self.monitor:
                return status, monitor
        raise SystemExit("monitor %d is not connected" % self.monitor)

    def restore(self, saved):
        for monitor in saved["status"]["monitors"]:
            self.call("workspace", monitor["active"], "--monitor", monitor["id"])
            self.call("columns", monitor["visible"], "--monitor", monitor["id"])
        if saved["focused"]:
            self.call("focus", saved["focused"])
        self.helper_run("warp", saved["pointer"][0], saved["pointer"][1])

    def save(self):
        status, monitor = self.monitor_of()
        per_monitor = []
        for other in status["monitors"]:
            active = next((w["id"] for w in other["workspaces"] if w["active"]), None)
            per_monitor.append({"id": other["id"], "active": active, "visible": other["visibleColumns"]})
        pointer = self.helper_run("pointer").stdout.split()
        return {"status": {"monitors": per_monitor}, "focused": status.get("focusedWindow"),
                "pointer": (float(pointer[0]), float(pointer[1])), "layout": layout_summary(status),
                "workArea": monitor["workArea"], "frame": monitor.get("frame") or monitor["workArea"]}

    def phase_status(self, count):
        def body():
            calls = []
            for _ in range(count):
                ms, _ = self.call("status")
                calls.append(ms)
            return calls, {}
        return body

    def phase_focus(self, pairs):
        def body():
            calls = []
            for _ in range(pairs):
                for direction in ("left", "right"):
                    ms, _ = self.call("focus", direction)
                    calls.append(ms)
                    time.sleep(0.25)
            return calls, {}
        return body

    def phase_workspace(self, pairs):
        def body():
            status, monitor = self.monitor_of()
            active = next(w["id"] for w in monitor["workspaces"] if w["active"])
            other = next((w["id"] for w in monitor["workspaces"] if w["id"] != active), None)
            if other is None:
                return [], {"skipped": "one workspace"}
            calls = []
            for _ in range(pairs):
                for target in (other, active):
                    ms, _ = self.call("workspace", target, "--monitor", self.monitor)
                    calls.append(ms)
                    time.sleep(0.4)
            return calls, {"windows": sum(len(c) for w in monitor["workspaces"] for c in w["columns"])}
        return body

    def phase_columns(self, pairs):
        def body():
            status, monitor = self.monitor_of()
            current = monitor["visibleColumns"]
            other = 3 if current != 3 else 2
            calls = []
            for _ in range(pairs):
                for target in (other, current):
                    ms, _ = self.call("columns", target, "--monitor", self.monitor)
                    calls.append(ms)
                    time.sleep(0.4)
            return calls, {"from": current, "to": other}
        return body

    def phase_scratch(self, windows, pans):
        def body():
            status, monitor = self.monitor_of()
            active = next(w["id"] for w in monitor["workspaces"] if w["active"])
            scratch = max(w["id"] for w in monitor["workspaces"]) + 1
            area = monitor["workArea"]
            self.helper_run("warp", area["x"] + area["width"] / 2, area["y"] + area["height"] / 2)
            self.call("workspace", scratch, "--monitor", self.monitor)
            calls, opened = [], 0
            for _ in range(windows):
                ms, text = self.call_kitten_launch()
                calls.append(ms)
                opened += 1
                time.sleep(0.5)
            time.sleep(1.0)
            before_pans = rusage(self.pid)
            pan_calls = []
            for index in range(pans):
                ms, _ = self.call("pan", "+1" if index % 2 == 0 else "-1")
                pan_calls.append(ms)
                time.sleep(0.25)
            time.sleep(SETTLE)
            pan_cpu = cpu_ms(rusage(self.pid)) - cpu_ms(before_pans)
            for window in self.opened:
                subprocess.run([self.kitten, "@", "close-window", "--match", "id:%d" % window],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            self.opened = []
            time.sleep(1.0)
            self.call("workspace", active, "--monitor", self.monitor)
            return pan_calls, {"opened": opened, "pan_cpu_ms": round(pan_cpu, 2),
                               "open_p50_ms": round(percentile(calls, 0.5), 2) if calls else 0.0}
        return body

    def call_kitten_launch(self, command=None):
        started = time.monotonic()
        args = [self.kitten, "@", "launch", "--type=os-window", "--title", "wm-perf-tick"]
        if command:
            args += ["bash", "-c", command]
        done = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if done.returncode != 0:
            self.errors += 1
            sys.stderr.write("kitten launch exited %d: %s\n" % (done.returncode, done.stderr.decode("utf-8", "replace").strip()))
            return (time.monotonic() - started) * 1000.0, ""
        text = done.stdout.decode("utf-8", "replace").strip()
        if text.isdigit():
            self.opened.append(int(text))
        return (time.monotonic() - started) * 1000.0, text

    def phase_overview(self, hold, windows, hz):
        def body():
            _, monitor_status = self.monitor_of()
            active = next(w["id"] for w in monitor_status["workspaces"] if w["active"])
            scratch = max(w["id"] for w in monitor_status["workspaces"]) + 1
            area = monitor_status["workArea"]
            self.helper_run("warp", area["x"] + area["width"] / 2, area["y"] + area["height"] / 2)
            self.call("workspace", scratch, "--monitor", self.monitor)
            opens = []
            for _ in range(windows):
                ms, _ = self.call_kitten_launch(TICK_COMMAND % (1.0 / hz))
                opens.append(ms)
                time.sleep(0.4)
            time.sleep(1.5)
            saved = self.save()
            frame = monitor_status.get("frame") or saved["frame"]
            min_area = frame["width"] * frame["height"] * 0.5
            watcher = subprocess.Popen([self.helper, "watch-overlay", str(self.pid), str(min_area), "4"],
                                       stdout=subprocess.PIPE, text=True)
            start = watcher.stdout.readline().split()
            if len(start) != 2 or start[0] != "START":
                raise SystemExit("watch-overlay did not start: %r" % start)
            offset = time.monotonic_ns() - int(start[1])
            time.sleep(0.2)
            ms, _ = self.call("overview", "on")
            sent = time.monotonic_ns() - offset
            seen = watcher.stdout.readline().split()
            watcher.wait()
            first = (int(seen[1]) - sent) / 1e6 if len(seen) == 2 and seen[0] == "SEEN" else -1.0
            time.sleep(hold)
            before_hold = rusage(self.pid)
            hold_started = time.monotonic()
            time.sleep(3.0)
            after_hold = rusage(self.pid)
            hold_cpu = cpu_ms(after_hold) - cpu_ms(before_hold)
            hold_wall = time.monotonic() - hold_started
            off_ms, _ = self.call("overview", "off")
            for window in self.opened:
                subprocess.run([self.kitten, "@", "close-window", "--match", "id:%d" % window],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            self.opened = []
            time.sleep(1.0)
            self.call("workspace", active, "--monitor", self.monitor)
            return [ms], {"first_visible_ms": round(first, 1), "off_p50_ms": round(off_ms, 2),
                          "hold_cpu_pct": round(100.0 * hold_cpu / (hold_wall * 1000.0), 2),
                          "hold_footprint_mb": round(after_hold.phys_footprint / 1048576.0, 1),
                          "opened": len(opens),
                          "open_p50_ms": round(percentile(opens, 0.5), 2) if opens else 0.0}
        return body

    def phase_idle(self, seconds):
        def body():
            time.sleep(QUIET_BEFORE_IDLE)
            before = rusage(self.pid)
            started = time.monotonic()
            time.sleep(seconds)
            wall = time.monotonic() - started
            used = cpu_ms(rusage(self.pid)) - cpu_ms(before)
            return [], {"cpu_pct": round(100.0 * used / (wall * 1000.0), 3)}
        return body


def daemon_pid(cli):
    done = subprocess.run([cli, "status"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    if done.returncode != 0:
        raise SystemExit("no daemon answers %s status" % cli)
    executable = json.loads(done.stdout).get("executablePath", "")
    if os.path.realpath(executable) != os.path.realpath(cli):
        raise SystemExit("the daemon runs %s, not %s; pass the daemon's own executable as --cli" % (executable, cli))
    listed = subprocess.run(["ps", "-axo", "pid=,command="], stdout=subprocess.PIPE, text=True).stdout
    pids = []
    for line in listed.splitlines():
        parts = line.strip().split(None, 2)
        if len(parts) != 3 or parts[2].strip() != "daemon":
            continue
        if os.path.realpath(parts[1]) == os.path.realpath(executable):
            pids.append(int(parts[0]))
    if len(pids) != 1:
        raise SystemExit("expected one daemon process for %s, found %s" % (executable, pids))
    return pids[0]


def self_test():
    failures = 0
    factor, timebase, burned = calibrate()
    print("probe time unit: factor %.4f, timebase %.4f, burn %.1f ms" % (factor, timebase, burned))
    info = rusage(os.getpid())
    mine = resource.getrusage(resource.RUSAGE_SELF)
    gap = abs(cpu_ms(info) - (mine.ru_utime + mine.ru_stime) * 1000.0)
    print("probe own cpu: rusage %.2fms, getrusage %.2fms, gap %.2fms" % (cpu_ms(info), (mine.ru_utime + mine.ru_stime) * 1000.0, gap))
    if gap > 5.0:
        print("SELF-TEST FAILED: proc_pid_rusage offsets disagree with getrusage")
        failures += 1
    if percentile([1, 2, 3, 4], 0.5) != 2.5 or percentile([5], 0.99) != 5:
        print("SELF-TEST FAILED: percentile interpolation")
        failures += 1
    sample = {"focusedWindow": 7, "monitors": [{"id": 3, "visibleColumns": 2, "workArea": {"x": 0, "y": 0, "width": 10, "height": 8},
                                                 "workspaces": [{"id": 1, "columns": [[1, 2], [3]], "floating": [9], "active": True}]}]}
    summary = layout_summary(sample)
    if summary["focused"] != 7 or summary["monitors"][0]["workspaces"] != [(1, 2, 1, True)] or not same_layout(summary, summary):
        print("SELF-TEST FAILED: layout summary")
        failures += 1
    if same_layout(summary, {"monitors": [{"workspaces": [(1, 2, 0, True)]}]}):
        print("SELF-TEST FAILED: a closed floating window must change the layout")
        failures += 1
    if failures:
        return 1
    print("SELF-TEST PASSED: CPU offsets, percentile interpolation, layout comparison")
    return 0


def main():
    parser = argparse.ArgumentParser(description="CPU time of the running daemon over a scripted workload")
    parser.add_argument("--cli")
    parser.add_argument("--monitor", type=int, default=0)
    parser.add_argument("--out")
    parser.add_argument("--repeat", type=int, default=1)
    parser.add_argument("--phases", default=",".join(ALL_PHASES))
    parser.add_argument("--idle-secs", type=float, default=30.0)
    parser.add_argument("--overview-windows", type=int, default=4)
    parser.add_argument("--overview-hz", type=float, default=10.0)
    parser.add_argument("--overview-hold", type=float, default=12.0)
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        sys.exit(self_test())
    if not args.cli or not args.out or not args.monitor:
        sys.exit(USAGE)
    phases = [p for p in args.phases.split(",") if p]
    unknown = [p for p in phases if p not in ALL_PHASES]
    if unknown:
        sys.exit("unknown phases %s; choose from %s" % (unknown, ALL_PHASES))
    cli = os.path.realpath(args.cli)
    kitten = shutil.which("kitten")
    if not kitten and "scratch" in phases:
        sys.exit("the scratch phase requires kitten")
    os.makedirs(args.out, exist_ok=True)
    work = tempfile.mkdtemp(prefix="wm-perf-workload-")
    helper = os.path.join(work, "perf-workload")
    built = subprocess.run(["swiftc", "-O", os.path.join(TOOLS_DIR, "perf-workload.swift"), "-o", helper],
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if built.returncode != 0:
        sys.exit("perf-workload.swift did not compile:\n" + built.stdout.decode("utf-8", "replace"))
    try:
        run(cli, args, phases, helper, kitten)
    finally:
        shutil.rmtree(work, ignore_errors=True)


def run(cli, args, phases, helper, kitten):
    factor, timebase, _ = calibrate()
    print("workload time unit: proc_pid_rusage factor %.4f (timebase %.4f)" % (factor, timebase), flush=True)
    workload = Workload(cli, args.monitor, helper, args.out, kitten)
    workload.pid = daemon_pid(cli)
    saved = workload.save()
    path = os.path.join(args.out, "workload.tsv")
    with open(path, "w", encoding="utf-8") as handle:
        handle.write("phase\trep\twall_s\tcpu_ms\tcalls\tp50_ms\tp99_ms\tfootprint_mb\tnote\n")
    print("workload daemon pid=%d cli=%s monitor=%d phases=%s repeat=%d" % (workload.pid, cli, args.monitor,
                                                                             ",".join(phases), args.repeat), flush=True)
    restored = False
    try:
        for rep in range(1, args.repeat + 1):
            for name in phases:
                if name == "status":
                    body = workload.phase_status(100)
                elif name == "focus":
                    body = workload.phase_focus(10)
                elif name == "workspace":
                    body = workload.phase_workspace(8)
                elif name == "columns":
                    body = workload.phase_columns(5)
                elif name == "scratch":
                    body = workload.phase_scratch(4, 12)
                elif name == "overview":
                    body = workload.phase_overview(args.overview_hold, args.overview_windows, args.overview_hz)
                else:
                    body = workload.phase_idle(args.idle_secs)
                workload.phase(name, rep, body)
                with open(path, "a", encoding="utf-8") as handle:
                    row = workload.rows[-1]
                    note = json.dumps({k: v for k, v in row.items() if k not in (
                        "phase", "rep", "wall_s", "cpu_ms", "calls", "p50_ms", "p99_ms", "footprint_mb")}, sort_keys=True)
                    cells = [row["phase"], row["rep"], row["wall_s"], row["cpu_ms"], row["calls"], row["p50_ms"],
                             row["p99_ms"], row["footprint_mb"], note]
                    handle.write("\t".join(str(cell) for cell in cells) + "\n")
    finally:
        workload.restore(saved)
        time.sleep(1.0)
        after = workload.save()
        restored = same_layout(saved["layout"], after["layout"]) and saved["focused"] == after["focused"]
        shutil.rmtree(os.path.dirname(helper), ignore_errors=True)
    with open(os.path.join(args.out, "workload.json"), "w", encoding="utf-8") as handle:
        json.dump({"cli": cli, "pid": workload.pid, "monitor": args.monitor, "rows": workload.rows,
                   "errors": workload.errors, "restored": restored,
                   "before": saved["layout"], "after": after["layout"]}, handle, indent=1, sort_keys=True)
    totals = {}
    for row in workload.rows:
        totals.setdefault(row["phase"], []).append(row["cpu_ms"])
    summary = " ".join("%s=%s" % (name, "/".join("%.1f" % v for v in values)) for name, values in totals.items())
    print("perf-workload: daemon cpu ms per repetition (%s), errors=%d, layout restored=%s -> %s" % (
        summary, workload.errors, restored, os.path.realpath(args.out)))
    return 1 if workload.errors or not restored else 0


if __name__ == "__main__":
    sys.exit(main())
