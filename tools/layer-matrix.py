#!/usr/bin/env python3
import argparse
import importlib.util
import io
import os
import shutil
import subprocess
import sys
import tempfile
from collections import Counter

TOOLS = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location("layout", os.path.join(TOOLS, "layout.py"))
layout = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(layout)

USAGE = """layer-matrix.py: references between the layers of the core, and a ratchet on the violations

tools/core-layers.tsv gives every file of Sources/WmCore a primary layer, the
layers mixed into it, whether it is a contract, its responsibility and the unit
that will split it. The references are the rows of xref-symbol-edges.tsv that
tools/xref.py writes (run here when --xref is not given; it needs sourcekit-lsp,
so this gate runs outside the nix build).

A reference counts under the primary layer of the file it comes from, so a
mixed file is a fact the baseline holds and never an allowlist. A reference to
a contract file is allowed from every layer. Any other reference is a violation
when the layer table forbids the pair:

    L0 Platform     names L0 and contracts
    L1 Kernel       names L0, L1, L2 and contracts
    L2 Component    names L0, L2 and contracts; it does not know its users
    L3 Policy       names L0 to L3 and contracts
    L4 Feature      names L0 to L4 and contracts
    L5 Composition  names anything
    API             names contracts only

No file of the core names a plugin.

The gate fails on a core file without a row, on a violation the baseline does
not hold, on a count above the baseline, and on a count below the baseline
(lower it with --write-baseline). --write-baseline lowers the held counts to the current
ones and drops the lines that no longer violate; it refuses to hold a new or a grown
violation: that is a decision, recorded as a line written by hand with its reason.

  --xref DIR          read xref-symbol-edges.tsv from this directory
  --table FILE        the layer table (default tools/core-layers.tsv)
  --baseline FILE     the held violations (default tools/layer-matrix-baseline.tsv)
  --write-baseline    lower the baseline to the current counts; never holds a new violation
  --self-test         check the gate on a fixture table and edges

Exit status is 0 when the gate passes and 1 when it rejects.
"""

LAYERS = ("L0", "L1", "L2", "L3", "L4", "L5", "API")
ALLOWED = {
    "L0": {"L0", "API"},
    "L1": {"L0", "L1", "L2", "API"},
    "L2": {"L0", "L2", "API"},
    "L3": {"L0", "L1", "L2", "L3", "API"},
    "L4": {"L0", "L1", "L2", "L3", "L4", "API"},
    "L5": set(LAYERS),
    "API": {"API"},
}
COLUMNS = ("path", "primary_layer", "mixed_layers", "contract", "responsibility", "planned_unit")


def read_tsv(path):
    with open(path, encoding="utf-8") as handle:
        rows = [line.rstrip("\n").split("\t") for line in handle if line.strip()]
    if rows[0] != list(COLUMNS[:len(rows[0])]):
        raise SystemExit("%s: the header is %s, not %s" % (path, rows[0], list(COLUMNS[:len(rows[0])])))
    return [dict(zip(rows[0], row)) for row in rows[1:]]


def load_table(path, root):
    table = {}
    for row in read_tsv(path):
        for name, value in row.items():
            if value is None:
                raise SystemExit("%s: %s has an empty %s" % (path, row["path"], name))
        if row["primary_layer"] not in LAYERS:
            raise SystemExit("%s: %s has no layer %s" % (path, row["path"], row["primary_layer"]))
        mixed = row["mixed_layers"].split()
        if row["primary_layer"] in mixed or any(layer not in LAYERS for layer in mixed):
            raise SystemExit("%s: %s mixes %s" % (path, row["path"], row["mixed_layers"]))
        if row["contract"] not in ("yes", "no"):
            raise SystemExit("%s: %s has contract %s" % (path, row["path"], row["contract"]))
        if row["path"] in table:
            raise SystemExit("%s: %s is listed twice" % (path, row["path"]))
        table[row["path"]] = row
    # The core and each module of the table that is laid out in folders need a row per file.
    roots = [os.path.join(root, "Sources", "WmCore")] + [os.path.join(root, path) for path in layout.modules(root).values()]
    for base in roots:
        for directory, subdirectories, names in os.walk(base):
            for name in sorted(names):
                if name.endswith(".swift"):
                    path = os.path.relpath(os.path.join(directory, name), root)
                    if path not in table and layout.unit(root, path) and layout.unit(root, path)[0] == layout.KIND_CORE and "/" in layout.unit(root, path)[1]:
                        raise SystemExit("%s is a core file without a row in %s" % (path, os.path.relpath(path, root)))
    for path in table:
        if not os.path.exists(os.path.join(root, path)):
            raise SystemExit("%s is in the table and not in the tree" % path)
    return table


def layer_of(table, path):
    row = table.get(path)
    if row is None:
        return "plugin" if path.startswith("plugins/") else "other"
    return "API" if row["contract"] == "yes" else row["primary_layer"]


def load_edges(directory):
    edges = Counter()
    path = os.path.join(directory, "xref-symbol-edges.tsv")
    if not os.path.exists(path):
        raise SystemExit("%s has no xref-symbol-edges.tsv; run tools/xref.py --out %s" % (directory, directory))
    with open(path, encoding="utf-8") as handle:
        next(handle)
        for line in handle:
            from_file, to_file, _symbol, _kind, refs, _container = line.rstrip("\n").split("\t")
            edges[(from_file, to_file)] += int(refs)
    return edges


def evaluate(table, edges):
    matrix = Counter()
    violations = Counter()
    for (from_file, to_file), refs in edges.items():
        if from_file == to_file:
            continue
        source, target = layer_of(table, from_file), layer_of(table, to_file)
        matrix[(source, target)] += refs
        if from_file in table and (target == "plugin" or target not in ALLOWED[table[from_file]["primary_layer"]]):
            violations[(from_file, target)] += refs
    return matrix, violations


def load_baseline(path):
    held = {}
    if not os.path.exists(path):
        return held
    with open(path, encoding="utf-8") as handle:
        header = handle.readline().rstrip("\n").split("\t")
        if header != ["from_file", "to_layer", "count"]:
            raise SystemExit("%s: the header is %s" % (path, header))
        for line in handle:
            if line.strip():
                from_file, to_layer, count = line.rstrip("\n").split("\t")
                held[(from_file, to_layer)] = int(count)
    return held


def write_baseline(path, violations):
    with open(path, "w", encoding="utf-8") as handle:
        handle.write("from_file\tto_layer\tcount\n")
        for (from_file, to_layer), count in sorted(violations.items()):
            handle.write("%s\t%s\t%d\n" % (from_file, to_layer, count))


def lower_baseline(out, path, violations, held, table):
    """Writes the current counts, unless one of them is a violation the baseline does not hold
    or holds smaller: the ratchet only ever tightens by a write."""
    refused = [problem for problem in compare(violations, held, table)
               if problem.startswith(("new violation", "grew"))]
    if refused:
        for problem in refused:
            out.write(problem + "\n")
        out.write("baseline not written: hold a new or grown violation by hand, with its reason; "
                  "then lower the rest\n")
        return 1
    write_baseline(path, violations)
    out.write("baseline written: %s\n" % os.path.relpath(path, os.path.dirname(TOOLS) or "."))
    return 0


def compare(violations, held, table):
    problems = []
    for key in sorted(set(violations) | set(held)):
        now, before = violations.get(key, 0), held.get(key, 0)
        if key[0] not in table:
            problems.append("%s is in the baseline and not in the table: remove the row" % key[0])
        elif before == 0:
            problems.append("new violation: %s names %s, %d refs" % (key[0], key[1], now))
        elif now > before:
            problems.append("grew: %s names %s, %d refs, baseline %d" % (key[0], key[1], now, before))
        elif now < before:
            problems.append("shrank: %s names %s, %d refs, baseline %d; lower the baseline" % (key[0], key[1], now, before))
    return problems


def render(matrix, table, described):
    rows = sorted({source for source, _ in matrix} | set(LAYERS))
    out = ["references by layer, %s (a contract target is one column; a mixed file counts under its primary layer)" % described]
    out.append("from \\ to\t" + "\t".join(LAYERS) + "\tplugin\tother\ttotal")
    for source in rows:
        cells = [matrix.get((source, target), 0) for target in LAYERS]
        cells += [matrix.get((source, "plugin"), 0), matrix.get((source, "other"), 0)]
        out.append(source + "\t" + "\t".join(str(cell) for cell in cells) + "\t%d" % sum(cells))
    mixed = sorted(path for path, row in table.items() if row["mixed_layers"])
    out.append("mixed files: %d of %d core files" % (len(mixed), len(table)))
    return "\n".join(out) + "\n"


def gate(out, root, table_path, baseline_path, xref, write):
    table = load_table(table_path, root)
    directory = xref
    if directory is None:
        directory = tempfile.mkdtemp(prefix="layer-matrix-")
        done = subprocess.run([sys.executable, os.path.join(TOOLS, "xref.py"), "--package", root, "--out", directory],
                             stdout=subprocess.DEVNULL)
        if done.returncode == 3:
            print("layer-matrix: SKIP, no cross-reference (tools/xref.py skipped)", file=sys.stderr)
            raise SystemExit(3)
        if done.returncode != 0:
            raise SystemExit("tools/xref.py exited %d" % done.returncode)
    edges = load_edges(directory)
    matrix, violations = evaluate(table, edges)
    described = os.path.relpath(directory, root) if xref else "xref run here"
    out.write(render(matrix, table, described))
    out.write("violations: %d files-layers, %d refs\n" % (len(violations), sum(violations.values())))
    if write:
        return lower_baseline(out, baseline_path, violations, load_baseline(baseline_path), table)
    problems = compare(violations, load_baseline(baseline_path), table)
    for problem in problems:
        out.write(problem + "\n")
    out.write("layer matrix: %s\n" % ("PASS" if not problems else "FAIL"))
    return 0 if not problems else 1


FIXTURE_TABLE = """path\tprimary_layer\tmixed_layers\tcontract\tresponsibility\tplanned_unit
Sources/WmCore/Kernel.swift\tL1\tL4\tno\tkernel\tU8
Sources/WmCore/Draw.swift\tL2\t\tno\tdrawing\t-
Sources/WmCore/Feature.swift\tL4\t\tno\tfeature\t-
Sources/WmCore/Ids.swift\tL1\t\tyes\tids\t-
Sources/WmCore/Policy.swift\tL3\t\tno\tpolicy\t-
Sources/WmCore/Compose.swift\tL5\t\tno\tcomposition\t-
"""

FIXTURE_EDGES = """from_file\tto_file\tsymbol\tkind\trefs\tcontainer
Sources/WmCore/Kernel.swift\tSources/WmCore/Feature.swift\tFeature\tclass\t40\t
Sources/WmCore/Kernel.swift\tSources/WmCore/Ids.swift\tIds\tstruct\t3\t
Sources/WmCore/Kernel.swift\tSources/WmCore/Draw.swift\tDraw\tclass\t2\t
Sources/WmCore/Kernel.swift\tSources/WmCore/Compose.swift\tCompose\tclass\t78\t
Sources/WmCore/Draw.swift\tSources/WmCore/Kernel.swift\tKernel\tclass\t5\t
Sources/WmCore/Draw.swift\tplugins/Demo/Feature.swift\tFeature\tclass\t1\t
plugins/Demo/Feature.swift\tSources/WmCore/Kernel.swift\tKernel\tclass\t9\t
Sources/WmCore/Policy.swift\tSources/WmCore/Feature.swift\tFeature\tclass\t1\t
Sources/WmCore/Feature.swift\tSources/WmCore/Policy.swift\tPolicy\tclass\t2\t
Sources/WmCore/Feature.swift\tSources/WmCore/Compose.swift\tCompose\tclass\t1\t
Sources/WmCore/Compose.swift\tSources/WmCore/Feature.swift\tFeature\tclass\t7\t
"""

FIXTURE_BASELINE = """from_file\tto_layer\tcount
Sources/WmCore/Kernel.swift\tL4\t40
Sources/WmCore/Kernel.swift\tL5\t78
Sources/WmCore/Draw.swift\tL1\t5
Sources/WmCore/Draw.swift\tplugin\t1
Sources/WmCore/Policy.swift\tL4\t1
"""


def self_test(root):
    scratch = tempfile.mkdtemp(prefix="layer-matrix-fixture-")
    passed = 0

    def expect(name, condition):
        nonlocal passed
        if not condition:
            raise SystemExit("self-test %d failed: %s" % (passed + 1, name))
        passed += 1

    def write(name, text):
        path = os.path.join(scratch, name)
        with open(path, "w", encoding="utf-8") as handle:
            handle.write(text)
        return path

    for name in ("Sources/WmCore/Kernel.swift", "Sources/WmCore/Draw.swift", "Sources/WmCore/Feature.swift", "Sources/WmCore/Ids.swift",
                 "Sources/WmCore/Policy.swift", "Sources/WmCore/Compose.swift", "plugins/Demo/Feature.swift"):
        os.makedirs(os.path.dirname(os.path.join(scratch, name)), exist_ok=True)
        open(os.path.join(scratch, name), "w").close()
    table_path = write("core-layers.tsv", FIXTURE_TABLE)
    edges_path = os.path.join(scratch, "xref")
    os.mkdir(edges_path)
    write("xref/xref-symbol-edges.tsv", FIXTURE_EDGES)
    baseline_path = write("layer-matrix-baseline.tsv", FIXTURE_BASELINE)
    table = {row["path"]: row for row in read_tsv(table_path)}
    edges = load_edges(edges_path)
    matrix, violations = evaluate(table, edges)
    expect("a contract target is exempt", ("Sources/WmCore/Kernel.swift", "API") not in violations and matrix[("Sources/WmCore/Kernel.swift", "API")] == 0)
    expect("the kernel's reference to ids is one to a contract", sum(n for (s, t), n in matrix.items() if s == "L1" and t == "API") == 3)
    expect("a mixed file counts under its primary layer", violations[("Sources/WmCore/Kernel.swift", "L4")] == 40)
    expect("a component does not name the kernel", violations[("Sources/WmCore/Draw.swift", "L1")] == 5)
    expect("a plugin file is not gated", ("plugins/Demo/Feature.swift", "L1") not in violations)
    expect("the core does not name a plugin", violations[("Sources/WmCore/Draw.swift", "plugin")] == 1)
    expect("a feature may name a policy", ("Sources/WmCore/Feature.swift", "L3") not in violations)
    expect("a feature does not name the composition", violations[("Sources/WmCore/Feature.swift", "L5")] == 1)
    expect("the composition names anything", ("Sources/WmCore/Compose.swift", "L4") not in violations)
    expect("a policy may name the kernel", ("Sources/WmCore/Policy.swift", "L1") not in violations)
    problems = compare(violations, load_baseline(baseline_path), table)
    expect("the one unheld violation is the new one", problems == ["new violation: Sources/WmCore/Feature.swift names L5, 1 refs"])
    held = {**load_baseline(baseline_path), ("Sources/WmCore/Feature.swift", "L5"): 1}
    expect("holding it passes", compare(violations, held, table) == [])
    grew = dict(held)
    grew[("Sources/WmCore/Kernel.swift", "L4")] = 39
    expect("growth is refused", any("grew" in problem for problem in compare(violations, grew, table)))
    shrank = dict(held)
    shrank[("Sources/WmCore/Kernel.swift", "L4")] = 41
    expect("a drop asks for a lower baseline", any("shrank" in problem for problem in compare(violations, shrank, table)))
    report = io.StringIO()
    before = open(baseline_path, encoding="utf-8").read()
    expect("a write beside a new violation is refused", lower_baseline(report, baseline_path, violations, load_baseline(baseline_path), table) == 1
           and "not written" in report.getvalue()
           and open(baseline_path, encoding="utf-8").read() == before)
    lowered = {**held, ("Sources/WmCore/Kernel.swift", "L4"): 41, ("Sources/WmCore/Gone.swift", "L4"): 1}
    lower_path = write("lower.tsv", "from_file\tto_layer\tcount\n" + "".join(
        "%s\t%s\t%d\n" % (k[0], k[1], v) for k, v in sorted(lowered.items())))
    report = io.StringIO()
    after = lower_baseline(report, lower_path, violations, lowered, table)
    written = load_baseline(lower_path)
    expect("a write lowers the held counts and drops a line that no longer violates", after == 0
           and written[("Sources/WmCore/Kernel.swift", "L4")] == 40
           and written[("Sources/WmCore/Feature.swift", "L5")] == 1
           and ("Sources/WmCore/Gone.swift", "L4") not in written)
    stale = dict(held)
    stale[("Sources/WmCore/Gone.swift", "L4")] = 1
    expect("a row of a file outside the table is refused", any("Gone" in problem for problem in compare(violations, stale, table)))
    missing = write("core-layers-missing.tsv", FIXTURE_TABLE.replace("Sources/WmCore/Policy.swift\tL3\t\tno\tpolicy\t-\n", ""))
    try:
        load_table(missing, scratch)
        expect("a core file without a row is refused", False)
    except SystemExit as error:
        expect("a core file without a row is refused", "without a row" in str(error))
    bad = write("core-layers-bad.tsv", FIXTURE_TABLE.replace("Sources/WmCore/Draw.swift\tL2\t\tno", "Sources/WmCore/Draw.swift\tL2\tL2\tno"))
    try:
        load_table(bad, scratch)
        expect("a file mixed with its own layer is refused", False)
    except SystemExit as error:
        expect("a file mixed with its own layer is refused", "mixes" in str(error))
    shutil.rmtree(scratch, ignore_errors=True)
    print("layer-matrix self-test: %d PASS" % passed)
    return 0


def main():
    parser = argparse.ArgumentParser(description=USAGE, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--root", default=os.path.dirname(TOOLS), help="package root (default: the parent of tools/)")
    parser.add_argument("--xref", help="directory that holds xref-symbol-edges.tsv")
    parser.add_argument("--table", help="the layer table (default tools/core-layers.tsv)")
    parser.add_argument("--baseline", help="the held violations (default tools/layer-matrix-baseline.tsv)")
    parser.add_argument("--write-baseline", action="store_true", help="write the baseline from the current counts")
    parser.add_argument("--self-test", action="store_true", help="check the gate on a fixture table and edges")
    arguments = parser.parse_args()
    if arguments.self_test:
        return self_test(arguments.root)
    table = arguments.table or os.path.join(TOOLS, "core-layers.tsv")
    baseline = arguments.baseline or os.path.join(TOOLS, "layer-matrix-baseline.tsv")
    return gate(sys.stdout, arguments.root, table, baseline, arguments.xref, arguments.write_baseline)


if __name__ == "__main__":
    sys.exit(main())
