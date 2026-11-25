#!/usr/bin/env python3
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import time

USAGE = """Latency baseline of the running daemon from the runtime tests.

Checks that the CLI is the executable the daemon runs, records the size of
the daemon trace, runs tests/runtime-place-latency.sh N times (or the copy in --harness,
which may print its measurements even when the run fails), computes p50
and p99 per measured operation over every run, summarizes the
trace written meanwhile with tools/trace-stats.py, and runs the other
runtime tests once each. tests/runtime-restart.sh is never run here because
it stops the daemon and starts it again outside its supervisor.

    python3 tools/perf-baseline.py --cli PATH --runs N --out DIR [--monitor ID] [--harness DIR] [--skip-others] [--self-test]"""

TOOLS_DIR = os.path.dirname(os.path.realpath(__file__))
PACKAGE = os.path.dirname(TOOLS_DIR)
MEASUREMENT = re.compile(r"([A-Za-z0-9-]+) (\d+)ms/(\d+)i")
BUDGET = re.compile(r"budget <= (\d+)ms")
OTHERS = ["runtime-fullscreen.sh", "runtime-panel.sh", "runtime-recovery.sh", "runtime-snapback.sh",
          "runtime-spaces.sh", "runtime-wallpaper.sh"]
PLACE = "runtime-place-latency.sh"


def percentile(values, fraction):
    ordered = sorted(values)
    position = (len(ordered) - 1) * fraction
    low = int(position)
    high = min(low + 1, len(ordered) - 1)
    return ordered[low] + (ordered[high] - ordered[low]) * (position - low)


def daemon_executable(cli):
    finished = subprocess.run([cli, "status"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    if finished.returncode != 0:
        return None
    return json.loads(finished.stdout).get("executablePath")


def parse_run(output):
    passed = "runtime tiling latency test passed" in output
    if not passed and "runtime tiling latency test FAILED" not in output:
        return False, {}, None
    samples = {}
    for line in output.splitlines():
        budget = BUDGET.search(line)
        for match in MEASUREMENT.finditer(line):
            label, latency, intermediate = match.groups()
            samples[label] = (int(latency), int(intermediate))
    return passed, samples, int(budget.group(1)) if budget else None


def run_place_runs(cli, runs, monitor, harness, out):
    command = ["bash", os.path.join(harness, PLACE)]
    if monitor:
        command += ["--monitor", str(monitor)]
    environment = dict(os.environ, MAC_OVERFLOW_CLI=cli)
    results, budgets, logs = [], set(), []
    for index in range(1, runs + 1):
        started = time.time()
        finished = subprocess.run(command, cwd=PACKAGE, env=environment, stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, timeout=300)
        output = finished.stdout.decode("utf-8", "replace")
        with open(os.path.join(out, "place-latency-%02d.log" % index), "w", encoding="utf-8") as handle:
            handle.write("exit %s\n%s" % (finished.returncode, output))
        passed, samples, budget = parse_run(output)
        if budget:
            budgets.add(budget)
        results.append((index, finished.returncode, passed, time.time() - started, samples))
        logs.append(output)
        print("place-latency %d/%d: exit %s, %s, %.0fs, %d measurements" % (
            index, runs, finished.returncode, "passed" if passed else "FAILED", time.time() - started, len(samples)),
            file=sys.stderr, flush=True)
    return results, sorted(budgets), logs


def latency_table(results, budgets):
    labels = []
    for _, _, _, _, samples in results:
        labels += [label for label in samples if label not in labels]
    rows = []
    for label in labels:
        latencies = [samples[label][0] for _, _, _, _, samples in results if label in samples]
        intermediates = [samples[label][1] for _, _, _, _, samples in results if label in samples]
        rows.append((label, len(latencies), round(percentile(latencies, 0.5), 1), round(percentile(latencies, 0.99), 1),
                     max(latencies), max(intermediates), ",".join(str(b) for b in budgets)))
    return rows


def run_others(cli, out):
    environment = dict(os.environ, MAC_OVERFLOW_CLI=cli)
    rows = []
    for name in OTHERS:
        started = time.time()
        finished = subprocess.run(["bash", os.path.join(PACKAGE, "tests", name)], cwd=PACKAGE, env=environment,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300)
        output = finished.stdout.decode("utf-8", "replace")
        with open(os.path.join(out, name + ".log"), "w", encoding="utf-8") as handle:
            handle.write("exit %s\n%s" % (finished.returncode, output))
        last = output.strip().splitlines()[-1] if output.strip() else ""
        rows.append((name, finished.returncode, round(time.time() - started, 1), last))
        print("%s: exit %s, %.0fs" % (name, finished.returncode, time.time() - started), file=sys.stderr, flush=True)
    return rows


def trace_stats(trace, offset, out):
    if not os.path.exists(trace):
        return "no trace at %s" % trace, 0
    size = os.path.getsize(trace)
    if size <= offset:
        return "trace did not grow (offset %d, size %d)" % (offset, size), 0
    finished = subprocess.run([sys.executable, os.path.join(TOOLS_DIR, "trace-stats.py"), trace, "--since-offset",
                               str(offset)], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    with open(os.path.join(out, "trace-stats.json"), "wb") as handle:
        handle.write(finished.stdout)
    return "wrote trace-stats.json", size - offset


def write_report(out, cli, executable, runs, monitor, harness, results, budgets, rows, others, trace, offset, note, grown):
    passed = sum(1 for r in results if r[2])
    with open(os.path.join(out, "perf-latency.tsv"), "w", encoding="utf-8") as handle:
        handle.write("operation\tsamples\tp50_ms\tp99_ms\tmax_ms\tmax_intermediate_frames\tbudget_ms\n")
        for row in rows:
            handle.write("\t".join(str(cell) for cell in row) + "\n")
    with open(os.path.join(out, "runtime-others.tsv"), "w", encoding="utf-8") as handle:
        handle.write("test\texit\tseconds\tlast_line\n")
        for row in others:
            handle.write("\t".join(str(cell).replace("\t", " ") for cell in row) + "\n")
    with open(os.path.join(out, "perf-summary.txt"), "w", encoding="utf-8") as handle:
        handle.write("cli: %s\n" % cli)
        handle.write("harness: %s\n" % harness)
        handle.write("daemon executable: %s\n" % executable)
        handle.write("monitor: %s\n" % (monitor or "the only display"))
        handle.write("place-latency runs: %d, passed: %d, budget: %s ms\n" % (runs, passed, ",".join(str(b) for b in budgets) or "unreported"))
        handle.write("operation\tsamples\tp50_ms\tp99_ms\tmax_ms\tmax_intermediate_frames\n")
        for label, samples, p50, p99, worst, intermediates, _budget in rows:
            handle.write("%s\t%d\t%s\t%s\t%d\t%d\n" % (label, samples, p50, p99, worst, intermediates))
        handle.write("trace: %s (%s, %d new bytes)\n" % (trace, note, grown))
        handle.write("not run: tests/runtime-restart.sh (it stops the daemon and starts it again outside its supervisor)\n")
        for name, code, seconds, last in others:
            handle.write("other test %s: exit %s, %.1fs, %s\n" % (name, code, seconds, last))


def main():
    parser = argparse.ArgumentParser(description="latency baseline of the running daemon")
    parser.add_argument("--cli")
    parser.add_argument("--runs", type=int, default=10)
    parser.add_argument("--out")
    parser.add_argument("--monitor", type=int, default=0)
    parser.add_argument("--harness")
    parser.add_argument("--trace", default=os.path.expanduser("~/Library/Application Support/mac-overflow-overview/trace.log"))
    parser.add_argument("--skip-others", action="store_true")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        sys.exit(self_test())
    if not args.cli or not args.out:
        sys.exit(USAGE)
    cli = os.path.realpath(args.cli)
    executable = daemon_executable(cli)
    if executable != cli:
        sys.exit("the daemon runs %s, not %s; pass the daemon's own executable as --cli" % (executable, cli))
    os.makedirs(args.out, exist_ok=True)
    offset = os.path.getsize(args.trace) if os.path.exists(args.trace) else 0
    results, budgets, _logs = run_place_runs(cli, args.runs, args.monitor, args.harness or os.path.join(PACKAGE, "tests"), args.out)
    rows = latency_table(results, budgets)
    others = [] if args.skip_others else run_others(cli, args.out)
    note, grown = trace_stats(args.trace, offset, args.out)
    write_report(args.out, cli, executable, args.runs, args.monitor, args.harness or os.path.join(PACKAGE, "tests"), results, budgets,
                 rows, others, args.trace, offset, note, grown)
    passed = sum(1 for r in results if r[2])
    over = [(row[0], row[4]) for row in rows if budgets and row[4] > budgets[0]]
    print("perf-baseline: %d/%d place-latency runs passed, %d operations, %d over budget -> %s" % (
        passed, args.runs, len(rows), len(over), os.path.realpath(args.out)))


SAMPLE = """runtime tiling latency test passed on monitor 1 (open 61ms/0i columns 52ms/0i columns-restore 55ms/0i close 70ms/0i; budget <= 100ms, exposed intermediate frames = 0)
"""


def self_test():
    passed, samples, budget = parse_run(SAMPLE)
    rows = latency_table([(1, 0, passed, 20.0, samples), (2, 0, passed, 20.0, {"open": (81, 1), "columns": (40, 0)})], {budget})
    got = [(row[0], row[1], row[2], row[3], row[5]) for row in rows]
    expected = [("open", 2, 71.0, 80.8, 1), ("columns", 2, 46.0, 51.9, 0), ("columns-restore", 1, 55.0, 55.0, 0), ("close", 1, 70.0, 70.0, 0)]
    print("probe rows: %s budget %s" % (got, budget))
    failed_run = "runtime tiling latency test FAILED on monitor 1 (open 206ms/2i close 78ms/0i; budget <= 100ms, exposed intermediate frames = 0)\n"
    incomplete = parse_run("open latency 206ms exceeds 100ms\n")
    if parse_run(failed_run) != (False, {"open": (206, 2), "close": (78, 0)}, 100) or incomplete != (False, {}, None):
        print("SELF-TEST FAILED: a failed run must still yield its measurements and an aborted run must yield none")
        return 1
    if got != expected or budget != 100:
        print("SELF-TEST FAILED: expected %s and budget 100" % expected)
        return 1
    print("SELF-TEST PASSED: operations are read from the pass line, p50 and p99 are interpolated, a failed run adds no pass")
    return 0


if __name__ == "__main__":
    main()
