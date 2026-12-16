#!/usr/bin/env python3
"""wait-list.py: the lines where test code waits on the clock, counted a file; the counts only fall.

A test that waits on the clock is slow when the machine is quick and wrong when the machine is
slow: what it waits for happened or not, the wait takes its time. The self-tests, the plugins'
suites and the Swift files under tests/ wait on the clock on N lines today, and tools/waits.tsv
holds one row a file: how many and what the file waits for. `--check` fails when a file waits
more often than its row says, when a file that waits has no row, when a row counts more than
its file does or names no waiting file (stale: `--write` lowers or drops it, and that diff is
the review), and when a row is unwritten. A wait is a line that holds one of WAITS.

    python3 tools/wait-list.py --check
    python3 tools/wait-list.py --write
    python3 tools/wait-list.py --self-test [--root DIR]
"""
from __future__ import annotations

import argparse
import glob
import os
import sys
import tempfile

TOOLS_DIR = os.path.dirname(os.path.realpath(__file__))
PACKAGE_DIR = os.path.dirname(TOOLS_DIR)
TABLE = "tools/waits.tsv"
PLACES = ("Sources/WmSelfTests/*.swift", "plugins/*/Tests/*.swift", "tests/**/*.swift")
WAITS = ("Thread.sleep(", "Task.sleep(", "usleep(", ".asyncAfter(", ".run(until:", "while Date() <")
UNWRITTEN = "UNWRITTEN: say what the file waits for"
HEADER = "file\twaits\twhat it waits for"


def counts(root):
    """The waiting lines of every Swift file under the three places, by path from the root."""
    found = {}
    for place in PLACES:
        for path in sorted(glob.glob(os.path.join(root, place), recursive=True)):
            relative = os.path.relpath(path, root)
            if any(part.startswith(".") for part in relative.split(os.sep)):
                continue
            with open(path, encoding="utf-8") as handle:
                waits = sum(1 for line in handle if any(wait in line for wait in WAITS))
            if waits:
                found[relative] = waits
    return found


def table(root):
    """The rows of the table: a file's count and its note."""
    path = os.path.join(root, TABLE)
    if not os.path.exists(path):
        return {}
    with open(path, encoding="utf-8") as handle:
        lines = handle.read().split("\n")
    if lines[0] != HEADER:
        raise SystemExit("%s has no header %r" % (TABLE, HEADER))
    rows = {}
    for line in lines[1:]:
        if not line:
            continue
        name, waits, note = line.split("\t")
        rows[name] = (int(waits), note)
    return rows


def problems(found, rows):
    out = []
    for name, count in sorted(found.items()):
        if name not in rows:
            out.append("%s waits on the clock %d times and has no row in %s: wait on state or an injected clock instead, "
                       "or say what the file waits for" % (name, count, TABLE))
        elif count > rows[name][0]:
            out.append("%s waits on the clock %d times, its row says %d: a wait on the clock is not added; wait on state or "
                       "an injected clock" % (name, count, rows[name][0]))
        elif count < rows[name][0]:
            out.append("%s waits on the clock %d times, its row says %d: stale, run --write" % (name, count, rows[name][0]))
    for name, (_count, note) in sorted(rows.items()):
        if name not in found:
            out.append("%s has a row and waits no more, or is no file: stale, run --write" % name)
        elif note == UNWRITTEN:
            out.append("%s's row is unwritten: say what the file waits for" % name)
    return out


def render(found, rows):
    lines = [HEADER]
    for name, count in sorted(found.items()):
        note = rows[name][1] if name in rows and rows[name][1] != UNWRITTEN else UNWRITTEN
        lines.append("%s\t%d\t%s" % (name, count, note))
    return "\n".join(lines) + "\n"


def run(root, write=False, report=print):
    found, rows = counts(root), table(root)
    text = render(found, rows)
    if write:
        path = os.path.join(root, TABLE)
        if not os.path.exists(path) or open(path, encoding="utf-8").read() != text:
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w", encoding="utf-8") as handle:
                handle.write(text)
            report("%s written: %d rows" % (TABLE, len(found)))
    found_problems = problems(found, table(root) if write else rows)
    for problem in found_problems:
        report("wait FAIL: %s" % problem)
    return found_problems


def self_test():
    checks = []
    with tempfile.TemporaryDirectory(prefix="wait-list-probe-") as root:
        files = {"Sources/WmSelfTests/A.swift": "Thread.sleep(1)\nlet a = 1\nusleep(2)\n",
                 "plugins/P/Tests/B.swift": "RunLoop.main.run(until: d)\n", "tests/C.swift": "let c = 1\n",
                 "Sources/WmCore/D.swift": "Thread.sleep(1)\n", "Sources/WmSelfTests/.hidden/H.swift": "Thread.sleep(1)\n"}

        def put(name, text):
            os.makedirs(os.path.dirname(os.path.join(root, name)), exist_ok=True)
            with open(os.path.join(root, name), "w", encoding="utf-8") as handle:
                handle.write(text)

        def notes(text):
            put(TABLE, text)
            return run(root, report=lambda line: None)

        for name, text in files.items():
            put(name, text)
        checks.append(("a file outside the three places and a hidden folder are not counted", sorted(counts(root)) == [
            os.path.join("Sources", "WmSelfTests", "A.swift"), os.path.join("plugins", "P", "Tests", "B.swift")]))
        good = HEADER + "\nSources/WmSelfTests/A.swift\t2\tthe pump twice\nplugins/P/Tests/B.swift\t1\tto the deadline\n"
        checks.append(("a tree equal to its table passes", notes(good) == []))
        stale = good.replace("A.swift\t2\t", "A.swift\t3\t")
        checks.append(("a row above its file is stale", [p.rsplit(": ", 1)[0] for p in notes(stale)]
                       == ["Sources/WmSelfTests/A.swift waits on the clock 2 times, its row says 3"]))
        grown = good.replace("A.swift\t2\t", "A.swift\t1\t")
        checks.append(("a file above its row is refused", [p.rsplit(": ", 1)[0] for p in notes(grown)]
                       == ["Sources/WmSelfTests/A.swift waits on the clock 2 times, its row says 1"]))
        checks.append(("a file without a row is refused", len(notes(HEADER + "\n")) == 2))
        checks.append(("an unwritten row is refused", len(notes(good.replace("the pump twice", UNWRITTEN))) == 1))
        put(TABLE, good.replace("A.swift\t2\t", "A.swift\t4\t") + "Sources/WmSelfTests/Gone.swift\t1\tgone\n")
        put("plugins/P/Tests/B.swift", "RunLoop.main.run(until: d)\nThread.sleep(1)\n")
        written = []
        checks.append(("--write lowers a stale row, drops a row without a file, counts a file again and keeps every note",
                       run(root, write=True, report=written.append) == []
                       and open(os.path.join(root, TABLE), encoding="utf-8").read() == HEADER + "\nSources/WmSelfTests/A.swift\t2\t"
                       + "the pump twice\nplugins/P/Tests/B.swift\t2\tto the deadline\n" and written == ["%s written: 2 rows" % TABLE]))
        put("tests/New.swift", "usleep(1)\n")
        run(root, write=True, report=lambda line: None)
        checks.append(("--write adds a new file's row unwritten, and --check refuses it until it is written",
                       len(run(root, report=lambda line: None)) == 1
                       and open(os.path.join(root, TABLE), encoding="utf-8").read().endswith("tests/New.swift\t1\t" + UNWRITTEN + "\n")))
    failed = [name for name, held in checks if not held]
    if failed:
        print("SELF-TEST FAILED: %s" % "; ".join(failed))
        return 1
    print("SELF-TEST PASSED: %d checks" % len(checks))
    return 0


def main():
    parser = argparse.ArgumentParser(description="the lines where test code waits on the clock, counted a file")
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--write", action="store_true")
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--root", default=PACKAGE_DIR)
    arguments = parser.parse_args()
    if arguments.self_test:
        return self_test()
    found_problems = run(arguments.root, write=arguments.write)
    if not found_problems:
        total = sum(counts(arguments.root).values())
        print("waits PASS: %d lines wait on the clock in %d files, each counted in %s" % (total, len(counts(arguments.root)), TABLE))
    return 1 if found_problems else 0


if __name__ == "__main__":
    sys.exit(main())
