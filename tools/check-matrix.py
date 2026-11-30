#!/usr/bin/env python3
from __future__ import annotations

import argparse
import importlib.util
import os
import re
import sys

USAGE = """Per-check execution matrix from recorded self-test logs.

Reads logs in which every check call wrote file, line, pass or fail and the
message (one run per log), counts how many runs executed each check site and
how many failed it, and classifies the sites: always-pass, always-fail,
flaky, or never executed when a declared check( call site of the sources
appears in no log.

    python3 tools/check-matrix.py --logs a.log,b.log --out DIR [--package DIR] [--self-test]"""

TOOLS_DIR = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location("layout", os.path.join(TOOLS_DIR, "layout.py"))
layout = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(layout)
DECLARED = re.compile(r"\bcheck\(")
CLASSES = ("always-pass", "always-fail", "flaky", "never-executed")


def read_log(path):
    sites = {}
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            cells = line.rstrip("\n").split("\t", 3)
            if len(cells) != 4:
                continue
            name, number, result, message = cells
            key = (name, int(number))
            if key in sites:
                continue
            sites[key] = (result == "fail", message)
    return sites


def declared(package):
    sites = set()
    base = os.path.join(package, layout.TESTS)
    for name in sorted(os.listdir(base)):
        if not name.endswith(".swift"):
            continue
        with open(os.path.join(base, name), encoding="utf-8") as handle:
            for number, line in enumerate(handle, 1):
                if DECLARED.search(line) and "func check(" not in line:
                    sites.add(("%s/%s" % (module(package), name), number))
    return sites


def tool(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), os.path.join(TOOLS_DIR, name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def module(package):
    for target in tool("layer-gate").package_targets(package):
        if target["path"] == layout.TESTS:
            return target["name"]
    return "?"


def classify(logs, declared_sites):
    runs = len(logs)
    rows = {}
    for sites in logs:
        for key, (failed, message) in sites.items():
            row = rows.setdefault(key, [message, 0, 0])
            row[1] += 1
            row[2] += failed
    table = []
    for key in sorted(declared_sites | set(rows)):
        message, executed, failed = rows.get(key, ["", 0, 0])
        if executed == 0:
            label = "never-executed"
        elif failed == 0:
            label = "always-pass"
        elif failed == runs:
            label = "always-fail"
        else:
            label = "flaky"
        table.append((key[0], key[1], label, executed, failed, message))
    return table


def write_report(out, table, runs):
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, "check-sites.tsv"), "w", encoding="utf-8") as handle:
        handle.write("file\tline\tclass\truns_executed\truns_failed\tmessage\n")
        for row in table:
            handle.write("\t".join(str(cell) for cell in row) + "\n")
    counts = {label: 0 for label in CLASSES}
    per_file = {}
    for name, _line, label, _executed, _failed, _message in table:
        counts[label] += 1
        per_file.setdefault(name, {label: 0 for label in CLASSES})[label] += 1
    with open(os.path.join(out, "check-matrix-summary.txt"), "w", encoding="utf-8") as handle:
        handle.write("runs: %d\n" % runs)
        handle.write("declared check( call sites: %d\n" % len(table))
        for label in CLASSES:
            handle.write("%s: %d\n" % (label, counts[label]))
        handle.write("per file (always-pass always-fail flaky never-executed)\n")
        for name in sorted(per_file):
            handle.write("  %s: %s\n" % (name, " ".join(str(per_file[name][label]) for label in CLASSES)))
        for label in ("always-fail", "flaky", "never-executed"):
            for name, line, kind, executed, failed, message in table:
                if kind == label:
                    handle.write("  %s  %s:%d  %s\n" % (label, name, line, message))


def self_test():
    import tempfile
    package = os.path.join(tempfile.mkdtemp(), "package")
    os.makedirs(os.path.join(package, layout.TESTS))
    with open(os.path.join(package, "Package.swift"), "w") as handle:
        handle.write('.target(name: "Kit", path: "%s")\n' % layout.TESTS)
    with open(os.path.join(package, layout.TESTS, "A.swift"), "w") as handle:
        handle.write("check(a, \"one\")\ncheck(b, \"two\")\n check(c,\n  \"three\")\n")
    logs = []
    for index, content in enumerate(("Kit/A.swift\t1\tpass\tone\nKit/A.swift\t2\tpass\ttwo\n",
                                     "Kit/A.swift\t1\tpass\tone\nKit/A.swift\t2\tfail\ttwo\n")):
        path = package + "-%d.log" % index
        with open(path, "w") as handle:
            handle.write(content)
        logs.append(read_log(path))
    table = classify(logs, declared(package))
    got = [(row[0].split("/")[-1], row[1], row[2], row[3], row[4]) for row in table]
    expected = [("A.swift", 1, "always-pass", 2, 0), ("A.swift", 2, "flaky", 2, 1), ("A.swift", 3, "never-executed", 0, 0)]
    print("probe rows: %s" % got)
    if got != expected:
        print("SELF-TEST FAILED: expected %s" % expected)
        return 1
    print("SELF-TEST PASSED: a site passing in every run is always-pass, one failing in half is flaky, "
          "a declared site absent from every log is never-executed")
    return 0


def main():
    parser = argparse.ArgumentParser(description="per-check execution matrix")
    parser.add_argument("--logs")
    parser.add_argument("--out")
    parser.add_argument("--package", default=os.path.dirname(TOOLS_DIR))
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        sys.exit(self_test())
    if not args.logs or not args.out:
        sys.exit(USAGE)
    logs = [read_log(path) for path in args.logs.split(",")]
    table = classify(logs, declared(os.path.realpath(args.package)))
    write_report(args.out, table, len(logs))
    counts = {}
    for row in table:
        counts[row[2]] = counts.get(row[2], 0) + 1
    print("check-matrix: %d runs, %s -> %s" % (len(logs), ", ".join("%s %d" % kv for kv in sorted(counts.items())),
                                              os.path.realpath(args.out)))


if __name__ == "__main__":
    main()
