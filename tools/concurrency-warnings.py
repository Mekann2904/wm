#!/usr/bin/env python3
from __future__ import annotations

import argparse
import importlib.util
import os
import re
import subprocess
import sys
import tempfile
from collections import Counter

USAGE = """Count the strict-concurrency diagnostics per file, by compiling each library target.

Runs swiftc -emit-sil -wmo -swift-version 5 -strict-concurrency=complete over the
library targets of Package.swift, one target at a time in dependency order, and
writes concurrency-warnings.tsv (one row per diagnostic), -by-file.tsv (one row
per file with its counts) and a summary. The full SIL pipeline is used because
-typecheck skips the isolation checks that report "sending" and "data races"
(measured: 0 such diagnostics with -typecheck, 91 with -emit-sil). A diagnostic is a warning or an error
of the compile; the summary splits the concurrency ones from the rest by the
text of the message. --log FILE reads a log of an earlier compile instead of
running swiftc, so the same tally can be made from a recorded run. The tool
changes no source file.

    python3 tools/concurrency-warnings.py --out DIR [--package DIR] [--log FILE] [--self-test]"""

TOOLS = os.path.dirname(os.path.realpath(__file__))
DIAGNOSTIC = re.compile(r"^([^\s:][^:]*\.swift):(\d+):(\d+): (warning|error): (.*)$")
LINK = re.compile(r"\x1b\]8;;[^\x1b]*\x1b\\")
GROUP = re.compile(r"\[#([A-Za-z]+)\]")
QUOTED = re.compile(r"'[^']*'")
AKA = re.compile(r"\s*\(aka '[^']*'\)")
CONCURRENCY = re.compile(
    r"main actor-isolated|nonisolated|Sendable|concurrently|concurrently-executing|data races|"
    r"concurrency-safe|async-safe scoped locking|isolated closure|preconcurrency|actor-isolated")


def tools(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), os.path.join(TOOLS, name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def kind_of(message):
    return AKA.sub("", QUOTED.sub("'X'", message))


def parse(log):
    diagnostics = []
    for line in log.split("\n"):
        line = LINK.sub("", line)
        found = DIAGNOSTIC.match(line)
        if not found:
            continue
        group = GROUP.search(line)
        message = GROUP.sub("", found.group(5)).strip()
        diagnostics.append({
            "file": found.group(1),
            "line": int(found.group(2)),
            "column": int(found.group(3)),
            "severity": found.group(4),
            "kind": kind_of(message),
            "group": group.group(1) if group else "",
            "message": message,
            "concurrency": bool(CONCURRENCY.search(message)),
        })
    return diagnostics


def compile_log(root, scratch):
    layer = tools("layer-gate")
    order = layer.library_order(layer.package_targets(root))
    identity = ["-package-name", layer.package_name(root)]
    logs = []
    for index, target in enumerate(order):
        files = layer.target_files(root, target)
        common = ["swiftc", "-emit-sil", "-wmo", "-swift-version", "5", "-strict-concurrency=complete",
                  "-parse-as-library", "-module-name", target["name"]] + identity + ["-I", scratch,
                  "-o", os.path.join(scratch, target["name"] + ".sil")]
        if index < len(order) - 1:
            subprocess.run(["swiftc", "-parse-as-library", "-module-name", target["name"],
                            "-swift-version", "5"] + identity + ["-I", scratch, "-emit-module", "-emit-module-path",
                            os.path.join(scratch, target["name"] + ".swiftmodule")] + files,
                           capture_output=True, text=True)
        result = subprocess.run(common + files, capture_output=True, text=True, cwd=root)
        logs.append(" ".join(common) + " " + " ".join(files) + "\n" + result.stdout + result.stderr)
    return "\n".join(logs)


def write(out, diagnostics, command):
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, "concurrency-warnings.tsv"), "w", encoding="utf-8") as handle:
        handle.write("file\tline\tcolumn\tseverity\tgroup\tconcurrency\tkind\n")
        for item in diagnostics:
            handle.write("%s\t%d\t%d\t%s\t%s\t%s\t%s\n" % (
                item["file"], item["line"], item["column"], item["severity"], item["group"],
                "yes" if item["concurrency"] else "no", item["kind"].replace("\t", " ")))
    by_file = Counter(item["file"] for item in diagnostics)
    concurrency = Counter(item["file"] for item in diagnostics if item["concurrency"])
    directories = Counter("/".join(item["file"].split("/")[:2]) for item in diagnostics)
    with open(os.path.join(out, "concurrency-warnings-by-file.tsv"), "w", encoding="utf-8") as handle:
        handle.write("file\tdiagnostics\tconcurrency\n")
        for path, count in sorted(by_file.items(), key=lambda pair: (-pair[1], pair[0])):
            handle.write("%s\t%d\t%d\n" % (path, count, concurrency.get(path, 0)))
    kinds = Counter(item["kind"] for item in diagnostics)
    groups = Counter(item["group"] for item in diagnostics if item["group"])
    with open(os.path.join(out, "concurrency-warnings-summary.txt"), "w", encoding="utf-8") as handle:
        handle.write("command: %s\n" % command.split("\n")[0][:180])
        handle.write("diagnostics: %d (%d concurrency, %d other)\n" % (
            len(diagnostics), sum(item["concurrency"] for item in diagnostics),
            sum(not item["concurrency"] for item in diagnostics)))
        handle.write("files: %d\n" % len(by_file))
        handle.write("by directory:\n")
        for name, count in sorted(directories.items(), key=lambda pair: (-pair[1], pair[0])):
            handle.write("  %-24s %4d\n" % (name, count))
        handle.write("by compiler group:\n")
        for name, count in groups.most_common():
            handle.write("  %-28s %4d\n" % (name, count))
        handle.write("by kind:\n")
        for name, count in kinds.most_common(12):
            handle.write("  %4d %s\n" % (count, name[:150]))
        handle.write("files with most diagnostics:\n")
        for path, count in sorted(by_file.items(), key=lambda pair: (-pair[1], pair[0]))[:15]:
            handle.write("  %4d %s\n" % (count, path))


PROBE_LOG = """Sources/Low/One.swift:3:9: warning: capture of 'value' with non-Sendable type 'Box' in a '@Sendable' closure [#SendableClosureCaptures]
Sources/Low/One.swift:4:9: warning: capture of 'other' with non-Sendable type 'Box' in a '@Sendable' closure [#SendableClosureCaptures]
Sources/Low/Two.swift:8:5: warning: main actor-isolated property 'frame' can not be mutated from a nonisolated context
Sources/Low/Two.swift:9:5: error: sending 'box' risks causing data races
Sources/CLI/main.swift:2:1: warning: result of call to 'run()' is unused [#NoUsage]
Sources/Low/One.swift:6:3: note: add '@preconcurrency' to suppress
"""


def self_test():
    diagnostics = parse(PROBE_LOG)
    by_file = Counter(item["file"] for item in diagnostics)
    kinds = Counter(item["kind"] for item in diagnostics)
    concurrency = Counter(item["file"] for item in diagnostics if item["concurrency"])
    checks = [
        len(diagnostics) == 5,
        by_file["Sources/Low/One.swift"] == 2 and by_file["Sources/Low/Two.swift"] == 2,
        concurrency["Sources/Low/One.swift"] == 2 and concurrency["Sources/Low/Two.swift"] == 2,
        sum(item["concurrency"] for item in diagnostics) == 4 and not diagnostics[-1]["concurrency"],
        kinds["capture of 'X' with non-Sendable type 'X' in a 'X' closure"] == 2,
        diagnostics[0]["group"] == "SendableClosureCaptures",
        kind_of("call to main actor-isolated method 'init(frame:)' in a synchronous context")
        == "call to main actor-isolated method 'X' in a synchronous context",
        kind_of("type 'Server' (aka 'Box') does not conform") == "type 'X' does not conform",
        parse("Sources/A.swift:1:2: note: not a diagnostic\n") == [],
    ]
    with tempfile.TemporaryDirectory(prefix="concurrency-probe-") as out:
        write(out, diagnostics, "probe")
        with open(os.path.join(out, "concurrency-warnings-by-file.tsv"), encoding="utf-8") as handle:
            rows = handle.read().splitlines()
        with open(os.path.join(out, "concurrency-warnings-summary.txt"), encoding="utf-8") as handle:
            summary = handle.read()
        checks.append(rows[1] == "Sources/Low/One.swift\t2\t2" or rows[1] == "Sources/Low/Two.swift\t2\t2")
        checks.append("diagnostics: 5 (4 concurrency, 1 other)" in summary)
    if not all(checks):
        print("SELF-TEST FAILED: %s" % checks)
        return 1
    return ("SELF-TEST PASSED: %d checks; a warning and an error count, a note line does not, "
            "a compiler group is kept, quoted names and (aka ...) are folded" % len(checks))


def main():
    if "--self-test" in sys.argv[1:]:
        print(self_test())
        return 0
    parser = argparse.ArgumentParser(usage=USAGE)
    parser.add_argument("--out", required=True)
    parser.add_argument("--package", default=os.path.dirname(TOOLS))
    parser.add_argument("--log")
    args = parser.parse_args()
    root = os.path.realpath(args.package)
    if args.log:
        with open(args.log, encoding="utf-8", errors="replace") as handle:
            log = handle.read()
        command = "log " + args.log
    else:
        os.makedirs(args.out, exist_ok=True)
        scratch = tempfile.mkdtemp(prefix="concurrency-warnings-")
        log = compile_log(root, scratch)
        command = log.split("\n")[0]
        with open(os.path.join(args.out, "concurrency-warnings.log"), "w", encoding="utf-8") as handle:
            handle.write(log)
    diagnostics = parse(log)
    unique, seen = [], set()
    for item in diagnostics:
        key = (item["file"], item["line"], item["column"], item["kind"], item["group"])
        if key not in seen:
            seen.add(key)
            unique.append(item)
    diagnostics = unique
    for item in diagnostics:
        item["file"] = os.path.relpath(item["file"], root) if os.path.isabs(item["file"]) else item["file"]
    write(args.out, diagnostics, command)
    print("concurrency warnings: %d diagnostics (%d concurrency), %d files -> %s" % (
        len(diagnostics), sum(item["concurrency"] for item in diagnostics),
        len({item["file"] for item in diagnostics}), args.out))
    return 0


if __name__ == "__main__":
    sys.exit(main())
