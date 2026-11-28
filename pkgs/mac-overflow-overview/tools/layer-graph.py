#!/usr/bin/env python3
from __future__ import annotations

import argparse
import importlib.util
import os
import sys
from collections import Counter

USAGE = """Write the unit and layer diagram of the design notes from the references the layer gate reads.

The diagram docs/diagrams/units.mmd is a Mermaid flowchart with one node per
unit (the directory of Sources/OverflowKit, the tests unit, the CLI and each
plugin), labeled with its rank in the layer order of tools/layer-gate.py and
its number of files, declared from the highest rank down, and one edge per pair
of units where one uses the other. An edge points down the order. The references are the ones the layer gate
reads: the SIL of the library targets plus the type names each file writes.
--write emits the file, --check emits it again and exits 1 when the committed
file differs, so the diagram changes with the tree or not at all. The SVG next
to the file is rendered from it by tools/diagrams.py --write.

    python3 tools/layer-graph.py (--check | --write) [--root DIR] [--out FILE] [--self-test]

--self-test checks the emitter on a fixture and that an edge to a unit outside
the layer order is refused.
"""

TOOLS = os.path.dirname(os.path.abspath(__file__))


def load(name):
    spec = importlib.util.spec_from_file_location(name, os.path.join(TOOLS, name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


gate = load("layer-gate")


def graph(root: str):
    owner, kinds, files = gate.declarations(root)
    directories = sorted(set(files.values()))
    plugins = gate.plugin_directories(root, directories)
    rank = gate.rank_of(gate.expand_layers(gate.LAYERS, plugins))
    edges, _, described = gate.references(root, None, False, plugins, owner, kinds, files)
    return rank, Counter(files.values()), edges, described


def emit(rank: dict[str, int], counts: Counter, edges) -> str:
    for a, b in edges:
        if a not in rank or b not in rank:
            raise ValueError("edge %s -> %s names a unit outside the layer order" % (a, b))
    lines = ["flowchart TB"]
    for level in sorted(set(rank.values()), reverse=True):
        for name in sorted(name for name, r in rank.items() if r == level):
            files = counts.get(name, 0)
            lines.append("    %s[\"%s<br/>rank %d, %d file%s\"]" % (name, name, level + 1, files, "" if files == 1 else "s"))
    for a, b in sorted(edges, key=lambda pair: (-rank[pair[0]], pair[0], -rank[pair[1]], pair[1])):
        lines.append("    %s --> %s" % (a, b))
    return "\n".join(lines) + "\n"


def self_test() -> int:
    rank = {"Model": 0, "Support": 1, "Engine": 2, "CLI": 3}
    counts = Counter({"Model": 3, "Support": 2, "Engine": 5, "CLI": 1})
    edges = Counter({("Engine", "Model"): 10, ("Engine", "Support"): 2, ("CLI", "Engine"): 1, ("Support", "Model"): 1})
    text = emit(rank, counts, edges)
    checks = []
    checks.append(text == """flowchart TB
    CLI["CLI<br/>rank 4, 1 file"]
    Engine["Engine<br/>rank 3, 5 files"]
    Support["Support<br/>rank 2, 2 files"]
    Model["Model<br/>rank 1, 3 files"]
    CLI --> Engine
    Engine --> Support
    Engine --> Model
    Support --> Model
""")
    checks.append(emit({"Bar": 1, "Spaces": 1, "Model": 0}, Counter(), Counter({("Spaces", "Model"): 1, ("Bar", "Model"): 1})).splitlines()[1:4]
                  == ['    Bar["Bar<br/>rank 2, 0 files"]', '    Spaces["Spaces<br/>rank 2, 0 files"]', '    Model["Model<br/>rank 1, 0 files"]'])
    try:
        emit(rank, counts, Counter({("Engine", "Nowhere"): 1}))
        checks.append(False)
    except ValueError as error:
        checks.append("outside the layer order" in str(error))
    try:
        emit(rank, counts, Counter({("Nowhere", "Model"): 1}))
        checks.append(False)
    except ValueError:
        checks.append(True)
    if not all(checks):
        print("SELF-TEST FAILED: %s" % checks)
        return 1
    print("SELF-TEST PASSED: %d checks; the nodes come in the layer order from the highest rank with the units of a rank "
          "sorted, a node carries its rank and file count, an edge is one line from the user to the used unit sorted by "
          "rank, an edge to or from a unit outside the layer order is refused" % len(checks))
    return 0


def main() -> int:
    if "--self-test" in sys.argv[1:]:
        return self_test()
    parser = argparse.ArgumentParser(usage=USAGE)
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--write", action="store_true")
    parser.add_argument("--root", default=os.path.dirname(TOOLS))
    parser.add_argument("--out", default=None)
    args = parser.parse_args()
    if args.check == args.write:
        parser.error("pass exactly one of --check or --write")
    out = args.out or os.path.join(args.root, "docs", "diagrams", "units.mmd")
    rank, counts, edges, described = graph(args.root)
    text = emit(rank, counts, edges)
    if args.write:
        os.makedirs(os.path.dirname(out), exist_ok=True)
        with open(out, "w", encoding="utf-8") as handle:
            handle.write(text)
        print("layer graph: wrote %s (%d units, %d pairs, %s)" % (os.path.relpath(out, args.root), len(rank), len(edges), described))
        return 0
    with open(out, encoding="utf-8") as handle:
        committed = handle.read()
    if committed != text:
        print("layer graph: FAIL, %s differs from the references, run --write" % os.path.relpath(out, args.root))
        return 1
    print("layer graph: PASS (%d units, %d pairs, %s)" % (len(rank), len(edges), described))
    return 0


if __name__ == "__main__":
    sys.exit(main())
