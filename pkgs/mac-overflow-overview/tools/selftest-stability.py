#!/usr/bin/env python3
from __future__ import annotations

import argparse
import importlib.util
import os
import re
import subprocess
import sys
import tempfile
import time

USAGE = """Stability of one self-test binary over repeated runs.

Runs the binary N times, N at most PARALLEL at a time, records the exit code,
the wall time and the failed checks of every run, and classifies each check
that failed in at least one run. A check that fails in every run is
always-fail; one that fails in some runs is flaky. Checks that never fail are
not reported by the binary, so they are counted only as a total. Concurrent
runs load the machine, and a check that depends on timing fails there first.

The sources are this repository's, Sources/ and plugins/ (layout.REPO_ROOTS).
A check declared by a plugin under external/ or by a file under tests/ is
located as "?" and is not among the checks declared in the sources.

    python3 tools/selftest-stability.py --binary PATH --runs N --out DIR [--parallel PARALLEL] [--timeout SECONDS] [--self-test]"""

FAILED = re.compile(r"^check failed at line (\d+): (.*)$")
TOOLS_DIR = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location("layout", os.path.join(TOOLS_DIR, "layout.py"))
layout = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(layout)


def run_batch(binary, timeout, count, parallel):
    runs = []
    for start in range(0, count, parallel):
        processes = []
        for _ in range(min(parallel, count - start)):
            processes.append((time.time(), subprocess.Popen(
                [binary, "--self-test"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)))
        for began, process in processes:
            try:
                raw, _ = process.communicate(timeout=timeout)
                code = process.returncode
            except subprocess.TimeoutExpired:
                process.kill()
                raw, _ = process.communicate()
                code = "timeout"
            output = raw.decode("utf-8", "replace")
            runs.append((code, time.time() - began, failed_checks(output), output))
    return runs


def run_once(binary, timeout):
    return run_batch(binary, timeout, 1, 1)[0]


def crashed_runs(runs):
    return [run for run in runs if run[0] != 0 and not run[2]]


def verdict(out, runs, rows):
    always = sum(1 for row in rows if row[3] == "always-fail")
    return "selftest-stability: %d runs, %d always-fail, %d flaky, %d crashed -> %s" % (
        len(runs), always, len(rows) - always, len(crashed_runs(runs)), os.path.realpath(out))


def failed_checks(output):
    checks = set()
    for line in output.splitlines():
        match = FAILED.match(line)
        if match:
            checks.add((int(match.group(1)), match.group(2)))
    return checks


def check_files(package):
    sources = {}
    for base in layout.REPO_ROOTS:
        for directory, _, names in os.walk(os.path.join(package, base)):
            for name in names:
                if name.endswith(".swift"):
                    path = os.path.join(directory, name)
                    with open(path, encoding="utf-8") as handle:
                        sources[os.path.relpath(path, package)] = handle.read()
    return sources


def locate(sources, message):
    literal = '"' + message.replace("\\", "\\\\").replace('"', '\\"') + '"'
    found = [path for path, text in sources.items() if literal in text]
    return found[0] if len(found) == 1 else ("several" if found else "?")


def classify(runs):
    crashed = crashed_runs(runs)
    counts = {}
    for run in runs:
        if run in crashed:
            continue
        for check in run[2]:
            counts[check] = counts.get(check, 0) + 1
    total = len(runs) - len(crashed)
    rows = []
    for (line, message), failed in sorted(counts.items()):
        rows.append((line, message, failed, "always-fail" if failed == total else "flaky"))
    return rows


def percentile(values, fraction):
    ordered = sorted(values)
    position = (len(ordered) - 1) * fraction
    low = int(position)
    high = min(low + 1, len(ordered) - 1)
    return ordered[low] + (ordered[high] - ordered[low]) * (position - low)


def write_report(out, binary, runs, rows, sources, total):
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, "selftest-runs.tsv"), "w", encoding="utf-8") as handle:
        handle.write("run\texit\tseconds\tfailed_checks\n")
        for index, (code, seconds, checks, _) in enumerate(runs, 1):
            handle.write("%d\t%s\t%.1f\t%d\n" % (index, code, seconds, len(checks)))
    with open(os.path.join(out, "selftest-checks.tsv"), "w", encoding="utf-8") as handle:
        handle.write("line\tmessage\tfile\truns_failed\tclass\n")
        for line, message, failed, label in rows:
            handle.write("%d\t%s\t%s\t%d\t%s\n" % (line, message, locate(sources, message), failed, label))
    codes = {}
    for code, _, _, _ in runs:
        codes[code] = codes.get(code, 0) + 1
    seconds = [s for _, s, _, _ in runs]
    always = [row for row in rows if row[3] == "always-fail"]
    flaky = [row for row in rows if row[3] == "flaky"]
    intersection = set.intersection(*(checks for _, _, checks, _ in runs)) if runs else set()
    union = set.union(*(checks for _, _, checks, _ in runs)) if runs else set()
    with open(os.path.join(out, "selftest-stability-summary.txt"), "w", encoding="utf-8") as handle:
        handle.write("binary: %s\n" % binary)
        handle.write("runs: %d  exit codes: %s\n" % (len(runs), ", ".join("%s=%d" % kv for kv in sorted(codes.items(), key=str))))
        handle.write("seconds per run: min %.1f  p50 %.1f  max %.1f\n" % (
            min(seconds), percentile(seconds, 0.5), max(seconds)))
        handle.write("checks declared in the sources: %d\n" % total)
        handle.write("failed in every run (intersection): %d\n" % len(intersection))
        handle.write("failed in at least one run (union): %d\n" % len(union))
        handle.write("crashed (nonzero exit without a failed check): %d\n" % len(crashed_runs(runs)))
        handle.write("always-fail: %d  flaky: %d\n" % (len(always), len(flaky)))
        for label, group in (("always-fail", always), ("flaky", flaky)):
            for line, message, failed, _kind in group:
                handle.write("  %s  %d/%d  %s:%d  %s\n" % (label, failed, len(runs), locate(sources, message), line, message))


def count_checks(package):
    total = 0
    for name in sorted(os.listdir(os.path.join(package, layout.TESTS))):
        if name.endswith(".swift"):
            with open(os.path.join(package, layout.TESTS, name), encoding="utf-8") as handle:
                total += len(re.findall(r"\bcheck\(", handle.read()))
    return total


FAKE = """#!/bin/sh
count=0
if [ -f "$FAKE_STATE" ]; then count=$(cat "$FAKE_STATE"); fi
echo "check failed at line 10: constant failure"
if [ $((count % 2)) = 1 ]; then echo "check failed at line 20: alternating failure"; fi
echo $((count + 1)) > "$FAKE_STATE"
echo "2 check(s) failed"
exit 2
"""

FAKE_PARALLEL = """#!/bin/sh
echo "check failed at line 30: parallel failure"
echo "1 check(s) failed"
exit 3
"""

PROBE_PACKAGE = layout.TESTS + "/SelfTestProbe.swift"


def self_test():
    with tempfile.TemporaryDirectory() as scratch:
        fake = os.path.join(scratch, "fake")
        with open(fake, "w", encoding="utf-8") as handle:
            handle.write(FAKE)
        os.chmod(fake, 0o755)
        os.environ["FAKE_STATE"] = os.path.join(scratch, "state")
        package = os.path.join(scratch, "package", layout.TESTS)
        os.makedirs(package)
        with open(os.path.join(scratch, "package", PROBE_PACKAGE), "w", encoding="utf-8") as handle:
            handle.write('func probe(_ test: inout SelfTest) {\n    test.check(false, "constant failure")\n'
                         '    test.check(true, "never fails")\n}\n')
        out = os.path.join(scratch, "out")
        runs = [run_once(fake, 60) for _ in range(4)]
        rows = classify(runs)
        package_root = os.path.join(scratch, "package")
        write_report(out, fake, runs, rows, check_files(package_root), count_checks(package_root))
        got = [(row[0], row[2], row[3]) for row in rows]
        with open(os.path.join(out, "selftest-stability-summary.txt"), encoding="utf-8") as handle:
            summary = handle.read()
        expected = [(10, 4, "always-fail"), (20, 2, "flaky")]
        print("probe rows: %s" % got)
        print("probe summary: %s" % " | ".join(summary.splitlines()[3:]))
        if got != expected:
            print("SELF-TEST FAILED: expected %s" % expected)
            return 1
        if crashed_runs(runs) or "crashed (nonzero exit without a failed check): 0" not in summary \
                or verdict(out, runs, rows) != "selftest-stability: 4 runs, 1 always-fail, 1 flaky, 0 crashed -> %s" % os.path.realpath(out):
            print("SELF-TEST FAILED: a run with a failed check is not a crash")
            return 1
        expected_summary = ["runs: 4  exit codes: 2=4", "checks declared in the sources: 2", "failed in every run (intersection): 1",
                            "failed in at least one run (union): 2", "always-fail: 1  flaky: 1",
                            "always-fail  4/4  %s:10  constant failure" % PROBE_PACKAGE,
                            "flaky  2/4  ?:20  alternating failure"]
        if any(line not in summary for line in expected_summary):
            print("SELF-TEST FAILED: the summary does not count the declared, intersecting and unioned checks")
            return 1
        crashed = runs + [(-11, 1.0, set(), "")]
        if verdict(out, crashed, classify(crashed)) != "selftest-stability: 5 runs, 1 always-fail, 1 flaky, 1 crashed -> %s" \
                % os.path.realpath(out):
            print("SELF-TEST FAILED: a signal exit without a failed check is one crashed run")
            return 1
        parallel_fake = os.path.join(scratch, "parallel")
        with open(parallel_fake, "w", encoding="utf-8") as handle:
            handle.write(FAKE_PARALLEL)
        os.chmod(parallel_fake, 0o755)
        concurrent = run_batch(parallel_fake, 60, 6, 3)
        rows = classify(concurrent)
        if len(concurrent) != 6 or [row[2] for row in rows] != [6] or any(code != 3 for code, _, _, _ in concurrent):
            print("SELF-TEST FAILED: six runs three at a time are six runs with the same failure: %s %s" % (
                len(concurrent), rows))
            return 1
        print("probe parallel: %d runs in batches of 3, %s" % (len(concurrent), [(row[0], row[2]) for row in rows]))
        print("SELF-TEST PASSED: a failure in every run is always-fail, a failure in half of the runs is flaky, "
              "the message is located in its file, the declared checks are counted and concurrent runs are all recorded")
        return 0


def main():
    parser = argparse.ArgumentParser(description="self-test stability over repeated runs")
    parser.add_argument("--binary")
    parser.add_argument("--runs", type=int, default=20)
    parser.add_argument("--out")
    parser.add_argument("--package", default=os.path.dirname(TOOLS_DIR))
    parser.add_argument("--parallel", type=int, default=1)
    parser.add_argument("--timeout", type=int, default=600)
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        sys.exit(self_test())
    if not args.binary or not args.out or args.parallel < 1:
        sys.exit(USAGE)
    runs = []
    os.makedirs(args.out, exist_ok=True)
    batches = [run_batch(args.binary, args.timeout, min(args.parallel, args.runs - start), args.parallel)
               for start in range(0, args.runs, args.parallel)]
    for batch in batches:
        for code, seconds, checks, output in batch:
            runs.append((code, seconds, checks, output))
            index = len(runs)
            with open(os.path.join(args.out, "run-%02d.log" % index), "w", encoding="utf-8") as handle:
                handle.write(output)
            print("run %d/%d: exit %s, %.1fs, %d failed checks" % (index, args.runs, code, seconds, len(checks)),
                  file=sys.stderr, flush=True)
    rows = classify(runs)
    write_report(args.out, args.binary, runs, rows, check_files(args.package), count_checks(args.package))
    print(verdict(args.out, runs, rows))


if __name__ == "__main__":
    main()
