#!/usr/bin/env python3
"""target-gate.py: the modules the nix build compiles are the manifest's, in its dependency order.

tools/targets.tsv has one row per in-tree module that wm-build.nix compiles: name, path,
depends (the names of other rows, or -), flags (space-separated, or - for none) and when. No module is compiled for testing:
the kit, the CLI and the tests name an in-tree module plainly, and what only they need is
package. public has a copy of the row's module emitted into modules/public, the only directory
a plugin's search path names; each row's module lands in modules/row/<name>; kit is linked
into wm-diagnostics alone; optional is linked only by the plugins whose files import it.
when is always, or bar for the module the profile's bar selects.

Package.swift is what SwiftPM builds. This gate fails when the two disagree, so neither
drifts from the other:

    a library target of the manifest under Sources/ with no row, or a row with no target
    a name, a directory or an in-tree dependency that differs between the two
    a row that depends on a row below it, on a name that is no row, on an unknown flag, or on an empty flags cell
    a Swift file under a row's path that imports an in-tree module not in that row's depends
    a library target of the manifest compiled for testing (-enable-testing in its swiftSettings)
    a directory under Sources/ that holds a Swift file and lies on no row's path, outside
    the path of an executable target
    a Swift file the manifest's wm-diagnostics target compiles that the swiftc call wm-build.nix
    makes for WmDiagnostics does not name, or a file that call names and the manifest does not
    compile (its target excludes it)

    python3 tools/target-gate.py --check [--root DIR]
    python3 tools/target-gate.py --self-test
"""
import argparse
import importlib.util
import os
import re
import shutil
import sys
import tempfile

TOOLS = os.path.dirname(os.path.realpath(__file__))


def _load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


layer_gate = _load("layer_gate", os.path.join(TOOLS, "layer-gate.py"))

HEADER = ["name", "path", "depends", "flags", "when"]
FLAGS = {"public", "kit", "optional"}
WHENS = {"always", "bar"}
DIAGNOSTICS = "wm-diagnostics"
IMPORT = re.compile(r"^\s*(?:@testable\s+|@_spi\([^)]*\)\s+)?import\s+(?:(?:class|struct|enum|protocol|func|var|let|typealias)\s+)?([A-Za-z_][A-Za-z0-9_]*)", re.M)


def read_table(root):
    rows = []
    with open(os.path.join(root, "tools", "targets.tsv"), encoding="utf-8") as handle:
        lines = [line.rstrip("\n") for line in handle if line.strip()]
    if not lines or lines[0].split("\t") != HEADER:
        raise SystemExit("tools/targets.tsv: its first line is not a tab-separated %s" % ", ".join(HEADER))
    for line in lines[1:]:
        fields = line.split("\t")
        if len(fields) != len(HEADER):
            raise SystemExit("tools/targets.tsv: a row has %d fields, not %d: %s" % (len(fields), len(HEADER), line))
        row = dict(zip(HEADER, fields))
        row["depends"] = [] if row["depends"] == "-" else row["depends"].split(" ")
        row["empty_flags"] = (row["flags"] == "")
        row["flags"] = [] if row["flags"] in ("", "-") else row["flags"].split(" ")
        rows.append(row)
    return rows


def manifest_modules(root):
    return modules_of(layer_gate.package_targets(root))


def modules_of(targets):
    names = {t["name"] for t in targets if t["kind"] == "target" and t["path"].startswith("Sources/")}
    modules = {}
    for target in targets:
        if target["name"] in names:
            modules[target["name"]] = {
                "path": target["path"],
                "depends": sorted(d for d in target["dependencies"] if d in names),
                "testing": target["testing"],
            }
    executables = sorted(t["path"] for t in targets if t["kind"] != "target" and t["path"].startswith("Sources/"))
    return modules, executables


def diagnostics_target(root):
    """The path and the excludes of the manifest's wm-diagnostics target, or None without that target. The name holds a
    hyphen, so package_targets, which reads the plugins' computed names there, leaves it out."""
    with open(os.path.join(root, "Package.swift"), encoding="utf-8") as handle:
        text = handle.read()
    for match in layer_gate.TARGET.finditer(text):
        depth, index = 1, match.end()
        while depth and index < len(text):
            depth += {"(": 1, ")": -1}.get(text[index], 0)
            index += 1
        body = text[match.end():index - 1]
        name = re.search(r'\bname:\s*"([^"]+)"', body)
        if name and name.group(1) == DIAGNOSTICS:
            path = re.search(r'\bpath:\s*"([^"]+)"', body)
            return (path.group(1) if path else DIAGNOSTICS, layer_gate.listed("exclude", body))
    return None


def manifest_diagnostics_sources(root):
    """The Swift files the manifest's wm-diagnostics target compiles, or None without that target."""
    target = diagnostics_target(root)
    if target is None:
        return None
    base = os.path.join(root, target[0])
    excluded = set(target[1])
    found = []
    for directory, _, names in os.walk(base):
        relative = os.path.relpath(directory, base)
        if any(relative == entry or relative.startswith(entry + os.sep) for entry in excluded):
            continue
        for name in names:
            if name.endswith(".swift") and os.path.normpath(os.path.join(relative, name)) not in excluded:
                found.append(os.path.normpath(os.path.join(target[0], relative, name)))
    return sorted(found)


def nix_diagnostics_sources(root):
    """The Swift files under tests/ that the swiftc call wm-build.nix makes for WmDiagnostics names, or None
    without that call."""
    path = os.path.join(root, "wm-build.nix")
    if not os.path.isfile(path):
        return None
    with open(path, encoding="utf-8") as handle:
        text = handle.read()
    call = re.search(r"-module-name WmDiagnostics\b(.*?)\s-o ", text, re.S)
    if not call:
        return None
    return sorted(set(re.findall(r"\btests/[\w./-]+\.swift", call.group(1))))


def diagnostics_problems(root):
    manifest = manifest_diagnostics_sources(root)
    nix = nix_diagnostics_sources(root)
    found = []
    if manifest is None or nix is None:
        return found
    for path in sorted(set(manifest) - set(nix)):
        found.append("%s: the manifest compiles it for %s and wm-build.nix does not name it" % (path, DIAGNOSTICS))
    for path in sorted(set(nix) - set(manifest)):
        found.append("%s: wm-build.nix names it for %s and the manifest does not compile it" % (path, DIAGNOSTICS))
    return found


def imported_modules(root, relative_path):
    base = os.path.join(root, relative_path)
    if not os.path.isdir(base):
        return set()
    found = set()
    for directory, _, names in os.walk(base):
        for name in names:
            if not name.endswith(".swift"):
                continue
            with open(os.path.join(directory, name), encoding="utf-8") as handle:
                text = handle.read()
            for match in IMPORT.finditer(text):
                found.add(match.group(1))
    return found


def swift_directories(root):
    found = []
    base = os.path.join(root, "Sources")
    for directory, _, names in os.walk(base):
        if any(name.endswith(".swift") for name in names):
            found.append(os.path.relpath(directory, root))
    return sorted(found)


def problems(root, rows, modules=None, executables=None):
    if modules is None:
        modules, executables = manifest_modules(root)
    found = []
    in_tree = {row["name"] for row in rows}
    seen = []
    for row in rows:
        name = row["name"]
        seen.append(name)
        module = modules.get(name)
        if module is None:
            found.append("row %s: the manifest has no library target of that name under Sources/" % name)
            continue
        if row["path"] != module["path"]:
            found.append("row %s: the path is %s in the table and %s in the manifest" % (name, row["path"], module["path"]))
        if module["testing"]:
            found.append("target %s: the manifest compiles it for testing; no in-tree module is compiled for testing" % name)
        if sorted(row["depends"]) != module["depends"]:
            found.append("row %s: the in-tree dependencies are %s in the table and %s in the manifest"
                         % (name, " ".join(row["depends"]) or "-", " ".join(module["depends"]) or "-"))
        for dependency in row["depends"]:
            if dependency not in seen:
                found.append("row %s: depends on %s, which is no row above it" % (name, dependency))
        if row.get("empty_flags"):
            found.append("row %s: flags is empty; write - for none" % name)
        for flag in row["flags"]:
            if flag not in FLAGS:
                found.append("row %s: unknown flag %s" % (name, flag))
        if row["when"] not in WHENS:
            found.append("row %s: when is %s, not always or bar" % (name, row["when"]))
        allowed = set(row["depends"]) | {name}
        for imported in sorted(imported_modules(root, row["path"]) & in_tree - allowed):
            found.append("row %s: its files import %s, which is not one of its dependencies" % (name, imported))
    for name in sorted(set(modules) - set(seen)):
        found.append("target %s: a library under Sources/ with no row in the table" % name)
    for directory in swift_directories(root):
        if (directory not in [row["path"] for row in rows]
                and not any(directory.startswith(row["path"] + os.sep) for row in rows)
                and directory not in executables):
            found.append("directory %s: it holds a Swift file and is on no row's path" % directory)
    found += diagnostics_problems(root)
    return found


def check(root):
    rows = read_table(root)
    found = problems(root, rows)
    for line in found:
        print(line)
    if found:
        return 1
    print("target gate: PASS (%d modules: %s)" % (len(rows), ", ".join(r["name"] for r in rows)))
    return 0


SELF_TEST_PACKAGE = """// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "probe",
    targets: [
        .target(name: "WmCore"),
        .target(name: "WmSelfTests", dependencies: ["WmCore"]),
        .executableTarget(
            name: "WmCLI",
            dependencies: ["WmCore"] + ["WmSelfTests"],
            path: "Sources/CLI"
        ),
    ]
)
"""
SELF_TEST_TABLE = "name\tpath\tdepends\tflags\twhen\nWmCore\tSources/WmCore\t-\tpublic\talways\nWmSelfTests\tSources/WmSelfTests\tWmCore\tkit\talways\n"
SELF_TEST_DIAGNOSTICS = """        .executableTarget(
            name: "wm-diagnostics",
            dependencies: ["WmCore"],
            path: "tests",
            exclude: ["WmCoreTests", "probe.swift"]
        ),
"""


def self_test():
    checks = 0
    root = tempfile.mkdtemp(prefix="wm-target-gate-")
    try:
        os.makedirs(os.path.join(root, "tools"))
        os.makedirs(os.path.join(root, "Sources", "WmCore", "Engine"))
        os.makedirs(os.path.join(root, "Sources", "WmSelfTests"))
        os.makedirs(os.path.join(root, "Sources", "CLI"))
        os.makedirs(os.path.join(root, "plugins"))
        with open(os.path.join(root, "Package.swift"), "w", encoding="utf-8") as handle:
            handle.write(SELF_TEST_PACKAGE)
        for name in ("layout.py", "layer-gate.py"):
            shutil.copy(os.path.join(TOOLS, name), os.path.join(root, "tools", name))
        for path in ("Sources/WmCore/Engine/A.swift", "Sources/WmSelfTests/B.swift", "Sources/CLI/main.swift"):
            open(os.path.join(root, path), "w", encoding="utf-8").close()

        def table(text, label, wanted):
            nonlocal checks
            with open(os.path.join(root, "tools", "targets.tsv"), "w", encoding="utf-8") as handle:
                handle.write(text)
            rows = read_table(root)
            found = problems(root, rows)
            checks += 1
            if wanted is None:
                if found:
                    raise SystemExit("target gate: %s has problems: %s" % (label, found))
            elif not any(wanted in line for line in found):
                raise SystemExit("target gate: %s was accepted; its problems are %s" % (label, found))

        table(SELF_TEST_TABLE, "a table that agrees with the manifest", None)
        modules, _ = manifest_modules(root)
        assert sorted(modules) == ["WmCore", "WmSelfTests"] and modules["WmSelfTests"]["depends"] == ["WmCore"], modules
        checks += 1
        if problems(root, read_table(root)):
            raise SystemExit("target gate: a table that agrees with the manifest has problems: %s" % problems(root, read_table(root)))
        table("name\tpath\tdepends\tflags\twhen\nWmCore\tSources/WmCore\t-\tpublic\talways\n",
              "a missing row", "target WmSelfTests: a library under Sources/ with no row")
        table(SELF_TEST_TABLE.replace("Sources/WmSelfTests\tWmCore", "Sources/Kit\tWmCore"),
              "a path that differs", "row WmSelfTests: the path is Sources/Kit")
        table("name\tpath\tdepends\tflags\twhen\nWmCore\tSources/WmCore\t-\tpublic\talways\nWmSelfTests\tSources/WmSelfTests\t-\tkit\talways\n",
              "a dependency the table leaves out", "row WmSelfTests: the in-tree dependencies are -")
        table("name\tpath\tdepends\tflags\twhen\nWmSelfTests\tSources/WmSelfTests\tWmCore\tkit\talways\nWmCore\tSources/WmCore\t-\tpublic\talways\n",
              "a row above its dependency", "row WmSelfTests: depends on WmCore, which is no row above it")
        table("name\tpath\tdepends\tflags\twhen\nWmCore\tSources/WmCore\t-\tpackage\talways\nWmSelfTests\tSources/WmSelfTests\tWmCore\tkit\talways\n",
              "an unknown flag", "row WmCore: unknown flag package")
        table("name\tpath\tdepends\tflags\twhen\nWmCore\tSources/WmCore\t-\tpublic\talways\nWmSelfTests\tSources/WmSelfTests\tWmCore\tkit\tbar2\n",
              "a when the loop does not know", "row WmSelfTests: when is bar2")
        table("name\tpath\tdepends\tflags\twhen\nWmCore\tSources/WmCore\t-\ttesting public\talways\nWmSelfTests\tSources/WmSelfTests\tWmCore\tkit\talways\n",
              "a row flagged testing", "row WmCore: unknown flag testing")
        with open(os.path.join(root, "Package.swift"), "w", encoding="utf-8") as handle:
            handle.write(SELF_TEST_PACKAGE.replace('.target(name: "WmCore"),',
                '.target(name: "WmCore", swiftSettings: [.unsafeFlags(["-enable-testing"])]),'))
        table(SELF_TEST_TABLE, "a manifest that compiles a module for testing",
              "target WmCore: the manifest compiles it for testing")
        with open(os.path.join(root, "Package.swift"), "w", encoding="utf-8") as handle:
            handle.write(SELF_TEST_PACKAGE)
        table("name\tpath\tdepends\tflags\twhen\nWmCore\tSources/WmCore\t-\tpublic\talways\nWmSelfTests\tSources/WmSelfTests\tWmCore\tkit\tbar\n",
              "a row the bar selects", None)
        os.makedirs(os.path.join(root, "Sources", "WmWidgets"))
        open(os.path.join(root, "Sources", "WmWidgets", "C.swift"), "w", encoding="utf-8").close()
        table(SELF_TEST_TABLE, "a directory on no row's path", "directory Sources/WmWidgets: it holds a Swift file")
        shutil.rmtree(os.path.join(root, "Sources", "WmWidgets"))
        table(SELF_TEST_TABLE + "WmBarHost\tSources/CLI/Bar\t-\t-\talways\n",
              "a row without a target", "row WmBarHost: the manifest has no library target of that name")
        table("name\tpath\tdepends\tflags\twhen\nWmCore\tSources/WmCore\t-\t-\talways\nWmSelfTests\tSources/WmSelfTests\tWmCore\tkit\talways\n",
              "a row whose flags are -", None)
        table("name\tpath\tdepends\tflags\twhen\nWmCore\tSources/WmCore\t-\t\talways\nWmSelfTests\tSources/WmSelfTests\tWmCore\tkit\talways\n",
              "a row with an empty flags cell", "row WmCore: flags is empty; write - for none")
        with open(os.path.join(root, "Sources/WmCore/Engine/A.swift"), "w", encoding="utf-8") as handle:
            handle.write("import WmSelfTests\n")
        table(SELF_TEST_TABLE, "a file importing an undeclared in-tree module",
              "row WmCore: its files import WmSelfTests, which is not one of its dependencies")
        open(os.path.join(root, "Sources/WmCore/Engine/A.swift"), "w", encoding="utf-8").close()

        with open(os.path.join(root, "Package.swift"), "w", encoding="utf-8") as handle:
            handle.write(SELF_TEST_PACKAGE.replace("    ]\n)", SELF_TEST_DIAGNOSTICS + "    ]\n)"))
        os.makedirs(os.path.join(root, "tests", "WmCoreTests"))
        for path in ("tests/Main.swift", "tests/WmCoreTests/X.swift", "tests/probe.swift"):
            open(os.path.join(root, path), "w", encoding="utf-8").close()

        def nix(names, label, wanted):
            nonlocal checks
            with open(os.path.join(root, "wm-build.nix"), "w", encoding="utf-8") as handle:
                handle.write("    swiftc -O -module-name WmDiagnostics ''${in_tree[@]} -I modules/plugins \\\n"
                             "      %s \\\n      ''${product_objects[@]} -o wm-diagnostics\n" % " ".join(names))
            found = problems(root, read_table(root))
            checks += 1
            if wanted is None:
                if found:
                    raise SystemExit("target gate: %s has problems: %s" % (label, found))
            elif not any(wanted in line for line in found):
                raise SystemExit("target gate: %s was accepted; its problems are %s" % (label, found))

        nix(["tests/Main.swift"], "a diagnostics list that agrees with the manifest", None)
        open(os.path.join(root, "tests", "BenchNew.swift"), "w", encoding="utf-8").close()
        nix(["tests/Main.swift"], "a file the manifest compiles and wm-build.nix does not name",
            "tests/BenchNew.swift: the manifest compiles it for wm-diagnostics and wm-build.nix does not name it")
        nix(["tests/Main.swift", "tests/BenchNew.swift", "tests/WmCoreTests/X.swift"], "a file the manifest excludes and wm-build.nix names",
            "tests/WmCoreTests/X.swift: wm-build.nix names it for wm-diagnostics and the manifest does not compile it")
        nix(["tests/Main.swift", "tests/BenchNew.swift"], "a diagnostics list that agrees again, an excluded directory and file aside", None)
        nix(["tests/Main.swift", "tests/BenchNew.swift", "tests/probe.swift"], "a file the manifest excludes and wm-build.nix names",
            "tests/probe.swift: wm-build.nix names it for wm-diagnostics and the manifest does not compile it")
    finally:
        shutil.rmtree(root, ignore_errors=True)
    print("SELF-TEST PASSED: %d checks; a table that agrees with the manifest has no problem, a row flagged testing and a "
          "manifest that compiles a module for testing are refused, each disagreement names its row, and the files "
          "wm-build.nix names for wm-diagnostics are the manifest's" % checks)
    return 0


def main():
    parser = argparse.ArgumentParser(description="the nix build's modules are the manifest's")
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--root", default=os.path.dirname(TOOLS))
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    return check(args.root)


if __name__ == "__main__":
    sys.exit(main())
