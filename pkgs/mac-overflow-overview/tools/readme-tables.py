#!/usr/bin/env python3
from __future__ import annotations

import argparse
import importlib.util
import os
import re
import shutil
import sys
import tempfile

USAGE = """Keep the README file table and its generated blocks in step with the tree.

The structure table of README.md names one or more files per row, as backticked
paths that start with the name of the file's unit: Engine/Engine.swift for a
core unit, OverflowSelfTests/SelfTest.swift for the tests unit and
CapsOverlay/Plugin.swift for a plugin; a row of tests/ names a file of
tests/. --check fails when a file of a
unit or of tests/ is missing from the table, when a listed file does not
exist, when the counts block disagrees with the tree, or when the configuration
table disagrees with the keys of Sources/OverflowKit/Support/Config.swift and
of the PluginSettings accessor calls under plugins/.
The tree is this repository's: Sources/, plugins/ and the Swift files directly
under tests/ (layout.REPO_ROOTS). external/, where the nix build copies the
plugin sources the operator passed in, is not read, so the tables do not change
with an external plugin in the tree.

Two blocks are generated. The counts block lists each unit with its rank
in the layer order of tools/layer-gate.py and its number of files. The
configuration table lists every key with the fields its key table entry
writes, or the plugin settings property a plugin's accessor call is assigned
to, and the number of product files that read those fields; --write fills it
from tools/config-usage.py output (--config DIR) and --list KEY prints the
files of one key. --check compares only the key names with Config.swift and
the accessor calls, so it runs in the nix sandbox where xref cannot.

    python3 tools/readme-tables.py [--check | --write --config DIR | --list KEY] [--package DIR] [--self-test]"""

TOOLS = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location("layout", os.path.join(TOOLS, "layout.py"))
layout = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(layout)
TABLE_HEADER = "| ファイル | 役割 |"
COUNT_OPEN, COUNT_CLOSE = "<!-- sources-counts -->", "<!-- /sources-counts -->"
KEY_OPEN, KEY_CLOSE = "<!-- config-keys -->", "<!-- /config-keys -->"
KEY_HEADER = "| キー | フィールド | 読む製品ファイル数 |"
PATH = re.compile(r"`([^`]+\.swift)`")


def tool(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), os.path.join(TOOLS, name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def source_files(root):
    files = {}
    for base in layout.REPO_ROOTS:
        for directory, _, names in os.walk(os.path.join(root, base)):
            for name in names:
                if not name.endswith(".swift"):
                    continue
                path = os.path.join(directory, name)
                place = layout.unit(root, path)
                if place is None:
                    raise SystemExit("%s is an orphan: no core, tests, cli or plugin unit holds it" % os.path.relpath(path, root))
                files[place[1] + "/" + os.path.relpath(path, os.path.join(root, layout.directory(root, path)))] = "sources"
    tests = os.path.join(root, "tests")
    if os.path.isdir(tests):
        for name in sorted(os.listdir(tests)):
            if name.endswith(".swift"):
                files["tests/" + name] = "tests"
    return files


def unit_of(root, path):
    return path.split("/")[0]


def structure(text, root):
    files = source_files(root)
    lines = text.split("\n")
    start = next((index for index, line in enumerate(lines) if line.strip() == TABLE_HEADER), None)
    if start is None:
        raise SystemExit("README.md has no structure table")
    listed, index = [], start + 1
    while index < len(lines) and lines[index].startswith("|"):
        row = lines[index]
        if not re.match(r"^\|\s*-+", row):
            for path in PATH.findall(row.split("|")[1]):
                listed.append(path)
        index += 1
    missing = sorted(set(files) - set(listed))
    stale = sorted({path for path in listed if path not in files})
    repeated = sorted({path for path in listed if listed.count(path) > 1})
    return files, missing, stale, repeated


def counts(files, root):
    order = tool("layer-gate")
    names = sorted({unit_of(root, path) for path, kind in files.items() if kind == "sources"})
    rank = order.rank_of(order.expand_layers(order.LAYERS, order.plugin_directories(root, names)))
    lines = [COUNT_OPEN, "| ディレクトリ | 層 | ファイル数 |", "|---|---|---|"]
    directories = {}
    for path, kind in files.items():
        if kind == "sources":
            name = unit_of(root, path)
            directories[name] = directories.get(name, 0) + 1
    for name in sorted(directories, key=lambda n: (rank.get(n, 99), n)):
        lines.append("| `%s/` | %d | %d |" % (name, rank.get(name, 0) + 1, directories[name]))
    tests = sum(1 for kind in files.values() if kind == "tests")
    lines.append("| `tests/` | - | %d |" % tests)
    lines.append(COUNT_CLOSE)
    return "\n".join(lines)


def key_cases(root):
    usage = tool("config-usage")
    with open(os.path.join(root, layout.CORE, "Support", "Config.swift"), encoding="utf-8") as handle:
        cases = usage.config_cases(handle.read()) + usage.plugin_cases(root)
    keys = []
    for names, fields, *_rest in cases:
        for section, key in names:
            name = ".".join(part for part in (section, "" if key is None else key) if part)
            keys.append(name + ("*" if key is None else ""))
    return sorted(set(keys)), cases


def usage_rows(directory):
    path = os.path.join(directory, "config-usage.tsv")
    if not os.path.exists(path):
        raise SystemExit("%s has no config-usage.tsv; run tools/config-usage.py --out there" % directory)
    with open(path, encoding="utf-8") as handle:
        header = handle.readline().rstrip("\n").split("\t")
        rows = [dict(zip(header, line.rstrip("\n").split("\t"))) for line in handle]
    merged = {}
    for row in rows:
        key = row["key"] + ("*" if row["wildcard"] else "")
        entry = merged.setdefault(key, {"fields": [], "files": set()})
        if row["field"] and row["declared_in"] != "?" and row["field"] not in entry["fields"]:
            entry["fields"].append(row["field"])
        entry["files"] |= {name for name in row["used_by_product"].split(",") if name}
    return merged


def key_block(merged):
    lines = [KEY_OPEN, KEY_HEADER, "|---|---|---|"]
    for key in sorted(merged, key=lambda name: (name.startswith("visible-columns"), name)):
        entry = merged[key]
        fields = ", ".join("`%s`" % name for name in entry["fields"]) or "(なし)"
        lines.append("| `%s` | %s | %d |" % (key, fields, len(entry["files"])))
    lines.append(KEY_CLOSE)
    return "\n".join(lines)


def block_files(text, open_marker, close_marker):
    start = text.index(open_marker)
    end = text.index(close_marker, start)
    return start, end + len(close_marker)


def replace_block(text, open_marker, close_marker, block):
    start, end = block_files(text, open_marker, close_marker)
    return text[:start] + block + text[end:]


def table_keys(text):
    start = text.index(KEY_OPEN)
    end = text.index(KEY_CLOSE, start)
    keys = []
    for line in text[start:end].split("\n"):
        cells = line.split("|")
        if len(cells) > 2:
            found = re.fullmatch(r"`([^`*]+)(\*?)`", cells[1].strip())
            if found:
                keys.append(found.group(1) + found.group(2))
    return sorted(keys)


def check(root, readme):
    with open(readme, encoding="utf-8") as handle:
        text = handle.read()
    problems = []
    files, missing, stale, repeated = structure(text, root)
    if missing:
        problems.append("files of the tree that the structure table does not list: %s" % ", ".join(missing))
    if stale:
        problems.append("paths of the structure table that no file has: %s" % ", ".join(stale))
    if repeated:
        problems.append("paths of the structure table that appear twice: %s" % ", ".join(repeated))
    if COUNT_OPEN not in text or COUNT_CLOSE not in text:
        problems.append("README.md has no %s block" % COUNT_OPEN)
    else:
        generated = counts(files, root)
        start, end = block_files(text, COUNT_OPEN, COUNT_CLOSE)
        if text[start:end] != generated:
            problems.append("the counts block differs from the tree; run --write")
    if KEY_OPEN not in text or KEY_CLOSE not in text:
        problems.append("README.md has no %s block" % KEY_OPEN)
    else:
        documented = table_keys(text)
        known, _cases = key_cases(root)
        if documented != known:
            problems.append("configuration table and Config.swift disagree: only in README %s, only in Config.swift %s" % (
                sorted(set(documented) - set(known)), sorted(set(known) - set(documented))))
    print("structure table: %d files of the tree, %d missing, %d stale, %d twice" % (
        len(files), len(missing), len(stale), len(repeated)))
    print("counts block: %s" % ("matches the tree" if not any("counts block" in p for p in problems) else "out of date"))
    print("configuration table: %d keys" % (len(table_keys(text)) if KEY_OPEN in text else 0))
    if problems:
        for problem in problems:
            print("FAIL " + problem)
        return 1
    print("README tables: PASS")
    return 0


def write(root, readme, config):
    with open(readme, encoding="utf-8") as handle:
        text = handle.read()
    files = source_files(root)
    text = replace_block(text, COUNT_OPEN, COUNT_CLOSE, counts(files, root))
    text = replace_block(text, KEY_OPEN, KEY_CLOSE, key_block(usage_rows(config)))
    with open(readme, "w", encoding="utf-8") as handle:
        handle.write(text)
    print("wrote the counts block (%d directories) and the configuration table (%d keys)" % (
        len({path.split("/")[0] for path, kind in files.items() if kind == "sources"}),
        len(usage_rows(config))))
    return 0


def listing(root, config, key):
    merged = usage_rows(config)
    if key not in merged:
        print("no key %s; keys are %s" % (key, ", ".join(sorted(merged))))
        return 1
    print("%s: %s" % (key, ", ".join(merged[key]["fields"]) or "(no field)"))
    for name in sorted(merged[key]["files"]):
        print("  " + name)
    return 0


FIXTURE_README = """# probe

| ファイル | 役割 |
|---|---|
| `Low/One.swift` | one |
| `Low/Two.swift` / `Low/TwoMore.swift` | two |
| `Support/Config.swift` | config |
| `CLI/main.swift` | entry |
| `OverflowSelfTests/ProbeTests.swift` | tests unit |
| `Alpha/Plugin.swift` / `Alpha/Deep/Extra.swift` | plugin |
| `tests/Probe.swift` | tests |

<!-- sources-counts -->
<!-- /sources-counts -->

<!-- config-keys -->
<!-- /config-keys -->
"""

FIXTURE_CONFIG = r"""public struct Config {
    public var innerGap = 0
    public var panelBundleIdentifier = ""
}

enum Parser {
    static let schema: [KeySpec] = [
        key("layout", "inner-gap", \Config.innerGap, doubleValue),
        key("panel", "bundle-identifier", \Config.panelBundleIdentifier, stringValue),
    ]
}
"""

FIXTURE_PLUGIN = """import OverflowKit

struct AlphaSettings {
    var width = 0

    init(_ settings: PluginSettings) {
        width = settings.double("width", default: 320)
    }
}
"""
FIXTURE_CORE = "Sources/OverflowKit"
FIXTURE_SOURCES = {
    FIXTURE_CORE + "/Low/One.swift": "enum One {}\\n",
    FIXTURE_CORE + "/Low/Two.swift": "enum Two {}\\n",
    FIXTURE_CORE + "/Low/TwoMore.swift": "enum TwoMore {}\\n",
    "Sources/CLI/main.swift": "print(1)\\n",
    FIXTURE_CORE + "/Support/Config.swift": FIXTURE_CONFIG,
    "Sources/OverflowSelfTests/ProbeTests.swift": "enum ProbeTests {}\\n",
    "plugins/Alpha/Plugin.swift": FIXTURE_PLUGIN,
    "plugins/Alpha/Deep/Extra.swift": "enum Extra {}\\n",
    "tests/Probe.swift": "enum Probe {}\\n",
}

FIXTURE_USAGE = """key\twildcard\tfield\tdeclared_in\tline\tproduct_files\tselftest_files\tused_by_product\tused_by_selftests
layout.inner-gap\t\tinnerGap\tSources/OverflowKit/Support/Config.swift\t6\t3\t0\tSources/OverflowKit/Low/One.swift,Sources/OverflowKit/Low/Two.swift\t
panel.bundle-identifier\t\t\t?\t0\t0\t0\t\t
plugin.alpha.width\t\tAlphaSettings.width\tplugins/Alpha/Plugin.swift\t4\t1\t0\tplugins/Alpha/Deep/Extra.swift\t
"""


def self_test():
    with tempfile.TemporaryDirectory(prefix="readme-tables-probe-") as root:
        for name, text in FIXTURE_SOURCES.items():
            path = os.path.join(root, name)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w", encoding="utf-8") as handle:
                handle.write(text)
        os.makedirs(os.path.join(root, "config"))
        with open(os.path.join(root, "config", "config-usage.tsv"), "w", encoding="utf-8") as handle:
            handle.write(FIXTURE_USAGE)
        readme = os.path.join(root, "README.md")
        with open(readme, "w", encoding="utf-8") as handle:
            handle.write(FIXTURE_README)
        gate = tool("layer-gate")
        ranks = gate.rank_of(gate.expand_layers(gate.LAYERS, ["Alpha"]))
        cli = "| `CLI/` | %d | 1 |" % (ranks["CLI"] + 1)
        tests_unit = "| `OverflowSelfTests/` | %d | 1 |" % (ranks["OverflowSelfTests"] + 1)
        plugin = "| `Alpha/` | %d | 2 |" % (ranks["Alpha"] + 1)
        checks = []
        checks.append(write(root, readme, os.path.join(root, "config")) == 0 and check(root, readme) == 0)
        text = open(readme, encoding="utf-8").read()
        checks.append("| `Support/` | 2 | 1 |" in text and cli in text and tests_unit in text and plugin in text
                      and "| `tests/` | - | 1 |" in text and "| `layout.inner-gap` | `innerGap` | 2 |" in text)
        files, missing, stale, repeated = structure(FIXTURE_README, root)
        checks.append(sorted(files) == ["Alpha/Deep/Extra.swift", "Alpha/Plugin.swift", "CLI/main.swift", "Low/One.swift",
                                        "Low/Two.swift", "Low/TwoMore.swift", "OverflowSelfTests/ProbeTests.swift",
                                        "Support/Config.swift", "tests/Probe.swift"]
                      and missing == [] and stale == [] and repeated == []
                      and [path for path in structure(FIXTURE_README.replace("| `CLI/main.swift` | entry |\n", ""), root)[1]]
                      == ["CLI/main.swift"])
        fixture_counts = counts(files, root)
        checks.append("| `Low/` | 1 | 3 |" in fixture_counts and cli in fixture_counts and tests_unit in fixture_counts
                      and plugin in fixture_counts and "| `tests/` | - | 1 |" in fixture_counts)
        checks.append(key_cases(root)[0] == ["layout.inner-gap", "panel.bundle-identifier", "plugin.alpha.width"])
        os.makedirs(os.path.join(root, "external", "Beta"))
        with open(os.path.join(root, "external", "Beta", "Plugin.swift"), "w", encoding="utf-8") as handle:
            handle.write("enum Beta {}\n")
        checks.append(sorted(source_files(root)) == sorted(files) and "Beta" not in counts(source_files(root), root)
                      and check(root, readme) == 0)
        shutil.rmtree(os.path.join(root, "external"))
        merged = usage_rows(os.path.join(root, "config"))
        checks.append(sorted(merged) == ["layout.inner-gap", "panel.bundle-identifier", "plugin.alpha.width"]
                      and merged["layout.inner-gap"]["fields"] == ["innerGap"]
                      and len(merged["layout.inner-gap"]["files"]) == 2 and merged["panel.bundle-identifier"]["files"] == set()
                      and merged["plugin.alpha.width"]["fields"] == ["AlphaSettings.width"]
                      and merged["plugin.alpha.width"]["files"] == {"plugins/Alpha/Deep/Extra.swift"})
        block = key_block(merged)
        checks.append("| `layout.inner-gap` | `innerGap` | 2 |" in block and "| `panel.bundle-identifier` | (なし) | 0 |" in block
                      and "| `plugin.alpha.width` | `AlphaSettings.width` | 1 |" in block)
        def rewrite(change):
            with open(readme, "w", encoding="utf-8") as handle:
                handle.write(text.replace(*change))
            return check(root, readme) == 1
        checks.append(rewrite(("`Low/TwoMore.swift`", "`Low/Gone.swift`")))
        checks.append(rewrite(("| `CLI/main.swift` | entry |", "| `main.swift` | entry |")))
        checks.append(rewrite(("| `layout.inner-gap` | `innerGap` | 2 |\n", "")))
        checks.append(rewrite(("| `layout.extra-key` | `extra` | 1 |\n", "")) == 0)
        checks.append(rewrite(("| `layout.inner-gap` | `innerGap` | 2 |",
                               "| `layout.inner-gap` | `innerGap` | 2 |\n| `layout.extra-key` | `extra` | 1 |")))
        checks.append(rewrite(("| `Low/` | 1 | 3 |", "| `Low/` | 1 | 4 |")))
        checks.append(rewrite(("| `plugin.alpha.width` | `AlphaSettings.width` | 1 |\n", "")))
        with open(os.path.join(root, FIXTURE_CORE, "Low", "Three.swift"), "w", encoding="utf-8") as handle:
            handle.write("enum Three {}\n")
        checks.append(rewrite(("| `Low/Two.swift` / `Low/TwoMore.swift` | two |",
                               "| `Low/Two.swift` / `Low/TwoMore.swift` / `Low/Three.swift` | two |")))
        checks.append(write(root, readme, os.path.join(root, "config")) == 0 and check(root, readme) == 0
                      and "| `Low/` | 1 | 4 |" in open(readme, encoding="utf-8").read())
        if not all(checks):
            print("SELF-TEST FAILED: %s" % checks)
            return 1
        print("SELF-TEST PASSED: %d checks; a file without a row fails, a stale row fails, a key without a row fails, "
              "an out-of-date counts block fails, a bare file name is a stale row, a plugin file, the CLI and a file of "
              "the tests unit are listed under the name of their unit, a plugin under external/ adds no file and no row, "
              "a plugin's accessor call is a key of the table with the property it is assigned to as its field, "
              "--write regenerates both blocks" % len(checks))
        return 0


def main():
    if "--self-test" in sys.argv[1:]:
        return self_test()
    parser = argparse.ArgumentParser(usage=USAGE)
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--write", action="store_true")
    parser.add_argument("--list", metavar="KEY")
    parser.add_argument("--config", metavar="DIR")
    parser.add_argument("--package", default=os.path.dirname(TOOLS))
    parser.add_argument("--readme", default=None)
    args = parser.parse_args()
    readme = args.readme or os.path.join(args.package, "README.md")
    if args.write:
        if not args.config:
            parser.error("--write needs --config DIR")
        return write(args.package, readme, args.config)
    if args.list:
        if not args.config:
            parser.error("--list needs --config DIR")
        return listing(args.package, args.config, args.list)
    return check(args.package, readme)


if __name__ == "__main__":
    sys.exit(main())
