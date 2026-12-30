#!/usr/bin/env python3
from __future__ import annotations

import argparse
import importlib.util
import os
import random
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

USAGE = """Mutation score of the self-tests for a sample of operator swaps.

Copies the package to a work directory, builds it once, runs the self-tests
to record the baseline failure set, then applies one operator swap at a time
to the listed files, rebuilds, reruns the self-tests and calls the mutant
killed when a check fails that fails in no baseline run and is not in the
known-flaky list, the run crashes or the run times out. A mutant whose build
fails is invalid and not counted. Every mutant is restored before the next
one. Supply an empty --work directory or omit it for a unique temporary
directory. --nulls K rebuilds and reruns the unmutated file K times through the
same verdict to show how often the procedure kills nothing; read a score
next to that null rate. Swap sites are the ones tools/mutation-sweep.py
finds: one per line, the first operator of its list.
The copy holds this repository's files, Sources/, plugins/ and tests/
(layout.REPO_ROOTS): external/ holds plugin sources that only the nix build
compiles, so it is left out.

    python3 tools/mutation-score.py --files a.swift,b.swift --out DIR [--sample N | --all] [--seed S]
                                    [--baseline-runs K] [--nulls K] [--known-flaky checks.tsv]
                                    [--timeout SECONDS] [--work DIR] [--self-test]"""

FAILED = re.compile(r"^check failed at line (\d+): (.*)$")
TOOLS_DIR = os.path.dirname(os.path.realpath(__file__))
PACKAGE = os.path.dirname(TOOLS_DIR)
_spec = importlib.util.spec_from_file_location("sweep", os.path.join(TOOLS_DIR, "mutation-sweep.py"))
sweep = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(sweep)
_spec = importlib.util.spec_from_file_location("layout", os.path.join(TOOLS_DIR, "layout.py"))
layout = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(layout)


def build(work, timeout):
    started = time.time()
    try:
        finished = subprocess.run(["swift", "build"], cwd=work, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
    except subprocess.TimeoutExpired:
        return False, timeout, "swift build timed out"
    return finished.returncode == 0, time.time() - started, finished.stdout.decode("utf-8", "replace")


def bin_path(work):
    finished = subprocess.run(["swift", "build", "--show-bin-path"], cwd=work, stdout=subprocess.PIPE, check=True)
    return finished.stdout.decode().strip()


def executable(path):
    for name in sorted(os.listdir(path), key=lambda name: ("diagnostics" not in name, name)):
        full = os.path.join(path, name)
        if "." not in name and os.path.isfile(full) and os.access(full, os.X_OK):
            return full
    return None


def run(binary, timeout):
    started = time.time()
    try:
        finished = subprocess.run([binary, "--self-test"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
        output = finished.stdout.decode("utf-8", "replace")
        code = finished.returncode
    except subprocess.TimeoutExpired as expired:
        output = (expired.stdout or b"").decode("utf-8", "replace")
        code = "timeout"
    failures = {(int(m.group(1)), m.group(2)) for m in (FAILED.match(line) for line in output.splitlines()) if m}
    finished_normally = "check(s) failed" in output or "model tests passed" in output
    return code, time.time() - started, failures, finished_normally


def known_flaky(path):
    if not path:
        return set()
    with open(path, encoding="utf-8") as handle:
        rows = [line.split("\t") for line in handle.read().splitlines()[1:]]
    return {(int(row[0]), row[1]) for row in rows if len(row) >= 5 and row[4] == "flaky"}


def verdict(outcome, baseline):
    code, _, failures, finished_normally = outcome
    new = failures - baseline
    if code == "timeout":
        return "killed", "timed out", new
    if not finished_normally:
        return "killed", "no summary line (exit %s)" % code, new
    return ("killed", "new check failure", new) if new else ("survived", "", new)


def copy_package(work, root):
    os.makedirs(work, exist_ok=True)
    if any(Path(work).iterdir()):
        sys.exit(f"work directory is not empty: {work}")
    for name in (*layout.REPO_ROOTS, "tests", "Package.swift"):
        source = os.path.join(root, name)
        if os.path.isdir(source):
            shutil.copytree(source, os.path.join(work, name))
        elif os.path.exists(source):
            shutil.copy2(source, os.path.join(work, name))


def sites(root, files, seed, sample, everything):
    found = []
    for name in files:
        path = Path(root) / name
        lines = path.read_text(encoding="utf-8").splitlines()
        found += [(name, line, orig, mut) for line, orig, mut in sweep.sites_in(path, [(1, len(lines))])]
    found.sort()
    if everything or sample >= len(found):
        return found
    return sorted(random.Random(seed).sample(found, sample))


def write_mutants(out, rows, null_rows=()):
    with open(os.path.join(out, "mutation-mutants.tsv"), "w", encoding="utf-8") as handle:
        handle.write("file\tline\tfrom\tto\tverdict\treason\tbuild_s\trun_s\texit\tnew_failures\tfirst_new_failures\n")
        for row in list(rows) + list(null_rows):
            handle.write("\t".join(str(cell) for cell in row) + "\n")


def measure(root, work, files, seed, sample, everything, baseline_runs, nulls, flaky, timeout, out):
    for name in files:
        if Path(name).is_absolute() or ".." in Path(name).parts:
            sys.exit(f"expected a package-relative file: {name}")
    copy_package(work, root)
    for name in files:
        target = Path(work) / name
        if not target.exists():
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(Path(root) / name, target)
    ok, seconds, log = build(work, timeout)
    if not ok:
        sys.exit("the baseline build failed after %.0fs:\n%s" % (seconds, log[-2000:]))
    binary = executable(bin_path(work))
    if not binary:
        sys.exit("no executable found in %s" % bin_path(work))
    print("baseline build: %.0fs, binary %s" % (seconds, binary), file=sys.stderr, flush=True)
    baseline = set()
    for index in range(baseline_runs):
        code, run_seconds, failures, finished_normally = run(binary, timeout)
        if not finished_normally:
            sys.exit("baseline run %d did not finish (exit %s)" % (index + 1, code))
        baseline |= failures - flaky
        print("baseline run %d: exit %s, %.0fs, %d failed checks, %d known-flaky ignored" % (
            index + 1, code, run_seconds, len(failures - flaky), len(failures & flaky)), file=sys.stderr, flush=True)
    os.makedirs(out, exist_ok=True)
    rows = []
    for index in range(nulls):
        name = files[index % len(files)]
        target = Path(work) / name
        target.touch()
        ok, build_seconds, _log = build(work, timeout)
        outcome = run(binary, timeout) if ok else ("", 0.0, set(), False)
        outcome = (outcome[0], outcome[1], outcome[2] - flaky, outcome[3])
        label, reason, new = verdict(outcome, baseline)
        rows.append((name, 0, "none", "none", "null-" + label, reason, "%.0f" % build_seconds, "%.0f" % outcome[1],
                     outcome[0], len(new), "; ".join(message for _, message in sorted(new)[:3])))
        print("null %d/%d: %s%s" % (index + 1, nulls, label, " (%s)" % reason if reason else ""), file=sys.stderr, flush=True)
        write_mutants(out, rows)
    null_rows, rows = rows, []
    chosen = sites(work, files, seed, sample, everything)
    for index, (name, line, orig, mut) in enumerate(chosen, 1):
        target = Path(work) / name
        original = target.read_bytes()
        try:
            sweep.apply_swap(target, line, orig, mut)
            ok, build_seconds, _log = build(work, timeout)
            if ok:
                outcome = run(binary, timeout)
                outcome = (outcome[0], outcome[1], outcome[2] - flaky, outcome[3])
                label, reason, new = verdict(outcome, baseline)
                run_seconds = outcome[1]
                code = outcome[0]
            else:
                label, reason, new, run_seconds, code = "invalid", "build failed", set(), 0.0, ""
        finally:
            target.write_bytes(original)
        first = "; ".join(message for _, message in sorted(new)[:3])
        rows.append((name, line, orig.strip(), mut.strip(), label, reason, "%.0f" % build_seconds, "%.0f" % run_seconds,
                     code, len(new), first))
        print("mutant %d/%d: %s:%d %s -> %s %s%s" % (index, len(chosen), name, line, orig.strip(), mut.strip(), label,
                                                     " (%s)" % reason if reason else ""), file=sys.stderr, flush=True)
        write_mutants(out, rows)
    return binary, baseline, rows, null_rows, seconds


def write_report(out, root, files, binary, baseline, rows, null_rows, seed, build_seconds):
    write_mutants(out, rows, null_rows)
    def score(selected):
        killed = sum(1 for row in selected if row[4] == "killed")
        counted = sum(1 for row in selected if row[4] in ("killed", "survived"))
        return killed, counted
    with open(os.path.join(out, "mutation-summary.txt"), "w", encoding="utf-8") as handle:
        handle.write("package: %s\n" % root)
        handle.write("binary: %s\n" % binary)
        handle.write("seed: %s\n" % seed)
        handle.write("baseline build seconds: %.0f\n" % build_seconds)
        handle.write("baseline failed checks (union): %d\n" % len(baseline))
        handle.write("null runs (unmutated rebuild and rerun): %d, of which killed: %d\n" % (
            len(null_rows), sum(1 for row in null_rows if row[4] == "null-killed")))
        killed, counted = score(rows)
        handle.write("mutants: %d  killed: %d  survived: %d  invalid: %d  score: %s\n" % (
            len(rows), killed, counted - killed, len(rows) - counted,
            ("%.1f%%" % (100.0 * killed / counted)) if counted else "n/a"))
        for name in files:
            selected = [row for row in rows if row[0] == name]
            killed, counted = score(selected)
            handle.write("  %s: sites sampled %d, killed %d, survived %d, invalid %d, score %s\n" % (
                name, len(selected), killed, counted - killed, len(selected) - counted,
                ("%.1f%%" % (100.0 * killed / counted)) if counted else "n/a"))
        for row in rows:
            if row[4] != "killed":
                handle.write("  %s: %s:%d %s -> %s %s\n" % (row[4], row[0], row[1], row[2], row[3], row[5]))


PROBE_PACKAGE = """// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Probe",
    targets: [.executableTarget(name: "ProbeCLI", path: "Sources/ProbeCLI")]
)
"""

PROBE_SOURCE = """import Foundation

var failures = 0

func check(_ ok: Bool, _ message: String) {
    if !ok {
        failures += 1
        print("check failed at line 0: \\(message)")
    }
}

func clamp(_ v: Int) -> Int {
    if v <= 3 { return v }
    return 3
}

check(clamp(2) == 2, "two stays")
check(clamp(5) == 3, "five clamps")
print(failures == 0 ? "model tests passed" : "\\(failures) check(s) failed")
exit(Int32(failures))
"""


def self_test():
    with tempfile.TemporaryDirectory() as scratch:
        root = os.path.join(scratch, "package")
        os.makedirs(os.path.join(root, "Sources", "ProbeCLI"))
        with open(os.path.join(root, "Package.swift"), "w", encoding="utf-8") as handle:
            handle.write(PROBE_PACKAGE)
        with open(os.path.join(root, "Sources", "ProbeCLI", "main.swift"), "w", encoding="utf-8") as handle:
            handle.write(PROBE_SOURCE)
        out = os.path.join(scratch, "out")
        binary, baseline, rows, null_rows, _ = measure(root, os.path.join(scratch, "work"), ["Sources/ProbeCLI/main.swift"], 1, 0,
                                                       True, 1, 2, set(), 300, out)
        os.makedirs(out, exist_ok=True)
        write_report(out, root, ["Sources/ProbeCLI/main.swift"], binary, baseline, rows, null_rows, 1, 0.0)
        got = [(row[1], row[2], row[3], row[4]) for row in rows]
        print("probe rows: %s" % got)
        expected = [(13, "<=", "<", "survived"), (17, "==", "!=", "killed"), (18, "==", "!=", "killed"), (19, "==", "!=", "survived")]
        if got != expected:
            print("SELF-TEST FAILED: expected %s" % expected)
            return 1
        with open(os.path.join(out, "mutation-summary.txt"), encoding="utf-8") as handle:
            summary = handle.read()
        if "mutants: 4  killed: 2  survived: 2  invalid: 0  score: 50.0%" not in summary \
                or "null runs (unmutated rebuild and rerun): 2, of which killed: 0" not in summary:
            print("SELF-TEST FAILED: the summary does not report 2 killed of 4 counted mutants")
            return 1
        print("SELF-TEST PASSED: the swap that breaks a check is killed, the equivalent boundary swap and the "
              "swap outside every check survive, and the score counts killed over counted mutants")
        return 0


def main():
    parser = argparse.ArgumentParser(description="mutation score of the self-tests")
    parser.add_argument("--files")
    parser.add_argument("--sample", type=int, default=0)
    parser.add_argument("--out")
    parser.add_argument("--package", default=PACKAGE)
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--all", action="store_true")
    parser.add_argument("--baseline-runs", type=int, default=2)
    parser.add_argument("--nulls", type=int, default=0)
    parser.add_argument("--known-flaky")
    parser.add_argument("--timeout", type=int, default=600)
    parser.add_argument("--work", help="empty directory for the isolated package")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        sys.exit(self_test())
    if not args.files or not args.out:
        sys.exit(USAGE)
    root = os.path.realpath(args.package)
    files = args.files.split(",")
    work = args.work or tempfile.mkdtemp(prefix="wm-mutation-score-")
    binary, baseline, rows, null_rows, seconds = measure(root, work, files, args.seed, args.sample, args.all,
                                                         args.baseline_runs, args.nulls, known_flaky(args.known_flaky),
                                                         args.timeout, args.out)
    os.makedirs(args.out, exist_ok=True)
    write_report(args.out, root, files, binary, baseline, rows, null_rows, args.seed, seconds)
    killed = sum(1 for row in rows if row[4] == "killed")
    counted = sum(1 for row in rows if row[4] in ("killed", "survived"))
    print("mutation-score: %d mutants, %d/%d killed -> %s" % (len(rows), killed, counted, os.path.realpath(args.out)))


if __name__ == "__main__":
    main()
