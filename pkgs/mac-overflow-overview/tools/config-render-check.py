#!/usr/bin/env python3
from __future__ import annotations

import argparse
import difflib
import io
import json
import os
import re
import subprocess
import sys
import tempfile

USAGE = """Keep the nix renderer and the self-test's literal one text.

Evaluates toConfigText of pkgs/mac-overflow-overview-config.nix on the fixture
pkgs/mac-overflow-overview/tests/nix-config-fixture.nix with nix-instantiate
--eval --strict --json and compares the text with the raw string literal that
follows the line `static let rendered = #\"\"\"` of
Sources/OverflowSelfTests/SelfTestConfigRender.swift, the text that self-test
parses with Config.parse. The literal is the rendered text itself, one
rendered line per file line, closed by a line that is exactly
\"\"\"# at column 0. Without --write a difference is printed as a diff and
the exit is 1; --write replaces the literal and exits 0. nix-instantiate is not
available inside the derivation, so this is a local gate and checkPhase does
not run it. --self-test renders a two-line fixture in a temporary directory,
writes its literal into a file that holds the marker lines, and fails when a
hand-edited literal is not reported.

    python3 tools/config-render-check.py [--write] [--package DIR] [--self-test]"""

TOOLS = os.path.dirname(os.path.realpath(__file__))
OPEN = re.compile(r"^[ \t]*static let rendered = #\"\"\"[ \t]*\n", re.M)
CLOSE = re.compile(r'^"""#[ \t]*(?:\n|\Z)', re.M)
SWIFT = os.path.join("Sources", "OverflowSelfTests", "SelfTestConfigRender.swift")
PROBE = 'enum Probe {\n    static let rendered = #"""\n%s\n"""#\n}\n'
TWO_LINES = '{ binds."cmd+q" = "none"; }\n'


def paths(package):
    package = os.path.abspath(package)
    return (
        os.path.join(os.path.dirname(package), "mac-overflow-overview-config.nix"),
        os.path.join(package, "tests", "nix-config-fixture.nix"),
        os.path.join(package, SWIFT),
    )


def render(renderer, fixture):
    expression = (
        "with import <nixpkgs> {}; "
        "(import %s { inherit (pkgs) lib; }).toConfigText (import %s)" % (renderer, fixture)
    )
    run = subprocess.run(
        ["nix-instantiate", "--eval", "--strict", "--json", "-E", expression],
        capture_output=True, text=True,
    )
    if run.returncode != 0:
        raise SystemExit("config render check: nix-instantiate failed:\n%s" % run.stderr.strip())
    return json.loads(run.stdout)


def split(text):
    opened = OPEN.search(text)
    if opened is None:
        raise SystemExit("the file has no line `static let rendered = #\"\"\"`")
    closed = CLOSE.search(text, opened.end())
    if closed is None:
        raise SystemExit('the literal of `static let rendered` is not closed by a line """# at column 0')
    return text[:opened.end()], text[opened.end():closed.start()], text[closed.start():]


def check_shape(rendered):
    if not rendered.endswith("\n") or rendered.endswith("\n\n"):
        raise SystemExit("the rendered text does not end with exactly one newline: %r" % rendered[-20:])


def compare(renderer, fixture, swift, write=False):
    rendered = render(renderer, fixture)
    check_shape(rendered)
    with open(swift, encoding="utf-8") as handle:
        before, literal, after = split(handle.read())
    if literal == rendered:
        print("config render check: PASS (%d lines)" % rendered.count("\n"))
        return 0
    if write:
        with open(swift, "w", encoding="utf-8") as handle:
            handle.write(before + rendered + after)
        print("config render check: wrote the literal (%d lines)" % rendered.count("\n"))
        return 0
    sys.stdout.writelines(difflib.unified_diff(
        literal.splitlines(keepends=True), rendered.splitlines(keepends=True),
        fromfile=os.path.relpath(swift, os.path.dirname(TOOLS)), tofile="toConfigText",
    ))
    print("config render check: FAIL (the literal differs from the rendered fixture; --write replaces it)")
    return 1


def self_test():
    renderer = paths(os.path.dirname(TOOLS))[0]
    with tempfile.TemporaryDirectory() as scratch:
        fixture = os.path.join(scratch, "fixture.nix")
        probe = os.path.join(scratch, "Probe.swift")
        with open(fixture, "w", encoding="utf-8") as handle:
            handle.write(TWO_LINES)
        with open(probe, "w", encoding="utf-8") as handle:
            handle.write(PROBE % "placeholder")
        codes, outputs, written = [], [], ""
        real_stdout = sys.stdout
        sys.stdout = printed = io.StringIO()
        try:
            for write in (False, True, False):
                codes.append(compare(renderer, fixture, probe, write=write))
                outputs.append(printed.getvalue())
                printed.seek(0)
                printed.truncate()
            with open(probe, encoding="utf-8") as handle:
                written = handle.read()
            with open(probe, "w", encoding="utf-8") as handle:
                handle.write(written.replace('"none"', '"close"'))
            codes.append(compare(renderer, fixture, probe))
            outputs.append(printed.getvalue())
        finally:
            sys.stdout = real_stdout
        try:
            split('enum Probe {\n    static let rendered = 1\n}\n')
        except SystemExit as error:
            refused = str(error)
        else:
            refused = ""
    if codes != [1, 0, 0, 1]:
        print("".join(outputs))
        print("SELF-TEST FAILED: a placeholder literal, --write, the written literal and a hand-edited literal "
              "exit %s, not 1, 0, 0 and 1" % codes)
        return 1
    if PROBE % '[binds]\n"cmd+q" = "none"' != written:
        print("SELF-TEST FAILED: --write did not put the two rendered lines between the marker lines:\n%s" % written)
        return 1
    placeholder, _wrote, passed, edited = outputs
    if ("-placeholder\n" not in placeholder or "+[binds]\n" not in placeholder
            or '-"cmd+q" = "close"\n' not in edited or '+"cmd+q" = "none"\n' not in edited
            or "PASS (2 lines)" not in passed):
        print("".join(outputs))
        print("SELF-TEST FAILED: a difference does not print the differing line of each side, or the pass has "
              "another line count than 2")
        return 1
    if "has no line" not in refused:
        print("SELF-TEST FAILED: a file without the marker line was not refused: %r" % refused)
        return 1
    print("SELF-TEST PASSED: a two-line fixture is rendered, a placeholder literal fails with its diff, "
          "--write replaces the literal, the written literal passes and a hand-edited literal fails")
    return 0


def main():
    parser = argparse.ArgumentParser(description="compare the rendered nix fixture with the self-test literal")
    parser.add_argument("--write", action="store_true", help="replace the literal instead of failing")
    parser.add_argument("--package", default=os.path.dirname(TOOLS))
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    return compare(*paths(args.package), write=args.write)


if __name__ == "__main__":
    sys.exit(main())
