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
each compile canonical names, and sorts the declaration listing and the blocks;
the gap before a comment is one space.
The SIL is compiled without debug information, so it carries no source positions;
a difference in a literal, a type or a call is still a difference. The file listing
is compared apart, and so are import lines; a file that exists on one side only is
reported, not a difference.
A trap message names its file and line (#fileID, #line). With --fileid OLD=NEW declared, a block
whose only differences are that file literal and line literals shifted by one constant is accepted,
for the code moved into the new file and for the blocks that stay in the old file.

    python3 tools/sil-proof.py --before DIR --after DIR --scratch DIR --module NAME \
        [--sources DIR ...] [--exclude PATH ...] [--move OLD=NEW ...] [--fileid OLD=NEW ...] \
        [--before-modules DIR --after-modules DIR]

--before-modules and --after-modules name, for each tree, a directory that holds the
.swiftmodule files of the modules this one imports, built from that tree
(swiftc -emit-module, under the package name of its tree); each is passed as -I to the compile of its tree.
A module that imports a sibling module of the package cannot be compiled without them.
--module is one name for both trees: the sources of a module do not name it, so a
renamed module is compiled under its new name on both sides.

Exit status is 0 when the SIL is identical. Otherwise the blocks that differ are
written to DIFF.txt under --scratch and the exit status is 1.
"""

TOP_LEVEL = re.compile(r"^sil(?!_stage\b)[_a-z]* ")
LISTING = re.compile(r"^//   '[^']+\.swift' => '<ROOT>/.+'$")
COMMENT_GAP = re.compile(r" {2,}//")
LINENO = re.compile(r"^  (%\d+ = integer_literal \$Builtin\.Int64, )(\d+)( +// user: %\d+)$")
FILEID_LENGTH = re.compile(r'(string_literal utf8 "[^"]+"[^\n]*\n[^\n]*integer_literal \$Builtin\.Word, )\d+')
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


def compile_sil(package, module, sources, excludes, target, output, modules=None):
    sdk = subprocess.check_output(["xcrun", "--show-sdk-path"], universal_newlines=True).strip()
    command = ["swiftc", "-emit-sil", "-wmo", "-parse-as-library", "-module-name", module, "-swift-version", "5",
               "-sdk", sdk, "-target", target, "-DSWIFT_PACKAGE", "-enable-experimental-feature", "DebugDescriptionMacro",
               "-o", output] + (["-I", modules] if modules else []) + source_files(package, sources, excludes)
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
        line = COMMENT_GAP.sub(" //", line)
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


def line_shift(before, after):
    left, right = before.split("\n"), after.split("\n")
    if len(left) != len(right):
        return None
    shift = None
    for index, (a, b) in enumerate(zip(left, right)):
        if a == b:
            continue
        ma, mb = LINENO.match(a), LINENO.match(b)
        if not ma or not mb or ma.group(1) != mb.group(1) or ma.group(3) != mb.group(3) or index + 1 >= len(left):
            return None
        if left[index + 1] != right[index + 1] or "struct $UInt (" not in left[index + 1]:
            return None
        delta = int(mb.group(2)) - int(ma.group(2))
        if shift is not None and delta != shift:
            return None
        shift = delta
    return shift


def retarget_fileid(block, old, new):
    marker = 'string_literal utf8 "%s"' % old
    if marker not in block:
        return block
    literal = 'string_literal utf8 "%s"' % new
    retargeted = block.replace(marker, literal)
    return FILEID_LENGTH.sub(lambda match: match.group(1) + str(len(new)), retargeted, count=1)


def prove(before, after, scratch, module, sources, excludes, target, moves, fileids=(), modules=(None, None)):
    outputs = []
    for name, tree, search in (("before", before, modules[0]), ("after", after, modules[1])):
        outputs.append(compile_sil(os.path.realpath(tree), module, sources, excludes, target,
                                   os.path.join(scratch, name + ".sil"), search))
    with open(outputs[0], encoding="utf-8") as handle:
        header_before, blocks_before, listed_before = normalize(handle.read(), os.path.realpath(before), moves)
    with open(outputs[1], encoding="utf-8") as handle:
        header_after, blocks_after, listed_after = normalize(handle.read(), os.path.realpath(after), {})
    only_before = Counter(blocks_before) - Counter(blocks_after)
    only_after = Counter(blocks_after) - Counter(blocks_before)
    only_header_before = sorted(set(header_before) - set(header_after))
    only_header_after = sorted(set(header_after) - set(header_before))
    files_before, files_after = listed_before - listed_after, listed_after - listed_before
    fileid_only = []
    for old, new in fileids:
        for block in sorted(only_before):
            candidate = retarget_fileid(block, old, new)
            if candidate == block:
                continue
            match = next((other for other in sorted(only_after) if only_after[other]
                          and (other == candidate or line_shift(candidate, other) is not None)), None)
            if match is None:
                continue
            only_before[block] -= 1
            only_after[match] -= 1
            shift = 0 if match == candidate else line_shift(candidate, match)
            fileid_only.append("%s: %s -> %s, line shift %+d" % (
                block.split("\n")[0].split("@")[1].split(" : ")[0], old, new, shift))
    pairs = [(block, other, line_shift(block, other)) for block in sorted(only_before) for other in sorted(only_after)
             if fileids and only_after[other] and line_shift(block, other) is not None]
    if len({shift for _block, _other, shift in pairs}) == 1:
        for block, other, _shift in pairs:
            only_before[block] -= 1
            only_after[other] -= 1
    else:
        pairs = []
    shifted = pairs
    only_before, only_after = +only_before, +only_after
    identical = not only_header_before and not only_header_after and not only_before and not only_after
    with open(os.path.join(scratch, "DIFF.txt"), "w", encoding="utf-8") as diff:
        if not identical or files_before or files_after or fileid_only or shifted:
            diff.write("== header lines only before: %d, only after: %d\n" % (len(only_header_before), len(only_header_after)))
            for line in only_header_before:
                diff.write("-- header before\n%s\n" % line)
            for line in only_header_after:
                diff.write("++ header after\n%s\n" % line)
            for name in sorted(files_before):
                diff.write("-- file only before %s\n" % (name,))
            for name in sorted(files_after):
                diff.write("++ file only after %s\n" % (name,))
            for entry in fileid_only:
                diff.write("~ file id literal only %s\n" % entry)
            for block, _other, shift in shifted:
                diff.write("~ line literal only %s (shift %+d)\n" % (
                    block.split("\n")[0].split("@")[1].split(" : ")[0], shift))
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
    if fileid_only:
        report.append("blocks that differ only by the file id and line of a trap message: %d (%s)" % (
            len(fileid_only), "; ".join(fileid_only)))
    if shifted:
        report.append("blocks that differ only by the line of a trap message: %d (shift %+d)" % (len(shifted), shifted[0][2]))
    report.append("SIL %s" % ("IDENTICAL" if identical else "DIFFERENT"))
    return identical, report


def write_probe(root, variant, moved=False, base=False):
    os.makedirs(os.path.join(root, "Sources", "Probe"), exist_ok=True)
    with open(os.path.join(root, "Package.swift"), "w", encoding="utf-8") as handle:
        handle.write(PACKAGE)
    if base:
        os.makedirs(os.path.join(root, "Sources", "Base"), exist_ok=True)
        with open(os.path.join(root, "Sources", "Base", "Base.swift"), "w", encoding="utf-8") as handle:
            handle.write("public enum Base {\n    public static let limit = %d\n}\n" % variant)
    with open(os.path.join(root, "Sources", "Probe", "Shape.swift"), "w", encoding="utf-8") as handle:
        handle.write("public enum Shape {\n    case square, circle\n    public var sides: Int {\n"
                     "        switch self {\n        case .square: return 4\n        case .circle: return 0\n        }\n    }\n"
                     "    fileprivate var secret: Int { 7 }\n}\n")
        if base:
            with open(os.path.join(root, "Sources", "Probe", "Uses.swift"), "w", encoding="utf-8") as handle:
                handle.write("import Base\n\npublic let budget = Base.limit\n")
    describe = ("public func describe(_ shape: Shape) -> String {\n"
                "    if shape.sides > 3 { fatalError(\"unsupported shape\") }\n"
                "    return \"sides \\(shape.sides) limit \\(limit)\"\n"
                "}\n")
    limit = "public let limit = %d\n" % variant
    later = ("public func later(_ shape: Shape) -> Int {\n"
             "    if shape.sides > 3 { fatalError(\"late\") }\n"
             "    return limit\n"
             "}\n")
    if moved in ("split", "split-shift"):
        files = {"Other.swift": ("\n" if moved == "split-shift" else "") + describe + limit, "Measure.swift": later}
    else:
        files = {("Inner/" if moved else "") + "Measure.swift": describe + limit + later}
    for name, text in files.items():
        target = os.path.join(root, "Sources", "Probe", name)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        with open(target, "w", encoding="utf-8") as handle:
            handle.write(text)


def package_name(tree):
    """-package-name and the name Package.swift of the tree gives its package, when it gives one."""
    with open(os.path.join(tree, "Package.swift"), encoding="utf-8") as handle:
        found = re.search(r'Package\(\s*name:\s*"([^"]+)"', handle.read())
    return ["-package-name", found.group(1)] if found else []


def emit_module(tree, directory, module, target):
    sdk = subprocess.check_output(["xcrun", "--show-sdk-path"], universal_newlines=True).strip()
    os.makedirs(directory, exist_ok=True)
    command = ["swiftc", "-emit-module", "-parse-as-library", "-module-name", module, "-swift-version", "5"] + package_name(tree) + \
              ["-sdk", sdk, "-target", target, "-emit-module-path",
               os.path.join(directory, module + ".swiftmodule")] + source_files(tree, ["Sources/" + module], [])
    with open(os.path.join(directory, module + ".log"), "w", encoding="utf-8") as handle:
        code = subprocess.call(command, stdout=handle, stderr=subprocess.STDOUT)
    if code != 0:
        raise SystemExit("SELF-TEST FAILED: swiftc exited %d building %s, see %s" % (
            code, module, os.path.join(directory, module + ".log")))
    return directory


def self_test():
    scratch = tempfile.mkdtemp(prefix="sil-proof-")
    try:
        trees = {}
        for name, variant, moved in (("before", 7, False), ("moved", 7, True), ("changed", 9, False),
                                     ("split", 7, "split"), ("split-shift", 7, "split-shift")):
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
        split, split_report = prove(trees["before"], trees["split"], os.path.join(scratch, "proof-split"), "Probe",
                                    ["Sources/Probe"], [], "arm64-apple-macos12.0", {})
        if split or "only after ['Probe/Other.swift']" not in " ".join(split_report):
            raise SystemExit("SELF-TEST FAILED: a trap message kept the old file id: %s" % split_report)
        split, split_report = prove(trees["before"], trees["split"], os.path.join(scratch, "proof-split-id"), "Probe",
                                    ["Sources/Probe"], [], "arm64-apple-macos12.0", {},
                                    [("Probe/Measure.swift", "Probe/Other.swift")])
        if not split or "file id and line of a trap message: 1 ($s5Probe8describeySSAA5ShapeOF: Probe/Measure.swift -> " \
                "Probe/Other.swift, line shift +0)" not in " ".join(split_report) \
                or "only by the line of a trap message: 1 (shift -5)" not in " ".join(split_report) \
                or "only after ['Probe/Other.swift']" not in " ".join(split_report):
            raise SystemExit("SELF-TEST FAILED: a declaration moved into a new file changed the SIL: %s" % split_report)
        shifted, shifted_report = prove(trees["before"], trees["split-shift"], os.path.join(scratch, "proof-shift"), "Probe",
                                        ["Sources/Probe"], [], "arm64-apple-macos12.0", {},
                                        [("Probe/Measure.swift", "Probe/Other.swift")])
        if not shifted or "Probe/Other.swift, line shift +1)" not in " ".join(shifted_report):
            raise SystemExit("SELF-TEST FAILED: a trap message line shift was not recognized: %s" % shifted_report)
        shifted, shifted_report = prove(trees["before"], trees["split-shift"], os.path.join(scratch, "proof-shift-strict"),
                                        "Probe", ["Sources/Probe"], [], "arm64-apple-macos12.0", {})
        if shifted:
            raise SystemExit("SELF-TEST FAILED: a trap message line shift was accepted without --fileid: %s" % shifted_report)
        strict, strict_report = prove(trees["before"], trees["changed"], os.path.join(scratch, "proof-changed"), "Probe",
                                      ["Sources/Probe"], [], "arm64-apple-macos12.0", {})
        if strict:
            raise SystemExit("SELF-TEST FAILED: a changed literal did not change the SIL: %s" % strict_report)
        with open(os.path.join(scratch, "proof-changed", "DIFF.txt"), encoding="utf-8") as handle:
            diff = handle.read()
        if "++ after" not in diff or "integer_literal $Builtin.Int64, 9" not in diff:
            raise SystemExit("SELF-TEST FAILED: DIFF.txt does not show the changed block")
        importing = {}
        for name in ("import-a", "import-b"):
            importing[name] = os.path.join(scratch, name)
            write_probe(importing[name], 7, False, base=True)
        try:
            prove(importing["import-a"], importing["import-b"], os.path.join(scratch, "proof-import-bare"), "Probe",
                  ["Sources/Probe"], [], "arm64-apple-macos12.0", {})
            raise SystemExit("SELF-TEST FAILED: a module importing a sibling compiled without its swiftmodule")
        except RuntimeError as error:
            if "no such module 'Base'" not in open(os.path.join(scratch, "proof-import-bare", "before.sil.log"),
                                                   encoding="utf-8").read():
                raise
        search = [emit_module(importing[name], os.path.join(scratch, name + "-modules"), "Base", "arm64-apple-macos12.0")
                  for name in ("import-a", "import-b")]
        same, report = prove(importing["import-a"], importing["import-b"], os.path.join(scratch, "proof-import"), "Probe",
                             ["Sources/Probe"], [], "arm64-apple-macos12.0", {}, (), search)
        sil = open(os.path.join(scratch, "proof-import", "after.sil"), encoding="utf-8").read()
        if not same or "Base.limit" not in sil:
            raise SystemExit("SELF-TEST FAILED: a module importing a sibling did not compile against the given modules: %s" % report)
        return "SELF-TEST PASSED: a file moved to another directory gives identical SIL, a declaration moved into " \
               "a new file gives identical SIL with the new file listed and the file id and line of its trap " \
               "message accepted only when declared, a changed literal gives DIFFERENT SIL with the changed block " \
               "in DIFF.txt, a module that imports a sibling module compiles against the swiftmodule given per tree " \
               "and not without it"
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
    parser.add_argument("--before-modules", help="directory of the .swiftmodule files this module imports, built from --before")
    parser.add_argument("--after-modules", help="directory of the .swiftmodule files this module imports, built from --after")
    parser.add_argument("--move", action="append", default=[], help="OLD=NEW source path, applied to the baseline")
    parser.add_argument("--fileid", action="append", default=[], dest="fileids",
                        help="OLD=NEW module file id (MODULE/File.swift) of code moved into a new file; a trap message "
                             "that names the old file is accepted when the block is otherwise identical")
    args = parser.parse_args()
    os.makedirs(args.scratch, exist_ok=True)
    moves = dict(text.rsplit("=", 1) for text in args.move)
    fileids = [tuple(text.rsplit("=", 1)) for text in args.fileids]
    identical, report = prove(args.before, args.after, args.scratch, args.module, args.sources, args.exclude,
                              args.target, moves, fileids, (args.before_modules, args.after_modules))
    print("\n".join(report))
    print("sil-proof: %s, details in %s" % ("identical" if identical else "DIFFERENT", args.scratch), file=sys.stderr)
    sys.exit(0 if identical else 1)

if __name__ == "__main__":
    main()
