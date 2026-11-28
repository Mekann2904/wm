#!/usr/bin/env python3
from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys

USAGE = """Render the Mermaid blocks of a Markdown file with Pele and fail on one that does not render.

Pele (github.com/obsidianmd/pele) is the renderer Obsidian uses for Mermaid
blocks. A block that Pele rejects is a diagram a reader of the repository in
Obsidian does not see. --check renders every ```mermaid block of the file with
pele-render and exits 1 naming the heading of the first block that fails.
--write DIR also writes each block as DIR/<heading>-<n>.svg. The renderer is
tools/pele-render.mjs run by the derivation tools/pele.nix; --pele PATH names
a built pele-render, and without it this tool builds the derivation with
nix-build and calls the result. Diagram names are the slug of the nearest
heading above the block and the 1-based index of the block under it.

    python3 tools/diagrams.py [--check | --write DIR] [--file docs/design.md] [--pele PATH] [--package DIR] [--self-test]

--self-test proves the extraction, the naming, a rendered block, a rejected
block and the exit code without the derivation by using a fake renderer.
"""

TOOLS = os.path.dirname(os.path.abspath(__file__))
FENCE = re.compile(r"(?ms)^```mermaid[ \t]*\n(.*?)^```[ \t]*$")
HEADING = re.compile(r"(?m)^(#{1,6})[ \t]+(.+?)[ \t]*$")
NIX_BUILD = ["nix-build", "--no-out-link", "-E", "with import <nixpkgs> {}; callPackage ./tools/pele.nix {}"]


def slug(heading: str) -> str:
    text = re.sub(r"`([^`]*)`", r"\1", heading).lower()
    text = re.sub(r"[^\w\s-]", "", text, flags=re.UNICODE)
    return text.strip().replace(" ", "-")


def extract(markdown: str) -> list[tuple[str, str]]:
    names: list[tuple[str, str]] = []
    heading = "top"
    counts: dict[str, int] = {}
    position = 0
    for match in FENCE.finditer(markdown):
        for head in HEADING.finditer(markdown, position, match.start()):
            heading = slug(head.group(2))
        position = match.end()
        counts[heading] = counts.get(heading, 0) + 1
        names.append(("%s-%d" % (heading, counts[heading]), match.group(1)))
    return names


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


def run(markdown: str, renderer: str, out_dir: str | None) -> tuple[int, str]:
    blocks = extract(markdown)
    if not blocks:
        return 1, "diagrams: no Mermaid block found"
    failures = []
    for name, source in blocks:
        code, result = render(renderer, source)
        if code != 0:
            failures.append("%s: %s" % (name, result))
            continue
        if out_dir:
            os.makedirs(out_dir, exist_ok=True)
            with open(os.path.join(out_dir, name + ".svg"), "w", encoding="utf-8") as handle:
                handle.write(result)
    if failures:
        return 1, "diagrams: FAILED\n" + "\n".join(failures)
    return 0, "diagrams: PASS (%d rendered)" % len(blocks)


FAKE = r"""import sys
source = sys.stdin.read()
if "A --> B" in source:
    sys.stdout.write("<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>")
    sys.exit(0)
sys.stderr.write("syntax: Parse error on line 2")
sys.exit(1)
"""

SAMPLE = """# Title

## How it works

Text.

```mermaid
flowchart LR
  A --> B
```

More text.

```mermaid
sequenceDiagram
  A->>B: Hi
```

### Deeper `code` heading

```mermaid
flowchart LR
  A --> B
```

```python
not a diagram
```
"""


def self_test() -> int:
    import tempfile

    checks = []
    blocks = extract(SAMPLE)
    checks.append([name for name, _ in blocks] == ["how-it-works-1", "how-it-works-2", "deeper-code-heading-1"])
    checks.append(blocks[0][1] == "flowchart LR\n  A --> B\n")
    checks.append(extract("no block here") == [])
    checks.append(slug("Input to frame (the `Engine`)") == "input-to-frame-the-engine")
    checks.append(slug("先頭の日本語") == "先頭の日本語")
    checks.append(extract("## A\n```mermaid\nx\n```\n## B\n```mermaid\ny\n```\n## A\n```mermaid\nz\n```\n")
                  and [name for name, _ in extract("## A\n```mermaid\nx\n```\n## B\n```mermaid\ny\n```\n## A\n```mermaid\nz\n```\n")]
                  == ["a-1", "b-1", "a-2"])
    with tempfile.TemporaryDirectory() as tmp:
        fake = os.path.join(tmp, "pele-render")
        with open(fake, "w", encoding="utf-8") as handle:
            handle.write("#!%s\n%s" % (sys.executable, FAKE))
        os.chmod(fake, 0o755)
        checks.append(render(fake, "flowchart LR\n  A --> B\n") == (0, '<svg xmlns="http://www.w3.org/2000/svg"></svg>'))
        checks.append(render(fake, "broken") == (1, "syntax: Parse error on line 2"))
        checks.append(run("```mermaid\nflowchart LR\n  A --> B\n```\n", fake, None)[0] == 0)
        checks.append(run("```mermaid\nbroken\n```\n", fake, None)[0] == 1)
        checks.append(run("## Flow\n```mermaid\nbroken\n```\n", fake, None) == (1, "diagrams: FAILED\nflow-1: syntax: Parse error on line 2"))
        out = os.path.join(tmp, "svg")
        checks.append(run(SAMPLE, fake, out)[0] == 1
                      and os.path.exists(os.path.join(out, "how-it-works-1.svg"))
                      and not os.path.exists(os.path.join(out, "how-it-works-2.svg")))
        good = SAMPLE.replace("  A->>B: Hi", "  A --> B").replace("sequenceDiagram", "flowchart LR")
        checks.append(run(good, fake, out)[0] == 0
                      and sorted(os.listdir(out)) == ["deeper-code-heading-1.svg", "how-it-works-1.svg", "how-it-works-2.svg"])
        checks.append(run("# nothing\n", fake, None) == (1, "diagrams: no Mermaid block found"))
    if not all(checks):
        print("SELF-TEST FAILED: %s" % checks)
        return 1
    print("SELF-TEST PASSED: %d checks; a block is named by its heading and index, a block under a later heading of "
          "the same name counts on, a non-Mermaid fence is not a block, a block Pele renders passes, a block Pele "
          "rejects fails naming the block, no block fails, --write writes one SVG per rendered block" % len(checks))
    return 0


def main() -> int:
    if "--self-test" in sys.argv[1:]:
        return self_test()
    parser = argparse.ArgumentParser(usage=USAGE)
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--write", metavar="DIR")
    parser.add_argument("--file", default=None)
    parser.add_argument("--pele", default=None)
    parser.add_argument("--package", default=os.path.dirname(TOOLS))
    args = parser.parse_args()
    if not args.check and not args.write:
        parser.error("pass --check or --write DIR")
    path = args.file or os.path.join(args.package, "docs", "design.md")
    with open(path, encoding="utf-8") as handle:
        markdown = handle.read()
    code, message = run(markdown, resolve_renderer(args.pele, args.package), args.write)
    print(message)
    return code


if __name__ == "__main__":
    sys.exit(main())
