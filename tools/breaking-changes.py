#!/usr/bin/env python3
"""breaking-changes.py: the sheet of what broke since the pin, and the migration document rendered from it

docs/breaking-changes.tsv has one row per breaking change since the pin: area, old, new, since
(the commits that made it) and evidence. A pointer of the evidence is one of

    REV:PATH:LINES      at that revision: the pin's tree or a later one
    HEAD PATH[:LINES]   at HEAD, and for every pointer after it until a REV:
    PATH[:LINES]        at the revision of the pointer before it
    commit REV          the commit itself

LINES is N or N-M, comma-separated. --check holds every pointer: the revision exists and is an
ancestor of HEAD, the path is in its tree, and each line is within the file. The same run renders
the sheet into docs/migration.md between its markers and requires the document to hold what was
rendered; --write puts it there.

    python3 tools/breaking-changes.py --check [--package DIR] [--pin REV]
    python3 tools/breaking-changes.py --write
    python3 tools/breaking-changes.py --self-test

Exit status is 0 when every pointer holds and the document holds the sheet.
"""
from __future__ import annotations

import argparse
import functools
import os
import re
import subprocess
import sys

TOOLS = os.path.dirname(os.path.realpath(__file__))
ROOT = os.path.dirname(TOOLS)
SHEET = "docs/breaking-changes.tsv"
DOCUMENT = "docs/migration.md"
PIN = "d68fc8857b50dd5ca8eb527d43852b5fd8bb7dce"
AREAS = [
    ("config-file", "The configuration file"),
    ("nix", "Nix"),
    ("plugin-layout", "The layout of a plugin"),
    ("plugin-module", "A plugin's module"),
    ("plugin-host", "The host types a plugin reads"),
    ("plugin-model", "The model types a plugin reads"),
    ("cli", "The command line"),
]
BEGIN = "<!-- breaking-changes: begin -->"
END = "<!-- breaking-changes: end -->"
POINTER = re.compile(r"^(?:([0-9a-f]{7,40}):(\S+?)(?::([\d,-]+))?|(HEAD )?([A-Za-z0-9_./-]+?)(?::([\d,-]+))?)$")


@functools.lru_cache(maxsize=None)
def git(root, *arguments):
    return subprocess.run(["git", *arguments], cwd=root, capture_output=True, text=True, errors="replace")


def read(root, relative):
    if not os.path.exists(os.path.join(root, relative)):
        return ""
    with open(os.path.join(root, relative), encoding="utf-8") as handle:
        return handle.read()


def sheet(text):
    """The rows of the sheet: dictionaries of the five columns, the header named."""
    lines = [line for line in text.split("\n") if line.strip()]
    if lines[0].split("\t") != ["area", "old", "new", "since", "evidence"]:
        return None
    rows = []
    for number, line in enumerate(lines[1:], 2):
        cells = line.split("\t")
        if len(cells) != 5:
            return [("line %d has %d fields, not 5" % (number, len(cells)))]
        rows.append(dict(zip(("area", "old", "new", "since", "evidence"), cells), line=number))
    return rows


def pointers(evidence):
    """(kind, revision, path, lines) for each pointer; a pointer that parses to no form is (None, token)."""
    revision = "HEAD"
    for token in [t.strip() for t in evidence.split(";") if t.strip()]:
        if token.startswith("commit "):
            revision = "HEAD"
            yield ("commit", token[7:].strip(), None, None)
            continue
        match = POINTER.match(token)
        if not match:
            yield (None, token, None, None)
            continue
        if match.group(1):
            revision = match.group(1)
            yield ("file", revision, match.group(2), match.group(3))
        else:
            if match.group(4):
                revision = "HEAD"
            yield ("file", revision, match.group(5), match.group(6))


def spans(lines):
    return [(int(part.split("-")[0]), int(part.split("-")[-1])) for part in lines.split(",")] if lines else []


def holds(root, row, head):
    """The problems of one row's pointers."""
    problems = []
    for kind, first, path, lines in pointers(row["evidence"]):
        if kind is None:
            problems.append("line %d: '%s' is no pointer" % (row["line"], first))
            continue
        revision = first
        if git(root, "cat-file", "-e", revision + "^{commit}").returncode != 0:
            problems.append("line %d: revision %s does not exist" % (row["line"], revision))
            continue
        if git(root, "merge-base", "--is-ancestor", revision, head).returncode != 0:
            problems.append("line %d: revision %s is not an ancestor of HEAD" % (row["line"], revision))
            continue
        if kind == "commit":
            continue
        shown = git(root, "show", "%s:%s" % (revision, path))
        if shown.returncode != 0:
            problems.append("line %d: %s is not in %s" % (row["line"], path, revision[:7]))
            continue
        count = shown.stdout.count("\n") + (0 if shown.stdout.endswith("\n") or not shown.stdout else 1)
        for first_line, last_line in spans(lines):
            if not 1 <= first_line <= last_line <= count:
                problems.append("line %d: %s at %s has %d lines, not %s" % (row["line"], path, revision[:7], count, lines))
    for commit in [c.strip() for c in row["since"].split(",") if c.strip()]:
        if git(root, "cat-file", "-e", commit + "^{commit}").returncode != 0 or git(root, "merge-base", "--is-ancestor", commit, head).returncode != 0:
            problems.append("line %d: since %s is no ancestor of HEAD" % (row["line"], commit))
    known = [area for area, _ in AREAS]
    if row["area"] not in known:
        problems.append("line %d: area '%s' is not one of %s" % (row["line"], row["area"], ", ".join(known)))
    return problems


def cell(text):
    return text.replace("|", "\\|").replace("\n", " ")


def render(rows, pin):
    """The document between the markers: a table per area."""
    out = [BEGIN, "", "Since `" + pin[:7] + "`, by area. *Since* names the commits that made the change; *evidence* the lines it was read at (`revision:path:line`, a path alone is at HEAD).", ""]
    for area, title in AREAS:
        mine = [row for row in rows if row["area"] == area]
        if not mine:
            continue
        out += ["### " + title, "", "| Before | Since | Now | Evidence |", "|---|---|---|---|"]
        for row in mine:
            out.append("| %s | %s | %s | %s |" % (cell(row["old"]), cell(row["since"]), cell(row["new"]), cell(row["evidence"])))
        out.append("")
    out += [END, ""]
    return "\n".join(out)


def document_problems(document, rendered):
    if BEGIN not in document or END not in document:
        return ["%s has no markers %s and %s" % (DOCUMENT, BEGIN, END)]
    held = document[document.index(BEGIN):document.index(END) + len(END)] + "\n"
    return [] if held == rendered else ["%s does not hold the sheet as it is rendered (run --write)" % DOCUMENT]


def run(root=ROOT, pin=PIN, write=False, report=print):
    git.cache_clear()
    rows = sheet(read(root, SHEET))
    if rows is None or (rows and isinstance(rows[0], str)):
        problems = rows or ["%s has no header 'area old new since evidence'" % SHEET]
    else:
        head = git(root, "rev-parse", "HEAD").stdout.strip()
        problems = []
        for row in rows:
            problems += holds(root, row, head)
    document = read(root, DOCUMENT)
    if not rows or isinstance(rows[0], str):
        return 1
    rendered = render(rows, pin)
    if write and not problems:
        before, _, after = document.partition(BEGIN)
        _, _, after = after.partition(END)
        if BEGIN not in document or END not in document:
            report("breaking changes FAIL: %s has no markers %s and %s; the document is written by hand around them" % (DOCUMENT, BEGIN, END))
            return 1
        with open(os.path.join(root, DOCUMENT), "w", encoding="utf-8") as handle:
            handle.write(before + rendered + after.lstrip("\n"))
        report("breaking changes: written: %d rows into %s" % (len(rows), DOCUMENT))
        return 0
    problems += document_problems(document, rendered)
    for problem in problems:
        report("breaking changes FAIL: %s" % problem)
    if not problems:
        report("breaking changes PASS: %d rows since %s, every pointer holds, %s holds the sheet" % (len(rows), pin[:7], DOCUMENT))
    return 1 if problems else 0


def self_test():
    checks = []
    rows = sheet("area\told\tnew\tsince\tevidence\ncli\ta\tb\t1111111\td68fc88:README.md:1-3; HEAD docs/x.md; y.md:5; commit 2222222\n")
    checks.append(("a sheet is read and a field count is named", isinstance(rows, list) and rows[0]["area"] == "cli" and sheet("area\told\n") is None and sheet("area\told\tnew\tsince\tevidence\nx\n") == ["line 2 has 1 fields, not 5"]))
    parsed = list(pointers(rows[0]["evidence"]))
    checks.append(("a revision holds until the next, HEAD resets it, a commit is its own kind",
                   parsed == [("file", "d68fc88", "README.md", "1-3"), ("file", "HEAD", "docs/x.md", None), ("file", "HEAD", "y.md", "5"), ("commit", "2222222", None, None)]))
    checks.append(("lines are spans", spans("3,5-7") == [(3, 3), (5, 7)] and spans(None) == []))
    checks.append(("a pointer that is none is named", next(pointers("see the commit of 2026-12-10; HEAD a.md")) == (None, "see the commit of 2026-12-10", None, None)))
    checks.append(("a pipe in a cell is escaped", cell("a | b") == "a \\| b"))
    rendered = render(rows, "abcdef1234567")
    checks.append(("the document is rendered between markers, by area, the pin named",
                   rendered.startswith(BEGIN + "\n\nSince `abcdef1`") and "### The command line\n\n| Before | Since | Now | Evidence |" in rendered and rendered.endswith(END + "\n")))
    checks.append(("a document without markers, or with other lines, is a problem",
                   document_problems("# x\n", rendered) == ["%s has no markers %s and %s" % (DOCUMENT, BEGIN, END)]
                   and document_problems(rendered.replace("| a |", "| changed |"), rendered) != [] and document_problems(rendered, rendered) == []))
    failed = [name for name, held in checks if not held]
    if failed:
        print("SELF-TEST FAILED: %s" % "; ".join(failed))
        return 1
    print("SELF-TEST PASSED: %d checks; a sheet is five columns, a pointer is read at its revision, the document is the rendered sheet" % len(checks))
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--check", action="store_true", help="hold every pointer and the document")
    parser.add_argument("--write", action="store_true", help="render the sheet into the document")
    parser.add_argument("--package", default=ROOT, help="the repository root (default: the one this file is in)")
    parser.add_argument("--pin", default=PIN, help="the revision the sheet starts from")
    parser.add_argument("--self-test", action="store_true", help="run against fixtures")
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    if not args.check and not args.write:
        parser.error("pass --check, --write or --self-test")
    return run(os.path.realpath(args.package), args.pin, args.write)


if __name__ == "__main__":
    sys.exit(main())
