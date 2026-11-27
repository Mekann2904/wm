#!/usr/bin/env python3
from __future__ import annotations

import argparse
import importlib.util
import os
import re
import sys
import tempfile
from collections import Counter, defaultdict

sys.dont_write_bytecode = True
TOOLS_DIR = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location("gate", os.path.join(TOOLS_DIR, "comment-gate.py"))
gate = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(gate)
_spec = importlib.util.spec_from_file_location("layout", os.path.join(TOOLS_DIR, "layout.py"))
layout = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(layout)

USAGE = """Inventory of system boundaries in the Swift sources.

Lists every call site where the program touches something outside its own
typed code (Accessibility API, subprocesses, files, JSON, string-to-number
parses, forced unwraps, queue hops, timers, shared state, environment) and,
for parses, whether the result is checked at the site.
The files are this repository's: Sources/, plugins/ and tests/. external/,
where the nix build copies the plugin sources the operator passed in, is not
read, so the inventory does not change with an external plugin in the tree.

    python3 tools/boundary-inventory.py --out DIR [--package DIR] [--self-test]
"""

PATTERNS = [
    ("ax-call", r"\b(?:AXUIElement[A-Za-z]+|_AXUIElement[A-Za-z]+|AXObserver[A-Za-z]+|AXValueCreate|AXIsProcessTrustedWithOptions|AXUIElementCreate[A-Za-z]*)\("),
    ("process-launch", r"\bProcess\s*\(\s*\)|\b\.launchPath\b|\b\.executableURL\b|\bNSWorkspace\.shared\.(?:open|launchApplication|openApplication)\b"),
    ("subprocess-path", r"\"/(?:usr|bin|sbin|opt|nix|etc|System|Library|Applications)/[^\"]+\""),
    ("file-io", r"\bFileManager\.default\.(?:fileExists|contents|subpaths|enumerator|createDirectory|createFile|remove|move|copy|replace|attributes|setAttributes|urls|url|homeDirectoryForCurrentUser|temporaryDirectory|currentDirectoryPath)\b"
                r"|\bData\(contentsOf:|\bString\(contentsOf:|\bwrite\(toFile:|\bwrite\(toURL:|\bwrite\(to:|\bUserDefaults\b|\bNSHomeDirectory\(\)|\bFileHandle\.(?:forWritingAtPath|forReadingAtPath|forUpdatingAtPath|fileHandleForWritingAtPath|fileHandleForReadingAtPath)"
                r"|\bOutputStream\(|\bInputStream\(|\bopen\(|\bopendir\(|\breaddir\("),
    ("external-decode", r"\bJSONSerialization\b|\bJSONDecoder\b|\bJSONEncoder\b|\bPropertyListDecoder\b|\bPropertyListSerialization\b|\bCodable\b|\bDecodable\b"),
    ("parse-number", r"\b(?:Int8|Int16|Int32|Int64|Int|UInt8|UInt16|UInt32|UInt64|UInt|Double|Float|CGFloat|NSNumber)\((?!\s*[0-9])"),
    ("force-try", r"\btry!"),
    ("force-cast", r"\bas!"),
    ("force-unwrap", r"(?<![=!+\-*/%&|^])[)\]\w?](?<!try)(?<!as)!(?!=)"),
    ("main-queue-hop", r"\bDispatchQueue\.main\.(?:async|asyncAfter|sync)\b|\bOperationQueue\.main\b|\bMainActor\.run\b|\bDispatchQueue\.main\.perform\b"),
    ("timer", r"\bTimer\.(?:scheduledTimer|init)\b|\bTimer\(timeInterval|\bDispatchSource\.makeTimerSource\b|\bCADisplayLink\b|\bCVDisplayLink\b|\b\.asyncAfter\b|\bNSAnimationContext\.runAnimationGroup\b|\b\.schedule\(afterDeadline|\bDispatchWorkItem\b"),
    ("shared-state", r"\bNSLock\b|\bos_unfair_lock|\bNSRecursiveLock\b|\bDispatchQueue\.global\b|\bDispatchQueue\(label|\bThread\.(?:init|detach|main)\b|\b@MainActor\b|\bSendable\b|\bnonisolated\(unsafe\)|\b@unchecked Sendable\b|\bDispatchGroup\b|\bDispatchSemaphore\b|\bNSCondition\b"),
    ("environment", r"\bProcessInfo\.processInfo\.environment\b|\bCommandLine\.arguments\b|\bProcessInfo\.processInfo\.(?:processorCount|physicalMemory|thermalState|isLowPowerModeEnabled)\b|\benviron\b|\bgetenv\("),
    ("pasteboard/clipboard", r"\bNSPasteboard\b|\bCGEvent\(|\bCGEventTap\b|\bCGWarpMouseCursorPosition\b|\bCGAssociateMouseAndMouseCursorPosition\b"),
    ("screen-capture", r"\bSCShareableContent\b|\bSCStream\b|\bSCScreenshotManager\b|\bCGWindowListCreateImage\b|\bCGDisplayCreateImage\b|\bCGWindowListCopyWindowInfo\b"),
]
COMPILED = [(name, re.compile(pattern)) for name, pattern in PATTERNS]
CHECK_PREFIX = re.compile(r"\b(?:if|guard|while)\s+let\b|\b(?:if|guard)\s+var\b")
CHECK_INFIX = re.compile(r"\?\?|\btry\b(?!\!)|\.flatMap\(|\.compactMap\(|==\s*nil\b|!=\s*nil\b|\bguard\b.*\belse\b|\belse\s*\{|\.map\(|\?\s*$|\?\s*[.,)\]]|\bnil\b\s*[,)]|\bcontains\(|\bcase\b")
TEST_CALL = re.compile(r"\bcheck\(")


def sources(root):
    files = []
    for base in layout.REPO_ROOTS + ("tests",):
        base_path = os.path.join(root, base)
        if not os.path.isdir(base_path):
            continue
        for directory, _, names in os.walk(base_path):
            files += [os.path.join(directory, n) for n in names if n.endswith(".swift")]
    return sorted(files)


def scope_of(root, path):
    parts = os.path.relpath(path, root).split(os.sep)
    if layout.label(layout.TESTS) in parts or parts[0] == "tests" or "Tests" in parts:
        return "test"
    if layout.label(layout.CLI) in parts:
        return "cli"
    return "product"


HASHES = re.compile(r'(#+)?"')
MULTILINE_END = '"""'


def mask(text):
    size = len(text)
    code, literals, comments = list(text), list(text), []

    def blank(start, end, both):
        for index in range(start, min(end, size)):
            if code[index] != "\n":
                code[index] = " "
                if both:
                    literals[index] = " "

    def string_end(start):
        match = HASHES.match(text, start)
        hashes = len(match.group(1) or "")
        index = start + hashes
        if text.startswith(MULTILINE_END, index):
            closing = MULTILINE_END + "#" * hashes
            index += 3
            while index < size:
                found = text.find(MULTILINE_END, index)
                if found < 0:
                    return size
                backslashes = len(text[:found]) - len(text[:found].rstrip("\\"))
                if backslashes % 2 == 0 and text.startswith(closing, found):
                    return found + len(closing)
                index = found + 3
            return size
        index += 1
        while index < size:
            char = text[index]
            if char == '"':
                return index + 1 + hashes
            if char == "\\":
                index += 2
            elif text.startswith("\\#(" , index) and hashes or text.startswith("\\(", index) and not hashes:
                index += 4 if hashes else 3
                depth = 1
                while index < size and depth:
                    inner = text[index]
                    if inner == "(":
                        depth += 1
                    elif inner == ")":
                        depth -= 1
                    elif inner == '"':
                        quote = index + 1
                        while quote < size and text[quote] != '"':
                            quote += 2 if text[quote] == "\\" else 1
                        index = quote
                    index += 1
            else:
                index += 1
        return size

    index = 0
    while index < size:
        char = text[index]
        if text.startswith("//", index):
            end = text.find("\n", index)
            end = size if end < 0 else end
            comments.append((index, end))
            blank(index, end, True)
            index = end
        elif text.startswith("/*", index):
            depth, end = 1, index + 2
            while end < size and depth:
                if text.startswith("/*", end):
                    depth, end = depth + 1, end + 2
                elif text.startswith("*/", end):
                    depth, end = depth - 1, end + 2
                else:
                    end += 1
            comments.append((index, end))
            blank(index, end, True)
            index = end
        elif char in {'"', "#"} and HASHES.match(text, index):
            end = string_end(index)
            blank(index, end, False)
            index = end
        else:
            index += 1
    return "".join(code), "".join(literals), comments


def call_span(code, start):
    depth, index = 0, start
    while index < len(code):
        char = code[index]
        if char == "(":
            depth += 1
        elif char == ")":
            depth -= 1
            if depth == 0:
                return index
        index += 1
    return start


def parse_handling(code, start, end):
    line_start = code.rfind("\n", 0, start) + 1
    previous_start = code.rfind("\n", 0, max(line_start - 1, 0)) + 1
    previous = code[previous_start:line_start]
    statement = code[line_start:code.find("\n", end) if code.find("\n", end) >= 0 else len(code)]
    prefix = code[line_start:start]
    if TEST_CALL.search(code[max(0, start - 400):start]):
        return "test fixture"
    if re.match(r"!|\s*as!", code[end + 1:end + 6]) or re.search(r"(?:try!|as!\s*[\w.<>?,\[\]]+)\s*$", prefix):
        return "forced"
    continues = previous.rstrip().endswith(("=", "(", ",", "&&", "||", "where", "else", ":", "?")) or prefix.startswith(("&&", "||", "."))
    earlier = previous if continues else ""
    checked = CHECK_PREFIX.search(prefix) or CHECK_PREFIX.search(earlier) or CHECK_INFIX.search(statement) or CHECK_INFIX.search(earlier)
    if checked:
        return "checked at site"
    following = "\n".join(code[end:end + 900].split("\n")[:6])
    if re.search(r"\breturn\s*(?:try\?\s*)?\s*$", prefix):
        return "returned as optional"
    assigned = re.search(r"(?:let|var)\s+(\w+)\s*(?::\s*[\w.?\[\]]+)?\s*=\s*(?:try\?\s*)?$", prefix)
    if not assigned:
        return "passed on as optional"
    name = re.escape(assigned.group(1))
    if re.search(r"\b(?:guard let|if let|case let|while let)\s+%s\b" % name, following) or \
            re.search(r"\b%s\s*(?:\?\?|==\s*nil|!=\s*nil|\.flatMap|\.map)" % name, following) or \
            re.search(r"\b(?:guard|if)\s+%s\b" % name, following):
        return "unwrapped within 5 lines"
    return "no check within 5 lines"


def inventory(root, paths):
    rows = []
    mismatches = []
    for path, text, spans in gate.swift_annotated(paths):
        code, literals, comments = mask(text)
        helper = {(span[1], span[2]) for span in spans if span[0] == "comment"}
        if helper != set(comments):
            mismatches.append((os.path.relpath(path, root), sorted(helper ^ set(comments))[:3]))
        lines = text.split("\n")
        scope = scope_of(root, path)
        found = {}
        for name, pattern in COMPILED:
            target = literals if name == "subprocess-path" else code
            for match in pattern.finditer(target):
                found.setdefault(match.start() + (len(match.group(0)) - len(match.group(0).lstrip())), []).append((name, match))
        for position, hits in sorted(found.items()):
            for name, match in hits:
                handling = ""
                if name == "parse-number":
                    end = call_span(code, match.end() - 1)
                    handling = parse_handling(code, match.start(), end)
                elif name in {"force-try", "force-cast", "force-unwrap"}:
                    handling = "forced"
                line = text.count("\n", 0, position) + 1
                site = lines[line - 1].strip()
                site = re.sub(r"\s+", " ", site)[:150]
                rows.append((scope, os.path.relpath(path, root), line, name, handling, site))
    if mismatches:
        for path, difference in mismatches:
            print("comment spans differ from tools/swift-comment-spans.swift in %s: %s" % (path, difference), file=sys.stderr)
        sys.exit("mask disagrees with the SwiftSyntax helper on %d file(s)" % len(mismatches))
    return sorted(set(rows))


def write(out, rows):
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, "boundaries.tsv"), "w", encoding="utf-8") as handle:
        handle.write("scope\tfile\tline\tcategory\thandling\tsite\n")
        for row in rows:
            handle.write("\t".join(str(cell) for cell in row) + "\n")
    by_scope = defaultdict(Counter)
    by_dir = defaultdict(Counter)
    for scope, path, _, name, handling, _ in rows:
        by_scope[name][scope] += 1
        by_dir[os.path.dirname(path)][name] += 1
    categories = [name for name, _ in PATTERNS]
    with open(os.path.join(out, "boundaries-summary.txt"), "w", encoding="utf-8") as handle:
        handle.write("category counts by scope (site counts; one line can hold several sites)\n")
        for name in categories:
            counts = by_scope[name]
            handle.write("%-18s product=%4d test=%4d cli=%3d\n" % (name, counts["product"], counts["test"], counts["cli"]))
        handle.write("\nparse-number handling by scope\n")
        handling = defaultdict(Counter)
        for scope, _, _, name, how, _ in rows:
            if name == "parse-number":
                handling[how][scope] += 1
        for how, counts in sorted(handling.items(), key=lambda item: -sum(item[1].values())):
            handle.write("%-34s product=%4d test=%4d cli=%3d\n" % (how, counts["product"], counts["test"], counts["cli"]))
        handle.write("\ncategory counts by directory\n")
        for directory in sorted(by_dir):
            handle.write("%s: %s\n" % (directory, ", ".join("%s=%d" % (name, by_dir[directory][name]) for name in categories if by_dir[directory][name])))
        handle.write("\nforced sites in product and cli code\n")
        for scope, path, line, name, how, site in rows:
            if scope != "test" and how == "forced":
                handle.write("%s:%d %s %s\n" % (path, line, name, site))
        handle.write("\nproduct and cli parse sites whose optional is not unwrapped at the site\n")
        for scope, path, line, name, how, site in rows:
            if scope != "test" and name == "parse-number" and how in {"no check within 5 lines", "returned as optional", "passed on as optional"}:
                handle.write("%s:%d %s %s\n" % (path, line, how, site))


SELF_TEST_SOURCES = {
    layout.CORE + "/Core/A.swift": 'import AppKit\n'
                            + 'let n = Int("12")!\n'
                            + 'if !flag.isEmpty { print(flag as? String ?? "") }\n'
                            + 'let a = Int("13")\n'
                            + 'guard let a else { return }\n'
                            + 'let b = Int("14")\n'
                            + 'func take(_ v: Int?) {}\n'
                            + 'take(Int("15"))\n'
                            + 'func give(_ s: String) -> Int? { Int(s) }\n'
                            + 'let m = Int(args[1]) ?? 0\n'
                            + 'if let v = Double(text) { print(v) }\n'
                            + 'let s = "// Int(\\"x\\") AXUIElementCreateApplication(pid)"\n'
                            + 'func launch() {\n'
                            + '    let p = Process()\n'
                            + '    p.launchPath = "/usr/bin/true"\n'
                            + '    FileManager.default.createDirectory(atPath: "/tmp/x", withIntermediateDirectories: true)\n'
                            + '    try! JSONSerialization.data(withJSONObject: [:])\n'
                            + '}\n',
    layout.TESTS + "/T.swift": 'import XCTest\n'
                              + 'final class T: XCTestCase { func testN() { check(Int32("7") == 7, "parses") } }\n',
    "plugins/Alpha/P.swift": 'let q = Int("9")!\n',
}
SELF_TEST_PACKAGE = "// swift-tools-version:5.9\nimport PackageDescription\n\nlet package = Package(\n    name: \"Probe\",\n    targets: [.target(name: \"Probe\", path: \"Sources/OverflowKit\"), .testTarget(name: \"ProbeTests\", dependencies: [\"Probe\"], path: \"Sources/OverflowSelfTests\")]\n)\n"
SELF_TEST_EXPECTED = (
    ("product", layout.CORE + "/Core/A.swift", "parse-number", "forced"),
    ("product", layout.CORE + "/Core/A.swift", "parse-number", "checked at site"),
    ("product", layout.CORE + "/Core/A.swift", "parse-number", "checked at site"),
    ("product", layout.CORE + "/Core/A.swift", "parse-number", "unwrapped within 5 lines"),
    ("product", layout.CORE + "/Core/A.swift", "parse-number", "no check within 5 lines"),
    ("product", layout.CORE + "/Core/A.swift", "parse-number", "passed on as optional"),
    ("product", layout.CORE + "/Core/A.swift", "parse-number", "passed on as optional"),
    ("product", layout.CORE + "/Core/A.swift", "process-launch", ""),
    ("product", layout.CORE + "/Core/A.swift", "process-launch", ""),
    ("product", layout.CORE + "/Core/A.swift", "subprocess-path", ""),
    ("product", layout.CORE + "/Core/A.swift", "file-io", ""),
    ("product", layout.CORE + "/Core/A.swift", "external-decode", ""),
    ("product", layout.CORE + "/Core/A.swift", "force-try", "forced"),
    ("product", layout.CORE + "/Core/A.swift", "force-unwrap", "forced"),
    ("product", "plugins/Alpha/P.swift", "parse-number", "forced"),
    ("product", "plugins/Alpha/P.swift", "force-unwrap", "forced"),
    ("test", layout.TESTS + "/T.swift", "parse-number", "test fixture"),
)


def self_test():
    with tempfile.TemporaryDirectory(prefix="boundary-probe-") as temporary:
        root = os.path.realpath(temporary)
        for name, text in SELF_TEST_SOURCES.items():
            path = os.path.join(root, name)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w", encoding="utf-8") as handle:
                handle.write(text)
        with open(os.path.join(root, "Package.swift"), "w", encoding="utf-8") as handle:
            handle.write(SELF_TEST_PACKAGE)
        rows = inventory(root, sources(root))
        got = Counter((scope, path, name, how) for scope, path, _, name, how, _ in rows)
        expected = Counter(SELF_TEST_EXPECTED)
        print("probe rows: %d" % len(rows))
        if got != expected:
            print("SELF-TEST FAILED: unexpected %s missing %s" % (sorted((got - expected).elements()), sorted((expected - got).elements())))
            return 1
        os.makedirs(os.path.join(root, "external", "Beta"))
        with open(os.path.join(root, "external", "Beta", "P.swift"), "w", encoding="utf-8") as handle:
            handle.write('let r = Int("9")!\n')
        again = inventory(root, sources(root))
        got = Counter((scope, path, name, how) for scope, path, _, name, how, _ in again)
        if got != expected:
            print("SELF-TEST FAILED: a plugin under external/ added sites %s" % sorted((got - expected).elements()))
            return 1
        print("SELF-TEST PASSED: the string and comment literals add no site; forced, checked and fixture parses are told apart; "
              "a plugin under external/ adds no site")
    return 0


def main():
    parser = argparse.ArgumentParser(description=USAGE, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--package", default=os.path.dirname(TOOLS_DIR))
    parser.add_argument("--out")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    if not args.out:
        parser.error("--out is required")
    root = os.path.realpath(args.package)
    rows = inventory(root, sources(root))
    write(os.path.realpath(args.out), rows)
    print("boundary inventory: %d sites in %d files -> %s" % (len(rows), len({r[1] for r in rows}), args.out))
    return 0


if __name__ == "__main__":
    sys.exit(main())
