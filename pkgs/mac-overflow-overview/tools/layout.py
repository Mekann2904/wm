#!/usr/bin/env python3
import os
import sys
import tempfile

USAGE = """layout.py: the one rule that says which unit a Swift file belongs to

Every other tool of the package asks this file; nothing else names a root, a
depth or a prefix. A package holds four kinds of unit. Today a core unit is a
directory directly under Sources/ that is neither SelfTests nor CLI nor a
plugin, and its members are the Swift files directly inside it. The tests unit
is Sources/SelfTests and the cli unit is Sources/CLI, and each holds the Swift
files directly inside it. A plugin is a directory under Sources/ whose name
starts with Plugin, and every Swift file below it belongs to it at any depth.
Any other Swift file is an orphan and belongs to no unit.

  unit(root, path)       (kind, name) or None for an orphan; kind is core, tests, cli or plugin
  units(root)            {kind: [name, ...]} with every kind present and the names sorted
  plugins(root)          {name: directory}, built-ins first and sorted; a name in two roots raises
  plugin_name(module)    the public name of a plugin module
  label(name)            the leaf of a directory path, unmodified
  is_plugin(name)        whether a unit name is a plugin's
  directory(root, path)  the directory of a file's unit; a file outside every unit is placed under the first two components of its path

root is the package root and path a file under it, each absolute or relative to
the current directory as the caller holds them. root None means path is already
relative to the package root.

  --self-test            check the rule on a fixture tree in today's shape

    python3 tools/layout.py --self-test
"""

SOURCES = "Sources"
CORE = SOURCES
TESTS = os.path.join(SOURCES, "SelfTests")
CLI = os.path.join(SOURCES, "CLI")
PLUGIN_ROOTS = (SOURCES,)
PLUGIN_PREFIX = "Plugin"
ROOTS = (SOURCES,)
KIND_CORE, KIND_TESTS, KIND_CLI, KIND_PLUGIN = "core", "tests", "cli", "plugin"
KINDS = (KIND_CORE, KIND_TESTS, KIND_CLI, KIND_PLUGIN)
FIXTURE = {
    "Sources/Model/One.swift": "enum One {}\n",
    "Sources/Model/Deep/Two.swift": "enum Two {}\n",
    "Sources/Stray.swift": "enum Stray {}\n",
    "Sources/SelfTests/Three.swift": "enum Three {}\n",
    "Sources/CLI/main.swift": "print(1)\n",
    "Sources/PluginA/Plugin.swift": "enum PluginA {}\n",
    "Sources/PluginA/Extra/Four.swift": "enum Four {}\n",
}


def label(name):
    return os.path.basename(name.rstrip("/"))


def is_plugin(name):
    return name.startswith(PLUGIN_PREFIX)


def plugin_name(module):
    return module


def relative(root, path):
    if root is None:
        if os.path.isabs(path):
            raise SystemExit("an absolute path needs its package root: %s" % path)
        return os.path.normpath(path)
    return os.path.relpath(path, root)


def member(parts):
    if len(parts) < 3 or not parts[-1].endswith(".swift"):
        return None
    head = os.path.join(parts[0], parts[1])
    if os.path.dirname(head) != CORE:
        return None
    if head == TESTS:
        return (KIND_TESTS, label(TESTS), TESTS) if len(parts) == 3 else None
    if head == CLI:
        return (KIND_CLI, label(CLI), CLI) if len(parts) == 3 else None
    if is_plugin(parts[1]):
        return KIND_PLUGIN, parts[1], head
    return (KIND_CORE, parts[1], head) if len(parts) == 3 else None


def unit(root, path):
    found = member(relative(root, path).split(os.sep))
    return found[:2] if found else None


def directory(root, path):
    parts = relative(root, path).split(os.sep)
    found = member(parts)
    if found:
        return found[2]
    return os.path.join(parts[0], parts[1]) if len(parts) > 2 else parts[0]


def units(root):
    found = {kind: set() for kind in KINDS}
    for base in ROOTS:
        for parent, _, names in os.walk(os.path.join(root, base)):
            for name in names:
                place = unit(root, os.path.join(parent, name))
                if place:
                    found[place[0]].add(place[1])
    return {kind: sorted(names) for kind, names in found.items()}


def plugins(root, roots=None):
    found = {}
    for base in PLUGIN_ROOTS if roots is None else roots:
        for name in sorted(os.listdir(os.path.join(root, base))):
            if not is_plugin(name) or not os.path.isdir(os.path.join(root, base, name)):
                continue
            if name in found:
                raise SystemExit("plugin %s exists as both a built-in and an external source" % name)
            found[name] = os.path.join(base, name)
    return found


def self_test():
    with tempfile.TemporaryDirectory(prefix="layout-probe-") as scratch:
        root = os.path.join(scratch, "layout-fixture")

        def write(name, text):
            path = os.path.join(root, name)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w", encoding="utf-8") as handle:
                handle.write(text)

        def full(name):
            return os.path.join(root, name)

        for name, text in FIXTURE.items():
            write(name, text)
        checks = []

        def outcome(action):
            try:
                return action(), None
            except SystemExit as error:
                return None, str(error)

        def check(name, action, want):
            got, refusal = outcome(action)
            detail = "got %r, want %r" % (got, want) if refusal is None else "refused: %s" % refusal
            checks.append((name, refusal is None and got == want, detail))

        def rejects(name, action, message):
            _got, refusal = outcome(action)
            detail = "accepted" if refusal is None else "got %r, want %r in the message" % (refusal, message)
            checks.append((name, refusal is not None and message in refusal, detail))

        check("a core file is a member of the core unit directly under Sources",
              lambda: unit(root, full("Sources/Model/One.swift")), (KIND_CORE, "Model"))
        check("a test file is a member of the tests unit",
              lambda: unit(root, full("Sources/SelfTests/Three.swift")), (KIND_TESTS, "SelfTests"))
        check("a cli file is a member of the cli unit", lambda: unit(root, full("Sources/CLI/main.swift")), (KIND_CLI, "CLI"))
        check("a plugin's entry file is a member of the plugin",
              lambda: unit(root, full("Sources/PluginA/Plugin.swift")), (KIND_PLUGIN, "PluginA"))
        check("a file below a plugin is a member of the plugin at any depth",
              lambda: unit(root, full("Sources/PluginA/Extra/Four.swift")), (KIND_PLUGIN, "PluginA"))
        check("a Swift file directly under Sources is an orphan", lambda: unit(root, full("Sources/Stray.swift")), None)
        check("a Swift file below a core unit is an orphan", lambda: unit(root, full("Sources/Model/Deep/Two.swift")), None)
        check("a Swift file below the tests unit is an orphan", lambda: unit(None, "Sources/SelfTests/Deep/One.swift"), None)
        check("a Swift file below the cli unit is an orphan", lambda: unit(None, "Sources/CLI/Deep/One.swift"), None)
        check("a file that is not Swift is an orphan", lambda: unit(None, "Sources/Model/Notes.md"), None)
        check("a Swift file outside Sources is an orphan", lambda: unit(None, "tests/OverflowKitTests/Bridge.swift"), None)
        check("a path that climbs out of the package is an orphan", lambda: unit(None, "../Sources/Model/One.swift"), None)
        check("a path relative to the package root is read as written",
              lambda: unit(None, "Sources/PluginA/Extra/Four.swift"), (KIND_PLUGIN, "PluginA"))
        check("a path relative to the package root is normalised",
              lambda: unit(None, "./Sources/Model/One.swift"), (KIND_CORE, "Model"))
        previous = os.getcwd()
        os.chdir(scratch)
        try:
            check("a root and a path held relative to the current directory are located on disk",
                  lambda: unit("layout-fixture", "layout-fixture/Sources/CLI/main.swift"), (KIND_CLI, "CLI"))
            check("a path relative to the current directory and outside the root is an orphan",
                  lambda: unit("layout-fixture", "elsewhere/Sources/Model/One.swift"), None)
        finally:
            os.chdir(previous)
        rejects("an absolute path without its root is refused", lambda: unit(None, full("Sources/Model/One.swift")),
                "an absolute path needs its package root")
        check("units lists every unit of the tree under its kind, sorted", lambda: units(root),
              {KIND_CORE: ["Model"], KIND_TESTS: ["SelfTests"], KIND_CLI: ["CLI"], KIND_PLUGIN: ["PluginA"]})
        check("plugins maps every plugin to its directory", lambda: plugins(root), {"PluginA": "Sources/PluginA"})
        write("Sources/PluginFile", "not a directory\n")
        check("a file with the plugin prefix is not a plugin", lambda: plugins(root), {"PluginA": "Sources/PluginA"})
        for name in ("More/PluginB/Plugin.swift", "More/Plugin0/Plugin.swift", "More/Model/One.swift"):
            write(name, "enum Probe {}\n")

        def both_roots():
            found = plugins(root, (SOURCES, "More"))
            return list(found), list(found.values())

        check("plugins lists the built-in root first and sorts each root", both_roots,
              (["PluginA", "Plugin0", "PluginB"], ["Sources/PluginA", "More/Plugin0", "More/PluginB"]))
        write("More/PluginA/Plugin.swift", "enum Twin {}\n")
        rejects("a plugin name in two roots is refused", lambda: plugins(root, (SOURCES, "More")),
                "plugin PluginA exists as both a built-in and an external source")
        check("label is the leaf of a directory path",
              lambda: [label(name) for name in ("Sources/Engine", "Engine", "Sources/", "a/b/c/d")],
              ["Engine", "Engine", "Sources", "d"])
        check("is_plugin is the prefix rule and nothing else",
              lambda: [is_plugin(name) for name in ("PluginA", "Plugin", "Model", "WallpaperPlugin", "plugin")],
              [True, True, False, False, False])
        check("plugin_name keeps the module name",
              lambda: [plugin_name(name) for name in ("CapsOverlay", "PluginKittyTint")], ["CapsOverlay", "PluginKittyTint"])
        check("directory is the directory of the unit",
              lambda: [directory(root, full("Sources/Model/One.swift")), directory(None, "Sources/SelfTests/Three.swift"),
                       directory(None, "Sources/CLI/main.swift"), directory(None, "Sources/PluginA/Extra/Four.swift")],
              ["Sources/Model", "Sources/SelfTests", "Sources/CLI", "Sources/PluginA"])
        check("directory of a file outside every unit is the first two components of its path",
              lambda: [directory(None, name) for name in (
                  "Sources/Stray.swift", "Sources/Model/Deep/Two.swift", "tests/RuntimeLatencyMonitor.swift",
                  "tests/OverflowKitTests/Bridge.swift", "Main.swift")],
              ["Sources", "Sources/Model", "tests", "tests/OverflowKitTests", "Main.swift"])
        check("the label of a directory is the unit name",
              lambda: [label(directory(None, name)) for name in (
                  "Sources/Engine/Engine.swift", "Sources/PluginCapsOverlay/Overlay.swift", "Sources/Stray.swift")],
              ["Engine", "PluginCapsOverlay", "Sources"])
        failed = [(name, detail) for name, ok, detail in checks if not ok]
        for name, detail in failed:
            print("SELF-TEST FAILED: %s: %s" % (name, detail))
        if failed:
            return 1
        print("SELF-TEST PASSED: %d checks; a core, tests, cli and plugin file is told apart, a plugin owns every Swift file below it, "
              "a stray, a nested and a foreign file is an orphan, units and plugins answer for the fixture and refuse a name in two roots, "
              "label is the leaf, is_plugin is the prefix, plugin_name keeps the module name, and directory names the unit's directory "
              "or the first two components of a file outside every unit" % len(checks))
        return 0


def main():
    if "--self-test" in sys.argv[1:]:
        return self_test()
    print(USAGE, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
