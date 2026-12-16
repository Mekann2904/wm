#!/usr/bin/env python3
"""nix-input-check.py: one tracked content, one source input, one product derivation

Evaluates the `src` and the product derivation of wm-build.nix four times with the
nixpkgs of NIX_PATH: on the working tree (A), again after Python ran and an editor
and the Finder left their files beside the sources (B), from a Git pin of HEAD (C),
and with one Swift file changed (D). A, B and C must agree; D must differ. The
files the check writes are removed before it returns, also when an evaluation
fails. It refuses a tree with uncommitted or untracked files: there the pin and
the checkout are not the same content. Files added under tests/ that are neither Swift
nor the fixture plugin, a script and a Nix file (E), give the same derivation: the build
reads nothing else under tests/ from its source. A tool under tools/ that the build does not
read (F) gives the same derivation too: the source holds the tools of the build by name.

    python3 tools/nix-input-check.py
    python3 tools/nix-input-check.py --self-test

Exit status is 0 when the input is one, and 1 with the stage that differs named.
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys

TOOLS = os.path.dirname(os.path.realpath(__file__))
PACKAGE = os.path.dirname(TOOLS)
PROBE = "Sources/WmCore/Model/Geometry.swift"
MARKER = "// nix-input-check: a product file that differs\n"
JUNK = ["tools/__pycache__/layout.cpython-313.pyc", "Sources/.DS_Store", "tests/nix-input-check~",
        "plugins/nix-input-check.swift.swp"]
TESTS_UNREAD = ["tests/nix-input-check.sh", "tests/nix-input-check.nix"]
TOOLS_UNREAD = ["tools/nix-input-check.py"]
UNREAD = TESTS_UNREAD + TOOLS_UNREAD
EXPRESSION = (
    'tree: let product = (import <nixpkgs> {}).callPackage (tree + "/wm-build.nix") { }; in\n'
    '{ src = toString product.src; drv = product.drvPath; }')


def on_tree(path):
    return 'let tree = builtins.toPath "%s"; in (%s) tree' % (path, EXPRESSION)


def git(root, *arguments):
    done = subprocess.run(["git", "-C", root] + list(arguments), stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True)
    return done.returncode, done.stdout


def evaluate(expression):
    done = subprocess.run(["nix-instantiate", "--eval", "--strict", "--json", "-E", expression], cwd=PACKAGE,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if done.returncode != 0:
        raise RuntimeError("nix-instantiate failed: %s" % done.stderr.strip()[-400:])
    return json.loads(done.stdout)


def tree_problems(root):
    problems = []
    for arguments, what in ((("status", "--porcelain", "--untracked-files=no"), "uncommitted changes"),
                            (("ls-files", "--others", "--exclude-standard"), "untracked files")):
        code, output = git(root, *arguments)
        if code != 0:
            problems.append("git %s failed: %s" % (" ".join(arguments), output.strip()))
        elif output.strip():
            problems.append("the tree has %s: %s" % (what, " ".join(output.split()[:6])))
    return problems


def head(root):
    code, output = git(root, "rev-parse", "HEAD")
    if code != 0:
        raise RuntimeError("git rev-parse HEAD failed: %s" % output.strip())
    return output.strip()


def verdict(a, b, c, d, e, f):
    problems = []
    if a != b:
        problems.append("B differs from A: %s against %s" % (b, a))
    if a != c:
        problems.append("C differs from A: %s against %s" % (c, a))
    if a == d:
        problems.append("D equals A: a changed Swift file gives the same derivation %s" % a["drv"])
    if a != e:
        problems.append("E differs from A: a file under tests/ that is neither Swift nor the fixture plugin is no input of the binary: %s against %s" % (e, a))
    if a != f:
        problems.append("F differs from A: a tool under tools/ that the build does not read is no input of the binary: %s against %s" % (f, a))
    return problems


def write_junk(root, relatives=JUNK):
    """The files that were not there, created empty; a cache that stood before stays."""
    created = []
    for relative in relatives:
        path = os.path.join(root, relative)
        if os.path.exists(path):
            continue
        created.append(path)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb"):
            pass
    return created


def remove_junk(root, created):
    for path in created:
        if os.path.exists(path):
            os.remove(path)
    for relative in sorted({os.path.dirname(path) for path in created}, key=len, reverse=True):
        directory = os.path.join(root, relative)
        if os.path.isdir(directory) and not os.listdir(directory) and relative != os.curdir:
            os.rmdir(directory)


def run(root=PACKAGE, evaluate=evaluate, report=print):
    problems = tree_problems(root)
    if problems:
        return problems
    pin = 'let tree = builtins.fetchGit { url = "%s"; rev = "%s"; shallow = true; }; in (%s) tree' % (
        root, head(root), EXPRESSION)
    results = {}
    created = []
    unread = []
    try:
        results["A"] = evaluate(on_tree(root))
        created = write_junk(root)
        results["B"] = evaluate(on_tree(root))
        remove_junk(root, created)
        results["C"] = evaluate(pin)
        with open(os.path.join(root, PROBE), "a", encoding="utf-8") as probe:
            probe.write(MARKER)
        results["D"] = evaluate(on_tree(root))
        # The probe goes back before E, or E would read D's change and differ for that reason.
        code, output = git(root, "checkout", "--", PROBE)
        if code != 0:
            raise RuntimeError("%s could not be restored: %s" % (PROBE, output.strip()))
        unread = write_junk(root, TESTS_UNREAD)
        results["E"] = evaluate(on_tree(root))
        remove_junk(root, unread)
        unread = write_junk(root, TOOLS_UNREAD)
        results["F"] = evaluate(on_tree(root))
    finally:
        remove_junk(root, created)
        remove_junk(root, unread)
        code, output = git(root, "checkout", "--", PROBE)
        if code != 0:
            problems.append("%s could not be restored: %s" % (PROBE, output.strip()))
    for stage in "ABCDEF":
        report("input %s: src=%s drv=%s" % (stage, results[stage]["src"], results[stage]["drv"]))
    return problems + verdict(results["A"], results["B"], results["C"], results["D"], results["E"], results["F"])


def self_test():
    checks = []
    same = {"src": "/nix/store/aaaa-source", "drv": "/nix/store/1111-wm.drv"}
    other = {"src": "/nix/store/bbbb-source", "drv": "/nix/store/2222-wm.drv"}
    checks.append(("equal A, B, C, E, F and another D pass", verdict(same, same, same, other, same, same) == []))
    checks.append(("B, C, D, E and F each name their stage",
                   [problem[0] for problem in verdict(same, other, other, same, other, other)] == ["B", "C", "D", "E", "F"]))
    with __import__("tempfile").TemporaryDirectory() as scratch:
        # A small package: the files the check reads and writes, nothing of this build's
        # directory, which carries what the build left beside the sources.
        # A cache that stood before the check is tracked: the check must leave it where it was.
        for relative, text in ((PROBE, "enum Geometry {}\n"), ("README.md", "# fixture\n"), ("tools/layout.py", "x = 1\n"),
                               (JUNK[0], "")):
            os.makedirs(os.path.dirname(os.path.join(scratch, relative)), exist_ok=True)
            with open(os.path.join(scratch, relative), "w", encoding="utf-8") as handle:
                handle.write(text)
        calls = []

        def fake_evaluate(expression):
            root = scratch
            calls.append(("fetchGit" in expression, MARKER in open(os.path.join(root, PROBE), encoding="utf-8").read(),
                          os.path.exists(os.path.join(root, JUNK[1])), any(os.path.exists(os.path.join(root, u)) for u in TESTS_UNREAD),
                          any(os.path.exists(os.path.join(root, u)) for u in TOOLS_UNREAD)))
            if MARKER in open(os.path.join(root, PROBE), encoding="utf-8").read():
                return dict(other)
            return dict(same)

        git(scratch, "init", "-q")
        git(scratch, "add", "-A")
        git(scratch, "-c", "user.email=check@example.invalid", "-c", "user.name=check", "commit", "-q", "-m", "fixture")
        checks.append(("a clean tree passes, B sees the junk, D the changed file, E the script, F the tool, all are gone after, and a cache that stood stays",
                       run(scratch, fake_evaluate, lambda line: None) == []
                       and calls == [(False, False, False, False, False), (False, False, True, False, False), (True, False, False, False, False),
                                     (False, True, False, False, False), (False, False, False, True, False), (False, False, False, False, True)]
                       and MARKER not in open(os.path.join(scratch, PROBE), encoding="utf-8").read()
                       and not os.path.exists(os.path.join(scratch, JUNK[1]))
                       and not any(os.path.exists(os.path.join(scratch, u)) for u in UNREAD)
                       and os.path.exists(os.path.join(scratch, JUNK[0])) and tree_problems(scratch) == []))
        with open(os.path.join(scratch, "README.md"), "a", encoding="utf-8") as readme:
            readme.write("uncommitted\n")
        checks.append(("an uncommitted file stops the check before any evaluation",
                       run(scratch, fake_evaluate) == ["the tree has uncommitted changes: M README.md"]
                       and len(calls) == 6))
        git(scratch, "checkout", "--", "README.md")
        open(os.path.join(scratch, "tools", "stray.txt"), "w").close()
        checks.append(("an untracked file stops the check before any evaluation",
                       run(scratch, fake_evaluate, lambda line: None)
                       == ["the tree has untracked files: tools/stray.txt"] and len(calls) == 6))
        git(scratch, "add", "tools/stray.txt")
        with open(os.path.join(scratch, "tools", "stray.txt"), "a", encoding="utf-8") as stray:
            stray.write("x")
        checks.append(("an uncommitted file that is staged stops the check too",
                       run(scratch, fake_evaluate)[0].startswith("the tree has uncommitted changes")))
        git(scratch, "checkout", "--", "tools/stray.txt")
        os.remove(os.path.join(scratch, "tools", "stray.txt"))

        failures = []

        def failing(expression):
            if "fetchGit" not in expression:
                failures.append(True)
                if len(failures) == 2:
                    raise RuntimeError("nix-instantiate failed: no cache")
            return dict(same)

        git(scratch, "add", "-A")
        git(scratch, "-c", "user.email=check@example.invalid", "-c", "user.name=check", "commit", "-q", "-m", "x")
        try:
            run(scratch, failing)
            escaped = ""
        except RuntimeError as error:
            escaped = str(error)
        checks.append(("an evaluation that fails with the junk in the tree reports it after restoring the tree",
                       "no cache" in escaped
                       and not os.path.exists(os.path.join(scratch, JUNK[1]))
                       and os.path.exists(os.path.join(scratch, JUNK[0]))))
    failed = [name for name, held in checks if not held]
    if failed:
        print("SELF-TEST FAILED: %s" % "; ".join(failed))
        return 1
    print("SELF-TEST PASSED: %d checks" % len(checks))
    return 0


def main():
    parser = argparse.ArgumentParser(description="the source input of the nix build is the tracked content")
    parser.add_argument("--self-test", action="store_true")
    arguments = parser.parse_args()
    if arguments.self_test:
        return self_test()
    problems = run()
    for problem in problems:
        print("input FAIL: %s" % problem)
    if not problems:
        print("input PASS: the checkout, the checkout after Python ran and the Git pin of HEAD are one input; a changed Swift file gives another, a script and a Nix file under tests/ and a tool the build does not read the same")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
