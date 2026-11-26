#!/usr/bin/env python3
import argparse
import os
import sys
from collections import Counter, defaultdict

USAGE = """xref-whatif.py: replay moves and a layer order against xref-symbol-edges.tsv

Reads from_file, to_file, symbol, kind, refs rows written by tools/xref.py and answers
two questions without touching the package: which directory cycles remain after
files or symbols move, and which references a layer order would reject.

A file move treats every edge of the file as coming from and going to the new
directory. A symbol move changes only the directory that declares that symbol; the
references written inside the moved symbol's body stay attributed to its old file.

  --move PATH=DIRECTORY          the file PATH lives in DIRECTORY afterwards
  --move-symbol NAME@PATH=DIRECTORY  the symbol NAME declared in PATH is declared in DIRECTORY afterwards
  --layers A,B,C                 allowed use order from the bottom; a file in A may not use symbols declared in B or C

Output: the directory matrix after the moves, the directory cycles that remain,
the cross-directory edges inside each cycle, and the references the layer order rejects.

  --compare A B                  print the cells where two rendered matrices differ; a dot and 0 both mean no reference

A prediction made before a move and the xref report made after it should compare equal.
"""


def directory_of(path):
    parts = path.split(os.sep)
    return parts[1] if len(parts) > 2 else parts[0]


def load(path):
    rows = []
    with open(path, encoding="utf-8") as handle:
        header = handle.readline().rstrip("\n").split("\t")
        if header != ["from_file", "to_file", "symbol", "kind", "refs"]:
            raise SystemExit("unexpected header in %s: %s" % (path, header))
        for line in handle:
            source, target, name, kind, refs = line.rstrip("\n").split("\t")
            rows.append((source, target, name, kind, int(refs)))
    return rows


def parse_move(text):
    if "@" in text.split("=", 1)[0]:
        head, directory = text.rsplit("=", 1)
        name, path = head.split("@", 1)
        return ("symbol", name, path, directory)
    path, directory = text.rsplit("=", 1)
    return ("file", None, path, directory)


def apply_moves(rows, moves):
    files, symbols = {}, {}
    for kind, name, path, directory in moves:
        if kind == "file":
            files[path] = directory
        else:
            symbols[(path, name)] = directory
    moved = []
    for source, target, name, kind, refs in rows:
        a = files.get(source, directory_of(source))
        b = files.get(target, symbols.get((target, name), directory_of(target)))
        moved.append((a, source, b, target, name, kind, refs))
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
            dir_symbols[(a, b)].add(name)
            file_edges[(source, target)] += refs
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
    rows = {}
    for line in lines[first + 1:]:
        cells = line.split()
        if cells and not line.startswith(" ") and cells[0] in columns and len(cells) == len(columns) + 1:
            rows[cells[0]] = dict(zip(columns, ["0" if cell == "." else cell for cell in cells[1:]]))
    return rows


def compare_matrices(predicted, actual):
    expected, measured = parse_matrix(predicted), parse_matrix(actual)
    compared, differences = 0, []
    for row in sorted(set(measured) & set(expected)):
        for column, value in measured[row].items():
            full = [name for name in expected[row] if name[:8] == column]
            if not full:
                continue
            compared += 1
            if expected[row][full[0]] != value:
                differences.append("%s uses %s: predicted %s, measured %s" % (row, column, expected[row][full[0]], value))
    return compared, differences


def self_test(scratch):
    path = os.path.join(scratch, "edges.tsv")
    with open(path, "w", encoding="utf-8") as handle:
        handle.write("from_file\tto_file\tsymbol\tkind\trefs\n")
        handle.write("Sources/Top/Top.swift\tSources/Low/Low.swift\tlow\tfunc\t3\n")
        handle.write("Sources/Low/Low.swift\tSources/Mid/Mid.swift\tmid\tfunc\t2\n")
        handle.write("Sources/Mid/Mid.swift\tSources/Top/Top.swift\ttop\tfunc\t1\n")
        handle.write("Sources/Mid/Mid.swift\tSources/Low/Low.swift\tlow\tfunc\t5\n")
    rows = load(path)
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
    compared, differences = compare_matrices(os.path.join(scratch, "matrix-a.txt"), os.path.join(scratch, "matrix-a.txt"))
    check.append(compared == 4 and differences == [])
    compared, differences = compare_matrices(os.path.join(scratch, "matrix-a.txt"), os.path.join(scratch, "matrix-b.txt"))
    check.append(compared == 4 and differences == ["Low uses Top: predicted 2, measured 9"])
    if not all(check):
        raise SystemExit("SELF-TEST FAILED: %s" % check)
    return "SELF-TEST PASSED: a 3-directory cycle is reported, a file move that breaks it leaves none, " \
           "a symbol move leaves the cycle its old file still closes, and a layer order lists the references it rejects"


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
    args = parser.parse_args()
    if not args.compare and not args.xref:
        parser.error("--xref is required unless --compare is given")
    if args.compare:
        compared, differences = compare_matrices(*args.compare)
        for difference in differences:
            print(difference)
        print("matrix cells compared: %d, differing: %d" % (compared, len(differences)))
        sys.exit(1 if differences else 0)
    rows = load(os.path.join(args.xref, "xref-symbol-edges.tsv"))
    moves = [parse_move(m) for m in args.move + args.move_symbol]
    layers = [d for d in args.layers.split(",") if d]
    moved = apply_moves(rows, moves)
    result = analyze(moved, layers)
    if args.out:
        with open(args.out, "w", encoding="utf-8") as handle:
            render(handle, moved, *result, layers)
        print("xref-whatif: %d edges, %d moves -> %s" % (len(rows), len(moves), args.out), file=sys.stderr)
    else:
        render(sys.stdout, moved, *result, layers)


if __name__ == "__main__":
    main()
