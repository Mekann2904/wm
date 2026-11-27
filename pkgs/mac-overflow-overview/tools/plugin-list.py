#!/usr/bin/env python3
import argparse
import importlib.util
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
`plugins` argument. Sources/Plugin* holds one directory per plugin module, and
Package.swift turns every such directory into a target. Sources/CLI/InstalledPlugins.swift
is generated from the selection and committed.

  --plugins "A B"   select these plugins (space or comma separated) instead of the nix default
  --nix FILE        read the default `plugins ? [ ... ]` from this derivation
  --emit-swift      print Sources/CLI/InstalledPlugins.swift for the selection
  --check           exit 1 and name both sides of every disagreement
  --self-test       check the tool on a fixture tree
"""

ENTRY = re.compile(
    r"^public final class Feature\s*:\s*[A-Za-z0-9_, ]*OverflowPlugin[A-Za-z0-9_, ]*\{",
    re.MULTILINE)
IMPORT = re.compile(r"^import\s+(%s[A-Za-z0-9_]*)\s*$" % layout.PLUGIN_PREFIX, re.MULTILINE)
NIX_LIST = re.compile(r"\bplugins\s*[?=]\s*\[([^\]]*)\]")
TARGET = re.compile(r"\.(target|executableTarget|testTarget)\s*\(")
TESTS = re.compile(r"extension\s+Feature\s*:\s*[A-Za-z0-9_, ]*PluginSelfTests")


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
        if not re.fullmatch(r"[A-Za-z][A-Za-z0-9_]*", name) or not layout.is_plugin(name):
            raise SystemExit("%s names `%s`, which is not a %s* module" % (source, name, layout.PLUGIN_PREFIX))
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
    path = os.path.join(root, layout.plugins(root)[directory], "Plugin.swift")
    if not os.path.exists(path):
        raise SystemExit("Sources/%s has no Plugin.swift; a plugin needs one entry file" % directory)
    found = ENTRY.findall(read(path))
    if len(found) != 1:
        raise SystemExit(
            "Sources/%s/Plugin.swift must declare exactly one `public final class Feature: OverflowPlugin`"
            % directory)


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
    return set(IMPORT.findall(read(path)))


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
    if 'hasPrefix("Plugin")' not in text:
        raise SystemExit("Package.swift does not glob the `Plugin` directory prefix")
    kit = bodies.get("OverflowKit")
    tool = bodies.get("mac-overflow-overview")
    if not kit or not re.search(r"exclude:\s*\[[^\]]*\]\s*\+\s*plugins", kit):
        raise SystemExit("Package.swift does not exclude the plugin glob from OverflowKit")
    if not tool or not re.search(r"dependencies:\s*\[[^\]]*\]\s*\+\s*plugins", tool):
        raise SystemExit("Package.swift does not make the executable depend on the plugin glob")


def check(root, names, mode, nix):
    problems = []
    directories = plugin_directories(root)
    for directory in directories:
        entry(root, directory)
    missing = [name for name in names if name not in directories]
    for name in missing:
        problems.append("the plugin list names %s but Sources/ has %s"
                        % (name, ", ".join(directories) or "no plugin directory"))
    if mode == "declared":
        for directory in directories:
            if directory not in names:
                problems.append("Sources/%s exists but the plugin list does not name it" % directory)
    else:
        known = committed(root)
        for directory in directories:
            if directory not in names and directory not in known:
                problems.append("Sources/%s is neither selected nor named by the committed "
                                "Sources/CLI/InstalledPlugins.swift" % directory)
    package_globs(root)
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


def write_fixture(base):
    root = os.path.join(base, "pkgs", "mac-overflow-overview")
    for directory in ["PluginAlpha", "PluginBeta", "WallpaperPlugin", "CLI"]:
        os.makedirs(os.path.join(root, "Sources", directory), exist_ok=True)
    with open(os.path.join(root, "Sources", "PluginAlpha", "Plugin.swift"), "w", encoding="utf-8") as handle:
        handle.write("import OverflowKit\n\npublic final class Feature: OverflowPlugin {\n"
                     "    public init(context: PluginContext) {}\n    public func start() {}\n}\n")
    with open(os.path.join(root, "Sources", "PluginAlpha", "SelfTest.swift"), "w", encoding="utf-8") as handle:
        handle.write("extension Feature: PluginSelfTests {\n    public static var selfTests: [SelfTestSuite] { [] }\n}\n")
    for directory in ["PluginBeta", "WallpaperPlugin"]:
        with open(os.path.join(root, "Sources", directory, "Plugin.swift"), "w", encoding="utf-8") as handle:
            handle.write("public final class Feature: OverflowPlugin {\n"
                         "    public init(context: PluginContext) {}\n    public func start() {}\n}\n")
    with open(os.path.join(root, "Package.swift"), "w", encoding="utf-8") as handle:
        handle.write('// swift-tools-version:5.9\n'
                     'import Foundation\nimport PackageDescription\n'
                     'let plugins = directories.filter { $0.hasPrefix("Plugin") }.sorted()\n'
                     'let package = Package(targets: [\n'
                     '    .target(name: "OverflowKit", path: "Sources", exclude: ["CLI", "SelfTests"] + plugins),\n'
                     '    .executableTarget(name: "mac-overflow-overview", dependencies: ["OverflowKit"] + plugins, path: "Sources/CLI"),\n'
                     '])\n')
    with open(os.path.join(base, "pkgs", "mac-overflow-overview.nix"), "w", encoding="utf-8") as handle:
        handle.write('{ plugins ? [ "PluginAlpha" "PluginBeta" ] }:\n')
    return root


def self_test():
    base = tempfile.mkdtemp(prefix="plugin-list-")
    root = write_fixture(base)
    committed_path = os.path.join(root, "Sources", "CLI", "InstalledPlugins.swift")
    with open(committed_path, "w", encoding="utf-8") as handle:
        handle.write(composition(root, ["PluginAlpha", "PluginBeta"]))
    check_list = []
    check_list.append(nix_names(os.path.join(base, "pkgs", "mac-overflow-overview.nix"))
                      == ["PluginAlpha", "PluginBeta"])
    check_list.append(check(root, ["PluginAlpha", "PluginBeta"], "declared", None) == 0)
    check_list.append("PluginAlpha.Feature.selfTests" in composition(root, ["PluginAlpha", "PluginBeta"])
                      and "PluginBeta.Feature.selfTests" not in composition(root, ["PluginAlpha", "PluginBeta"]))
    check_list.append(composition(root, []) ==
                      "import OverflowKit\nimport OverflowSelfTests\n\nenum InstalledPlugins {\n"
                      "    static let types: [any OverflowPlugin.Type] = []\n"
                      "    static let selfTestSuites: [SelfTestSuite] = []\n}\n")
    check_list.append(check(root, ["PluginAlpha", "PluginGamma"], "declared", None) == 1)
    check_list.append(check(root, ["PluginAlpha"], "declared", None) == 1)
    os.makedirs(os.path.join(root, "Sources", "PluginExtra"), exist_ok=True)
    with open(os.path.join(root, "Sources", "PluginExtra", "Plugin.swift"), "w", encoding="utf-8") as handle:
        handle.write("public final class Feature: OverflowPlugin {\n"
                     "    public init(context: PluginContext) {}\n    public func start() {}\n}\n")
    check_list.append(check(root, ["PluginAlpha", "PluginBeta"], "declared", None) == 1)
    check_list.append(check(root, ["PluginAlpha", "PluginBeta"], "selection", None) == 1)
    os.remove(os.path.join(root, "Sources", "PluginExtra", "Plugin.swift"))
    os.rmdir(os.path.join(root, "Sources", "PluginExtra"))
    with open(committed_path, "a", encoding="utf-8") as handle:
        handle.write("\n")
    check_list.append(check(root, ["PluginAlpha", "PluginBeta"], "declared", None) == 1)
    with open(committed_path, "w", encoding="utf-8") as handle:
        handle.write(composition(root, ["PluginAlpha", "PluginBeta"]))
    check_list.append(check(root, ["PluginAlpha"], "selection", None) == 0)
    check_list.append(check(root, [], "selection", None) == 0)
    os.makedirs(os.path.join(root, "Sources", "WallpaperPlugin"), exist_ok=True)
    with open(os.path.join(root, "Sources", "WallpaperPlugin", "Plugin.swift"), "w", encoding="utf-8") as handle:
        handle.write("public final class Feature: OverflowPlugin {\n"
                     "    public init(context: PluginContext) {}\n    public func start() {}\n}\n")
    check_list.append(check(root, ["PluginAlpha", "PluginBeta"], "declared", None) == 0)
    if not all(check_list):
        raise SystemExit("SELF-TEST FAILED: %s" % check_list)
    return "SELF-TEST PASSED: %d checks; the nix default list is read, a missing directory and an " \
           "unlisted directory reject, a hand-edited generated file rejects, a directory that does " \
           "not start with Plugin is ignored, and a selection may name a subset" % len(check_list)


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
