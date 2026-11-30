#!/usr/bin/env python3
import os
import re
import sys
import tempfile

USAGE = """layout.py: the one rule that says which unit a Swift file belongs to

Every other tool of the package asks this file; nothing else names a root, a
depth or a prefix. A package holds four kinds of unit. A core unit is a
directory directly under Sources/OverflowKit, and its members are the Swift
files directly inside it. The tests unit is Sources/OverflowSelfTests and holds
the Swift files below it at any depth, as a plugin does (Bar/ holds the suites
of the status-bar host, which a build without plugins subtracts); the cli unit
is Sources/CLI and holds the Swift files directly inside it. A plugin is a
directory directly under plugins/ or external/, and every Swift file below it
belongs to it at any depth. external/ may be absent. Any other Swift file is an
orphan and belongs to no unit.

Two root lists follow. REPO_ROOTS (Sources and plugins) holds the files of this
repository: a tool whose result describes this repository walks it and never
sees external/. ROOTS adds external/, which the nix build fills with the plugin
sources the operator passed in: a tool whose result describes every plugin of a
build walks it.

  unit(root, path)       (kind, name) or None for an orphan; kind is core, tests, cli or plugin
  units(root)            {kind: [name, ...]} with every kind present and the names sorted
  plugins(root)          {name: directory}, built-ins first and sorted; a name in two roots raises
  repo_plugins(root)     {name: directory}, the plugins under this repository's plugin root alone
  plugin_name(module)    the public name of a plugin module in kebab case: CapsOverlay is caps-overlay,
                         HTTPServer is httpserver
  label(name)            the leaf of a directory path, unmodified
  is_plugin(name, root)  whether a unit name is a plugin directory of the package
  directory(root, path)  the directory of a file's unit; a file outside every unit is placed under the first two components of its path

root is the package root and path a file under it, each absolute or relative to
the current directory as the caller holds them. root None means path is already
relative to the package root.

  --self-test            check the rule on a fixture tree in today's shape

    python3 tools/layout.py --self-test
"""

SOURCES = "Sources"
CORE = os.path.join(SOURCES, "OverflowKit")
TESTS = os.path.join(SOURCES, "OverflowSelfTests")
CLI = os.path.join(SOURCES, "CLI")
BUILT_IN_ROOT = "plugins"
EXTERNAL_ROOT = "external"
PLUGIN_ROOTS = (BUILT_IN_ROOT, EXTERNAL_ROOT)
REPO_ROOTS = (SOURCES, BUILT_IN_ROOT)
ROOTS = REPO_ROOTS + (EXTERNAL_ROOT,)
RESERVED = {"OverflowKit", "OverflowSelfTests", "mac-overflow-overview"}
KIND_CORE, KIND_TESTS, KIND_CLI, KIND_PLUGIN = "core", "tests", "cli", "plugin"
KINDS = (KIND_CORE, KIND_TESTS, KIND_CLI, KIND_PLUGIN)
FIXTURE = {
    "Sources/OverflowKit/Model/One.swift": "enum One {}\n",
    "Sources/OverflowKit/Model/Deep/Two.swift": "enum Two {}\n",
    "Sources/OverflowKit/Stray.swift": "enum Stray {}\n",
    "Sources/OverflowSelfTests/Three.swift": "enum Three {}\n",
    "Sources/OverflowSelfTests/Bar/Four.swift": "enum Four {}\n",
    "Sources/CLI/main.swift": "print(1)\n",
    "plugins/Alpha/Plugin.swift": "enum Alpha {}\n",
    "plugins/Alpha/Extra/Four.swift": "enum Four {}\n",
}


def label(name):
    return os.path.basename(name.rstrip("/"))


def is_plugin(name, root):
    return name in plugins(root)


def plugin_name(module):
    return re.sub(r"(?<=[a-z0-9])(?=[A-Z])", "-", module).lower()


def relative(root, path):
    if root is None:
        if os.path.isabs(path):
            raise SystemExit("an absolute path needs its package root: %s" % path)
        return os.path.normpath(path)
    return os.path.relpath(path, root)


def member(parts):
    if len(parts) < 3 or not parts[-1].endswith(".swift"):
        return None
    if parts[0] in PLUGIN_ROOTS:
        return KIND_PLUGIN, parts[1], os.path.join(parts[0], parts[1])
    if parts[0] == SOURCES and parts[1] == label(TESTS):
        return KIND_TESTS, label(TESTS), TESTS
    if len(parts) == 3 and parts[0] == SOURCES and parts[1] == label(CLI):
        return KIND_CLI, label(CLI), CLI
    place = os.path.join(parts[0], parts[1], parts[2])
    if len(parts) == 4 and os.path.dirname(place) == CORE:
        return KIND_CORE, parts[2], place
    return None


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


def plugins(root, roots=PLUGIN_ROOTS):
    found = {}
    for base in roots:
        if not os.path.isdir(os.path.join(root, base)):
            continue
        for name in sorted(os.listdir(os.path.join(root, base))):
            if not os.path.isdir(os.path.join(root, base, name)):
                continue
            if name in found:
                raise SystemExit("plugin %s exists as both a built-in and an external source" % name)
            found[name] = os.path.join(base, name)
    return found


def repo_plugins(root):
    return plugins(root, [base for base in REPO_ROOTS if base in PLUGIN_ROOTS])


def self_test():
    with tempfile.TemporaryDirectory(prefix="layout-probe-") as scratch:
        root = os.path.join(scratch, "layout-fixture")

        def write(name, text):
            path = os.path.join(root, name)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w", encoding="utf-8") as handle:
                handle.write(text)

        def remove(name):
            os.remove(os.path.join(root, name))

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

        check("a core file is a member of the core unit directly under Sources/OverflowKit",
              lambda: unit(root, full("Sources/OverflowKit/Model/One.swift")), (KIND_CORE, "Model"))
        check("a test file is a member of the tests unit",
              lambda: unit(root, full("Sources/OverflowSelfTests/Three.swift")), (KIND_TESTS, "OverflowSelfTests"))
        check("a test file below a subdirectory of the tests unit is a member of the tests unit at any depth",
              lambda: [unit(root, full(name)) for name in ("Sources/OverflowSelfTests/Bar/Four.swift",
                                                           "Sources/OverflowSelfTests/Bar/Deep/Five.swift")],
              [(KIND_TESTS, "OverflowSelfTests")] * 2)
        check("a cli file is a member of the cli unit", lambda: unit(root, full("Sources/CLI/main.swift")), (KIND_CLI, "CLI"))
        check("a plugin's entry file is a member of the plugin",
              lambda: unit(root, full("plugins/Alpha/Plugin.swift")), (KIND_PLUGIN, "Alpha"))
        check("a file below a plugin is a member of the plugin at any depth",
              lambda: unit(root, full("plugins/Alpha/Extra/Four.swift")), (KIND_PLUGIN, "Alpha"))
        check("the roots of this repository are Sources and the built-in plugins, and every root adds external/",
              lambda: (REPO_ROOTS, ROOTS), ((SOURCES, "plugins"), (SOURCES, "plugins", "external")))
        check("a Swift file directly under Sources is an orphan",
              lambda: [unit(None, name) for name in ("Sources/Stray.swift", "Sources/Engine/Engine.swift")], [None, None])
        check("a Swift file directly under Sources/OverflowKit is an orphan",
              lambda: unit(root, full("Sources/OverflowKit/Stray.swift")), None)
        check("a Swift file below a core unit is an orphan",
              lambda: unit(root, full("Sources/OverflowKit/Model/Deep/Two.swift")), None)
        check("a Swift file below the cli unit is an orphan", lambda: unit(None, "Sources/CLI/Deep/One.swift"), None)
        check("a Swift file directly under a plugin root is an orphan",
              lambda: [unit(None, name) for name in ("plugins/Loose.swift", "external/Loose.swift")], [None, None])
        check("a file that is not Swift is an orphan", lambda: unit(None, "Sources/OverflowKit/Model/Notes.md"), None)
        check("a Swift file outside the roots is an orphan", lambda: unit(None, "tests/OverflowKitTests/Bridge.swift"), None)
        check("a path that climbs out of the package is an orphan", lambda: unit(None, "../Sources/OverflowKit/Model/One.swift"), None)
        check("a path relative to the package root is read as written",
              lambda: unit(None, "plugins/Alpha/Extra/Four.swift"), (KIND_PLUGIN, "Alpha"))
        check("a path relative to the package root is normalised",
              lambda: unit(None, "./Sources/OverflowKit/Model/One.swift"), (KIND_CORE, "Model"))
        previous = os.getcwd()
        os.chdir(scratch)
        try:
            check("a root and a path held relative to the current directory are located on disk",
                  lambda: unit("layout-fixture", "layout-fixture/Sources/CLI/main.swift"), (KIND_CLI, "CLI"))
            check("a path relative to the current directory and outside the root is an orphan",
                  lambda: unit("layout-fixture", "elsewhere/Sources/OverflowKit/Model/One.swift"), None)
        finally:
            os.chdir(previous)
        rejects("an absolute path without its root is refused", lambda: unit(None, full("Sources/OverflowKit/Model/One.swift")),
                "an absolute path needs its package root")
        check("units lists every unit of the tree under its kind, sorted", lambda: units(root),
              {KIND_CORE: ["Model"], KIND_TESTS: ["OverflowSelfTests"], KIND_CLI: ["CLI"], KIND_PLUGIN: ["Alpha"]})
        check("a missing plugin root contributes no plugin", lambda: plugins(root), {"Alpha": "plugins/Alpha"})
        write("plugins/AFile", "not a directory\n")
        check("a file in a plugin root is not a plugin", lambda: plugins(root), {"Alpha": "plugins/Alpha"})
        for name in ("external/Beta/Plugin.swift", "external/Gamma/Extra/Five.swift", "external/Delta/Notes.md"):
            write(name, "enum Probe {}\n")
        check("an external plugin's entry file is a member of the plugin",
              lambda: unit(root, full("external/Beta/Plugin.swift")), (KIND_PLUGIN, "Beta"))
        check("a file below an external plugin is a member of the plugin at any depth",
              lambda: unit(root, full("external/Gamma/Extra/Five.swift")), (KIND_PLUGIN, "Gamma"))
        check("plugins lists the built-in root first and sorts each root", lambda: list(plugins(root).items()),
              [("Alpha", "plugins/Alpha"), ("Beta", "external/Beta"), ("Delta", "external/Delta"), ("Gamma", "external/Gamma")])
        check("repo_plugins lists this repository's plugins while external/ holds more beside them",
              lambda: (repo_plugins(root), plugins(root, (EXTERNAL_ROOT,))),
              ({"Alpha": "plugins/Alpha"}, {"Beta": "external/Beta", "Delta": "external/Delta", "Gamma": "external/Gamma"}))
        check("units lists the plugins of both roots, a directory without a Swift file among the units of none",
              lambda: (units(root)[KIND_PLUGIN], units(root)[KIND_CORE]),
              (["Alpha", "Beta", "Gamma"], ["Model"]))
        write("external/Alpha/Plugin.swift", "enum Twin {}\n")
        rejects("a plugin name in two roots is refused", lambda: plugins(root),
                "plugin Alpha exists as both a built-in and an external source")
        check("a name in two roots does not reach repo_plugins", lambda: repo_plugins(root), {"Alpha": "plugins/Alpha"})
        remove("external/Alpha/Plugin.swift")
        os.rmdir(os.path.join(root, "external", "Alpha"))
        write("external/Model/Plugin.swift", "enum Namesake {}\n")
        check("a plugin named like a core unit is listed under both kinds and left to plugin-list.py",
              lambda: (units(root)[KIND_CORE], units(root)[KIND_PLUGIN], plugins(root)["Model"]),
              (["Model"], ["Alpha", "Beta", "Gamma", "Model"], "external/Model"))
        remove("external/Model/Plugin.swift")
        os.rmdir(os.path.join(root, "external", "Model"))
        check("label is the leaf of a directory path",
              lambda: [label(name) for name in ("Sources/OverflowKit/Engine", "Engine", "Sources/", "a/b/c/d")],
              ["Engine", "Engine", "Sources", "d"])
        check("is_plugin answers from the directories of the two roots",
              lambda: [is_plugin(name, root) for name in ("Alpha", "Beta", "Plugin", "Model", "AFile", "plugin")],
              [True, True, False, False, False, False])
        check("the reserved names are the module names a plugin may not take",
              lambda: [name in RESERVED for name in ("OverflowKit", "OverflowSelfTests", "mac-overflow-overview", "CapsOverlay")],
              [True, True, True, False])
        check("plugin_name puts a hyphen before an uppercase letter that follows a lowercase letter or a digit, "
              "then lowercases everything",
              lambda: [plugin_name(name) for name in ("CapsOverlay", "KittyTint", "Wallpaper", "Tabs2", "HTTPServer", "Tabs2X")],
              ["caps-overlay", "kitty-tint", "wallpaper", "tabs2", "httpserver", "tabs2-x"])
        check("directory is the directory of the unit",
              lambda: [directory(root, full("Sources/OverflowKit/Model/One.swift")),
                       directory(None, "Sources/OverflowSelfTests/Three.swift"), directory(None, "Sources/OverflowSelfTests/Bar/Four.swift"),
                       directory(None, "Sources/CLI/main.swift"),
                       directory(None, "plugins/Alpha/Extra/Four.swift"), directory(None, "external/Beta/Plugin.swift")],
              ["Sources/OverflowKit/Model", "Sources/OverflowSelfTests", "Sources/OverflowSelfTests", "Sources/CLI",
               "plugins/Alpha", "external/Beta"])
        check("directory of a file outside every unit is the first two components of its path",
              lambda: [directory(None, name) for name in (
                  "Sources/Stray.swift", "Sources/OverflowKit/Stray.swift", "Sources/OverflowKit/Model/Deep/Two.swift",
                  "plugins/Loose.swift", "tests/RuntimeLatencyMonitor.swift", "tests/OverflowKitTests/Bridge.swift", "Main.swift")],
              ["Sources", "Sources/OverflowKit", "Sources/OverflowKit", "plugins", "tests", "tests/OverflowKitTests", "Main.swift"])
        check("the label of a directory is the unit name",
              lambda: [label(directory(None, name)) for name in (
                  "Sources/OverflowKit/Engine/Engine.swift", "plugins/CapsOverlay/Overlay.swift", "Sources/Stray.swift")],
              ["Engine", "CapsOverlay", "Sources"])
        failed = [(name, detail) for name, ok, detail in checks if not ok]
        for name, detail in failed:
            print("SELF-TEST FAILED: %s: %s" % (name, detail))
        if failed:
            return 1
        print("SELF-TEST PASSED: %d checks; a core, tests, cli and plugin file is told apart, a plugin owns every Swift file below it "
              "and so does the tests unit, a stray, a nested core or cli and a foreign file is an orphan, the roots of this repository "
              "and every root are two lists, "
              "units and plugins answer for the fixture, a missing root adds nothing "
              "and a name in two roots is refused, an external plugin owns every Swift file below it and stays out of "
              "repo_plugins, a plugin named like a core unit is left to plugin-list.py, "
              "label is the leaf, is_plugin answers from the two roots, plugin_name derives the kebab-case name, "
              "and directory names the unit's directory or the first two components of a file outside every unit" % len(checks))
        return 0


def main():
    if "--self-test" in sys.argv:
        return self_test()
    print(USAGE, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
