#!/usr/bin/env python3
from __future__ import annotations

import argparse
import glob
import os
import re
import subprocess
import sys

USAGE = """Keep the SVG diagrams of Markdown files equal to what Pele renders from their sources.

Pele (github.com/obsidianmd/pele) is the renderer Obsidian uses for Mermaid.
A diagram is a Mermaid source file DIR/<name>.mmd and the image a Markdown
file shows, DIR/<name>.svg, which a Markdown file references as an image
link. --write renders every DIR/*.mmd with pele-render into DIR/<name>.svg.
--check renders every source again and exits 1 when a source does not render,
when a committed SVG differs from the rendered one, when the Markdown files
reference an SVG that is not committed, or when DIR holds an SVG without a
source or without a reference in any of the Markdown files. The files are
every docs/*.md, or the ones --file names. Rendering is
deterministic, so the comparison is byte for byte. The renderer is
tools/pele-render.mjs run by the derivation tools/pele.nix; --pele PATH names
a built pele-render, and without it this tool builds the derivation with
nix-build and calls the result.

    python3 tools/diagrams.py (--check | --write) [--file docs/<name>.md] [--dir docs/diagrams]
                               [--pele PATH] [--package DIR] [--self-test]

--self-test proves the write, the check, a diagram shown by a second file,
a stale SVG, a missing SVG, an orphan SVG, a broken source and the exit codes
with a fake renderer.
"""

TOOLS = os.path.dirname(os.path.abspath(__file__))
NIX_BUILD = ["nix-build", "--no-out-link", "-E", "with import <nixpkgs> {}; callPackage ./tools/pele.nix {}"]
IMAGE = re.compile(r"!\[[^\]]*\]\(([^)\s]+)\)")


def resolve_renderer(path: str | None, package: str) -> str:
    if path:
        return path
    built = subprocess.run(NIX_BUILD, cwd=package, capture_output=True, text=True)
    if built.returncode != 0:
        sys.stderr.write(built.stderr)
        raise SystemExit("diagrams: nix-build of tools/pele.nix failed")
    return os.path.join(built.stdout.strip().splitlines()[-1], "bin", "pele-render")


def render(renderer: str, source: str) -> tuple[int, str]:
    done = subprocess.run([renderer, "-", "-"], input=source, capture_output=True, text=True)
    return done.returncode, done.stdout if done.returncode == 0 else done.stderr.strip()


def sources(diagrams: str) -> list[str]:
    return sorted(glob.glob(os.path.join(diagrams, "*.mmd")))


def referenced(markdown: str) -> set[str]:
    names = set()
    for match in IMAGE.finditer(markdown):
        names.add(os.path.basename(match.group(1)))
    return names


def write(renderer: str, diagrams: str) -> tuple[int, str]:
    failures = []
    written = 0
    for source in sources(diagrams):
        with open(source, encoding="utf-8") as handle:
            text = handle.read()
        code, result = render(renderer, text)
        if code != 0:
            failures.append("%s: %s" % (os.path.basename(source), result))
            continue
        with open(source[:-4] + ".svg", "w", encoding="utf-8") as handle:
            handle.write(result)
        written += 1
    if failures:
        return 1, "diagrams: FAILED\n" + "\n".join(failures)
    return 0, "diagrams: wrote %d SVG" % written


def check(renderer: str, markdown: list[str], diagrams: str) -> tuple[int, str]:
    failures = []
    files = sources(diagrams)
    if not files:
        return 1, "diagrams: no source in %s" % diagrams
    shown: set[str] = set()
    for text in markdown:
        shown |= referenced(text)
    svgs = {os.path.basename(path) for path in glob.glob(os.path.join(diagrams, "*.svg"))}
    rendered = 0
    for source in files:
        name = os.path.basename(source)[:-4]
        with open(source, encoding="utf-8") as handle:
            text = handle.read()
        code, result = render(renderer, text)
        if code != 0:
            failures.append("%s.mmd: %s" % (name, result))
            continue
        rendered += 1
        target = os.path.join(diagrams, name + ".svg")
        if not os.path.exists(target):
            failures.append("%s.svg: missing, run --write" % name)
            continue
        with open(target, encoding="utf-8") as handle:
            committed = handle.read()
        if committed != result:
            failures.append("%s.svg: differs from what Pele renders, run --write" % name)
        if name + ".svg" not in shown:
            failures.append("%s.svg: no image link in the Markdown files" % name)
    for svg in sorted(svgs):
        if not os.path.exists(os.path.join(diagrams, svg[:-4] + ".mmd")):
            failures.append("%s: no source" % svg)
    for name in sorted(shown):
        if name.endswith(".svg") and name not in svgs and not os.path.exists(os.path.join(diagrams, name[:-4] + ".mmd")):
            failures.append("%s: linked but not committed" % name)
    if failures:
        return 1, "diagrams: FAILED\n" + "\n".join(failures)
    return 0, "diagrams: PASS (%d rendered, %d shown)" % (rendered, len(shown))


FAKE = r"""import sys
source = sys.stdin.read()
if "A --> B" in source:
    sys.stdout.write('<svg xmlns="http://www.w3.org/2000/svg"><title>' + source.splitlines()[0] + "</title></svg>")
    sys.exit(0)
sys.stderr.write("syntax: Parse error on line 2")
sys.exit(1)
"""


def self_test() -> int:
    import tempfile

    checks = []
    with tempfile.TemporaryDirectory() as tmp:
        fake = os.path.join(tmp, "pele-render")
        with open(fake, "w", encoding="utf-8") as handle:
            handle.write("#!%s\n%s" % (sys.executable, FAKE))
        os.chmod(fake, 0o755)
        diagrams = os.path.join(tmp, "diagrams")
        os.makedirs(diagrams)
        markdown = os.path.join(tmp, "design.md")
        with open(os.path.join(diagrams, "one.mmd"), "w", encoding="utf-8") as handle:
            handle.write("flowchart LR\n  A --> B\n")
        with open(os.path.join(diagrams, "two.mmd"), "w", encoding="utf-8") as handle:
            handle.write("flowchart LR\n  A --> B\n")
        with open(markdown, "w", encoding="utf-8") as handle:
            handle.write("# D\n\n![one](diagrams/one.svg)\n\n![two](diagrams/two.svg)\n")

        both = [open(markdown, encoding="utf-8").read()]
        checks.append(check(fake, both, diagrams)
                      == (1, "diagrams: FAILED\none.svg: missing, run --write\ntwo.svg: missing, run --write"))
        checks.append(write(fake, diagrams) == (0, "diagrams: wrote 2 SVG"))
        checks.append(check(fake, both, diagrams) == (0, "diagrams: PASS (2 rendered, 2 shown)"))
        checks.append(check(fake, ["![one](diagrams/one.svg)\n", "![two](diagrams/two.svg)\n"], diagrams)
                      == (0, "diagrams: PASS (2 rendered, 2 shown)"))
        checks.append(check(fake, ["![one](diagrams/one.svg)\n", ""], diagrams)
                      == (1, "diagrams: FAILED\ntwo.svg: no image link in the Markdown files"))
        checks.append(open(os.path.join(diagrams, "one.svg"), encoding="utf-8").read()
                      == '<svg xmlns="http://www.w3.org/2000/svg"><title>flowchart LR</title></svg>')
        checks.append(write(fake, diagrams)[0] == 0 and check(fake, both, diagrams)[0] == 0)

        with open(os.path.join(diagrams, "one.svg"), "a", encoding="utf-8") as handle:
            handle.write(" ")
        checks.append(check(fake, both, diagrams)
                      == (1, "diagrams: FAILED\none.svg: differs from what Pele renders, run --write"))
        checks.append(write(fake, diagrams)[0] == 0 and check(fake, both, diagrams)[0] == 0)

        checks.append(check(fake, ["![one](diagrams/one.svg)\n"], diagrams)
                      == (1, "diagrams: FAILED\ntwo.svg: no image link in the Markdown files"))
        checks.append(check(fake, ["![one](diagrams/one.svg)\n", "![gone](diagrams/gone.svg)\n"], diagrams)
                      == (1, "diagrams: FAILED\ntwo.svg: no image link in the Markdown files\ngone.svg: linked but not committed"))
        checks.append(referenced("![a](diagrams/x.svg) ![b](diagrams/y.svg \"title\")") == {"x.svg"})

        with open(os.path.join(diagrams, "orphan.svg"), "w", encoding="utf-8") as handle:
            handle.write("<svg/>")
        checks.append(check(fake, both, diagrams) == (1, "diagrams: FAILED\norphan.svg: no source"))
        os.remove(os.path.join(diagrams, "orphan.svg"))

        with open(os.path.join(diagrams, "broken.mmd"), "w", encoding="utf-8") as handle:
            handle.write("broken\n")
        checks.append(write(fake, diagrams) == (1, "diagrams: FAILED\nbroken.mmd: syntax: Parse error on line 2"))
        checks.append(check(fake, both, diagrams)
                      == (1, "diagrams: FAILED\nbroken.mmd: syntax: Parse error on line 2"))
        os.remove(os.path.join(diagrams, "broken.mmd"))

        empty = os.path.join(tmp, "empty")
        os.makedirs(empty)
        checks.append(check(fake, [""], empty) == (1, "diagrams: no source in %s" % empty))
    if not all(checks):
        print("SELF-TEST FAILED: %s" % checks)
        return 1
    print("SELF-TEST PASSED: %d checks; --write renders every source to its SVG, --check passes when the Markdown files "
          "show every committed SVG and each equals what Pele renders, a diagram shown by a second file alone passes, "
          "a missing SVG fails, a stale SVG fails, an SVG without an image link fails, a link without an SVG fails, an "
          "SVG without a source fails, a source Pele rejects fails naming the source, no source fails" % len(checks))
    return 0


def main() -> int:
    if "--self-test" in sys.argv[1:]:
        return self_test()
    parser = argparse.ArgumentParser(usage=USAGE)
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--write", action="store_true")
    parser.add_argument("--file", action="append", default=None)
    parser.add_argument("--dir", default=None)
    parser.add_argument("--pele", default=None)
    parser.add_argument("--package", default=os.path.dirname(TOOLS))
    args = parser.parse_args()
    if args.check == args.write:
        parser.error("pass exactly one of --check or --write")
    package = args.package
    diagrams = args.dir or os.path.join(package, "docs", "diagrams")
    renderer = resolve_renderer(args.pele, package)
    if args.write:
        code, message = write(renderer, diagrams)
    else:
        paths = args.file or sorted(glob.glob(os.path.join(package, "docs", "*.md")))
        markdown = []
        for path in paths:
            with open(path, encoding="utf-8") as handle:
                markdown.append(handle.read())
        code, message = check(renderer, markdown, diagrams)
    print(message)
    return code


if __name__ == "__main__":
    sys.exit(main())
