#!/usr/bin/env python3
import argparse
import importlib.util
import os
import sys
from collections import Counter, defaultdict

TOOLS = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location("layout", os.path.join(TOOLS, "layout.py"))
layout = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(layout)

USAGE = """xref-whatif.py: replay moves and a layer order against xref-symbol-edges.tsv

Reads from_file, to_file, symbol, kind, refs rows written by tools/xref.py and answers
two questions without touching the package: which directory cycles remain after
files or symbols move, and which references a layer order would reject.

A file move treats every edge of the file as coming from and going to the new
directory. A symbol move changes the directory that declares that symbol and, when
xref-symbol-edges.tsv rows carry the declaring container, a symbol move
relocates exactly the rows of that symbol and of the declarations nested in it.
When xref-body-edges.tsv and xref-declarations.tsv are present, it moves the references
written inside its body and inside the declarations nested in it as well, and
turns the same-file references to it into cross-directory ones when
xref-local-edges.tsv is present; a same-named member of another declaration stays.

  --move PATH=DIRECTORY          the file PATH lives in DIRECTORY afterwards
  --move-symbol NAME@PATH=DIRECTORY  the symbol NAME declared in PATH is declared in DIRECTORY afterwards
  --layers A,B,C                 allowed use order from the bottom; a file in A may not use symbols declared in B or C

Output: the directory matrix after the moves, the directory cycles that remain,
the cross-directory edges inside each cycle, and the references the layer order rejects.

  --compare A B                  print the cells where two rendered matrices differ; a dot and 0 both mean no reference
  --expect "FROM TO=VALUE"       a differing cell that the change explains; every differing cell must be expected and every expect must differ

A prediction made before a move and the xref report made after it should compare equal.
"""


def directory_of(path):
    return layout.label(layout.directory(None, path))


def load(path):
    rows = []
    with open(path, encoding="utf-8") as handle:
        header = handle.readline().rstrip("\n").split("\t")
        if header not in (["from_file", "to_file", "symbol", "kind", "refs"],
                          ["from_file", "to_file", "symbol", "kind", "refs", "container"]):
            raise SystemExit("unexpected header in %s: %s" % (path, header))
        for line in handle:
            cells = line.rstrip("\n").split("\t")
            rows.append(tuple(cells[:4]) + (int(cells[4]), cells[5] if len(cells) > 5 else ""))
    return rows


def load_table(path, columns):
    if not os.path.exists(path):
        return []
    rows = []
    with open(path, encoding="utf-8") as handle:
        header = handle.readline().rstrip("\n").split("\t")
        if header != columns:
            raise SystemExit("unexpected header in %s: %s" % (path, header))
        for line in handle:
            cells = line.rstrip("\n").split("\t")
            rows.append(tuple(int(cell) if cell.lstrip("-").isdigit() else cell for cell in cells))
    return rows


def moving_declarations(declarations, moves):
    moving = {}
    for kind, name, path, directory in moves:
        if kind != "symbol":
            continue
        containers = [d[4] for d in declarations if d[0] == path and d[3] == name] or [""]
        for container in containers:
            moving[(path, name, container)] = directory
        for _pass in range(len(declarations)):
            added = False
            for d in declarations:
                key = (d[0], d[3], d[4])
                inside = any(d[0] == o[0] and o[5] <= d[5] and d[6] <= o[6] for o in declarations if (o[0], o[3], o[4]) in moving)
                if d[0] == path and key not in moving and inside:
                    moving[key] = directory
                    added = True
            if not added:
                break
    return moving


def parse_move(text):
    if "@" in text.split("=", 1)[0]:
        head, directory = text.rsplit("=", 1)
        name, path = head.split("@", 1)
        return ("symbol", name, path, directory)
    path, directory = text.rsplit("=", 1)
    return ("file", None, path, directory)


def apply_moves(rows, moves, body=(), declarations=(), local=()):
    files, symbols = {}, {}
    for kind, name, path, directory in moves:
        if kind == "file":
            files[path] = directory
        else:
            symbols[(path, name)] = directory
    moving = moving_declarations(declarations, moves)
    by_name = {}
    for path, name, container in moving:
        by_name.setdefault((path, name), set()).add(moving[(path, name, container)])
    moved = []
    for source, target, name, kind, refs, container in rows:
        a = files.get(source, directory_of(source))
        b = files.get(target, directory_of(target))
        if (target, name, container) in moving:
            b = moving[(target, name, container)]
        elif container == "" and len(by_name.get((target, name), ())) == 1:
            b = next(iter(by_name[(target, name)]))
        moved.append((a, source, b, target, name, kind, refs))
    for source, name, container, target, referenced, refs in body:
        if (source, name, container) not in moving:
            continue
        b = files.get(target, symbols.get((target, referenced), directory_of(target)))
        moved.append((directory_of(source), source, b, target, name, "body", -refs))
        moved.append((moving[(source, name, container)], source, b, target, name, "body", refs))
    for path, source, container, name, to_container, refs in local:
        if (path, source, container) in moving or (path, name, to_container) not in moving:
            continue
        target = moving[(path, name, to_container)]
        if target != directory_of(path):
            moved.append((directory_of(path), path, target, path, name, "local", refs))
    return moved


def components(nodes, edges):
    graph = defaultdict(set)
    for a, b in edges:
        graph[a].add(b)
    index, low, stack, on_stack, result, counter = {}, {}, [], set(), [], [0]

    def visit(node):
        index[node] = low[node] = counter[0]
        counter[0] += 1
        stack.append(node)
        on_stack.add(node)
        for next_node in sorted(graph[node]):
            if next_node not in index:
                visit(next_node)
                low[node] = min(low[node], low[next_node])
            elif next_node in on_stack:
                low[node] = min(low[node], index[next_node])
        if low[node] == index[node]:
            members = []
            while True:
                member = stack.pop()
                on_stack.discard(member)
                members.append(member)
                if member == node:
                    break
            if len(members) > 1 or node in graph[node]:
                result.append(sorted(members))

    for node in nodes:
        if node not in index:
            visit(node)
    return sorted(result, key=lambda members: (-len(members), members))


def analyze(moved, layers):
    dir_edges, dir_symbols, file_edges = Counter(), defaultdict(set), Counter()
    for a, source, b, target, name, kind, refs in moved:
        if a != b:
            dir_edges[(a, b)] += refs
            if refs > 0:
                dir_symbols[(a, b)].add(name)
                file_edges[(source, target)] += refs
    dir_edges = Counter({pair: refs for pair, refs in dir_edges.items() if refs > 0})
    dirs = sorted({d for d, *_ in moved} | {m[2] for m in moved})
    cycles = components(dirs, dir_edges)
    order = {name: index for index, name in enumerate(layers)}
    violations = [(a, b, refs, sorted(dir_symbols[(a, b)])) for (a, b), refs in dir_edges.items()
                  if a in order and b in order and order[a] < order[b]]
    return dirs, dir_edges, dir_symbols, cycles, violations


def render(out, moved, dirs, dir_edges, dir_symbols, cycles, violations, layers):
    short = {d: d for d in dirs}
    out.write("directory matrix after the moves (rows use the symbols declared in the column directory)\n")
    width = max(len(short[d]) for d in dirs) + 2
    out.write(" " * width + "".join(short[d].rjust(width) for d in dirs) + "\n")
    for a in dirs:
        out.write(short[a].ljust(width) + "".join(
            ("." if a == b else str(dir_edges[(a, b)])).rjust(width) for b in dirs))
        out.write("\n")
    out.write("directory cycles (strongly connected components, %d)\n" % len(cycles))
    for members in cycles:
        out.write("  %d members: %s\n" % (len(members), ", ".join(members)))
        inside = sorted((a, b, refs, len(dir_symbols[(a, b)])) for (a, b), refs in dir_edges.items()
                        if a in members and b in members and a != b)
        for a, b, refs, count in inside:
            out.write("    %s -> %s refs=%d symbols=%d\n" % (a, b, refs, count))
    out.write("layer order (bottom to top): %s\n" % ", ".join(layers))
    out.write("references the order rejects: %d directory pairs, %d references\n" % (
        len(violations), sum(v[2] for v in violations)))
    for a, b, refs, names in sorted(violations, key=lambda v: -v[2]):
        out.write("  %s uses %s: refs=%d symbols=%d %s\n" % (a, b, refs, len(names), ", ".join(names[:6])))
    unlayered = [d for d in dirs if d not in layers]
    if unlayered:
        out.write("directories outside the order: %s\n" % ", ".join(unlayered))


def parse_matrix(path):
    lines = open(path, encoding="utf-8").read().split("\n")
    first = 0
    while not lines[first].startswith(" "):
        first += 1
    columns = lines[first].split()
    labels = [line.split()[0] for line in lines[first + 1:] if line and not line.startswith(" ")]
    for column in columns:
        if labels.count(column) > 1:
            raise SystemExit("two matrix rows are labelled %s" % column)
    rows = {}
    for line in lines[first + 1:]:
        cells = line.split()
        if cells and not line.startswith(" ") and cells[0] in columns:
            values = ["0" if cell == "." else cell for cell in cells[1:]]
            rows[cells[0]] = dict(zip(columns, values))
    return rows


def cell_value(text):
    text = text.strip()
    return "0" if text in ("", ".", "0") else text


def compare_matrices(predicted, actual, expectations=()):
    expected, measured = parse_matrix(predicted), parse_matrix(actual)
    wanted = {}
    for spec in expectations:
        cells, _, value = spec.partition("=")
        parts = cells.split()
        if len(parts) != 2 or not _:
            raise SystemExit("--expect takes FROM TO=VALUE, not %r" % spec)
        wanted[(parts[0], parts[1])] = cell_value(value)
    compared, differences, explained, seen = 0, [], [], set()
    only = {}
    for label, side, other in (("prediction", expected, measured), ("measurement", measured, expected)):
        names = sorted(set(side) - set(other))
        if names:
            only[label] = names
            print("directories only in the %s, not compared: %s" % (label, ", ".join(names)))
    for row in sorted(set(measured) & set(expected)):
        for column, value in measured[row].items():
            if column not in expected[row]:
                continue
            compared += 1
            before = expected[row][column]
            if before != value:
                key = (row, column)
                if key in wanted:
                    seen.add(key)
                    if wanted[key] == value:
                        explained.append("%s uses %s: predicted %s, measured %s (expected)" % (row, column, before, value))
                    else:
                        differences.append("%s uses %s: predicted %s, measured %s, expected %s" % (
                            row, column, before, value, wanted[key]))
                else:
                    differences.append("%s uses %s: predicted %s, measured %s" % (row, column, before, value))
    for key, value in sorted(wanted.items()):
        if key not in seen:
            differences.append("expected %s uses %s=%s but the matrices agree" % (key[0], key[1], value))
    return compared, differences, explained


def self_test(scratch):
    path = os.path.join(scratch, "edges.tsv")
    with open(path, "w", encoding="utf-8") as handle:
        handle.write("from_file\tto_file\tsymbol\tkind\trefs\n")
        handle.write("Sources/Top/Top.swift\tSources/Low/Low.swift\tlow\tfunc\t3\n")
        handle.write("Sources/Low/Low.swift\tSources/Mid/Mid.swift\tmid\tfunc\t2\n")
        handle.write("Sources/Mid/Mid.swift\tSources/Top/Top.swift\ttop\tfunc\t1\n")
        handle.write("Sources/Mid/Mid.swift\tSources/Low/Low.swift\tlow\tfunc\t5\n")
    rows = load(path)
    with open(path, "w", encoding="utf-8") as handle:
        handle.write("from_file\tto_file\tsymbol\tkind\trefs\tcontainer\n")
        for source, target, name, kind, refs, container in rows:
            handle.write("%s\t%s\t%s\t%s\t%d\t%s\n" % (source, target, name, kind, refs, container))
    check = []

    def run(moves, layers):
        return analyze(apply_moves(rows, [parse_move(m) for m in moves]), layers)

    *_, cycles, violations = run([], ["Low", "Mid", "Top"])
    check.append(cycles == [["Low", "Mid", "Top"]]
                 and sorted(violations) == [("Low", "Mid", 2, ["mid"]), ("Mid", "Top", 1, ["top"])])
    *_, cycles, violations = run(["Sources/Mid/Mid.swift=Top"], ["Low", "Top"])
    check.append(cycles == [["Low", "Top"]] and violations == [("Low", "Top", 2, ["mid"])])
    *_, cycles, violations = run(["mid@Sources/Mid/Mid.swift=Low"], ["Low", "Mid", "Top"])
    check.append(cycles == [] and violations == [("Mid", "Top", 1, ["top"])])
    with open(os.path.join(scratch, "declarations.tsv"), "w", encoding="utf-8") as handle:
        handle.write("file\tline\tkind\tsymbol\tcontainer\tstart_line\tend_line\n")
        handle.write("Sources/Low/Low.swift\t1\tstruct\tlow\t\t1\t9\n")
    body = [("Sources/Low/Low.swift", "low", "", "Sources/Mid/Mid.swift", "init(x:y:)", 2)]
    declarations = load_table(os.path.join(scratch, "declarations.tsv"),
                              ["file", "line", "kind", "symbol", "container", "start_line", "end_line"])
    relocated = apply_moves(rows, [parse_move("low@Sources/Low/Low.swift=Top")], body, declarations)
    *_, cycles, violations = analyze(relocated, ["Low", "Mid", "Top"])
    check.append(cycles == [["Mid", "Top"]] and violations == [("Mid", "Top", 6, ["low", "top"])]
                 and analyze(relocated, [])[1][("Low", "Mid")] == 0)
    with open(os.path.join(scratch, "nested.tsv"), "w", encoding="utf-8") as handle:
        handle.write("file\tline\tkind\tsymbol\tcontainer\tstart_line\tend_line\n")
        handle.write("Sources/Mid/Mid.swift\t1\textension\tExt\t\t1\t9\n")
        handle.write("Sources/Mid/Mid.swift\t2\tfunc\tinner()\tExt\t2\t4\n")
        handle.write("Sources/Mid/Mid.swift\t5\tfunc\touter()\tExt\t5\t7\n")
        handle.write("Sources/Mid/Mid.swift\t8\tproperty\tid\tExt\t8\t8\n")
        handle.write("Sources/Mid/Mid.swift\t11\tfunc\tcaller()\t\t11\t13\n")
        handle.write("Sources/Mid/Mid.swift\t20\tstruct\tOther\t\t20\t22\n")
        handle.write("Sources/Mid/Mid.swift\t21\tproperty\tid\tOther\t21\t21\n")
    nested_declarations = load_table(os.path.join(scratch, "nested.tsv"),
                                     ["file", "line", "kind", "symbol", "container", "start_line", "end_line"])
    nested_body = [("Sources/Mid/Mid.swift", "outer()", "Ext", "Sources/Top/Top.swift", "top", 2)]
    nested_local = [("Sources/Mid/Mid.swift", "caller()", "", "inner()", "Ext", 4),
                    ("Sources/Mid/Mid.swift", "outer()", "Ext", "inner()", "Ext", 1),
                    ("Sources/Mid/Mid.swift", "caller()", "", "id", "Ext", 2), ("Sources/Mid/Mid.swift", "caller()", "", "id", "Other", 5)]
    nested_rows = rows + [("Sources/Top/Top.swift", "Sources/Mid/Mid.swift", "inner()", "func", 1, "")]
    nested = apply_moves(nested_rows, [parse_move("Ext@Sources/Mid/Mid.swift=Low")], nested_body, nested_declarations, nested_local)
    nested_edges = analyze(nested, [])[1]
    check.append(nested_edges[("Top", "Low")] == 4 and nested_edges[("Mid", "Low")] == 11
                 and nested_edges[("Low", "Top")] == 2 and ("Mid", "Top") not in nested_edges)
    shadowed = apply_moves([("Sources/Top/Top.swift", "Sources/Mid/Mid.swift", "id", "property", 2, "Other"),
                            ("Sources/Top/Top.swift", "Sources/Mid/Mid.swift", "id", "property", 3, "Ext"),
                            ("Sources/Top/Top.swift", "Sources/Mid/Mid.swift", "id", "property", 4, "")],
                           [parse_move("Ext@Sources/Mid/Mid.swift=Low")], (), nested_declarations)
    shadowed_edges = analyze(shadowed, [])[1]
    check.append(shadowed_edges[("Top", "Low")] == 7 and shadowed_edges[("Top", "Mid")] == 2)
    out = []

    class Sink:
        def write(self, text):
            out.append(text)

    moved = apply_moves(rows, [parse_move("Sources/Mid/Mid.swift=Top")])
    render(Sink(), moved, *analyze(moved, ["Low", "Top"]), ["Low", "Top"])
    rendered = "".join(out)
    check.append("directory cycles (strongly connected components, 1)" in rendered and "Low uses Top: refs=2" in rendered)
    with open(os.path.join(scratch, "matrix-a.txt"), "w", encoding="utf-8") as handle:
        handle.write(rendered)
    with open(os.path.join(scratch, "matrix-b.txt"), "w", encoding="utf-8") as handle:
        handle.write(rendered.replace("    2\n", "    9\n", 1))
    a, b = os.path.join(scratch, "matrix-a.txt"), os.path.join(scratch, "matrix-b.txt")
    compared, differences, explained = compare_matrices(a, a)
    check.append(compared == 4 and differences == [] and explained == [])
    compared, differences, explained = compare_matrices(a, b)
    check.append(compared == 4 and differences == ["Low uses Top: predicted 2, measured 9"] and explained == [])
    compared, differences, explained = compare_matrices(a, b, ["Low Top=9"])
    check.append(compared == 4 and differences == [] and len(explained) == 1 and "expected" in explained[0])
    compared, differences, explained = compare_matrices(a, b, ["Low Top=2"])
    check.append("expected 2" in differences[0])
    compared, differences, explained = compare_matrices(a, b, ["Top Low=0"])
    check.append(any("but the matrices agree" in difference for difference in differences))
    try:
        compare_matrices(a, b, ["Low=9"])
        loose = "accepted"
    except SystemExit:
        loose = "rejected"
    check.append(loose == "rejected")
    long_a, long_b = os.path.join(scratch, "long-a.txt"), os.path.join(scratch, "long-b.txt")
    labels = ["Persistence", "CapsLockPanel", "CapsLockOverlay"]
    width = max(len(label) for label in labels) + 2

    def line(label, cells):
        return label.ljust(width) + "".join(str(cell).rjust(width) for cell in cells) + "\n"

    for path, uses in ((long_a, "."), (long_b, "5")):
        with open(path, "w", encoding="utf-8") as handle:
            handle.write("rows use the symbols declared in the column directory (reference count)\n")
            handle.write(" " * width + "".join(label.rjust(width) for label in labels) + "\n")
            handle.write(line("Persistence", [".", ".", "."]))
            handle.write(line("CapsLockPanel", [uses, ".", "."]))
            handle.write(line("CapsLockOverlay", ["2", ".", "."]))
    compared, differences, explained = compare_matrices(long_a, long_b, ["CapsLockPanel Persistence=5"])
    check.append(compared == 9 and differences == [] and len(explained) == 1
                 and "CapsLockPanel uses Persistence: predicted 0, measured 5" in explained[0])
    out = []
    moved = apply_moves([("plugins/CapsLockOverlay/Overlay.swift", "plugins/Persistence/Store.swift", "store", "func", 2, ""),
                         ("plugins/CapsLockPanel/Lock.swift", "plugins/Persistence/Store.swift", "store", "func", 5, "")], [])
    render(Sink(), moved, *analyze(moved, []), [])
    predicted = os.path.join(scratch, "long-c.txt")
    with open(predicted, "w", encoding="utf-8") as handle:
        handle.write("".join(out))
    compared, differences, explained = compare_matrices(predicted, long_b)
    check.append(compared == 9 and differences == [])
    twin = os.path.join(scratch, "twin.txt")
    with open(twin, "w", encoding="utf-8") as handle:
        handle.write("directory matrix after the moves\n")
        handle.write("      Caps\n")
        handle.write("Caps   .\nCaps   1\n")
    try:
        parse_matrix(twin)
        twins = "accepted"
    except SystemExit:
        twins = "rejected"
    check.append(twins == "rejected")
    if not all(check):
        raise SystemExit("SELF-TEST FAILED: %s" % check)
    return "SELF-TEST PASSED: a 3-directory cycle is reported, a file move that breaks it leaves none, " \
           "a symbol move leaves the cycle its old file still closes, a layer order lists the references it rejects, " \
           "and a nested symbol move relocates body, nested and same-file references, a same-named " \
           "member of another declaration only without a container; an expected cell must differ with the stated value; " \
           "a directory whose label is longer than 8 characters and two directories sharing their first 8 characters are each compared " \
           "under its full name, in a rendered prediction and in a measured matrix, two rows with one label are rejected, " \
           "and a directory present on one side only is listed"


def main():
    if "--self-test" in sys.argv[1:]:
        scratch = os.environ.get("TMPDIR", "/tmp")
        print(self_test(scratch))
        return
    parser = argparse.ArgumentParser(usage=USAGE)
    parser.add_argument("--xref", help="directory holding xref-symbol-edges.tsv")
    parser.add_argument("--move", action="append", default=[], help="PATH=DIRECTORY")
    parser.add_argument("--move-symbol", action="append", default=[], help="NAME@PATH=DIRECTORY")
    parser.add_argument("--layers", default="", help="comma separated directory order from the bottom")
    parser.add_argument("--out", help="write the report here instead of stdout")
    parser.add_argument("--compare", nargs=2, metavar=("PREDICTED", "MEASURED"), help="compare two rendered matrices")
    parser.add_argument("--expect", action="append", default=[], metavar="FROM TO=VALUE",
                        help="a differing cell that the change explains; every differing cell must be expected")
    args = parser.parse_args()
    if not args.compare and not args.xref:
        parser.error("--xref is required unless --compare is given")
    if args.compare:
        compared, differences, explained = compare_matrices(*args.compare, args.expect)
        for difference in differences:
            print(difference)
        for cell in explained:
            print(cell)
        print("matrix cells compared: %d, differing: %d, explained: %d, unexplained: %d" % (
            compared, len(differences) + len(explained), len(explained), len(differences)))
        sys.exit(1 if differences else 0)
    rows = load(os.path.join(args.xref, "xref-symbol-edges.tsv"))
    body = load_table(os.path.join(args.xref, "xref-body-edges.tsv"), ["from_file", "from_symbol", "container", "to_file", "to_symbol", "refs"])
    declarations = load_table(os.path.join(args.xref, "xref-declarations.tsv"), ["file", "line", "kind", "symbol", "container", "start_line", "end_line"])
    local = load_table(os.path.join(args.xref, "xref-local-edges.tsv"),
                       ["file", "from_symbol", "container", "to_symbol", "to_container", "refs"])
    moves = [parse_move(m) for m in args.move + args.move_symbol]
    layers = [d for d in args.layers.split(",") if d]
    moved = apply_moves(rows, moves, body, declarations, local)
    result = analyze(moved, layers)
    if args.out:
        with open(args.out, "w", encoding="utf-8") as handle:
            render(handle, moved, *result, layers)
        print("xref-whatif: %d edges, %d moves -> %s" % (len(rows), len(moves), args.out), file=sys.stderr)
    else:
        render(sys.stdout, moved, *result, layers)


if __name__ == "__main__":
    main()
