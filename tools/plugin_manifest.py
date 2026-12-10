#!/usr/bin/env python3
"""The manifest of a plugin and the membership of its files.

A plugin is a directory. Its product sources are the Swift files outside `Tests/`,
its suite is the Swift files under `Tests/`, its resources live in `Assets/` and
its integrations in `integrations/`. `plugin.json` names the entry type of each
half, and the frameworks the plugin needs:

    {"entry": {"daemon": "Feature", "bar": null}, "frameworks": []}

The generated composition root names the entry types in a typed position, so the
compiler checks the declaration against the real conformance. A plugin without
`Tests/` has no suite: it builds alone and the diagnostics binary lists none of
its suites. A directory without `plugin.json` is not read: the check names the
file and the place that documents the move.

    python3 tools/plugin_manifest.py --product DIR     one path per line
    python3 tools/plugin_manifest.py --suite DIR       one path per line
    python3 tools/plugin_manifest.py --frameworks DIR  one name per line
    python3 tools/plugin_manifest.py --lists DIR OUT   the three lists as OUT.product, OUT.suite, OUT.frameworks
    python3 tools/plugin_manifest.py --self-test
"""
from __future__ import annotations

import json
import os
import re
import shutil
import sys
import tempfile

MANIFEST = "plugin.json"
SUITE_DIRECTORY = "Tests"
KEYS = ("entry", "frameworks")
IDENTIFIER = re.compile(r"[A-Za-z_][A-Za-z0-9_]*$")
FRAMEWORK = re.compile(r"[A-Za-z0-9_.+-]+$")
MISSING = ("%s has no %s; a plugin names the entry type of each half and its frameworks there "
           "(docs/development.md, Writing a plugin)")


def place(directory, *parts):
    """`directory` as the check names it: its root and name, as under the repository (`plugins/Alpha`)."""
    directory = os.path.normpath(directory)
    return os.path.join(os.path.basename(os.path.dirname(directory)), os.path.basename(directory), *parts)


def read(path):
    with open(path, encoding="utf-8") as source:
        return source.read()


def swift_files(base):
    """Every Swift file under `base`, sorted by path."""
    found = []
    for directory, _, names in os.walk(base):
        found += [os.path.join(directory, name) for name in names if name.endswith(".swift")]
    return sorted(found)


def manifest(directory):
    """The manifest of `directory`: {"daemon": type or None, "bar": type or None, "frameworks": [names]}."""
    path = os.path.join(directory, MANIFEST)
    label = place(directory, MANIFEST)
    if not os.path.exists(path):
        raise SystemExit(MISSING % (place(directory), MANIFEST))
    try:
        with open(path, encoding="utf-8") as source:
            document = json.load(source)
    except ValueError as error:
        raise SystemExit("%s is not JSON: %s" % (label, error))
    if not isinstance(document, dict):
        raise SystemExit("%s is not a JSON object" % label)
    unknown = sorted(set(document) - set(KEYS))
    if unknown:
        raise SystemExit("%s names %s; a manifest holds %s and nothing else" % (label, ", ".join(unknown), " and ".join(KEYS)))
    entry = document.get("entry", {})
    if not isinstance(entry, dict) or set(entry) - {"daemon", "bar"}:
        raise SystemExit("%s: entry is an object of `daemon` and `bar`, each a type name or null" % label)
    for half, value in entry.items():
        if value is not None and (not isinstance(value, str) or not IDENTIFIER.match(value)):
            raise SystemExit("%s: entry.%s is %r; it is a type name or null" % (label, half, value))
    if entry.get("daemon") is None and entry.get("bar") is None:
        raise SystemExit("%s: entry declares no half; a plugin has a daemon half, a bar half or both" % label)
    frameworks = document.get("frameworks", [])
    if not isinstance(frameworks, list) or any(not isinstance(name, str) or not FRAMEWORK.match(name) for name in frameworks):
        raise SystemExit("%s: frameworks is a list of framework names" % label)
    return {
        "daemon": entry.get("daemon"),
        "bar": entry.get("bar"),
        "frameworks": list(frameworks),
    }


def suite_files(directory):
    """The suite of `directory`: the Swift files under Tests/."""
    suite = os.path.join(directory, SUITE_DIRECTORY)
    if not os.path.isdir(suite):
        return []
    files = swift_files(suite)
    if not files:
        raise SystemExit("%s holds no Swift file; remove the directory or add the suite" % place(directory, SUITE_DIRECTORY))
    return files


def in_suite(directory, path):
    relative = os.path.relpath(path, directory)
    return relative == SUITE_DIRECTORY or relative.startswith(SUITE_DIRECTORY + os.sep)


def product_files(directory):
    """The product sources of `directory`: every Swift file outside Tests/."""
    return [path for path in swift_files(directory) if not in_suite(directory, path)]


def has_suite(directory):
    return bool(suite_files(directory))


def entry(directory):
    """(daemon, bar): the entry type name of each half, or None for a half the plugin does not have."""
    declared = manifest(directory)
    return declared["daemon"], declared["bar"]


def frameworks(directory):
    return manifest(directory)["frameworks"]


def self_test():
    checks = []

    def check(name, holds):
        checks.append(holds)
        if not holds:
            print("plugin manifest: FAIL %s" % name)

    def refuses(action):
        try:
            action()
        except SystemExit as error:
            return str(error)
        return ""

    base = tempfile.mkdtemp(prefix="plugin-manifest-")
    try:
        new = os.path.join(base, "New")
        os.makedirs(os.path.join(new, SUITE_DIRECTORY))

        def write(name, text):
            path = os.path.join(new, name)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w", encoding="utf-8") as source:
                source.write(text)

        def manifest_of(document):
            with open(os.path.join(new, MANIFEST), "w", encoding="utf-8") as source:
                json.dump(document, source)
            return manifest(new)

        for name, text in [("Plugin.swift", "public final class Feature: WmPlugin {}\n"),
                           ("Other.swift", "// product\n"),
                           (SUITE_DIRECTORY + "/SelfTestNew.swift", "extension Feature: PluginSelfTests {}\n"),
                           (SUITE_DIRECTORY + "/BenchNew.swift", "// a bench\n")]:
            write(name, text)
        check("a directory without plugin.json is refused with the file and the place that documents the move",
              "New has no plugin.json" in refuses(lambda: manifest(new))
              and "(docs/development.md, Writing a plugin)" in refuses(lambda: manifest(new)))

        manifest_of({"entry": {"daemon": "Feature", "bar": None}, "frameworks": []})
        check("product files are the Swift files outside Tests/",
              [os.path.basename(p) for p in product_files(new)] == ["Other.swift", "Plugin.swift"])
        check("suite files are the Swift files under Tests/",
              [os.path.basename(p) for p in suite_files(new)] == ["BenchNew.swift", "SelfTestNew.swift"])
        check("the entry comes from the manifest, not from the text", entry(new) == ("Feature", None))
        check("frameworks come from the manifest", frameworks(new) == [])
        check("an unknown key is refused by name, as a path under the plugin's root",
              "/New/plugin.json names legacy" in refuses(lambda: manifest_of({"entry": {}, "legacy": 1})))
        check("a manifest with no half is refused", "declares no half" in refuses(lambda: manifest_of({"entry": {"daemon": None, "bar": None}})))
        check("an entry that is not a type name is refused", "entry.daemon is" in refuses(lambda: manifest_of({"entry": {"daemon": "Not A Type", "bar": None}})))
        check("a framework name with a space is refused", "frameworks is a list" in refuses(
            lambda: manifest_of({"entry": {"daemon": "Feature"}, "frameworks": ["Core Image"]})))
        check("a file that is not JSON is refused", "is not JSON" in refuses(lambda: write(MANIFEST, "{") or manifest(new)))
        manifest_of({"entry": {"daemon": "Main", "bar": "Strip"}, "frameworks": ["CoreImage"]})
        check("the entry type names are the manifest's, both halves and a framework are read",
              entry(new) == ("Main", "Strip") and frameworks(new) == ["CoreImage"])
        manifest_of({"entry": {"daemon": "Feature", "bar": None}, "frameworks": []})
        with open(os.path.join(new, SUITE_DIRECTORY, "SelfTestNew.swift"), "w", encoding="utf-8") as source:
            source.write("// a comment, not a conformance\n")
        check("a comment in a suite file changes nothing", [os.path.basename(p) for p in suite_files(new)] == ["BenchNew.swift", "SelfTestNew.swift"])
        os.remove(os.path.join(new, SUITE_DIRECTORY, "SelfTestNew.swift"))
        os.remove(os.path.join(new, SUITE_DIRECTORY, "BenchNew.swift"))
        check("an empty Tests/ directory is refused", "holds no Swift file" in refuses(lambda: suite_files(new)))
        os.rmdir(os.path.join(new, SUITE_DIRECTORY))
        with open(os.path.join(new, "SelfTestNew.swift"), "w", encoding="utf-8") as source:
            source.write("// PluginSelfTests in a comment moves nothing\n")
        check("a plugin without Tests/ has no suite and builds alone, whatever a file says",
              suite_files(new) == [] and has_suite(new) is False
              and sorted(os.path.basename(p) for p in product_files(new)) == ["Other.swift", "Plugin.swift", "SelfTestNew.swift"])
        bar_only = os.path.join(base, "Clock")
        os.makedirs(bar_only)
        with open(os.path.join(bar_only, MANIFEST), "w", encoding="utf-8") as source:
            json.dump({"entry": {"daemon": None, "bar": "Feature"}}, source)
        check("a bar-only plugin is read", entry(bar_only) == (None, "Feature"))
        spaced = os.path.join(base, "With Space")
        os.makedirs(spaced)
        with open(os.path.join(spaced, "A File.swift"), "w", encoding="utf-8") as source:
            source.write("// x\n")
        with open(os.path.join(spaced, MANIFEST), "w", encoding="utf-8") as source:
            json.dump({"entry": {"daemon": "Feature"}}, source)
        check("a path with a space is one path", [os.path.basename(p) for p in product_files(spaced)] == ["A File.swift"])
        out = os.path.join(base, "lists")
        main(["--lists", spaced, out])
        with open(out + ".product", encoding="utf-8") as source:
            listed = source.read().split("\n")
        with open(out + ".suite", encoding="utf-8") as source:
            no_suite = source.read()
        with open(out + ".frameworks", encoding="utf-8") as source:
            no_framework = source.read()
        check("--lists writes the three lists for mapfile, a path with a space on one line",
              listed == [os.path.join(spaced, "A File.swift"), ""] and no_suite == "" and no_framework == "")
    finally:
        shutil.rmtree(base, ignore_errors=True)
    failed = checks.count(False)
    print("plugin manifest: %s (%d checks)" % ("PASS" if not failed else "FAIL", len(checks)))
    return 1 if failed else 0


def main(arguments):
    if arguments[:1] == ["--self-test"]:
        return self_test()
    if len(arguments) == 3 and arguments[0] == "--lists":
        directory, out = arguments[1:]
        if not os.path.isdir(directory):
            raise SystemExit("plugin manifest: %s is not a directory" % directory)
        # One path per line in a file each, so that a shell reads them with mapfile and a path with
        # a space stays one path.
        for suffix, listed in (("product", product_files), ("suite", suite_files), ("frameworks", frameworks)):
            with open("%s.%s" % (out, suffix), "w", encoding="utf-8") as target:
                for line in listed(directory):
                    target.write(line + "\n")
        return 0
    if len(arguments) != 2 or arguments[0] not in ("--product", "--suite", "--frameworks"):
        print(__doc__, file=sys.stderr)
        return 2
    option, directory = arguments
    if not os.path.isdir(directory):
        raise SystemExit("plugin manifest: %s is not a directory" % directory)
    lines = {"--product": product_files, "--suite": suite_files, "--frameworks": frameworks}[option](directory)
    for line in lines:
        print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
