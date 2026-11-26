#!/usr/bin/env python3
import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
from collections import Counter

USAGE = """layer-gate.py: reject references that point up the layer order

A directory may use the directories above it only as far as the baseline lists.
The gate fails on a directory pair that points up the order and is not in the
baseline, on a baseline line whose pair no longer points up the order, and on a
directory outside the order.

The references come from the SIL of the module (swiftc -emit-sil, compiled here
unless --sil or --text-only is given) plus the type names each file writes. A
SIL block belongs to the directory that declares its outermost type or function
at column 0, and it uses every directory named by the mangled symbols, member
references and type names inside it. A constant the compiler folds away is not
in the SIL; the written name of its type is. With --xref the references are the
rows of xref-symbol-edges.tsv instead.

  --layers LOW,MID|PEER,HIGH  directory order from the bottom; directories joined by | share a rank
  --root DIR                  package root (default: the parent of tools/)
  --module NAME               module to compile (default: OverflowKit)
  --sources DIR               directory holding the layer directories (default: Sources)
  --exclude PATH              directory to leave out of the compile (default: Sources/CLI)
  --sil FILE                  read this SIL file instead of compiling one
  --text-only                 written type names only, no SIL
  --xref DIR                  references from xref-symbol-edges.tsv written by tools/xref.py
  --baseline FILE             known violating pairs: from_dir, to_dir and a note per line
  --compare-xref DIR          print the directory pairs where the references and xref disagree
  --self-test                 check the gate on a fixture tree

Exit status is 0 when the gate passes and 1 when it rejects.
"""

LAYERS = "Model,Support,Spaces|Bar|Wallpaper,Windows|Persistence|Slide,Engine,UI,Daemon|SelfTests|CLI"
DECLARATION = re.compile(r"^(?:@[A-Za-z_][A-Za-z0-9_.]*(?:\((?:[^()\n]|\([^()\n]*\))*\))?\s+)*"
                         r"(?:(?:public|package|internal|final|private|fileprivate|indirect|open|required|nonisolated)\s+)*"
                         r"(class|struct|enum|protocol|actor|typealias|func|let|var)\s+(`[^`]+`|[A-Za-z_][A-Za-z0-9_]*)")
TYPE_KINDS = ("class", "struct", "enum", "protocol", "actor", "typealias")
SYMBOL = re.compile(r"\$s[0-9A-Za-z_]+")
BLOCK = re.compile(r"(?m)^(?=sil(?!_stage\b)[_a-z]* )")
FILE_PRIVATE = re.compile(r"swift_[0-9A-Za-z]+$")
MEMBER = re.compile(r"#([A-Z][A-Za-z0-9_]*)\.[A-Za-z_!]")
STRING = re.compile(r'"(?:\\.|[^"\\\n])*"')
COMMENT = re.compile(r"//[^\n]*")


def words(names):
    if not names:
        return None
    alternation = "|".join(sorted((re.escape(name) for name in names), key=len, reverse=True))
    return re.compile(r"(?<![A-Za-z0-9_])(?:%s)(?![A-Za-z0-9_])" % alternation)


def rank_of(layers):
    rank = {}
    for index, group in enumerate(layers.split(",")):
        for name in group.split("|"):
            if name in rank:
                raise SystemExit("directory %s is listed twice in the layer order" % name)
            rank[name] = index
    return rank


def declarations(root, sources):
    owner, kinds, files = {}, {}, {}
    base = os.path.join(root, sources)
    for directory, _, names in os.walk(base):
        for name in sorted(names):
            if not name.endswith(".swift"):
                continue
            path = os.path.join(directory, name)
            parts = os.path.relpath(path, base).split(os.sep)
            if len(parts) != 2:
                raise SystemExit("%s is not directly inside a directory of %s" % (path, sources))
            files[path] = parts[0]
            with open(path, encoding="utf-8") as handle:
                for line in handle:
                    match = DECLARATION.match(line)
                    if match:
                        kind, ident = match.group(1), match.group(2).strip("`")
                        if ident in owner and owner[ident] != parts[0]:
                            raise SystemExit("%s is declared at column 0 in the directories %s and %s" % (
                                ident, owner[ident], parts[0]))
                        owner.setdefault(ident, parts[0])
                        kinds.setdefault(ident, kind)
    return owner, kinds, files


def identifier(text, pos):
    digits = re.match(r"\d+", text[pos:])
    if not digits:
        return None
    start = pos + len(digits.group(0))
    end = start + int(digits.group(0))
    return (text[start:end], end) if len(text) >= end else None


def root_of(mangled, module):
    head = identifier(mangled[2:], 0)
    if not head or head[0] != module:
        return None
    second = identifier(mangled[2:], head[1])
    return FILE_PRIVATE.sub("", second[0]) if second else None


def table_context(head, module):
    body = head.split(" ", 1)[1]
    tokens = [token for token in body.split() if token[0].isupper() or token[0] == "`"]
    if " module " in body and body.rsplit(" module ", 1)[1].rstrip(" {") != module:
        return None
    if not tokens:
        return None
    parts = tokens[0].rstrip(":{").split(".")
    return parts[1] if parts[0] == module else parts[0]


def compile_sil(root, module, sources, excludes, output):
    files = []
    for directory, _, names in os.walk(os.path.join(root, sources)):
        relative = os.path.relpath(directory, root)
        if any(relative == exclude or relative.startswith(exclude + os.sep) for exclude in excludes):
            continue
        files += [os.path.join(directory, name) for name in sorted(names) if name.endswith(".swift")]
    command = ["swiftc", "-emit-sil", "-wmo", "-parse-as-library", "-module-name", module, "-swift-version", "5",
               "-o", output] + sorted(files)
    with open(output + ".log", "w", encoding="utf-8") as handle:
        code = subprocess.call(command, stdout=handle, stderr=subprocess.STDOUT)
    if code != 0 or not os.path.exists(output):
        raise SystemExit("swiftc exited %d, see %s.log" % (code, output))
    with open(output, encoding="utf-8") as handle:
        text = handle.read()
    os.remove(output)
    os.remove(output + ".log")
    return text


def sil_edges(text, owner, kinds, module):
    roots = {}
    for mangled in set(SYMBOL.findall(text)):
        root = root_of(mangled, module)
        if root is not None:
            roots[mangled] = root
    edges, unattributed = Counter(), set()
    pattern = words([name for name, kind in kinds.items() if kind in TYPE_KINDS])
    for block in BLOCK.split(text)[1:]:
        head = block.split("\n", 1)[0]
        mangled = SYMBOL.search(head)
        context = roots.get(mangled.group(0)) if mangled else None
        if context is None and head.startswith(("sil_witness_table", "sil_vtable")):
            context = table_context(head, module)
        if context is not None and context not in owner:
            context = next((roots[s] for s in SYMBOL.findall(block) if roots.get(s) in owner), context)
        if context is None:
            continue
        if context not in owner:
            unattributed.add(context)
            continue
        code = COMMENT.sub("", block)
        used = {roots[s] for s in set(SYMBOL.findall(code)) if roots.get(s) in owner}
        used |= {t for t in MEMBER.findall(code) if t in owner}
        if pattern:
            used |= set(pattern.findall(code))
        for name in used:
            if owner[name] != owner[context]:
                edges[(owner[context], owner[name])] += 1
    return edges, sorted(unattributed), len(roots)


def text_edges(files, owner, kinds):
    pattern = words([name for name, kind in kinds.items() if kind in TYPE_KINDS])
    edges = Counter()
    for path, directory in sorted(files.items()):
        with open(path, encoding="utf-8") as handle:
            code = COMMENT.sub("", STRING.sub('""', handle.read()))
        found = pattern.findall(code) if pattern else []
        for name in set(found):
            if owner[name] != directory:
                edges[(directory, owner[name])] += found.count(name)
    return edges


def xref_edges(directory):
    path = os.path.join(directory, "xref-symbol-edges.tsv")
    edges = Counter()
    with open(path, encoding="utf-8") as handle:
        header = handle.readline().rstrip("\n").split("\t")
        if header[:4] != ["from_file", "to_file", "symbol", "kind"]:
            raise SystemExit("unexpected header in %s: %s" % (path, header))
        for line in handle:
            cells = line.rstrip("\n").split("\t")
            parts_a, parts_b = cells[0].split("/"), cells[1].split("/")
            a = parts_a[1] if len(parts_a) > 2 else parts_a[0]
            b = parts_b[1] if len(parts_b) > 2 else parts_b[0]
            if a != b:
                edges[(a, b)] += int(cells[4])
    return edges


def load_baseline(path):
    rows = []
    with open(path, encoding="utf-8") as handle:
        header = handle.readline().rstrip("\n").split("\t")
        if header != ["from_dir", "to_dir", "note"]:
            raise SystemExit("unexpected header in %s: %s" % (path, header))
        for line in handle:
            if line.strip():
                a, b, note = line.rstrip("\n").split("\t", 2)
                rows.append((a, b, note))
    return rows


def evaluate(edges, rank, baseline, directories):
    up = {pair: n for pair, n in edges.items() if pair[0] in rank and pair[1] in rank and rank[pair[0]] < rank[pair[1]]}
    known = {(a, b) for a, b, _ in baseline}
    new = sorted(pair for pair in up if pair not in known)
    stale = sorted(pair for pair in known if pair not in up)
    outside = sorted(d for d in directories if d not in rank)
    return up, new, stale, outside


def report(out, edges, rank, baseline, sources, note, directories):
    up, new, stale, outside = evaluate(edges, rank, baseline, directories)
    out.write("references from %s\n" % sources)
    out.write("layer order (bottom to top): %s\n" % ", ".join(
        "|".join(d for d in sorted(rank) if rank[d] == i) for i in range(max(rank.values()) + 1)))
    out.write("directory pairs that point up the order: %d\n" % len(up))
    notes = {(a, b): text for a, b, text in baseline}
    for (a, b), n in sorted(up.items(), key=lambda item: (-item[1], item[0])):
        out.write("  %s uses %s: %d, %s\n" % (a, b, n, "baseline, %s" % notes[(a, b)] if (a, b) in notes else "NEW"))
    for a, b in stale:
        out.write("  baseline line %s uses %s no longer points up the order: delete it\n" % (a, b))
    for d in outside:
        out.write("  directory %s is outside the layer order\n" % d)
    if note:
        out.write(note)
    passed = not new and not stale and not outside
    out.write("layer gate: %s\n" % ("PASS" if passed else "FAIL"))
    return passed


def gate(out, root, layers, module, sources, excludes, sil, text_only, xref, baseline, compare):
    rank = rank_of(layers)
    owner, kinds, files = declarations(root, sources)
    directories = sorted(set(files.values()))
    notes = []
    edges = Counter()
    if xref:
        edges = xref_edges(xref)
        described = "xref-symbol-edges.tsv"
    else:
        if not text_only:
            if sil:
                with open(sil, encoding="utf-8") as handle:
                    text = handle.read()
            else:
                handle, output = tempfile.mkstemp(suffix=".sil", prefix="layer-gate-")
                os.close(handle)
                text = compile_sil(root, module, sources, excludes, output)
            compiled, unattributed, resolved = sil_edges(text, owner, kinds, module)
            if unattributed:
                raise SystemExit("compiled names that are not declared at column 0: %s" % ", ".join(unattributed))
            edges += compiled
            notes.append("SIL: %d module symbols resolved, %d blocks that use another directory\n" % (
                resolved, sum(compiled.values())))
        written = text_edges(files, owner, kinds)
        edges += written
        notes.append("written type names: %d mentions that use another directory\n" % sum(written.values()))
        described = "SIL and written type names" if not text_only else "written type names"
    if compare:
        other = Counter({pair: n for pair, n in xref_edges(compare).items()
                         if pair[0] in directories and pair[1] in directories})
        only_here = sorted(pair for pair in edges if pair not in other)
        only_xref = sorted(pair for pair in other if pair not in edges)
        notes.append("xref comparison: %d pairs here only %s, %d pairs xref only %s\n" % (
            len(only_here), only_here, len(only_xref), only_xref))
    passed = report(out, edges, rank, baseline, described, "".join(notes), directories)
    return 0 if passed else 1


class Sink:
    def __init__(self):
        self.text = []

    def write(self, text):
        self.text.append(text)

    def joined(self):
        return "".join(self.text)


FIXTURE_SIL = """
sil_stage canonical

struct Mid {
  sil [transparent] @$s3Kit3MidC1fyyF : $@convention(method) (@thin Mid.Type) -> Bool
}

sil_witness_table hidden Top: Swift.Equatable module Kit {
  (protocolWitnessCard=0) method hidden @$s3Kit3MidCSHAASH9hashValueSivgTW : $@convention(witness_method: Hashable) (@guaranteed Mid) -> Int
}

sil @$s3Kit3LowC1gyyF : $@convention(method) (@thin Low.Type) -> Bool {
bb0(%0 : $@thin Low.Type):
  // function_ref Top.isEmpty
  %1 = function_ref @$s3Kit3MidC1fyyF : $@convention(method) (@thin Mid.Type) -> Bool
  %2 = struct $Bool ()
  return %2
}

sil hidden @$s3Kit3TopC7isEmptySbvg : $@convention(method) (Top) -> Bool {
bb0(%0 : @guaranteed Top):
  %1 = class_method %0, #Mid.f!function:1 : $@convention(method) (@thin Mid.Type) -> Bool
  %3 = struct_extract %0 : $Top, #Top.isEmpty!getter
  return %3
}

sil private @$s3Kit4PeerC1xyyF : $@convention(method) (@thin Peer.Type) -> () {
bb0(%0 : $@thin Peer.Type):
  %1 = function_ref @$s2So3FooC3baryyF
  return
}

sil_vtable Server {
  (method_offset=0) method hidden @$s3Kit3MidC6ServerC4stopyyF : $@convention(method) (@guaranteed Server) -> ()
  (method_offset=1) method public @$s3Kit3TopC8transport3for3get33_ABCDEFLL5 PeerCSg10IdentifierV_SitF : $@convention(method) (@guaranteed Server) -> @owned Optional<Peer>
}
"""


def self_test(scratch):
    root = os.path.join(scratch, "layer-gate-fixture")
    shutil.rmtree(root, ignore_errors=True)
    for directory, name, body in [
            ("Low", "Low.swift", "struct Low {\n    static func g() -> Bool { Mid.f() }\n}\n"),
            ("Mid", "Mid.swift", "struct Mid {\n    static func f() -> Bool { Low() == Low() }\n}\n"),
            ("Mid", "Upward.swift", 'enum Upward {\n    static func g(_ t: Top) -> Bool { t.isEmpty && "Low" == "Mid" }\n}\n'),
            ("Top", "Top.swift", "struct Top: Equatable {\n    var isEmpty: Bool { true }\n}\n"),
            ("Peer", "Peer.swift", "struct Peer {\n}\n"),
            ("Top", "Attributed.swift", "@available(macOS 14.0, *)\n@MainActor public final class Attributed {\n    @ViewBuilder var body: Bool { true }\n}\n")]:
        os.makedirs(os.path.join(root, "Sources", directory), exist_ok=True)
        with open(os.path.join(root, "Sources", directory, name), "w", encoding="utf-8") as handle:
            handle.write(body)
    owner, kinds, files = declarations(root, "Sources")
    dirs = sorted(set(files.values()))
    check = [owner == {"Low": "Low", "Mid": "Mid", "Upward": "Mid", "Top": "Top", "Peer": "Peer", "Attributed": "Top"}
             and kinds["Upward"] == "enum" and kinds["Attributed"] == "class" and len(files) == 6
             and dirs == ["Low", "Mid", "Peer", "Top"]]
    check.append(root_of("$s3Kit3LowC1gyyF", "Kit") == "Low" and root_of("$s3Kit3MidC1fyyF", "Kit") == "Mid"
                 and root_of("$s3Kit3MidC12withDeadline33_5E42LLyxSd_xyYaYbKctYaKs8SendableRzlFZ", "Kit") == "Mid"
                 and root_of("$s3Kit3MidC1fSbSgcfU_", "Kit") == "Mid"
                 and root_of("$s3Kit3TopC7isEmpty33_ABCDEFGHIJKLMNOPQRSTUVWX123456yyF", "Kit") == "Top"
                 and root_of("$s2So3FooC3baryyF", "Kit") is None and root_of("$s3Kit", "Kit") is None
                 and root_of("$s33_ABC3FooCyyF", "Kit") is None and root_of("$s3Kit3", "Kit") is None)
    compiled, unattributed, resolved = sil_edges(FIXTURE_SIL, owner, kinds, "Kit")
    expected = Counter({("Low", "Mid"): 1, ("Top", "Mid"): 2, ("Mid", "Top"): 1, ("Mid", "Peer"): 1})
    check.append(unattributed == [] and resolved == 7 and compiled == expected)
    check.append(sil_edges(FIXTURE_SIL, owner, dict.fromkeys(owner, "let"), "Kit")[0]
                 == Counter({("Low", "Mid"): 1, ("Top", "Mid"): 2, ("Mid", "Top"): 1})
                 and sil_edges(FIXTURE_SIL, owner, kinds, "Elsewhere") == (Counter(), ["Server"], 0)
                 and table_context("sil_vtable hidden Kit.Top.Bar: Foo {", "Kit") == "Top"
                 and table_context("sil_vtable CodingAgentMonitor {", "Kit") == "CodingAgentMonitor"
                 and table_context("sil_witness_table private Box.CodingKeys: CodingKey module Kit {", "Kit") == "Box"
                 and table_context("sil_witness_table shared URLResourceKey: Hashable module Foundation {", "Kit") is None
                 and table_context("sil_witness_table Date: Equatable module Foundation", "Kit") is None
                 and root_of("$s3Kit0025WorkspaceSlideswift_jqFBgfMX", "Kit") == "WorkspaceSlide")
    written = text_edges(files, owner, kinds)
    check.append(written == Counter({("Low", "Mid"): 1, ("Mid", "Low"): 2, ("Mid", "Top"): 1}))
    rank = rank_of("Low,Mid|Peer,Top")
    check.append(rank == {"Low": 0, "Mid": 1, "Peer": 1, "Top": 2})
    try:
        rank_of("Low,Low|Top")
        duplicate = "accepted"
    except SystemExit:
        duplicate = "rejected"
    check.append(duplicate == "rejected")
    edges = compiled + written
    up, new, stale, outside = evaluate(edges, rank, [("Mid", "Top", "step 1")], dirs)
    check.append(up == {("Low", "Mid"): 2, ("Mid", "Top"): 2} and new == [("Low", "Mid")] and stale == [] and outside == [])
    up, new, stale, outside = evaluate(edges, rank, [("Mid", "Top", "step 1"), ("Low", "Mid", "step 2")], dirs)
    check.append(up == {("Low", "Mid"): 2, ("Mid", "Top"): 2} and new == [] and stale == [] and outside == [])
    up, new, stale, outside = evaluate(edges, rank, [("Mid", "Top", "step 1"), ("Low", "Mid", "step 2"), ("Top", "Mid", "never")], dirs)
    check.append(new == [] and stale == [("Top", "Mid")])
    up, new, stale, outside = evaluate(edges, rank_of("Low,Top"), [], dirs)
    check.append(up == {} and new == [] and outside == ["Mid", "Peer"])
    sink = Sink()
    passed = report(sink, edges, rank, [("Mid", "Top", "step 1")], "fixture", "", dirs)
    text = sink.joined()
    check.append(passed is False and "Low uses Mid: 2, NEW" in text and "Mid uses Top: 2, baseline, step 1" in text
                 and "layer gate: FAIL" in text)
    sink = Sink()
    check.append(report(sink, edges, rank, [("Mid", "Top", "step 1"), ("Low", "Mid", "step 2")], "fixture", "", dirs) is True
                 and "layer gate: PASS" in sink.joined())
    with open(os.path.join(scratch, "xref-symbol-edges.tsv"), "w", encoding="utf-8") as handle:
        handle.write("from_file\tto_file\tsymbol\tkind\trefs\tcontainer\n")
        handle.write("Sources/Low/Low.swift\tSources/Mid/Mid.swift\tf\tfunc\t3\t\n")
        handle.write("Sources/Mid/Mid.swift\tSources/Low/Low.swift\tLow\tstruct\t2\t\n")
        handle.write("Sources/Top/Top.swift\tSources/Mid/Mid.swift\tMid\tstruct\t1\t\n")
    check.append(xref_edges(scratch) == Counter({("Low", "Mid"): 3, ("Mid", "Low"): 2, ("Top", "Mid"): 1}))
    baseline = os.path.join(scratch, "baseline.tsv")
    with open(baseline, "w", encoding="utf-8") as handle:
        handle.write("from_dir\tto_dir\tnote\nMid\tTop\tstep 1\n")
    rows = load_baseline(baseline)
    check.append(rows == [("Mid", "Top", "step 1")])
    sil_path = os.path.join(scratch, "fixture.sil")
    with open(sil_path, "w", encoding="utf-8") as handle:
        handle.write(FIXTURE_SIL)
    layers = "Low,Mid|Peer,Top"
    sink = Sink()
    code = gate(sink, root, layers, "Kit", "Sources", [], sil_path, False, None, rows, scratch)
    text = sink.joined()
    check.append(code == 1 and "Low uses Mid: 2, NEW" in text
                 and "xref comparison: 2 pairs here only [('Mid', 'Peer'), ('Mid', 'Top')], 0 pairs xref only []" in text)
    sink = Sink()
    check.append(gate(sink, root, layers, "Kit", "Sources", [], None, True, None, rows, None) == 1
                 and "Low uses Mid: 1, NEW" in sink.joined() and "SIL:" not in sink.joined())
    sink = Sink()
    check.append(gate(sink, root, layers, "Kit", "Sources", [], None, False, scratch, [("Low", "Mid", "x")], None) == 0
                 and "Low uses Mid: 3, baseline, x" in sink.joined() and "layer gate: PASS" in sink.joined())
    with open(os.path.join(root, "Sources", "Loose.swift"), "w", encoding="utf-8") as handle:
        handle.write("enum Loose {}\n")
    try:
        gate(Sink(), root, layers, "Kit", "Sources", [], None, True, None, [], None)
        loose = "accepted"
    except SystemExit as error:
        loose = str(error)
    check.append("not directly inside a directory" in loose)
    os.remove(os.path.join(root, "Sources", "Loose.swift"))
    os.makedirs(os.path.join(root, "Sources", "Loose"), exist_ok=True)
    with open(os.path.join(root, "Sources", "Loose", "Loose.swift"), "w", encoding="utf-8") as handle:
        handle.write("enum Loose {}\n")
    sink = Sink()
    code = gate(sink, root, layers, "Kit", "Sources", [], None, True, None, rows + [("Low", "Mid", "step 2")], None)
    check.append(code == 1 and "directory Loose is outside the layer order" in sink.joined()
                 and "pairs that point up the order: 2" in sink.joined() and "layer gate: FAIL" in sink.joined())
    if not all(check):
        raise SystemExit("SELF-TEST FAILED: %s" % check)
    return "SELF-TEST PASSED: %d checks; a SIL block belongs to the directory of its outermost declaration, " \
           "comments and other modules add nothing, a witness table and a member reference count, " \
           "a written type name counts and a string does not, lateral directories are allowed, " \
           "a new pair rejects, a stale baseline line rejects, a directory outside the order rejects" % len(check)


def main():
    if "--self-test" in sys.argv[1:]:
        print(self_test(os.environ.get("TMPDIR", "/tmp")))
        return
    parser = argparse.ArgumentParser(usage=USAGE)
    parser.add_argument("--layers", default=LAYERS)
    parser.add_argument("--root", default=os.path.dirname(os.path.dirname(os.path.realpath(__file__))))
    parser.add_argument("--module", default="OverflowKit")
    parser.add_argument("--sources", default="Sources")
    parser.add_argument("--exclude", action="append", default=[])
    parser.add_argument("--sil")
    parser.add_argument("--text-only", action="store_true")
    parser.add_argument("--xref")
    parser.add_argument("--baseline")
    parser.add_argument("--compare-xref", metavar="DIR")
    args = parser.parse_args()
    excludes = args.exclude or [args.sources + "/CLI"]
    baseline = args.baseline or os.path.join(args.root, "tools", "layer-baseline.tsv")
    rows = load_baseline(baseline) if os.path.exists(baseline) else []
    sys.exit(gate(sys.stdout, args.root, args.layers, args.module, args.sources, excludes, args.sil,
                  args.text_only, args.xref, rows, args.compare_xref))


if __name__ == "__main__":
    main()
