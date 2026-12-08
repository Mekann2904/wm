#!/usr/bin/env python3
import argparse
import re
import sys

USAGE = """machine-census.py: one row of machine code per function, with its call sites by class

The input is the text of `xcrun otool -tvV <binary>` piped through `xcrun
swift-demangle`, so every label and every call target carries its Swift name. It
is read from a file or from stdin. The first line otool prints is the binary's
path and is skipped. A label is a line that ends with a colon and does not start
with a slash; an instruction is a line that starts with the address otool
prints, a tab, and the disassembly.

A call site is an instruction that transfers control out of its own function:
`bl`, `blr`, `br`, and the unconditional `b` whose target lies outside the
function. A function's range is its first instruction up to its last one plus
four bytes, the width of an arm64 instruction, and an arm64 module is contiguous
in otool's output, so the range covers the function. `b` inside the range is a
jump. Conditional branches are never counted: they stay in the function.
`tail` counts the `b` sites apart, because `bl` and `b` together are what an
earlier census summed to 80,864.

Every target falls in one class, in this order of precedence:

  exclusivity   swift_beginAccess, swift_endAccess
  arc           swift_bridgeObjectRelease, swift_bridgeObjectRetain, swift_release,
                swift_retain, swift_release_n, swift_unknownObjectRelease,
                objc_retain, objc_release and the names that contain them
  alloc         swift_allocObject, swift_slowAlloc, swift_slowDealloc,
                _swift_allocBox, _swift_allocBoxedOp, malloc, calloc, realloc,
                free, __allocateBuffer, consumeAndCreateNew,
                _swift_stdlib_array, String.append, and the stdlib container
                growth entry points _allocateBufferUninitialized,
                _createNewBuffer, _reserveCapacityAssumingUniqueBuffer,
                _copyOrMoveAndResize, _DictionaryStorage.allocate,
                _NativeDictionary.copy, _StringGuts.grow
  witness       getWitnessTable, getGenericTypeMetadata, swift_conformsToProtocol
  bridging      _bridgeAnyObjectToAny, swift_dynamicCast
  own           the modules of --own, WmCore and wmPlugin by default
  objc_cf       objc_msgSend, objc_storeStrong, CFRetain, CFRelease, _CF
  appkit        -[NS, SLPS, SLS, CGS, CGWindow, CGMain, _CG, CGEvent, CGDisplay
  system        every other named target
  unnamed       a branch whose target otool printed as a bare address
  indirect      blr and br, which name no target at all

The order is a precedence because a demangled name can hold more than one token:
a stdlib array growth helper specialized on a WmCore type is alloc, not own, and
a WmCore function whose signature mentions __C.CGPoint is own, not appkit. A
generic specialization of a Swift function on a WmCore type carries the module
in its name and counts as own.

Each row carries the twelve most-called targets of the function as `<count>x<name>`,
joined by `; `. The plain table truncates a function name to 64 characters and
marks the cut with a trailing `~`. --tsv keeps every name whole and writes one
tab-separated row per function, after a header line.

  --functions REGEX   keep the functions whose demangled label a regular
                      expression matches; comma separated. A pattern that matches
                      no function prints one line saying so, which is how an
                      inlined name is told from a present one
  --top N             print the N rows that come first under --sort
  --sort COLUMN       sort by a column of the row: instructions, calls, tail, arc,
                      exclusivity, alloc, witness, bridging, own, objc_cf, appkit,
                      system, unnamed, indirect, arc_per_1k, exclusivity_per_1k,
                      alloc_per_1k; calls by default, ties by name
  --summary           print the whole-binary totals; with no --functions, the rows
                      are left out
  --own MODULES       the modules that count as own code
  --targets N         how many of the whole binary's most-called targets the
                      summary lists
  --tsv               write rows as tab-separated values
  --self-test         check the class of every target and the arithmetic of a row
                      on a fixture

    xcrun otool -tvV BINARY | xcrun swift-demangle > DISASSEMBLY
    python3 tools/machine-census.py DISASSEMBLY --summary
    python3 tools/machine-census.py DISASSEMBLY --functions 'Engine.pan,Engine.focusWindow' \\
        --sort alloc_per_1k --top 6
"""

INSTRUCTION = re.compile(r"^([0-9a-f]{8,16})\t(.*)$")
SECTION = re.compile(r"^\(.*\)\s*section$")
STUB = "; symbol stub for: "
MESSAGE = "; Objc message: "
WIDTH = 4

CLASSES = ("arc", "exclusivity", "alloc", "witness", "bridging", "own",
           "objc_cf", "appkit", "system", "unnamed", "indirect")
RUNTIME = ("arc", "exclusivity", "alloc")
RATE_COLUMNS = tuple(name + "_per_1k" for name in CLASSES)
BRANCHES = ("bl", "blr", "br", "b_inner")
COLUMNS = ("instructions", "calls", "tail") + CLASSES + RATE_COLUMNS
DEFAULT_OWN = ("WmCore", "wmPlugin")

RULES = (
    ("exclusivity", ("swift_beginAccess", "swift_endAccess")),
    ("arc", ("swift_bridgeObjectRelease", "swift_bridgeObjectRetain",
             "swift_release_n", "swift_release", "swift_retain",
             "swift_unknownObjectRelease", "objc_retain", "objc_release")),
    ("alloc", ("swift_allocObject", "swift_slowAlloc", "swift_slowDealloc",
               "_swift_allocBoxedOp", "_swift_allocBox", "malloc", "calloc",
               "realloc", "free", "__allocateBuffer", "consumeAndCreateNew",
               "_swift_stdlib_array", "String.append",
               "_allocateBufferUninitialized", "_createNewBuffer",
               "_reserveCapacityAssumingUniqueBuffer", "_copyOrMoveAndResize",
               "_DictionaryStorage.allocate", "_NativeDictionary.copy",
               "_StringGuts.grow")),
    ("witness", ("getWitnessTable", "getGenericTypeMetadata",
                 "swift_conformsToProtocol")),
    ("bridging", ("_bridgeAnyObjectToAny", "swift_dynamicCast")),
    ("objc_cf", ("objc_msgSend", "objc_storeStrong", "CFRetain", "CFRelease",
                 "_CF")),
    ("appkit", ("-[NS", "SLPS", "SLS", "CGS", "CGWindow", "CGMain", "_CG",
                "CGEvent", "CGDisplay")),
)
OWN_AT = 5


def rule_set(own):
    return RULES[:OWN_AT] + (("own", own),) + RULES[OWN_AT:]


def classify(target, rules):
    if target is None:
        return "indirect"
    for name, tokens in rules:
        if any(token in target for token in tokens):
            return name
    return "system"


def operand(rest):
    for mark in (STUB, MESSAGE):
        if mark in rest:
            return rest.split(mark, 1)[1].strip()
    return rest.split(";")[0].strip()


def branch(body):
    head, _, rest = body.partition("\t")
    if head == "bl":
        return (head, operand(rest))
    if head in ("blr", "br"):
        return (head, None)
    if head == "b":
        return ("jump", operand(rest))
    return ("other", None)


def parse(text):
    functions = []
    current = None
    header = True
    for raw in text.splitlines():
        if not raw.strip() or SECTION.match(raw):
            continue
        if header:
            header = False
            if raw.endswith(":") and not SECTION.match(raw):
                continue
        m = INSTRUCTION.match(raw)
        if m:
            if current is not None:
                current["code"].append((int(m.group(1), 16),) + branch(m.group(2)))
            continue
        if raw.endswith(":") and not raw.startswith("/"):
            current = {"name": raw[:-1], "code": []}
            functions.append(current)
    return functions


def measure(function, rules, tally):
    counts = {name: 0 for name in CLASSES}
    branches = {name: 0 for name in BRANCHES}
    targets = {}
    tail = 0
    calls = 0
    code = function["code"]
    if not code:
        return None
    low = code[0][0]
    high = code[-1][0] + WIDTH
    for address, kind, payload in code:
        if kind in ("bl", "blr", "br"):
            branches[kind] += 1
            calls += 1
        elif kind == "jump":
            if payload.startswith("0x") and low <= int(payload, 16) < high:
                branches["b_inner"] += 1
                continue
            tail += 1
            calls += 1
        else:
            continue
        name = payload if payload and not payload.startswith("0x") else None
        counts[classify(name, rules)] += 1
        if name:
            targets[name] = targets.get(name, 0) + 1
            tally[name] = tally.get(name, 0) + 1
    row = {"name": function["name"], "instructions": len(code), "calls": calls,
           "tail": tail}
    row.update(counts)
    row.update(branches)
    for name in CLASSES:
        row[name + "_per_1k"] = (1000.0 * counts[name] / len(code)) if code else 0.0
    return row


def dominates(row):
    best = max(row[name] for name in RUNTIME)
    if best == 0:
        return "-"
    return "+".join(name for name in RUNTIME if row[name] == best)


def top_targets(function, count):
    tally = {}
    code = function["code"]
    low, high = code[0][0], code[-1][0] + WIDTH
    for address, kind, payload in code:
        if kind == "jump" and payload.startswith("0x") and low <= int(payload, 16) < high:
            continue
        if kind not in ("bl", "blr", "br", "jump") or not payload or payload.startswith("0x"):
            continue
        tally[payload] = tally.get(payload, 0) + 1
    ordered = sorted(tally.items(), key=lambda item: (-item[1], item[0]))
    return ["%dx%s" % (n, name) for name, n in ordered[:count]]


def census(text, own):
    functions = parse(text)
    rules = rule_set(own)
    rows = []
    tally = {}
    for function in functions:
        row = measure(function, rules, tally)
        if row is None:
            rows.append({"name": function["name"], "instructions": 0, "calls": 0,
                         "tail": 0, **{name: 0 for name in CLASSES},
                         **{name: 0 for name in BRANCHES},
                         **{name + "_per_1k": 0.0 for name in CLASSES}})
            continue
        row["targets"] = top_targets(function, 12)
        rows.append(row)
    return rows, sorted(tally.items(), key=lambda item: (-item[1], item[0]))


def totals(rows):
    out = {"functions": len(rows)}
    for column in ("instructions", "calls", "tail") + CLASSES + BRANCHES:
        out[column] = sum(row[column] for row in rows)
    named = out["calls"] - out["indirect"]
    out["named_per_call"] = (named / out["calls"]) if out["calls"] else 0.0
    out["runtime"] = sum(out[name] for name in RUNTIME)
    out["runtime_share"] = 100.0 * out["runtime"] / out["calls"] if out["calls"] else 0.0
    out["per_1k"] = (1000.0 * out["calls"] / out["instructions"]) if out["instructions"] else 0.0
    return out


def share(part, whole):
    return "%5.1f%%" % (100.0 * part / whole) if whole else "    -"


def selected(rows, patterns):
    if not patterns:
        return rows
    rules = [re.compile(pattern) for pattern in patterns]
    return [row for row in rows if any(rule.search(row["name"]) for rule in rules)]


def sort_rows(rows, column):
    return sorted(rows, key=lambda row: (-row[column], row["name"]))


def render_summary(total, path, tally, count):
    out = ["machine census",
           "  %-14s %s" % ("input", path),
           "  %-14s %d" % ("functions", total["functions"]),
           "  %-14s %d" % ("instructions", total["instructions"]),
           "  %-14s %d" % ("call sites", total["calls"]),
           "  %-14s %.2f" % ("calls per 1k", total["per_1k"]),
           "",
           "  branch instructions"]
    for name, label in (("bl", "bl"), ("blr", "blr"), ("br", "br"),
                        ("tail", "b, tail"), ("b_inner", "b, inside")):
        out.append("    %-12s %7d" % (label, total[name]))
    out.append("")
    out.append("  by class")
    for name in CLASSES:
        out.append("    %-12s %7d %8s" % (name, total[name], share(total[name], total["calls"])))
    out.append("  %-14s %7d %8s" % ("arc+excl+alloc", total["runtime"],
                                    share(total["runtime"], total["calls"])))
    if count:
        out.append("")
        out.append("  most-called targets")
        for name, sites in tally[:count]:
            out.append("    %7d  %s" % (sites, name))
    return out


def render(rows, total, path, column, limit, csv):
    if csv:
        out = ["\t".join(("function",) + COLUMNS + ("dominates", "targets"))]
        for row in sort_rows(rows, column)[:limit]:
            cells = [row["name"]]
            cells += [str(row[name]) for name in ("instructions", "calls", "tail")]
            cells += [str(row[name]) for name in CLASSES]
            cells += ["%.2f" % row[name] for name in RATE_COLUMNS]
            cells += [dominates(row), "; ".join(row.get("targets", []))]
            out.append("\t".join(cells))
        return out
    out = ["  %-64s %6s %6s %6s %6s %6s %6s %6s %6s %6s %6s"
           % ("function", "insns", "calls", "tail", "arc", "excl", "alloc",
              "wit", "brg", "own", "sys"),
           "  %-64s %6s %6s %6s %6s %6s %6s %6s %6s %6s %6s"
           % ("", "", "", "", "arc/k", "excl/k", "alloc/k", "", "", "", "")]
    for row in sort_rows(rows, column)[:limit]:
        name = row["name"]
        if len(name) > 64:
            name = name[:63] + "~"
        out.append("  %-64s %6d %6d %6d %6d %6d %6d %6d %6d %6d %6d"
                   % (name, row["instructions"], row["calls"], row["tail"],
                      row["arc"], row["exclusivity"], row["alloc"],
                      row["witness"], row["bridging"], row["own"], row["system"]))
        out.append("  %-64s %6s %6s %6s %6.1f %6.1f %6.1f %6s %6s %6s %6s"
                   % ("", "", "", "", row["arc_per_1k"], row["exclusivity_per_1k"],
                      row["alloc_per_1k"], "", "", "", ""))
    if limit and len(rows) > limit:
        out.append("  %d of %d rows" % (limit, len(rows)))
    out.append("")
    out.append("  most-called targets")
    for row in sort_rows(rows, column)[:limit]:
        if not row.get("targets"):
            continue
        out.append("  %s" % row["name"])
        out.append("    %s" % "; ".join(row["targets"]))
    return out


FIXTURE = """/tmp/fixture:
(__TEXT,__text) section
_main:
0000000100000000	stp	x29, x30, [sp, #-0x10]!
0000000100000004	bl	0x100000100 ; symbol stub for: _swift_bridgeObjectRelease
0000000100000008	blr	x8
000000010000000c	bl	0x100000104 ; symbol stub for: _swift_beginAccess
0000000100000010	bl	0x100000108 ; symbol stub for: _swift_allocObject
0000000100000014	bl	0x10000010c ; symbol stub for: _swift_getWitnessTable
0000000100000018	bl	0x100000110 ; symbol stub for: _swift_dynamicCast
000000010000001c	bl	0x100000114 ; Objc message: _objc_msgSend
0000000100000020	bl	0x100000118 ; symbol stub for: _CGWindowListCopyWindowInfo
0000000100000024	bl	WmCore.Engine.assignments.getter : [Swift.Int : WmCore.Box]
0000000100000028	bl	0x10000011c ; symbol stub for: Foundation.URL.standardized
000000010000002c	bl	0x100000100 ; symbol stub for: _swift_bridgeObjectRelease
0000000100000030	b	0x100000008
0000000100000034	b	WmCore.Engine.pan(_: WmCore.Box) -> ()
0000000100000038	cbz	x0, 0x100000104
000000010000003c	ret
(extension in WmCore):WmCore.Box.isFree.getter : Swift.Bool:
0000000100000100	mov	w0, #0x1
0000000100000104	bl	0x100000120 ; symbol stub for: Swift.String.append(Swift.String) -> ()
0000000100000108	ret
"""


WIDE = """wide:
(__TEXT,__text) section
Wide.many() -> ():
""" + "".join("00000001000%05x\tbl\t0x100000200 ; symbol stub for: Swift.T%d.f() -> ()\n" % (index * 4, index)
             for index in range(14)) + "0000000100000038\tret\n"


def self_test():
    checks = []

    def check(name, got, want):
        checks.append((name, got == want, "got %r, want %r" % (got, want)))

    own = DEFAULT_OWN
    rules = rule_set(own)
    check("a label that starts with a parenthesis is a function",
          [entry["name"] for entry in parse(FIXTURE)],
          ["_main", "(extension in WmCore):WmCore.Box.isFree.getter : Swift.Bool"])
    check("the binary path line is not a function", len(parse(FIXTURE)), 2)
    for target, want in (
            ("_swift_bridgeObjectRelease", "arc"),
            ("_swift_retain", "arc"),
            ("_objc_retainAutoreleasedReturnValue", "arc"),
            ("_swift_beginAccess", "exclusivity"),
            ("_swift_endAccess", "exclusivity"),
            ("_swift_allocObject", "alloc"),
            ("_swift_slowDealloc", "alloc"),
            ("_malloc_size", "alloc"),
            ("Swift.String.append(Swift.String) -> ()", "alloc"),
            ("generic specialization <WmCore.Box> of Swift._ArrayBuffer"
             "._consumeAndCreateNew()", "alloc"),
            ("_NativeDictionary._copyOrMoveAndResize(capacity: Swift.Int,"
             " moveElements: Swift.Bool) -> ()", "alloc"),
            ("Swift.ContiguousArray._createNewBuffer(bufferIsUnique: Swift.Bool)", "alloc"),
            ("_swift_slowAlloc", "alloc"),
            ("_swift_getWitnessTable", "witness"),
            ("_swift_dynamicCast", "bridging"),
            ("WmCore.Engine.assignments.getter", "own"),
            ("wmPlugin.start() -> ()", "own"),
            ("_objc_msgSend", "objc_cf"),
            ("_objc_storeStrong", "objc_cf"),
            ("_CFRunLoopGetMain", "objc_cf"),
            ("_CGWindowListCopyWindowInfo", "appkit"),
            ("_SLSCurrentInputPointerPosition", "appkit"),
            ("-[NSApplication run]", "appkit"),
            ("Foundation.URL.standardized", "system"),
            ("DispatchQueue.main.async", "system"),
            ("_free", "alloc"),
            (None, "indirect")):
        check("class of %s" % target, classify(target, rules), want)
    check("a WmCore function that names an SDK type is own",
          classify("WmCore.WallpaperCache.init(size: __C.CGSize)", rules), "own")
    check("a module outside --own is other system",
          classify("ActiveBorder.Feature.tick() -> ()", rules), "system")
    check("a plugin module counts as own when --own names it",
          classify("ActiveBorder.Feature.tick() -> ()",
                   rule_set(("WmCore", "ActiveBorder"))), "own")

    rows, tally = census(FIXTURE, own)
    main = rows[0]
    check("a function's instructions are the instruction lines of its label",
          main["instructions"], 16)
    check("a call site is bl, blr and the b that leaves the function", main["calls"], 12)
    check("a b inside the function is a jump, not a call site", main["tail"], 1)
    check("the classes cover every call site",
          sum(main[name] for name in CLASSES), main["calls"])
    check("the classes of the fixture row",
          [main[name] for name in CLASSES],
          [2, 1, 1, 1, 1, 2, 1, 1, 1, 0, 1])
    check("a call site repeats a target, and the repeat is counted",
          [main["instructions"], main["calls"] - 2 * main["arc"]], [16, 8])
    check("calls per thousand is relative to the instructions of the row",
          round(main["arc_per_1k"], 2), round(2000.0 / 16, 2))
    check("the class that holds the most of arc, exclusivity and alloc dominates",
          [dominates(main), dominates({"arc": 0, "exclusivity": 0, "alloc": 0})],
          ["arc", "-"])
    check("the top targets are sorted by count and come twelve at most",
          [main["targets"][0], len(main["targets"])], ["2x_swift_bridgeObjectRelease", 10])
    check("the second function counts its own instruction lines",
          [rows[1]["instructions"], rows[1]["calls"], rows[1]["tail"], rows[1]["alloc"]],
          [3, 1, 0, 1])
    check("summary totals sum the rows",
          [totals(rows)[name] for name in ("functions", "instructions", "calls", "arc")],
          [2, 19, 13, 2])
    wide_rows, wide_tally = census(WIDE, own)
    check("the twelve-target list of a function stops at twelve",
          [wide_rows[0]["targets"].__len__(), wide_rows[0]["calls"]], [12, 14])
    check("the whole-binary tally keeps the targets below a function's twelve",
          [sum(sites for _name, sites in wide_tally), len(wide_tally)], [14, 14])
    check("the whole-binary targets are the per-function ones added up",
          [tally[0], tally[1]], [("_swift_bridgeObjectRelease", 2),
                                 ("Foundation.URL.standardized", 1)])
    check("the runtime share is arc, exclusivity and alloc over every call site",
          round(totals(rows)["runtime_share"], 1), round(100.0 * 5 / 13, 1))
    check("--functions selects by a regular expression of the demangled name",
          [row["name"] for row in selected(rows, ["Box\\.isFree"])],
          ["(extension in WmCore):WmCore.Box.isFree.getter : Swift.Bool"])
    check("two patterns select the union",
          len(selected(rows, ["_main", "isFree"])), 2)
    check("--sort orders the rows by a column and breaks ties by name",
          [row["name"] for row in sort_rows(rows, "alloc_per_1k")],
          ["(extension in WmCore):WmCore.Box.isFree.getter : Swift.Bool", "_main"])
    text = "\n".join(render_summary(totals(rows), "fixture", tally, 5)
                     + render(rows, totals(rows), "fixture", "calls", 10, False))
    check("the report names the input and the class table",
          ["fixture" in text, "by class" in text, "arc+excl+alloc" in text,
           "_main" in text, "most-called targets" in text],
          [True, True, True, True, True])
    check("--tsv writes a header and one row per function",
          [len(render(rows, totals(rows), "fixture", "calls", 10, True)),
           render(rows, totals(rows), "fixture", "calls", 10, True)[0].split("\t")[0]],
          [3, "function"])
    check("a truncated name is marked",
          "~" in "\n".join(render([dict(main, name="x" * 80)], totals(rows), "f",
                                 "calls", 1, False)),
          True)
    failed = [(name, detail) for name, ok, detail in checks if not ok]
    for name, detail in failed:
        print("SELF-TEST FAILED: %s: %s" % (name, detail))
    if failed:
        return 1
    print("SELF-TEST PASSED: %d checks; every token of the eight classes lands in its class and a target of "
          "two tokens follows the precedence, a function's instructions are its own lines, a call site is bl, "
          "blr and the b that leaves the function while a jump inside it and a conditional branch are not, the "
          "classes cover every call site, the per-1000 rates are against the row's instructions, the dominant "
          "runtime class is named, --functions selects by regular expression, --sort breaks ties by name, and "
          "the report and --tsv write one row per function" % len(checks))
    return 0


def modules(text):
    return tuple(name.strip() for name in text.split(",") if name.strip())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("path", nargs="?")
    ap.add_argument("--functions", default="")
    ap.add_argument("--top", type=int, default=0)
    ap.add_argument("--sort", default="calls", choices=COLUMNS)
    ap.add_argument("--summary", action="store_true")
    ap.add_argument("--own", default=",".join(DEFAULT_OWN))
    ap.add_argument("--targets", type=int, default=20)
    ap.add_argument("--tsv", action="store_true")
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args()
    if args.self_test:
        return self_test()
    if args.top < 0:
        print("machine-census: --top takes a count of rows", file=sys.stderr)
        return 2
    try:
        if args.path and args.path != "-":
            with open(args.path, "r", encoding="utf-8", errors="replace") as handle:
                text = handle.read()
            label = args.path
        else:
            text = sys.stdin.read()
            label = "stdin"
    except OSError as error:
        print("machine-census: %s" % error, file=sys.stderr)
        return 2
    rows, tally = census(text, modules(args.own))
    total = totals(rows)
    patterns = [name.strip() for name in args.functions.split(",") if name.strip()]
    try:
        rows = selected(rows, patterns)
    except re.error as error:
        print("machine-census: %s" % error, file=sys.stderr)
        return 2
    if args.summary and not patterns:
        rows = []
    out = []
    if args.summary:
        out += render_summary(total, label, tally, args.targets)
    if rows:
        limit = args.top if args.top else len(rows)
        if out:
            out.append("")
        out += render(rows, total, label, args.sort, limit, args.tsv)
    elif patterns:
        out.append("no function matches %s" % args.functions)
    elif not args.summary:
        out.append("no function in the input")
    try:
        print("\n".join(out))
    except BrokenPipeError:
        return 0
    return 0


if __name__ == "__main__":
    sys.exit(main())
