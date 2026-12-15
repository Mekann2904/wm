#!/usr/bin/env python3
import argparse
import collections
import importlib.util
import os
import re
import sys
import tempfile

USAGE = """plugin-api.py: the public surface of the wm core as one table

tools/plugin-api.tsv holds one row per public top-level declaration and per
public member of a public type in Sources/WmCore (module WmCore) and
Sources/WmSelfTests (module WmSelfTests), and in each module
tools/targets.tsv names. A member is public when
it carries the modifier or when its context makes it so: a requirement of a
public protocol and a member of a public extension need no modifier. A member
of an internal type is not recorded, whatever modifier it carries. A protocol
requirement and its default implementation are one row when their signatures
agree. audience is cli for the declaration App, plugin for a row of the core
or of a module of the table flagged public, suite for a row of the module
flagged kit, and package for a row of any other module of the table: a
plugin names a plugin row, a suite adds a suite row, and an in-tree module
sees all three.

The rows come from a text scan: brace depth outside strings and comments, the
modifier keywords before a declaration keyword and the attribute lines above
it; a line break inside a declaration leaves no space beside a parenthesis.
The scan does not resolve types. It reads the access of an extended type
from its declaration at column 0 of the two scanned modules and treats every
other extended type as public. It does not see what a declaration inherits,
synthesizes or re-exports, nor the access an attribute may change.

  --write       write tools/plugin-api.tsv
  --check       regenerate to a temporary file, exit 1 and name every row that differs
  --self-test   check the scan and the comparison on a fixture tree

    python3 tools/plugin-api.py [--root DIR] [--write | --check | --self-test]
"""

TOOLS = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location("layout", os.path.join(TOOLS, "layout.py"))
layout = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(layout)
COLUMNS = ("module", "unit", "audience", "kind", "name", "signature")
RECORD = os.path.join("tools", "plugin-api.tsv")
MODULES = ((layout.KIND_CORE, "WmCore"), (layout.KIND_TESTS, "WmSelfTests"))
# The SDK names no AX element type: the machine's elements are WmDarwin's, and the one shell that wraps the
# type for the kernel's ports may name it.
SDK_ROOT = os.path.join(layout.CORE)
SDK_SHELL = os.path.join(layout.CORE, "Windows", "AXKernel.swift")
SDK_AX = re.compile(r"\bAXUIElement[A-Za-z0-9_]*\b")
SDK_MESSAGE = "is the accessibility machine's type; the SDK names none outside Windows/AXKernel.swift"


def modules(root):
    """The two modules above, then each module tools/targets.tsv names, which holds its files directly."""
    return MODULES + tuple((layout.KIND_CORE, name) for name in sorted(layout.modules(root)))


def table_flags(root):
    """Each module tools/targets.tsv names, with the flags of its row."""
    try:
        with open(os.path.join(root, layout.MODULE_TABLE), encoding="utf-8") as handle:
            rows = [line.rstrip("\n").split("\t") for line in handle if line.strip()]
    except OSError:
        rows = []
    return {row[0]: set(row[3].split()) for row in rows[1:] if len(row) >= 5}


def sdk_modules(root):
    """The modules a plugin may name: the core and each module of the table flagged public. A public
    declaration of any other module is not a plugin's: its audience is suite or package."""
    return {"WmCore"} | {name for name, flags in table_flags(root).items() if "public" in flags}


def kit_modules(root):
    """The modules a suite may name and a plugin may not: each module of the table flagged kit. Without
    a table the kit is WmSelfTests."""
    flagged = table_flags(root)
    return {"WmSelfTests"} if not flagged else {name for name, flags in flagged.items() if "kit" in flags}
CLI_DECLARATION = "App"
TYPE_KINDS = ("class", "struct", "enum", "protocol", "actor")
DECLARATION_KINDS = TYPE_KINDS + ("typealias", "associatedtype", "extension", "init", "func", "var", "let", "subscript")
BODY_KINDS = ("init", "func", "var", "let", "subscript", "typealias")
OPEN = {"public": True, "open": True, "package": False, "internal": False, "fileprivate": False, "private": False}
MODIFIERS = ("final", "required", "convenience", "lazy", "weak", "unowned", "dynamic", "static", "class",
             "mutating", "nonmutating", "override", "optional", "nonisolated", "isolated", "indirect", "distributed",
             "consuming", "borrowing", "__consuming", "package", "public", "internal", "fileprivate", "private", "open")
ATTRIBUTE = r"@[A-Za-z_][A-Za-z0-9_.]*(?:\((?:[^()]|\([^()]*\))*\))?"
MODIFIER = r"(?:%s)(?:\([a-z, ]+\))?" % "|".join(MODIFIERS)
NAME = r"`[^`]+`|[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*|[=/+\-*%<>!&|^~]+"
ATTRIBUTES = re.compile(r"(?:%s\s*)+$" % ATTRIBUTE)
DECLARATION = re.compile(r"(?:(?:%s)\s+)*((?:(?:%s)\s+)*)(%s)\s*(%s)?" % (
    ATTRIBUTE, MODIFIER, "|".join(DECLARATION_KINDS), NAME))


class Frame:
    def __init__(self, depth, kind, name, access, lift=False):
        self.depth, self.kind, self.name, self.access, self.lift = depth, kind, name, access, lift


def read(path):
    with open(path, encoding="utf-8") as handle:
        return handle.read()


def write(path, text):
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)


def mask(text):
    out = list(text)
    n = len(text)

    def blank(a, b):
        for index in range(a, min(b, n)):
            if out[index] != "\n":
                out[index] = " "

    def string_end(opening, hashes):
        triple = text.startswith('"""', opening)
        closer = ('"""' if triple else '"') + "#" * hashes
        index = opening + (3 if triple else 1)
        while index < n:
            char = text[index]
            if char == "\\":
                if text[index + 1:index + 2 + hashes] == "#" * hashes + "(":
                    index = expression_end(index + 1 + hashes)
                else:
                    index += 1 if hashes else 2
                continue
            if text.startswith(closer, index):
                return index + len(closer)
            index += 1
        return n

    def expression_end(opening):
        level = 0
        index = opening
        while index < n:
            char = text[index]
            if char == '"':
                index = string_end(index, 0)
                continue
            if char == "#":
                hashes = index
                while hashes < n and text[hashes] == "#":
                    hashes += 1
                if hashes < n and text[hashes] == '"':
                    index = string_end(hashes, hashes - index)
                else:
                    index = hashes
                continue
            if text.startswith("//", index):
                end = text.find("\n", index)
                index = n if end < 0 else end
                continue
            if text.startswith("/*", index):
                index = comment_end(index)
                continue
            if char == "(":
                level += 1
            elif char == ")":
                level -= 1
                if level == 0:
                    return index + 1
            index += 1
        return n

    def comment_end(opening):
        level = 0
        index = opening
        while index < n:
            if text.startswith("/*", index):
                level += 1
                index += 2
            elif text.startswith("*/", index):
                level -= 1
                index += 2
                if level == 0:
                    return index
            else:
                index += 1
        return n

    index = 0
    while index < n:
        char = text[index]
        if char == '"':
            end = string_end(index, 0)
            blank(index, end)
            index = end
        elif char == "#":
            hashes = index
            while hashes < n and text[hashes] == "#":
                hashes += 1
            if hashes < n and text[hashes] == '"':
                end = string_end(hashes, hashes - index)
                blank(index, end)
                index = end
            else:
                index = hashes
        elif text.startswith("//", index):
            end = text.find("\n", index)
            end = n if end < 0 else end
            blank(index, end)
            index = end
        elif text.startswith("/*", index):
            end = comment_end(index)
            blank(index, end)
            index = end
        else:
            index += 1
    return "".join(out)


def access_of(modifiers):
    words = re.findall(r"\b[a-z]+\b(?!\()", modifiers)
    if "public" in words or "open" in words:
        return True
    if "package" in words or "internal" in words or "fileprivate" in words or "private" in words:
        return False
    return None


def boundary(masked, start):
    parentheses = brackets = 0
    index = start
    while index < len(masked):
        char = masked[index]
        if char == "(":
            parentheses += 1
        elif char == ")":
            parentheses -= 1
        elif char == "[":
            brackets += 1
        elif char == "]":
            brackets -= 1
        elif char == "{" and parentheses == 0:
            return index, None
        elif char == "\n" and parentheses == 0 and brackets == 0:
            return None, index
        index += 1
    return None, len(masked)


def signature(masked, original, start, stop):
    line = masked.rfind("\n", 0, start) + 1
    while line > 0:
        previous = masked.rfind("\n", 0, line - 1) + 1
        above = masked[previous:line].strip()
        if not ATTRIBUTES.fullmatch(above):
            break
        line = previous
    return re.sub(r" (?=[),])|(?<=[(]) ", "", " ".join(original[line:stop].split()))


def scan(text, module, unit, types):
    masked = mask(text)
    rows, declared = [], {}
    frames = []
    depth = 0
    index = 0
    fresh = True
    while index < len(masked):
        char = masked[index]
        if char in " \t\r":
            index += 1
            continue
        if char in "\n;":
            fresh = True
            index += 1
            continue
        if char == "{":
            depth += 1
            frames.append(Frame(depth, "body", "", False))
            fresh = True
            index += 1
            continue
        if char == "}":
            depth -= 1
            while frames and frames[-1].depth > depth:
                frames.pop()
            fresh = True
            index += 1
            continue
        if not fresh:
            index += 1
            continue
        fresh = False
        found = DECLARATION.match(masked, index)
        if not found:
            continue
        modifiers, kind = found.group(1), found.group(2)
        name = kind if kind == "init" else (found.group(3) or kind).strip("`")
        brace, end = boundary(masked, found.end())
        stop = brace if brace is not None else end
        explicit = access_of(modifiers)
        enclosing = frames[-1] if frames else None
        if enclosing is not None and enclosing.kind not in TYPE_KINDS + ("extension",):
            index = found.end()
            continue
        if enclosing is None:
            qualified = name
            visible = explicit is True
        else:
            qualified = enclosing.name + "." + name
            inherited = enclosing.lift
            visible = (explicit if explicit is not None else inherited) and enclosing.access is not False
        audience = ("cli" if qualified.split(".")[0] == CLI_DECLARATION
                    else "plugin" if module in scan.plugin
                    else "suite" if module in scan.kit else "package")
        if kind == "extension":
            visible = explicit is True
            owner = types.get((module, name.split(".")[0]))
            access = not (explicit is False or owner is False)
            lift = explicit is True and access
        elif kind in TYPE_KINDS:
            access = visible
            lift = visible and kind == "protocol"
        else:
            access = lift = False
        if enclosing is None and kind in TYPE_KINDS:
            declared[name] = explicit is True
        if visible:
            rows.append((module, unit, audience, "type" if kind in TYPE_KINDS else kind, qualified,
                         signature(masked, text, index, stop)))
        if brace is not None:
            depth += 1
            frames.append(Frame(depth, kind, qualified, access, lift))
            index = brace + 1
        else:
            index = end
        fresh = True
    return rows, declared


def sources(root):
    found = []
    for kind, module in modules(root):
        base = os.path.join(root, {"WmCore": layout.CORE, "WmSelfTests": layout.TESTS}.get(module)
                            or layout.modules(root)[module])
        for directory, _, names in os.walk(base):
            for name in sorted(names):
                if not name.endswith(".swift"):
                    continue
                path = os.path.join(directory, name)
                place = layout.unit(root, path)
                if place is None or place[0] != kind:
                    raise SystemExit("%s is an orphan: no unit of the record holds it" % os.path.relpath(path, root))
                found.append((path, module, place[1]))
    return sorted(found)


scan.plugin = {"WmCore"}  # rows(root) sets both from the table
scan.kit = {"WmSelfTests"}


def rows(root):
    scan.plugin = sdk_modules(root)
    scan.kit = kit_modules(root)
    files = [(path, module, unit, read(path)) for path, module, unit in sources(root)]
    types = {}
    for _path, module, _unit, text in files:
        for name, public in scan(text, module, "", types)[1].items():
            types.setdefault((module, name), public)
    found = []
    for _path, module, unit, text in files:
        found += scan(text, module, unit, types)[0]
    return sorted(set(found), key=lambda row: (row[0], row[1], row[4], row[3], row[5]))


def tsv_text(rows):
    lines = ["\t".join(COLUMNS)]
    lines += ["\t".join(row) for row in rows]
    return "\n".join(lines) + "\n"


def tsv_rows(path):
    lines = [line for line in read(path).split("\n") if line]
    if not lines or lines[0].split("\t") != list(COLUMNS):
        raise SystemExit("%s must start with the header %s" % (path, "\t".join(COLUMNS)))
    for number, line in enumerate(lines[1:], 2):
        if len(line.split("\t")) != len(COLUMNS):
            raise SystemExit("%s:%d has %d cells, expected %d" % (path, number, len(line.split("\t")), len(COLUMNS)))
    return [tuple(line.split("\t")) for line in lines[1:]]


def summary(found):
    by_module, by_audience = {}, {}
    for row in found:
        by_module[row[0]] = by_module.get(row[0], 0) + 1
        by_audience[row[2]] = by_audience.get(row[2], 0) + 1
    return "plugin-api: PASS (%d rows: %s; %s)" % (
        len(found),
        ", ".join("%s %d" % (module, by_module[module]) for _kind, module in MODULES if module in by_module)
        + "".join(", %s %d" % (module, count) for module, count in sorted(by_module.items()) if module not in {named for _kind, named in MODULES}),
        ", ".join("%s %d" % (name, by_audience[name])
                  for name in ("cli", "plugin", "suite", "package") if name in by_audience) or "none")


def sdk_findings(root):
    """Every Swift file of the SDK but the shell, read with its comments masked."""
    findings = []
    for directory, _, names in os.walk(os.path.join(root, SDK_ROOT)):
        for name in sorted(names):
            path = os.path.join(directory, name)
            if not name.endswith(".swift") or os.path.relpath(path, root) == SDK_SHELL:
                continue
            for number, line in enumerate(mask(read(path)).split("\n"), 1):
                found = SDK_AX.search(line)
                if found:
                    findings.append("%s:%d: %s %s" % (
                        os.path.relpath(path, root), number, found.group(0), SDK_MESSAGE))
    return findings


def check(root, say=print):
    findings = sdk_findings(root)
    if findings:
        for finding in findings:
            say(finding)
        say("plugin-api: FAIL (%d AX element name(s) in the SDK)" % len(findings))
        return 1
    path = os.path.join(root, RECORD)
    if not os.path.exists(path):
        say("%s is missing; run `python3 tools/plugin-api.py --write`" % RECORD)
        return 1
    committed = tsv_rows(path)
    generated = rows(root)
    if committed == generated:
        say(summary(generated))
        return 0
    committed_counts, generated_counts = collections.Counter(committed), collections.Counter(generated)
    stale = sorted((committed_counts - generated_counts).elements())
    new = sorted((generated_counts - committed_counts).elements())
    say("plugin-api: FAIL (%d row(s) of the record are gone or changed, %d row(s) of the source are not recorded)"
        % (len(stale), len(new)))
    for row in stale:
        say("- " + "\t".join(row))
    for row in new:
        say("+ " + "\t".join(row))
    say("run `python3 tools/plugin-api.py --write` and read the difference")
    return 1


FIXTURE = {
    "Sources/WmCore/Model/One.swift": '''import Foundation

public struct One {
    public let size: Int
    let hidden: Int

    public init(size: Int, hidden: Int) {
        self.size = size
        self.hidden = hidden
    }

    public func sized(_ value: Int = { () -> Int in 1 }()) -> Two {
        Two(hidden)
    }

    public func open(_ text: String) -> String {
        let raw = #"a raw string keeps its backslash: \\"# + text
        return "a brace \\("{") in a string and \\(text) stay one literal"
    }
}

struct Two {
    public var count = 0
}

public protocol Feeding: AnyObject {
    associatedtype Food
    var amount: Int { get set }
    init(amount: Int)
    @discardableResult func feed(
        _ value: Int,
        on done: @escaping (Int) -> Void
    ) -> Bool
}

public extension Feeding {
    static var twice: Int { 2 }
    static func make(amount: Int) -> DefaultFeed { DefaultFeed(amount: amount) }
}

final class DefaultFeed: Feeding {
    associatedtype Food = DefaultFeed
    let amount: Int

    init(amount: Int) {
        self.amount = amount
    }

    func feed(_ value: Int, on done: @escaping (Int) -> Void) -> Bool { true }
}

extension Two {
    public var doubled: Int { count * 2 }
    var tripled: Int { count * 3 }
}

@available(macOS 14.0, *)
public final class Attributed {
    @ViewBuilder public var body: Bool { true }
    public static func == (left: Attributed, right: Attributed) -> Bool { true }
    struct Nested {
        public var seen = false
    }
}
''',
    "Sources/WmCore/Daemon/App.swift": '''public enum App {
    public static func run(count: Int) -> Int32 { DaemonMain.run(count: count) }
}
''',
    "Sources/WmCore/Daemon/DaemonMain.swift": '''enum DaemonMain {
    static func run(count: Int) -> Int32 { 0 }
}
''',
    "Sources/WmSelfTests/Probe.swift": '''import WmCore

public struct Probe {
    public mutating func check(_ expression: Bool) {}
    mutating func note(_ text: String) {}
}

extension One {
    public func extra() -> Int { size }
}

extension Probe {
    internal func hidden() {}
}
''',
}

EXPECTED = [
    ("WmCore", "Daemon", "cli", "type", "App", "public enum App"),
    ("WmCore", "Daemon", "cli", "func", "App.run", "public static func run(count: Int) -> Int32"),
    ("WmCore", "Model", "plugin", "type", "Attributed", "@available(macOS 14.0, *) public final class Attributed"),
    ("WmCore", "Model", "plugin", "func", "Attributed.==", "public static func == (left: Attributed, right: Attributed) -> Bool"),
    ("WmCore", "Model", "plugin", "var", "Attributed.body", "@ViewBuilder public var body: Bool"),
    ("WmCore", "Model", "plugin", "extension", "Feeding", "public extension Feeding"),
    ("WmCore", "Model", "plugin", "type", "Feeding", "public protocol Feeding: AnyObject"),
    ("WmCore", "Model", "plugin", "associatedtype", "Feeding.Food", "associatedtype Food"),
    ("WmCore", "Model", "plugin", "var", "Feeding.amount", "var amount: Int"),
    ("WmCore", "Model", "plugin", "func", "Feeding.feed",
     "@discardableResult func feed(_ value: Int, on done: @escaping (Int) -> Void) -> Bool"),
    ("WmCore", "Model", "plugin", "init", "Feeding.init", "init(amount: Int)"),
    ("WmCore", "Model", "plugin", "func", "Feeding.make", "static func make(amount: Int) -> DefaultFeed"),
    ("WmCore", "Model", "plugin", "var", "Feeding.twice", "static var twice: Int"),
    ("WmCore", "Model", "plugin", "type", "One", "public struct One"),
    ("WmCore", "Model", "plugin", "init", "One.init", "public init(size: Int, hidden: Int)"),
    ("WmCore", "Model", "plugin", "func", "One.open", "public func open(_ text: String) -> String"),
    ("WmCore", "Model", "plugin", "let", "One.size", "public let size: Int"),
    ("WmCore", "Model", "plugin", "func", "One.sized", "public func sized(_ value: Int = { () -> Int in 1 }()) -> Two"),
    ("WmSelfTests", "WmSelfTests", "suite", "func", "One.extra", "public func extra() -> Int"),
    ("WmSelfTests", "WmSelfTests", "suite", "type", "Probe", "public struct Probe"),
    ("WmSelfTests", "WmSelfTests", "suite", "func", "Probe.check", "public mutating func check(_ expression: Bool)"),
]


OPEN_FUNCTION = """    public func open(_ text: String) -> String {
        let raw = #"a raw string keeps its backslash: \\"# + text
        return "a brace \\("{") in a string and \\(text) stay one literal"
    }
"""


def fixture(base):
    root = base
    for name, text in list(FIXTURE.items()) + [(RECORD, "")]:
        path = os.path.join(root, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        if text:
            write(path, text)
    return root


def self_test():
    with tempfile.TemporaryDirectory(prefix="plugin-api-") as base:
        root = fixture(base)
        checks = []
        said = []

        def refusing(label, want):
            checks.append((label, code == 1 and all(any(needle in line for line in said) for needle in want)))

        found = rows(root)
        checks.append(("the rows of the fixture", found == EXPECTED))
        order = [(row[0], row[1], row[4], row[3], row[5]) for row in found]
        checks.append(("rows are sorted by module, unit, name, kind and signature", order == sorted(order)
                       and [row[4] for row in found[:2]] == ["App", "App.run"]
                       and [row[4] for row in found[5:7]] == ["Feeding", "Feeding"]))
        checks.append(("every file of the two modules is read once, under its unit",
                       sorted((unit, os.path.basename(path)) for path, _module, unit in sources(root))
                       == [("Daemon", "App.swift"), ("Daemon", "DaemonMain.swift"), ("Model", "One.swift"),
                           ("WmSelfTests", "Probe.swift")]))
        path = os.path.join(root, "Sources", "WmCore", "Stray.swift")
        write(path, "public enum Stray {}\n")
        try:
            rows(root)
            checks.append(("an orphan under the kit is refused", False))
        except SystemExit as error:
            checks.append(("an orphan under the kit is refused", "Sources/WmCore/Stray.swift is an orphan" in str(error)))
        os.remove(path)
        record = os.path.join(root, RECORD)
        code = check(root, said.append)
        checks.append(("check without a record refuses and names it", code == 1 and said == [
            "tools/plugin-api.tsv is missing; run `python3 tools/plugin-api.py --write`"]))
        write(record, tsv_text(found))
        said.clear()
        code = check(root, said.append)
        checks.append(("check of a faithful record passes and counts the modules and the audiences", code == 0 and said == [
            "plugin-api: PASS (21 rows: WmCore 18, WmSelfTests 3; cli 2, plugin 16, suite 3)"]))
        write(record, read(record).replace("public let size: Int", "public let size: Int?"))
        said.clear()
        code = check(root, said.append)
        refusing("a hand-edited row differs on both sides", [
            "plugin-api: FAIL (1 row(s) of the record are gone or changed, 1 row(s) of the source are not recorded)",
            "- WmCore\tModel\tplugin\tlet\tOne.size\tpublic let size: Int?",
            "+ WmCore\tModel\tplugin\tlet\tOne.size\tpublic let size: Int"])
        write(record, tsv_text(found))
        model = os.path.join(root, "Sources", "WmCore", "Model", "One.swift")
        good = read(model)
        write(model, good.replace(OPEN_FUNCTION, ""))
        said.clear()
        code = check(root, said.append)
        refusing("a removed public declaration differs", [
            "plugin-api: FAIL (1 row(s) of the record are gone or changed, 0 row(s) of the source are not recorded)",
            "- WmCore\tModel\tplugin\tfunc\tOne.open\tpublic func open(_ text: String) -> String"])
        write(model, good.replace("    public let size: Int\n", "    let size: Int\n"))
        said.clear()
        code = check(root, said.append)
        refusing("a declaration that lost its public differs", [
            "- WmCore\tModel\tplugin\tlet\tOne.size\tpublic let size: Int"])
        write(model, good.replace("    let hidden: Int\n", "    public let hidden: Int\n"))
        said.clear()
        code = check(root, said.append)
        refusing("a declaration that gained public differs", [
            "+ WmCore\tModel\tplugin\tlet\tOne.hidden\tpublic let hidden: Int"])
        write(model, good.replace("public protocol Feeding: AnyObject {", "protocol Feeding: AnyObject {"))
        said.clear()
        code = check(root, said.append)
        refusing("a protocol that lost its public drops its requirements and the members of its extension", [
            "plugin-api: FAIL (7 row(s) of the record are gone or changed, 0 row(s) of the source are not recorded)",
            "- WmCore\tModel\tplugin\ttype\tFeeding\tpublic protocol Feeding: AnyObject",
            "- WmCore\tModel\tplugin\tassociatedtype\tFeeding.Food\tassociatedtype Food",
            "- WmCore\tModel\tplugin\tvar\tFeeding.amount\tvar amount: Int",
            "- WmCore\tModel\tplugin\tvar\tFeeding.twice\tstatic var twice: Int"])
        write(model, good)
        write(model, good + "\npublic typealias Pair = (Int, Int)\n")
        said.clear()
        code = check(root, said.append)
        refusing("a new public declaration differs", [
            "+ WmCore\tModel\tplugin\ttypealias\tPair\tpublic typealias Pair = (Int, Int)"])
        write(model, good)
        said.clear()
        code = check(root, said.append)
        checks.append(("the restored fixture passes again", code == 0))
        ax_probe = os.path.join(root, layout.CORE, "Daemon", "AXProbe.swift")
        write(ax_probe, "public struct AXProbe { public let element: AXUIElement }\n")
        said.clear()
        code = check(root, said.append)
        refusing("an AX element type anywhere in the SDK, outside the model too", [
            "Sources/WmCore/Daemon/AXProbe.swift:1: AXUIElement " + SDK_MESSAGE,
            "plugin-api: FAIL (1 AX element name(s) in the SDK)"])
        write(ax_probe, "let probe = AXUIElementCreateApplication(1)\n")
        said.clear()
        code = check(root, said.append)
        refusing("an AX function whose name begins with the element type", [
            "Sources/WmCore/Daemon/AXProbe.swift:1: AXUIElementCreateApplication " + SDK_MESSAGE])
        write(ax_probe, "// AXUIElement in a comment is not a name\n")
        said.clear()
        code = check(root, said.append)
        checks.append(("a comment that names AXUIElement in the SDK is not a name", code == 0))
        os.remove(ax_probe)
        shell = os.path.join(root, SDK_SHELL)
        os.makedirs(os.path.dirname(shell), exist_ok=True)
        write(shell, "enum AXKernel { static func frame(of element: AXUIElement) {} }\n")
        said.clear()
        code = check(root, said.append)
        checks.append(("the shell that wraps the element type for the ports may name it", code == 0))
        os.remove(shell)
        os.rmdir(os.path.dirname(shell))
        write(record, read(record).replace("module\tunit", "modules\tunit"))
        try:
            check(root, lambda _line: None)
            checks.append(("a wrong header refuses", False))
        except SystemExit as error:
            checks.append(("a wrong header refuses", "must start with the header" in str(error)))
        os.makedirs(os.path.join(root, "Sources", "WmExtra"))
        write(os.path.join(root, "Sources", "WmExtra", "Widget.swift"), "public enum Widget { public static let width = 1 }\n")
        checks.append(("a folder no table names contributes no row", [row for row in rows(root) if row[0] == "WmExtra"] == []))
        write(os.path.join(root, layout.MODULE_TABLE), "name\tpath\tdepends\tflags\twhen\nWmCore\tSources/WmCore\t-\tpublic\talways\n"
              "WmSelfTests\tSources/WmSelfTests\tWmCore\tkit\talways\nWmExtra\tSources/WmExtra\tWmCore\tpublic\talways\n")
        layout._module_cache.pop(root, None)
        extra = [row for row in rows(root) if row[0] == "WmExtra"]
        checks.append(("a module the table names records its public declarations under its name",
                       [row[:3] for row in extra] == [("WmExtra", "WmExtra", "plugin")] * 2 and extra[0][4] == "Widget"
                       and "WmExtra 2" in summary(rows(root))
                       and ("WmExtra", "Widget.swift") in [(unit, os.path.basename(path)) for path, _m, unit in sources(root)]))
        write(os.path.join(root, layout.MODULE_TABLE), "name\tpath\tdepends\tflags\twhen\nWmCore\tSources/WmCore\t-\tpublic\talways\n"
              "WmSelfTests\tSources/WmSelfTests\tWmCore\tkit\talways\nWmExtra\tSources/WmExtra\tWmCore\t\talways\n")
        layout._module_cache.pop(root, None)
        extra = [row for row in rows(root) if row[0] == "WmExtra"]
        checks.append(("a module the table names without the flag public records its public declarations for the package alone",
                       [row[:3] for row in extra] == [("WmExtra", "WmExtra", "package")] * 2 and "package 2" in summary(rows(root))))
        write(os.path.join(root, layout.MODULE_TABLE), "name\tpath\tdepends\tflags\twhen\nWmCore\tSources/WmCore\t-\tpublic\talways\n"
              "WmSelfTests\tSources/WmSelfTests\tWmCore\t\talways\nWmExtra\tSources/WmExtra\tWmCore\tpublic\talways\n")
        layout._module_cache.pop(root, None)
        checks.append(("a kit the table no longer flags kit records for the package alone",
                       {row[2] for row in rows(root) if row[0] == "WmSelfTests"} == {"package"}
                       and "WmSelfTests 3" in summary(rows(root))))
        os.remove(os.path.join(root, layout.MODULE_TABLE))
        layout._module_cache.pop(root, None)
        checks.append(("without the table the module's file contributes no row again",
                       [row for row in rows(root) if row[0] == "WmExtra"] == []))
        failed = [label for label, ok in checks if not ok]
        if failed:
            raise SystemExit("SELF-TEST FAILED: %s" % failed)
        print("SELF-TEST PASSED: %d checks; a public type with a public and an internal member, an internal type "
              "and an extension of it, a multi-line public init, a public member whose type is internal, a protocol "
              "requirement and a member of a public extension that carry no modifier, a public extension, an "
              "operator, an associatedtype, an attribute line and a same-line attribute, a nested type inside an "
              "internal type, a string with braces, a nested interpolation and a raw string ending on a backslash, "
              "a tests file and a cli-audience App are told apart and sorted; a missing record, "
              "a wrong header, a hand-edited row, a removed declaration, a declaration that lost or gained public, "
              "a protocol that lost its public and a new declaration each fail --check and are named; an AX element "
              "type outside the shell, anywhere in the SDK and under a prefixed name too, fails --check and is named "
              "where a comment and the shell pass; a module the "
              "target table names records under its name as plugin, suite or package by its flags, and without the "
              "table its file contributes none" % len(checks))
        return 0


def main():
    parser = argparse.ArgumentParser(usage=USAGE)
    parser.add_argument("--root", default=os.path.dirname(TOOLS))
    parser.add_argument("--write", action="store_true")
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--self-test", action="store_true")
    options = parser.parse_args()
    if options.self_test:
        return self_test()
    if options.write:
        found = rows(options.root)
        write(os.path.join(options.root, RECORD), tsv_text(found))
        print(summary(found) + " -> %s" % RECORD)
        return 0
    if options.check:
        return check(options.root)
    print(USAGE, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
