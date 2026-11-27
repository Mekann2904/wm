#!/usr/bin/env python3
import argparse
import json
import re
import sys

LINE = re.compile(r"^\[moo-trace\] ([\d.]+) (.*)$")
WRITE_OK = re.compile(r"^write ok id=(\d+) pid=(\d+) owner=(\S+) ([\d.]+)ms$")
BUSY = re.compile(r"^write busy-retry id=\d+ pid=(\d+)")
FAILED = re.compile(r"^write FAILED id=\d+ pid=(\d+)")
DRAIN_BEGIN = re.compile(r"^drain begin pid=(\d+) windows=(\d+) calls=(\d+)")
DRAIN_END = re.compile(r"^drain end pid=(\d+) total=([\d.]+)ms")
GATE_READS = re.compile(r"gate-reads=([\d.]+)ms")
IPC = re.compile(r"^ipc (\S+)")
FOCUS_APPLY = re.compile(
    r"^focus apply id=(\d+) pid=(\d+) owner=(\S+)"
    r" activate=(([\d.]+)ms|skip) raise=(([\d.]+)ms|skip) write=([\d.]+)ms"
)
SCAN_DIFF = re.compile(
    r"^scan diff listed=(\d+) added=(\d+) walked=(\d+) discovered=(\d+) total=([\d.]+)ms"
)


def percentile(sorted_values, p):
    if not sorted_values:
        return None
    return sorted_values[min(len(sorted_values) - 1, int(p * len(sorted_values)))]


def summarize(values):
    if not values:
        return None
    v = sorted(values)
    return {
        "n": len(v),
        "p50": percentile(v, 0.5),
        "p90": percentile(v, 0.9),
        "p99": percentile(v, 0.99),
        "max": v[-1],
        "mean": round(sum(v) / len(v), 3),
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("path", nargs="?", default=None)
    ap.add_argument("--since-offset", type=int, default=0)
    ap.add_argument("--group-by", choices=["owner", "pid"], default="owner")
    args = ap.parse_args()

    path = args.path
    if path is None:
        import os

        path = os.path.expanduser(
            "~/Library/Application Support/mac-overflow-overview/trace.log"
        )
    with open(path, "rb") as f:
        if args.since_offset:
            f.seek(args.since_offset)
        raw = f.read()

    writes = {}
    busy = {}
    failed = {}
    drain_totals = {}
    calls_hist = {}
    gate = []
    ipc_commands = {}
    write_lines_per_ipc = []
    focus_activate = []
    focus_activate_skipped = 0
    focus_raise = []
    focus_write = []
    scan_totals = []
    scan_discovered = 0
    scan_added = 0
    scan_walked = 0

    current_ipc = None
    writes_since_ipc = 0

    for line in raw.decode(errors="replace").splitlines():
        m = LINE.match(line)
        if not m:
            continue
        _ts, msg = m.groups()

        m = IPC.match(msg)
        if m:
            if current_ipc is not None:
                write_lines_per_ipc.append({"ipc": current_ipc, "writes": writes_since_ipc})
            current_ipc = msg
            writes_since_ipc = 0
            ipc_commands[current_ipc] = ipc_commands.get(current_ipc, 0) + 1
            continue

        m = WRITE_OK.match(msg)
        if m:
            _wid, pid, owner, ms = m.groups()
            key = owner if args.group_by == "owner" else pid
            writes.setdefault(key, []).append(float(ms))
            writes_since_ipc += 1
            continue

        m = BUSY.match(msg)
        if m:
            busy[m.group(1)] = busy.get(m.group(1), 0) + 1
            continue

        m = FAILED.match(msg)
        if m:
            failed[m.group(1)] = failed.get(m.group(1), 0) + 1
            continue

        m = DRAIN_BEGIN.match(msg)
        if m:
            _pid, _windows, calls = m.groups()
            c = int(calls)
            calls_hist[c] = calls_hist.get(c, 0) + 1
            continue

        m = DRAIN_END.match(msg)
        if m:
            pid, total = m.groups()
            drain_totals.setdefault(pid, []).append(float(total))
            continue

        m = GATE_READS.search(msg)
        if m:
            gate.append(float(m.group(1)))
            continue

        m = FOCUS_APPLY.match(msg)
        if m:
            _id, _pid, _owner, activate, activate_ms, raise_tok, raise_ms, write_ms = m.groups()
            if activate == "skip":
                focus_activate_skipped += 1
            else:
                focus_activate.append(float(activate_ms))
            if raise_tok != "skip":
                focus_raise.append(float(raise_ms))
            focus_write.append(float(write_ms))
            continue

        m = SCAN_DIFF.match(msg)
        if m:
            _listed, added, walked, discovered, total = m.groups()
            scan_totals.append(float(total))
            scan_discovered += int(discovered)
            scan_added += int(added)
            scan_walked += int(walked)
            continue

    if current_ipc is not None:
        write_lines_per_ipc.append({"ipc": current_ipc, "writes": writes_since_ipc})

    per_ipc_writes = [w for e in write_lines_per_ipc for w in [e["writes"]] if w > 0]
    out = {
        "trace_path": path,
        "since_offset": args.since_offset,
        "bytes": len(raw),
        "group_by": args.group_by,
        "write_ok_ms": {k: summarize(v) for k, v in sorted(writes.items())},
        "drain_total_ms": {k: summarize(v) for k, v in sorted(drain_totals.items())},
        "busy_retry": busy,
        "write_failed": failed,
        "drain_calls_histogram": {str(k): v for k, v in sorted(calls_hist.items())},
        "gate_reads_ms": summarize(gate),
        "focus": {
            "n": len(focus_write),
            "activate_ms": summarize(focus_activate),
            "activate_skipped": focus_activate_skipped,
            "raise_ms": summarize(focus_raise),
            "write_ms": summarize(focus_write),
        },
        "scan_diff": {
            "n": len(scan_totals),
            "total_ms": summarize(scan_totals),
            "added_total": scan_added,
            "walked_total": scan_walked,
            "discovered_total": scan_discovered,
        },
        "ipc_command_counts": ipc_commands,
        "write_ok_lines_per_ipc_command": summarize(per_ipc_writes),
    }
    json.dump(out, sys.stdout, indent=1, sort_keys=True)
    print()


if __name__ == "__main__":
    main()
