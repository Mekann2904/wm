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

USAGE = """Keep the nix renderer, the settings schema and the self-test's literal one text.

Evaluates toConfigText of wm-config.nix on the
settings of tests/nix-config-fixture.nix with
nix-instantiate --eval --strict --json and compares the text with the raw
string literal that follows the line `static let rendered = #\"\"\"` of
Sources/WmSelfTests/SelfTestConfigRender.swift, the text that self-test
parses with Config.parse. The literal is the rendered text itself, one
rendered line per file line, closed by a line that is exactly
\"\"\"# at column 0. Without --write a difference is printed as a diff and
the exit is 1; --write replaces the literal and exits 0. Then the `refused`
entries of the fixture (name, path, settings) are each evaluated: every one
must fail at evaluation with the key path in the message, which proves that
settings is evaluated against the generated module of
wm-settings.nix before anything renders. Then the `rendered` entries of
the fixture (name, settings, text) are each evaluated: the whole text
toConfigText answers must be `text`, which pins a rendering the main
fixture cannot show, such as a list of tables with no entry, which is no
line. nix-instantiate
is not available inside the derivation, so this is a local gate and checkPhase
does not run it. --self-test renders a two-line fixture in a temporary
directory, writes its literal into a file that holds the marker lines, fails
when a hand-edited literal is not reported, and holds the refusal check
against one refused entry, one entry that names another path, one entry
that is not refused at all and one entry whose path is only a prefix of the
refused path.

    python3 tools/config-render-check.py [--write] [--package DIR] [--self-test]"""

TOOLS = os.path.dirname(os.path.realpath(__file__))
OPEN = re.compile(r"^[ \t]*static let rendered = #\"\"\"[ \t]*\n", re.M)
CLOSE = re.compile(r'^"""#[ \t]*(?:\n|\Z)', re.M)
SWIFT = os.path.join("Sources", "WmSelfTests", "SelfTestConfigRender.swift")
PROBE = 'enum Probe {\n    static let rendered = #"""\n%s\n"""#\n}\n'
TWO_LINES = '{ binds."cmd+q" = "none"; }'
UNKNOWN_KEY = '{ name = "an unknown key"; path = "core.visible-column"; settings = { core.visible-column = 3; }; }'
OTHER_PATH = '{ name = "an entry refused under another path"; path = "core.nothin"; settings = { core.visible-columns = "x"; }; }'
NOT_REFUSED = '{ name = "an entry that is not refused"; path = "core.visible-columns"; settings = { core.visible-columns = 3; }; }'
HELD_TEXT = '{ name = "a held text"; settings = { binds."cmd+q" = "none"; }; text = "[binds]\\n\\"cmd+q\\" = \\"none\\"\\n"; }'
OTHER_TEXT = '{ name = "an entry that renders another text"; settings = { binds."cmd+q" = "none"; }; text = "[binds]\n"; }'
HELD_RENDERED = '[binds]\n"cmd+q" = "none"\n'
PATH_PREFIX = '{ name = "an entry whose path is a prefix of the refused path"; path = "core.visible-column"; settings = { core.visible-columns = "x"; }; }'


NOISY = re.compile(r"^(fetching |warning: Nix search path entry)")


def paths(package):
    package = os.path.abspath(package)
    return (
        os.path.join(package, "wm-config.nix"),
        os.path.join(package, "tests", "nix-config-fixture.nix"),
        os.path.join(package, SWIFT),
    )


def attempt(renderer, settings):
    expression = (
        "with import <nixpkgs> {}; "
        "(import %s { inherit (pkgs) lib; }).toConfigText %s" % (renderer, settings)
    )
    return subprocess.run(
        ["nix-instantiate", "--eval", "--strict", "--json", "-E", expression],
        capture_output=True, text=True,
    )


def last_error(stderr):
    lines = [line for line in stderr.split("\n") if not NOISY.match(line)]
    starts = [index for index, line in enumerate(lines) if line.strip().startswith("error: ")]
    if not starts:
        return ""
    block = [lines[starts[-1]].strip()[len("error: "):]]
    for line in lines[starts[-1] + 1:]:
        if not line.strip():
            break
        block.append(line.strip())
    return " ".join(block)


def render(renderer, fixture):
    run = attempt(renderer, "(import %s).settings" % fixture)
    if run.returncode != 0:
        raise SystemExit("config render check: nix-instantiate failed to render the fixture:\n%s" % last_error(run.stderr))
    return json.loads(run.stdout)


def refused(renderer, fixture):
    run = subprocess.run(
        ["nix-instantiate", "--eval", "--strict", "--json", "-E", "(import %s).refused" % fixture],
        capture_output=True, text=True,
    )
    if run.returncode != 0:
        raise SystemExit("config render check: nix-instantiate failed to read `refused` of the fixture:\n%s" % last_error(run.stderr))
    failed = False
    for index, row in enumerate(json.loads(run.stdout)):
        run = attempt(renderer, "(builtins.elemAt (import %s).refused %d).settings" % (fixture, index))
        message = last_error(run.stderr)
        if run.returncode == 0:
            failed = True
            print("config render check: FAIL (%s (`%s`) is accepted at evaluation)" % (row["name"], row["path"]))
        elif "`%s'" % row["path"] not in message:
            failed = True
            print("config render check: FAIL (%s: the message names no `%s': %s)" % (row["name"], row["path"], message))
        else:
            print("config render check: %s (`%s`) is refused at evaluation: %s" % (row["name"], row["path"], message))
    return 1 if failed else 0


def rendered(renderer, fixture):
    """Every `rendered` entry of the fixture (name, settings, text) renders exactly `text`."""
    run = subprocess.run(
        ["nix-instantiate", "--eval", "--strict", "--json", "-E", "(import %s).rendered" % fixture],
        capture_output=True, text=True,
    )
    if run.returncode != 0:
        raise SystemExit("config render check: nix-instantiate failed to read `rendered` of the fixture:\n%s" % last_error(run.stderr))
    failed = False
    for index, row in enumerate(json.loads(run.stdout)):
        run = attempt(renderer, "(builtins.elemAt (import %s).rendered %d).settings" % (fixture, index))
        text = json.loads(run.stdout) if run.returncode == 0 else last_error(run.stderr)
        if run.returncode == 0 and text == row["text"]:
            print("config render check: %s renders %r" % (row["name"], text))
        else:
            failed = True
            print("config render check: FAIL (%s renders %r, not %r)" % (row["name"], text, row["text"]))
    return 1 if failed else 0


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
    renderer, _fixture, _swift = paths(os.path.dirname(TOOLS))
    with tempfile.TemporaryDirectory() as scratch:
        fixture = os.path.join(scratch, "fixture.nix")
        probe = os.path.join(scratch, "Probe.swift")
        with open(fixture, "w", encoding="utf-8") as handle:
            handle.write("{ settings = %s; refused = [ %s %s %s %s ]; rendered = [ %s %s ]; }" % (
                TWO_LINES, UNKNOWN_KEY, OTHER_PATH, NOT_REFUSED, PATH_PREFIX, HELD_TEXT, OTHER_TEXT))
        with open(probe, "w", encoding="utf-8") as handle:
            handle.write(PROBE % "placeholder")
        codes, outputs, written = [], [], ""
        real_stdout = sys.stdout
        sys.stdout = printed = io.StringIO()

        def capture(action):
            codes.append(action())
            outputs.append(printed.getvalue())
            printed.seek(0)
            printed.truncate()

        try:
            for write in (False, True, False):
                capture(lambda: compare(renderer, fixture, probe, write=write))
            with open(probe, encoding="utf-8") as handle:
                written = handle.read()
            with open(probe, "w", encoding="utf-8") as handle:
                handle.write(written.replace('"none"', '"close"'))
            capture(lambda: compare(renderer, fixture, probe))
            held_fixture = os.path.join(scratch, "held.nix")
            with open(held_fixture, "w", encoding="utf-8") as handle:
                handle.write("{ settings = %s; refused = [ %s ]; }" % (TWO_LINES, UNKNOWN_KEY))
            capture(lambda: refused(renderer, held_fixture))
            capture(lambda: refused(renderer, fixture))
            capture(lambda: rendered(renderer, fixture))
            with open(held_fixture, "w", encoding="utf-8") as handle:
                handle.write("{ settings = %s; rendered = [ %s ]; }" % (TWO_LINES, HELD_TEXT))
            capture(lambda: rendered(renderer, held_fixture))
        finally:
            sys.stdout = real_stdout
        try:
            split('enum Probe {\n    static let rendered = 1\n}\n')
        except SystemExit as error:
            unmarked = str(error)
        else:
            unmarked = ""
    if codes != [1, 0, 0, 1, 0, 1, 1, 0]:
        print("".join(outputs))
        print("SELF-TEST FAILED: a placeholder literal, --write, the written literal, a hand-edited literal, a refused entry, "
              "a not refused entry, a `rendered` entry with another text and a held one exit %s, not 1, 0, 0, 1, 0, 1, 1 and 0" % codes)
        return 1
    placeholder, _wrote, passed, edited, held, broken, other_text, held_text = outputs
    if ("-placeholder\n" not in placeholder or "+[binds]\n" not in placeholder
            or '-"cmd+q" = "close"\n' not in edited or '+"cmd+q" = "none"\n' not in edited
            or "PASS (2 lines)" not in passed):
        print("".join(outputs))
        print("SELF-TEST FAILED: a difference does not print the differing line of each side, or the pass has "
              "another line count than 2")
        return 1
    if ("has no line" not in unmarked):
        print("SELF-TEST FAILED: a file without the marker line was not refused: %r" % unmarked)
        return 1
    if ("an unknown key (`core.visible-column`) is refused at evaluation: The option `core.visible-column' does not exist" not in held
            or "FAIL" in held):
        print(held)
        print("SELF-TEST FAILED: an unknown key is not reported as refused with its path in the message")
        return 1
    if ("FAIL (an entry refused under another path: the message names no `core.nothin': " not in broken
            or "FAIL (an entry that is not refused (`core.visible-columns`) is accepted at evaluation)" not in broken
            or "FAIL (an entry whose path is a prefix of the refused path: the message names no `core.visible-column': " not in broken
            or "is refused at evaluation: The option `core.visible-column' does not exist" not in broken):
        print(broken)
        print("SELF-TEST FAILED: an entry refused under another path or not refused at all is not reported")
        return 1
    other = 'FAIL (an entry that renders another text renders %r, not %r)' % (HELD_RENDERED, '[binds]\n')
    if other not in other_text or 'FAIL (a held text' in other_text \
            or 'a held text renders %r' % HELD_RENDERED not in held_text or 'FAIL' in held_text:
        print(other_text + held_text)
        print("SELF-TEST FAILED: a `rendered` entry with another text is not reported with both texts, or a held one fails")
        return 1
    canned = "error:\n       … while calling the 'deepSeq' builtin\n\n       error: The option `x.y' does not exist. Definition values:\n       - In `<unknown-file>': 1\n\n       Did you mean `x.z'?\n"
    if last_error(canned) != "The option `x.y' does not exist. Definition values: - In `<unknown-file>': 1" or last_error("fetching path input 'x'\nwarning: Nix search path entry 'y' does not exist, ignoring\n"):
        print("SELF-TEST FAILED: the last error block of a nix-instantiate trace is not read as one message")
        return 1
    print("SELF-TEST PASSED: a two-line fixture is rendered, a placeholder literal fails with its diff, "
          "--write replaces the literal, the written literal passes, a hand-edited literal fails, "
          "a refused entry naming its path passes, an entry refused under another path, an entry not refused and an entry whose path is only a prefix fail, "
          "a `rendered` entry with another text fails with both texts and a held one passes, "
          "and the last error block of a trace is one message")
    return 0


def main():
    parser = argparse.ArgumentParser(description="compare the rendered nix fixture with the self-test literal")
    parser.add_argument("--write", action="store_true", help="replace the literal instead of failing")
    parser.add_argument("--package", default=os.path.dirname(TOOLS))
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    renderer, fixture, swift = paths(args.package)
    code = compare(renderer, fixture, swift, write=args.write)
    if code or args.write:
        return code
    code = refused(renderer, fixture)
    return rendered(renderer, fixture) or code


if __name__ == "__main__":
    sys.exit(main())
