#!/usr/bin/env python3
"""Samples a wm process's memory by state, without changing it.

Writes <out>/samples.tsv (one row per sample), <out>/events.tsv (log lines
that mark a state change, with the time they were first seen) and, when the
operator has been idle for --heap-idle seconds, <out>/heap-<n>.txt from
`heap --sortBySize` (the one call that suspends the target, for under 2 s).

    mem-watch.py --pid PID --out DIR [--interval 2] [--vmmap-every 5]
                 [--heap-idle 30 --heap-max 6] [--seconds 3600]
                 [--log PATH --trace PATH]
"""
import argparse
import os
import re
import subprocess
import sys
import time

SIZE = {"K": 1024, "M": 1024 ** 2, "GB": 1024 ** 3, "G": 1024 ** 3, "B": 1}
ROWS = [
    ("ca", "CoreAnimation"), ("iosurf", "IOSurface"), ("cgraster", "CG raster data"),
    ("mlarge", "MALLOC_LARGE"), ("mlarge_empty", "MALLOC_LARGE (empty)"),
    ("msmall", "MALLOC_SMALL"), ("msmall_empty", "MALLOC_SMALL (empty)"),
    ("stack", "Stack"), ("data", "__DATA"), ("mapped", "mapped file"),
]
COLUMNS = ["t", "hidle_s", "foot_mb", "peak_mb"] + [k + "_kb" for k, _ in ROWS]
EVENT = re.compile(r"overview: (open|close)|daemon ready|workspace|slide")


def kb(text):
    m = re.match(r"([\d.]+)([KMG]|GB|B)?", text)
    return int(float(m.group(1)) * SIZE.get(m.group(2) or "B", 1)) // 1024 if m else -1


def run(*args):
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=20).stdout
    except (subprocess.TimeoutExpired, OSError):
        return ""


def hidle():
    out = run("ioreg", "-c", "IOHIDSystem")
    m = re.search(r'"HIDIdleTime" = (\d+)', out)
    return int(m.group(1)) // 10 ** 9 if m else -1


def sample(pid, want_vmmap):
    out = run("footprint", "--pid", str(pid))
    foot = re.search(r"phys_footprint:\s+([\d.]+)\s*(\w+)", out)
    peak = re.search(r"phys_footprint_peak:\s+([\d.]+)\s*(\w+)", out)
    row = {"foot_mb": -1.0, "peak_mb": -1.0}
    for key, m in (("foot_mb", foot), ("peak_mb", peak)):
        if m:
            unit = m.group(2)
            row[key] = float(m.group(1)) * (1024 if unit == "GB" else 1) / (1024 if unit == "KB" else 1)
    for name, _ in ROWS:
        row[name + "_kb"] = ""
    if want_vmmap:
        for line in run("vmmap", "--summary", str(pid)).splitlines():
            for name, prefix in ROWS:
                if line.startswith(prefix + " ") and row[name + "_kb"] == "":
                    parts = line[len(prefix):].split()
                    if len(parts) >= 8:
                        row[name + "_kb"] = kb(parts[1])
    return row


def tail_new(path, state, sink):
    """Append lines added to path since the last call; return state-changing ones."""
    try:
        size = os.path.getsize(path)
        with open(path, "rb") as handle:
            if state.get(path) is None or size < state[path]:
                handle.seek(max(0, size - 4096))
                handle.readline()
            else:
                handle.seek(state[path])
            data = handle.read()
            state[path] = handle.tell()
    except OSError:
        return []
    marked = []
    for line in data.decode("utf-8", "replace").splitlines():
        if EVENT.search(line):
            marked.append(line.strip()[:200])
    if marked:
        sink.write("".join(f"{time.time():.3f}\t{line}\n" for line in marked))
        sink.flush()
    return marked


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--pid", type=int, required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--interval", type=float, default=2)
    parser.add_argument("--vmmap-every", type=int, default=5)
    parser.add_argument("--heap-idle", type=int, default=30)
    parser.add_argument("--heap-max", type=int, default=6)
    parser.add_argument("--seconds", type=float, default=3600)
    parser.add_argument("--log", default=os.path.expanduser(
        "~/Library/Application Support/mac-overflow-overview/daemon.log"))
    parser.add_argument("--trace", default=os.path.expanduser(
        "~/Library/Application Support/mac-overflow-overview/trace.log"))
    args = parser.parse_args()
    os.makedirs(args.out, exist_ok=True)
    started = time.time()
    last_sample = last_heap = 0.0
    heaps = count = 0
    state = {}
    with open(os.path.join(args.out, "samples.tsv"), "a") as samples, \
            open(os.path.join(args.out, "events.tsv"), "a") as events:
        if samples.tell() == 0:
            samples.write("\t".join(COLUMNS) + "\n")
        while time.time() - started < args.seconds:
            if time.time() - last_sample < args.interval:
                time.sleep(0.2)
                continue
            last_sample = time.time()
            idle = hidle()
            marked = tail_new(args.log, state, events)
            tail_new(args.trace, state, events)
            count += 1
            row = sample(args.pid, count % args.vmmap_every == 1)
            values = [f"{last_sample:.3f}", idle, f"{row['foot_mb']:.1f}", f"{row['peak_mb']:.1f}"] + [row[k + "_kb"] for k, _ in ROWS]
            samples.write("\t".join(str(v) for v in values) + "\n")
            samples.flush()
            if marked:
                events.write(f"{last_sample:.3f}\tSAMPLE\tfoot={row['foot_mb']:.1f}\n")
            if (idle >= args.heap_idle and heaps < args.heap_max
                    and time.time() - last_heap >= args.heap_idle):
                heaps += 1
                last_heap = time.time()
                dump = run("heap", "--sortBySize", str(args.pid))
                name = os.path.join(args.out, f"heap-{heaps}-{int(last_heap)}.txt")
                with open(name, "w") as handle:
                    handle.write(dump)
                events.write(f"{last_heap:.3f}\tHEAP\t{os.path.basename(name)}\t{len(dump)} chars\n")
                events.flush()
    return 0


if __name__ == "__main__":
    sys.exit(main())
