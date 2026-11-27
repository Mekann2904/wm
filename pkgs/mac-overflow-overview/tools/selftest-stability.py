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

Runs the binary N times one after another, records the exit code, the wall
time and the failed checks of every run, and classifies each check that
failed in at least one run. A check that fails in every run is always-fail;
one that fails in some runs is flaky. Checks that never fail are not
reported by the binary, so they are counted only as a total.

    python3 tools/selftest-stability.py --binary PATH --runs N --out DIR [--timeout SECONDS] [--self-test]"""

FAILED = re.compile(r"^check failed at line (\d+): (.*)$")
TOOLS_DIR = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location("layout", os.path.join(TOOLS_DIR, "layout.py"))
layout = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(layout)


def run_once(binary, timeout):
    started = time.time()
    try:
        finished = subprocess.run([binary, "--self-test"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                  timeout=timeout)
        output = finished.stdout.decode("utf-8", "replace")
        code = finished.returncode
    except subprocess.TimeoutExpired as expired:
        output = (expired.stdout or b"").decode("utf-8", "replace")
        code = "timeout"
    checks = set()
    for line in output.splitlines():
        match = FAILED.match(line)
        if match:
            checks.add((int(match.group(1)), match.group(2)))
    return code, time.time() - started, checks, output


def check_files(package):
    sources = {}
    for directory, _, names in os.walk(os.path.join(package, layout.SOURCES)):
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
    counts = {}
    for code, _, checks, _ in runs:
        for check in checks:
            counts[check] = counts.get(check, 0) + 1
    total = len(runs)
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
        handle.write("always-fail: %d  flaky: %d\n" % (len(always), len(flaky)))
        for label, group in (("always-fail", always), ("flaky", flaky)):
            for line, message, failed, _kind in group:
                handle.write("  %s  %d/%d  %s:%d  %s\n" % (label, failed, len(runs), locate(sources, message), line, message))


def count_checks(package):
    total = 0
    for directory, _, names in os.walk(os.path.join(package, layout.SOURCES)):
        if os.path.basename(directory) != layout.label(layout.TESTS):
            continue
        for name in names:
            if name.endswith(".swift"):
                with open(os.path.join(directory, name), encoding="utf-8") as handle:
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

PROBE_PACKAGE = "Sources/SelfTests/SelfTestProbe.swift"


def self_test():
    with tempfile.TemporaryDirectory() as scratch:
        fake = os.path.join(scratch, "fake")
        with open(fake, "w", encoding="utf-8") as handle:
            handle.write(FAKE)
        os.chmod(fake, 0o755)
        os.environ["FAKE_STATE"] = os.path.join(scratch, "state")
        package = os.path.join(scratch, "package", "Sources", "SelfTests")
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
        expected_summary = ["runs: 4  exit codes: 2=4", "checks declared in the sources: 2", "failed in every run (intersection): 1",
                            "failed in at least one run (union): 2", "always-fail: 1  flaky: 1",
                            "always-fail  4/4  Sources/SelfTests/SelfTestProbe.swift:10  constant failure",
                            "flaky  2/4  ?:20  alternating failure"]
        if any(line not in summary for line in expected_summary):
            print("SELF-TEST FAILED: the summary does not count the declared, intersecting and unioned checks")
            return 1
        print("SELF-TEST PASSED: a failure in every run is always-fail, a failure in half of the runs is flaky, "
              "the message is located in its file and the declared checks are counted")
        return 0


def main():
    parser = argparse.ArgumentParser(description="self-test stability over repeated runs")
    parser.add_argument("--binary")
    parser.add_argument("--runs", type=int, default=20)
    parser.add_argument("--out")
    parser.add_argument("--package", default=os.path.dirname(TOOLS_DIR))
    parser.add_argument("--timeout", type=int, default=600)
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        sys.exit(self_test())
    if not args.binary or not args.out:
        sys.exit(USAGE)
    runs = []
    os.makedirs(args.out, exist_ok=True)
    for index in range(args.runs):
        code, seconds, checks, output = run_once(args.binary, args.timeout)
        runs.append((code, seconds, checks, output))
        with open(os.path.join(args.out, "run-%02d.log" % (index + 1)), "w", encoding="utf-8") as handle:
            handle.write(output)
        print("run %d/%d: exit %s, %.1fs, %d failed checks" % (index + 1, args.runs, code, seconds, len(checks)),
              file=sys.stderr, flush=True)
    rows = classify(runs)
    write_report(args.out, args.binary, runs, rows, check_files(args.package), count_checks(args.package))
    always = sum(1 for row in rows if row[3] == "always-fail")
    print("selftest-stability: %d runs, %d always-fail, %d flaky -> %s" % (
        len(runs), always, len(rows) - always, os.path.realpath(args.out)))


if __name__ == "__main__":
    main()
