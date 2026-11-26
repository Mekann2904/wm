#!/usr/bin/env python3
import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
from collections import Counter

USAGE = """Prove a move-only change: compile two package trees to SIL and compare the normalized text.

Runs `swiftc -emit-sil -wmo` over the sources of one module in each tree, writes one
SIL file per tree, and compares the two as sorted lists of top-level blocks.
Normalization replaces the package root with <ROOT>, rewrites the source paths
given by --move OLD=NEW in the baseline, gives the existential opening UUIDs of
each compile canonical names, and sorts the declaration listing and the blocks.
The SIL is compiled without debug information, so it carries no source positions;
a difference in a literal, a type or a call is still a difference. The file listing
is compared apart, and so are import lines; a file that exists on one side only is reported, not a difference.

    python3 tools/sil-proof.py --before DIR --after DIR --scratch DIR --module NAME \
        [--sources DIR ...] [--exclude PATH ...] [--move OLD=NEW ...]

Exit status is 0 when the SIL is identical. Otherwise the blocks that differ are
written to DIFF.txt under --scratch and the exit status is 1.
"""

TOP_LEVEL = re.compile(r"^sil(?!_stage\b)[_a-z]* ")
LISTING = re.compile(r"^//   '[^']+\.swift' => '<ROOT>/.+'$")
UUID = re.compile(r"[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}")
PACKAGE = """// swift-tools-version:5.9
import PackageDescription

let package = Package(name: "Probe", targets: [.target(name: "Probe", path: "Sources/Probe")])
"""


def source_files(package, sources, excludes):
    files = []
    for base in sources:
        for directory, _dirs, names in os.walk(os.path.join(package, base)):
            relative = os.path.relpath(directory, package)
            if any(relative == exclude or relative.startswith(exclude + os.sep) for exclude in excludes):
                continue
            files += [os.path.join(directory, name) for name in sorted(names) if name.endswith(".swift")]
    return sorted(files)


def compile_sil(package, module, sources, excludes, target, output):
    sdk = subprocess.check_output(["xcrun", "--show-sdk-path"], universal_newlines=True).strip()
    command = ["swiftc", "-emit-sil", "-wmo", "-parse-as-library", "-module-name", module, "-swift-version", "5",
               "-sdk", sdk, "-target", target, "-DSWIFT_PACKAGE", "-enable-experimental-feature", "DebugDescriptionMacro",
               "-o", output] + source_files(package, sources, excludes)
    os.makedirs(os.path.dirname(output), exist_ok=True)
    log = output + ".log"
    with open(log, "w", encoding="utf-8") as handle:
        code = subprocess.call(command, stdout=handle, stderr=subprocess.STDOUT)
    if code != 0 or not os.path.exists(output):
        raise RuntimeError("swiftc exited %d, see %s" % (code, log))
    return output


def canonical_uuids(text):
    seen = {}

    def replace(match):
        return seen.setdefault(match.group(0), "UUID%d" % len(seen))

    return UUID.sub(replace, text)


def normalize(text, root, moves):
    text = text.replace(root, "<ROOT>")
    for old, new in moves.items():
        text = text.replace("<ROOT>/" + old, "<ROOT>/" + new)
    header, blocks, current, listing = [], [], None, Counter()
    for line in text.split("\n"):
        if LISTING.match(line):
            name = line.split("'")
            listing[(name[1], name[-2].rsplit("/", 1)[-1])] += 1
        elif TOP_LEVEL.match(line):
            if current is not None:
                blocks.append("\n".join(current))
            current = [line]
        elif current is None:
            if line and not line.startswith("import "):
                header.append(line)
        else:
            current.append(line)
    if current is not None:
        blocks.append("\n".join(current))
    sorted_blocks = []
    for block in blocks:
        lines = block.split("\n")
        cut = len(lines)
        while cut > 1 and (not lines[cut - 1] or lines[cut - 1].startswith("//")):
            cut -= 1
        if cut < len(lines):
            sorted_blocks.append(canonical_uuids("\n".join(sorted(line for line in lines[cut:] if line))))
        sorted_blocks.append(canonical_uuids("\n".join(lines[:cut])))
    lines = sorted(canonical_uuids(line) for line in header if line)
    return lines, sorted(sorted_blocks), listing


def prove(before, after, scratch, module, sources, excludes, target, moves):
    outputs = []
    for name, tree in (("before", before), ("after", after)):
        outputs.append(compile_sil(os.path.realpath(tree), module, sources, excludes, target,
                                   os.path.join(scratch, name + ".sil")))
    with open(outputs[0], encoding="utf-8") as handle:
        header_before, blocks_before, listed_before = normalize(handle.read(), os.path.realpath(before), moves)
    with open(outputs[1], encoding="utf-8") as handle:
        header_after, blocks_after, listed_after = normalize(handle.read(), os.path.realpath(after), {})
    only_before = Counter(blocks_before) - Counter(blocks_after)
    only_after = Counter(blocks_after) - Counter(blocks_before)
    only_header_before = sorted(set(header_before) - set(header_after))
    only_header_after = sorted(set(header_after) - set(header_before))
    files_before, files_after = listed_before - listed_after, listed_after - listed_before
    identical = not only_header_before and not only_header_after and not only_before and not only_after
    with open(os.path.join(scratch, "DIFF.txt"), "w", encoding="utf-8") as diff:
        if not identical or files_before or files_after:
            diff.write("== header lines only before: %d, only after: %d\n" % (len(only_header_before), len(only_header_after)))
            for line in only_header_before:
                diff.write("-- header before\n%s\n" % line)
            for line in only_header_after:
                diff.write("++ header after\n%s\n" % line)
            for name in sorted(files_before):
                diff.write("-- file only before %s\n" % (name,))
            for name in sorted(files_after):
                diff.write("++ file only after %s\n" % (name,))
            for block in sorted(only_before):
                diff.write("-- before\n%s\n" % block)
            for block in sorted(only_after):
                diff.write("++ after\n%s\n" % block)
    report = ["blocks before %d, after %d, only before %d, only after %d; header lines before %d, after %d, "
              "only before %d, only after %d" % (
                  len(blocks_before), len(blocks_after), sum(only_before.values()), sum(only_after.values()),
                  len(header_before), len(header_after), len(only_header_before), len(only_header_after))]
    if files_before or files_after:
        report.append("files only before %s, only after %s" % (
            sorted(name[0] for name in files_before), sorted(name[0] for name in files_after)))
    report.append("SIL %s" % ("IDENTICAL" if identical else "DIFFERENT"))
    return identical, report


def write_probe(root, variant, moved=False):
    os.makedirs(os.path.join(root, "Sources", "Probe"), exist_ok=True)
    with open(os.path.join(root, "Package.swift"), "w", encoding="utf-8") as handle:
        handle.write(PACKAGE)
    with open(os.path.join(root, "Sources", "Probe", "Shape.swift"), "w", encoding="utf-8") as handle:
        handle.write("public enum Shape {\n    case square, circle\n    public var sides: Int {\n"
                     "        switch self {\n        case .square: return 4\n        case .circle: return 0\n        }\n    }\n"
                     "    fileprivate var secret: Int { 7 }\n}\n")
    extra = "public func describe(_ shape: Shape) -> String {\n    return \"sides \\(shape.sides) limit \\(limit)\"\n}\n" \
            "public let limit = %d\n" % variant
    if moved == "split":
        target = os.path.join(root, "Sources", "Probe", "Other.swift")
    else:
        target = os.path.join(root, "Sources", "Probe", "Inner" if moved else "", "Measure.swift")
    os.makedirs(os.path.dirname(target), exist_ok=True)
    with open(target, "w", encoding="utf-8") as handle:
        handle.write(extra)


def self_test():
    scratch = tempfile.mkdtemp(prefix="sil-proof-")
    try:
        trees = {}
        for name, variant, moved in (("before", 7, False), ("moved", 7, True), ("changed", 9, False),
                                     ("split", 7, "split")):
            trees[name] = os.path.join(scratch, name)
            write_probe(trees[name], variant, moved)
        move = {"Sources/Probe/Measure.swift": "Sources/Probe/Inner/Measure.swift"}
        same, report = prove(trees["before"], trees["moved"], os.path.join(scratch, "proof-moved"), "Probe",
                             ["Sources/Probe"], [], "arm64-apple-macos12.0", move)
        if not same:
            raise SystemExit("SELF-TEST FAILED: a moved file changed the SIL: %s" % report)
        with open(os.path.join(scratch, "proof-moved", "DIFF.txt"), encoding="utf-8") as handle:
            if handle.read():
                raise SystemExit("SELF-TEST FAILED: DIFF.txt is not empty for identical SIL")
        same, report = prove(trees["before"], trees["changed"], os.path.join(scratch, "proof-changed"), "Probe",
                             ["Sources/Probe"], [], "arm64-apple-macos12.0", {})
        split, split_report = prove(trees["before"], trees["split"], os.path.join(scratch, "proof-split"), "Probe",
                                    ["Sources/Probe"], [], "arm64-apple-macos12.0", {})
        if not split or "only after ['Probe/Other.swift']" not in " ".join(split_report):
            raise SystemExit("SELF-TEST FAILED: a declaration moved into a new file changed the SIL: %s" % split_report)
        if same:
            raise SystemExit("SELF-TEST FAILED: a changed literal did not change the SIL: %s" % report)
        with open(os.path.join(scratch, "proof-changed", "DIFF.txt"), encoding="utf-8") as handle:
            diff = handle.read()
        if "++ after" not in diff or "integer_literal $Builtin.Int64, 9" not in diff:
                raise SystemExit("SELF-TEST FAILED: DIFF.txt does not show the changed block")
        return "SELF-TEST PASSED: a file moved to another directory gives identical SIL, a declaration moved into " \
               "a new file gives identical SIL with the new file listed, a changed literal gives DIFFERENT SIL " \
               "with the changed block in DIFF.txt"
    finally:
        shutil.rmtree(scratch, ignore_errors=True)


def main():
    if "--self-test" in sys.argv[1:]:
        print(self_test())
        return
    parser = argparse.ArgumentParser(usage=USAGE)
    parser.add_argument("--before", required=True, help="package directory of the baseline")
    parser.add_argument("--after", required=True, help="package directory after the change")
    parser.add_argument("--scratch", required=True, help="the SIL files, swiftc logs and DIFF.txt go here")
    parser.add_argument("--module", required=True, help="module name passed to swiftc")
    parser.add_argument("--sources", nargs="+", default=["Sources"], help="source directories of the module")
    parser.add_argument("--exclude", nargs="*", default=[], help="paths under the package that belong to other targets")
    parser.add_argument("--target", default="arm64-apple-macos14.0", help="target triple")
    parser.add_argument("--move", action="append", default=[], help="OLD=NEW source path, applied to the baseline")
    args = parser.parse_args()
    os.makedirs(args.scratch, exist_ok=True)
    moves = dict(text.rsplit("=", 1) for text in args.move)
    identical, report = prove(args.before, args.after, args.scratch, args.module, args.sources, args.exclude,
                              args.target, moves)
    print("\n".join(report))
    print("sil-proof: %s, details in %s" % ("identical" if identical else "DIFFERENT", args.scratch), file=sys.stderr)
    sys.exit(0 if identical else 1)

if __name__ == "__main__":
    main()
