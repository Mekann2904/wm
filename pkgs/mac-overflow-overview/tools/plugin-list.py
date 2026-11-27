#!/usr/bin/env python3
import argparse
import contextlib
import importlib.util
import io
import os
import re
import sys
import tempfile

TOOLS = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location("layout", os.path.join(TOOLS, "layout.py"))
layout = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(layout)

USAGE = """plugin-list.py: keep the plugin selection and its generated files in agreement

The plugin names live in pkgs/mac-overflow-overview.nix as the default of the
`plugins` argument. plugins/ holds one directory per plugin module, and
Package.swift turns every such directory into a target. Sources/CLI/InstalledPlugins.swift
is generated from the selection and committed. A plugin may not take the name
of a core unit or a reserved module name. Every Swift file under plugins/ and
external/ carries no @testable and no @_spi, and names no declaration whose
tools/plugin-api.tsv row has the audience cli (the declaration followed by a dot).

  --plugins "A B"   select these plugins (space or comma separated) instead of the nix default
  --nix FILE        read the default `plugins ? [ ... ]` from this derivation
  --emit-swift      print Sources/CLI/InstalledPlugins.swift for the selection
  --check           exit 1 and name both sides of every disagreement
  --self-test       check the tool on a fixture tree
"""

ENTRY = re.compile(
    r"^public final class Feature\s*:\s*[A-Za-z0-9_, ]*OverflowPlugin[A-Za-z0-9_, ]*\{",
    re.MULTILINE)
IMPORT = re.compile(r"^import\s+([A-Za-z_][A-Za-z0-9_]*)\s*$", re.MULTILINE)
CORE_IMPORTS = ("OverflowKit", "OverflowSelfTests")
NIX_LIST = re.compile(r"\bplugins\s*[?=]\s*\[([^\]]*)\]")
TARGET = re.compile(r"\.(target|executableTarget|testTarget)\s*\(")
TESTS = re.compile(r"extension\s+Feature\s*:\s*[A-Za-z0-9_, ]*PluginSelfTests")
ENTRY_SOURCE = ("public final class Feature: OverflowPlugin {\n"
                   "    public init(context: PluginContext) {}\n    public func start() {}\n}\n")
BANNED = re.compile(r"@\s*(?:testable|_spi)\b")
RECORD = os.path.join("tools", "plugin-api.tsv")
NO_TESTABLE = "a plugin file does not contain @testable or @_spi"


def read(path):
    with open(path, encoding="utf-8") as handle:
        return handle.read()


def nix_names(path):
    match = NIX_LIST.search(read(path))
    if not match:
        raise SystemExit("%s has no `plugins ? [ ... ]` list" % path)
    return re.findall(r'"([^"]+)"', match.group(1))


def names_of(text):
    return [name for name in re.split(r"[\s,]+", text or "") if name]


def validate(names, source):
    for name in names:
        if not re.fullmatch(r"[A-Za-z][A-Za-z0-9_]*", name):
            raise SystemExit("%s names `%s`, which is not a Swift identifier" % (source, name))
    if len(set(names)) != len(names):
        raise SystemExit("%s names a plugin twice: %s" % (source, " ".join(names)))


def plugin_directories(root):
    return sorted(layout.plugins(root))


def plugin_files(root, directory):
    base = os.path.join(root, layout.plugins(root)[directory])
    for directory, _, names in os.walk(base):
        for name in sorted(names):
            if name.endswith(".swift"):
                yield os.path.join(directory, name)


def entry(root, directory):
    place = layout.plugins(root)[directory]
    path = os.path.join(root, place, "Plugin.swift")
    if not os.path.exists(path):
        raise SystemExit("%s has no Plugin.swift; a plugin needs one entry file" % place)
    found = ENTRY.findall(read(path))
    if len(found) != 1:
        raise SystemExit(
            "%s/Plugin.swift must declare exactly one `public final class Feature: OverflowPlugin`"
            % place)


def cli_declarations(root):
    path = os.path.join(root, RECORD)
    if not os.path.exists(path):
        raise SystemExit("%s is missing; run `python3 tools/plugin-api.py --write`" % RECORD)
    found = []
    for line in read(path).splitlines()[1:]:
        cells = line.split("\t")
        declaration = cells[4].split(".")[0] if len(cells) == 6 else None
        if cells[2] == "cli" and declaration not in found:
            found.append(declaration)
    return found


def boundary_problems(root):
    declarations = cli_declarations(root)
    cli = re.compile(r"(?<![A-Za-z0-9_])%s\s*\." % "|".join(re.escape(name) for name in declarations)) if declarations else None
    problems = []
    for base in layout.PLUGIN_ROOTS:
        for parent, directories, names in os.walk(os.path.join(root, base)):
            directories.sort()
            for name in sorted(names):
                if not name.endswith(".swift"):
                    continue
                path = os.path.join(parent, name)
                place = os.path.relpath(path, root)
                for number, line in enumerate(read(path).split("\n"), 1):
                    if BANNED.search(line):
                        problems.append("%s:%d: %s" % (place, number, NO_TESTABLE))
                    found = cli.search(line) if cli else None
                    if found:
                        problems.append("%s:%d: a plugin file does not name %s., a declaration of audience cli"
                                        % (place, number, found.group(0)[:-1].strip()))
    return problems


def has_self_tests(root, directory):
    return any(TESTS.search(read(path)) for path in plugin_files(root, directory))


def composition(root, names):
    types, suites = [], []
    for name in names:
        entry(root, name)
        types.append("        %s.Feature.self" % name)
        if has_self_tests(root, name):
            suites.append("%s.Feature.selfTests" % name)
    lines = ["import %s" % name for name in names]
    lines += ["import OverflowKit", "import OverflowSelfTests", "", "enum InstalledPlugins {"]
    if types:
        lines.append("    static let types: [any OverflowPlugin.Type] = [")
        lines += [line + "," for line in types]
        lines.append("    ]")
    else:
        lines.append("    static let types: [any OverflowPlugin.Type] = []")
    if suites:
        lines.append("    static let selfTestSuites: [SelfTestSuite] =")
        lines.append("        " + " +\n        ".join(suites))
    else:
        lines.append("    static let selfTestSuites: [SelfTestSuite] = []")
    lines.append("}")
    return "\n".join(lines) + "\n"


def committed(root):
    path = os.path.join(root, layout.CLI, "InstalledPlugins.swift")
    if not os.path.exists(path):
        return set()
    return set(IMPORT.findall(read(path))) - set(CORE_IMPORTS)


def target_bodies(root):
    text = read(os.path.join(root, "Package.swift"))
    bodies = {}
    for match in TARGET.finditer(text):
        depth, index = 1, match.end()
        while depth and index < len(text):
            depth += {"(": 1, ")": -1}.get(text[index], 0)
            index += 1
        body = text[match.end():index - 1]
        name = re.search(r"\bname:\s*\"([^\"]+)\"", body)
        if name:
            bodies[name.group(1)] = body
    return text, bodies


def package_globs(root):
    text, bodies = target_bodies(root)
    if 'appendingPathComponent("plugins")' not in text:
        raise SystemExit("Package.swift does not list the plugins/ directory")
    tool = bodies.get("mac-overflow-overview")
    if not tool or not re.search(r"dependencies:\s*\[[^\]]*\]\s*\+\s*plugins", tool):
        raise SystemExit("Package.swift does not make the executable depend on the plugin glob")


def check(root, names, mode, nix):
    problems = []
    directories = plugin_directories(root)
    places = layout.plugins(root)
    core = layout.units(root)[layout.KIND_CORE]
    for directory in directories:
        entry(root, directory)
        if directory in core:
            problems.append("%s is a core unit name" % directory)
        if directory in layout.RESERVED:
            problems.append("%s is a reserved name" % directory)
    missing = [name for name in names if name not in directories]
    for name in missing:
        problems.append("the plugin list names %s but the plugin roots have %s"
                        % (name, ", ".join(directories) or "no plugin directory"))
    if mode == "declared":
        for directory in directories:
            if directory not in names:
                problems.append("%s exists but the plugin list does not name it" % places[directory])
    else:
        known = committed(root)
        for directory in directories:
            if directory not in names and directory not in known:
                problems.append("%s is neither selected nor named by the committed "
                                "Sources/CLI/InstalledPlugins.swift" % places[directory])
    package_globs(root)
    problems += boundary_problems(root)
    expected = composition(root, names) if not missing else ""
    path = os.path.join(root, layout.CLI, "InstalledPlugins.swift")
    actual = read(path) if os.path.exists(path) else ""
    if not missing and (mode == "declared" or set(names) == committed(root)):
        if actual != expected:
            problems.append("Sources/CLI/InstalledPlugins.swift disagrees with the plugin list %s; "
                            "run `python3 tools/plugin-list.py --emit-swift > Sources/CLI/InstalledPlugins.swift`"
                            % (names or "[]"))
    if problems:
        for problem in problems:
            print(problem, file=sys.stderr)
        return 1
    print("plugin list: PASS (%s, %s)" % (", ".join(names) if names else "no plugins", mode))
    return 0


def write(path, text):
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)


def write_fixture(base):
    root = os.path.join(base, "pkgs", "mac-overflow-overview")
    for directory in ["plugins/Alpha", "plugins/Beta", "Sources/OverflowKit/Core", layout.CLI, "tools"]:
        os.makedirs(os.path.join(root, directory), exist_ok=True)
    write(os.path.join(root, layout.CORE, "Core", "One.swift"), "enum One {}\n")
    write(os.path.join(root, "plugins", "Alpha", "Plugin.swift"),
          "import OverflowKit\n\npublic final class Feature: OverflowPlugin {\n"
          "    public init(context: PluginContext) {}\n    public func start() {}\n}\n")
    write(os.path.join(root, "plugins", "Alpha", "SelfTest.swift"),
          "extension Feature: PluginSelfTests {\n    public static var selfTests: [SelfTestSuite] { [] }\n}\n")
    write(os.path.join(root, "plugins", "Beta", "Plugin.swift"),
          "import OverflowKit\n\n" + ENTRY_SOURCE + "\nextension Feature {\n"
          "    static var corner: ParkCorner { ParkCorner.parkingCorner(for: AppDelegate.shared.monitor, monitors: []) }\n}\n")
    write(os.path.join(root, "Package.swift"),
          '// swift-tools-version:5.9\n'
          'import Foundation\nimport PackageDescription\n'
          'let plugins = ((try? FileManager.default.contentsOfDirectory(atPath: packageRoot.appendingPathComponent("plugins").path)) ?? [])\n'
          '    .filter { FileManager.default.isDirectory(atPath: packageRoot.appendingPathComponent("plugins").appendingPathComponent($0).path) }\n'
          '    .sorted()\n'
          'let package = Package(targets: [\n'
          '    .target(name: "OverflowKit", swiftSettings: [.unsafeFlags(["-enable-testing"])]),\n'
          '    .executableTarget(name: "mac-overflow-overview", dependencies: ["OverflowKit"] + plugins, path: "Sources/CLI"),\n'
          '])\n')
    write(os.path.join(base, "pkgs", "mac-overflow-overview.nix"), '{ plugins ? [ "Alpha" "Beta" ] }:\n')
    write(os.path.join(root, RECORD),
          "module\tunit\taudience\tkind\tname\tsignature\n"
          "OverflowKit\tDaemon\tcli\ttype\tApp\tpublic enum App\n"
          "OverflowKit\tDaemon\tcli\tfunc\tApp.runBench\tpublic static func runBench() -> Int32\n"
          "OverflowKit\tContract\tplugin\ttype\tParkCorner\tpublic enum ParkCorner\n")
    return root


def self_test():
    base = tempfile.mkdtemp(prefix="plugin-list-")
    root = write_fixture(base)
    committed_path = os.path.join(root, layout.CLI, "InstalledPlugins.swift")
    write(committed_path, composition(root, ["Alpha", "Beta"]))
    listed = ["Alpha", "Beta"]
    check_list = []

    def outcome(action):
        said = io.StringIO()
        with contextlib.redirect_stderr(said):
            try:
                return action(), None, said.getvalue()
            except SystemExit as error:
                return None, str(error), said.getvalue()

    def plugin(name, root_name="plugins"):
        path = os.path.join(root, root_name, name)
        os.makedirs(path)
        write(os.path.join(path, "Plugin.swift"), ENTRY_SOURCE)
        return path

    def gone(path):
        os.remove(os.path.join(path, "Plugin.swift"))
        os.rmdir(path)

    check_list.append(nix_names(os.path.join(base, "pkgs", "mac-overflow-overview.nix")) == listed)
    check_list.append(check(root, listed, "declared", None) == 0)
    check_list.append("Alpha.Feature.selfTests" in composition(root, listed)
                      and "Beta.Feature.selfTests" not in composition(root, listed))
    check_list.append(composition(root, []) ==
                      "import OverflowKit\nimport OverflowSelfTests\n\nenum InstalledPlugins {\n"
                      "    static let types: [any OverflowPlugin.Type] = []\n"
                      "    static let selfTestSuites: [SelfTestSuite] = []\n}\n")
    check_list.append(check(root, ["Alpha", "Gamma"], "declared", None) == 1)
    check_list.append(check(root, ["Alpha"], "declared", None) == 1)
    extra = plugin("Extra")
    check_list.append(check(root, listed, "declared", None) == 1)
    check_list.append(check(root, listed, "selection", None) == 1)
    gone(extra)
    with open(committed_path, "a", encoding="utf-8") as handle:
        handle.write("\n")
    check_list.append(check(root, listed, "declared", None) == 1)
    write(committed_path, composition(root, listed))
    check_list.append(check(root, ["Alpha"], "selection", None) == 0)
    check_list.append(check(root, [], "selection", None) == 0)
    write(os.path.join(root, "plugins", "Notes"), "not a directory\n")
    check_list.append(check(root, listed, "declared", None) == 0)
    namesake = plugin("Core")
    write(committed_path, composition(root, listed + ["Core"]))
    code, refusal, said = outcome(lambda: check(root, listed + ["Core"], "declared", None))
    gone(namesake)
    check_list.append(code == 1 and refusal is None and said == "Core is a core unit name\n")
    reserved = plugin("OverflowKit")
    write(committed_path, composition(root, listed + ["OverflowKit"]))
    code, refusal, said = outcome(lambda: check(root, listed + ["OverflowKit"], "declared", None))
    gone(reserved)
    write(committed_path, composition(root, listed))
    check_list.append(code == 1 and refusal is None and said == "OverflowKit is a reserved name\n")
    twin = plugin("Beta", "external")
    code, refusal, said = outcome(lambda: check(root, listed, "declared", None))
    gone(twin)
    os.rmdir(os.path.join(root, "external"))
    check_list.append(code is None and refusal == "plugin Beta exists as both a built-in and an external source")
    code, refusal, said = outcome(lambda: validate(["Alpha", "alpha-1"], "--plugins"))
    check_list.append(code is None and refusal == "--plugins names `alpha-1`, which is not a Swift identifier")
    code, refusal, said = outcome(lambda: validate(["Alpha", "Alpha"], "--plugins"))
    check_list.append(code is None and refusal == "--plugins names a plugin twice: Alpha Alpha")
    record = os.path.join(root, RECORD)
    good_record = read(record)
    os.remove(record)
    code, refusal, said = outcome(lambda: check(root, listed, "declared", None))
    write(record, good_record)
    check_list.append(code is None and refusal == "tools/plugin-api.tsv is missing; run `python3 tools/plugin-api.py --write`")
    entry_path = os.path.join(root, "plugins", "Alpha", "Plugin.swift")
    good_entry = read(entry_path)
    write(entry_path, good_entry.replace("import OverflowKit", "@testable import OverflowKit", 1))
    code, refusal, said = outcome(lambda: check(root, listed, "declared", None))
    write(entry_path, good_entry)
    check_list.append(code == 1 and refusal is None and said == "plugins/Alpha/Plugin.swift:1: %s\n" % NO_TESTABLE)
    write(entry_path, good_entry.replace("public func start() {}", "public func start() { _ = App.runBench() }"))
    code, refusal, said = outcome(lambda: check(root, listed, "declared", None))
    write(entry_path, good_entry)
    check_list.append(code == 1 and refusal is None
                      and said == "plugins/Alpha/Plugin.swift:5: a plugin file does not name App., a declaration of audience cli\n")
    external = plugin("Gamma", "external")
    write(os.path.join(external, "Plugin.swift"), "@_spi(Internal) import OverflowKit\n" + ENTRY_SOURCE)
    code, refusal, said = outcome(lambda: boundary_problems(root))
    gone(external)
    os.rmdir(os.path.join(root, "external"))
    check_list.append(code == ["external/Gamma/Plugin.swift:1: %s" % NO_TESTABLE] and refusal is None)
    manifest = os.path.join(root, "Package.swift")
    good = read(manifest)
    write(manifest, good.replace('appendingPathComponent("plugins")', 'appendingPathComponent("Sources")'))
    code, refusal, said = outcome(lambda: check(root, listed, "declared", None))
    write(manifest, good.replace('dependencies: ["OverflowKit"] + plugins', 'dependencies: ["OverflowKit"]'))
    code_tool, refusal_tool, said = outcome(lambda: check(root, listed, "declared", None))
    check_list.append(code is None and refusal == "Package.swift does not list the plugins/ directory"
                     and code_tool is None and refusal_tool == "Package.swift does not make the executable depend on the plugin glob")
    if not all(check_list):
        raise SystemExit("SELF-TEST FAILED: %s" % check_list)
    return "SELF-TEST PASSED: %d checks; the nix default list is read, a missing directory and an " \
           "unlisted directory reject, a hand-edited generated file rejects, a file in the plugin root and a " \
           "core unit are not plugins, a plugin named like a core unit or a reserved module name is refused, " \
           "a name in two roots, a name that is not an identifier and a manifest without plugins/ are refused, " \
           "and a selection may name a subset; a plugin file with @testable, @_spi or a cli-audience declaration "\
           "is refused with its file, line and rule, a missing plugin-api.tsv is refused, and a word that merely "\
           "contains App or a declaration of audience plugin passes" % len(check_list)


def main():
    parser = argparse.ArgumentParser(usage=USAGE)
    parser.add_argument("--plugins", default=None)
    parser.add_argument("--nix")
    parser.add_argument("--emit-swift", action="store_true")
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--root", default=os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    options = parser.parse_args()
    if options.self_test:
        print(self_test())
        return 0
    if options.plugins is not None:
        names = names_of(options.plugins)
        mode = "selection"
        validate(names, "--plugins")
    elif "OVERFLOW_PLUGINS" in os.environ:
        names = names_of(os.environ["OVERFLOW_PLUGINS"])
        mode = "selection"
        validate(names, "OVERFLOW_PLUGINS")
    else:
        nix = options.nix or os.path.join(os.path.dirname(options.root), "mac-overflow-overview.nix")
        names = nix_names(nix)
        mode = "declared"
        validate(names, nix)
    if options.emit_swift:
        sys.stdout.write(composition(options.root, names))
        return 0
    if options.check:
        return check(options.root, names, mode, options.nix)
    print(USAGE, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
