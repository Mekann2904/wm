#!/usr/bin/env python3
from __future__ import annotations

import argparse
import importlib.util
import os
import re
import shutil
import sys
import tempfile

USAGE = """Keep the README file table and its generated block in step with the tree, and
check the README's links and its size.

The structure table of README.md names one or more files per row, as backticked
paths that start with the name of the file's unit: Engine/Engine.swift for a
core unit, OverflowSelfTests/SelfTest.swift for the tests unit and
CapsOverlay/Plugin.swift for a plugin; a row of tests/ names a file of
tests/. --check fails when a file of a
unit or of tests/ is missing from the table, when a listed file does not
exist, when the configuration table disagrees with the keys of
Sources/OverflowKit/Support/Config.swift and of the PluginSettings accessor
calls under plugins/, when a link of the form ](#anchor) names no heading of
README.md, or when README.md is over 61440 bytes.
The tree is this repository's: Sources/, plugins/ and the Swift files directly
under tests/ (layout.REPO_ROOTS). external/, where the nix build copies the
plugin sources the operator passed in, is not read, so the tables do not change
with an external plugin in the tree.

One block is generated. The configuration table lists every key with the
fields its key table entry writes, or the plugin settings property a plugin's
accessor call is assigned to, and the number of product files that read those
fields; --write --config DIR fills it from tools/config-usage.py output
(--write alone leaves it) and --list KEY prints the files of one key. --check
compares only the key names with Config.swift and the accessor calls, so it
runs in the nix sandbox where xref cannot.

The link check holds each anchor against the headings of README.md, slugged the
way GitHub slugs them: lowercase, spaces to hyphens, other punctuation dropped.
The size check fails when README.md is over 61440 bytes.

    python3 tools/readme-tables.py [--check | --write [--config DIR] | --list KEY --config DIR] [--package DIR] [--self-test]"""

TOOLS = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location("layout", os.path.join(TOOLS, "layout.py"))
layout = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(layout)
TABLE_HEADER = "| ファイル | 役割 |"
KEY_OPEN, KEY_CLOSE = "<!-- config-keys -->", "<!-- /config-keys -->"
KEY_HEADER = "| キー | フィールド | 読む製品ファイル数 |"
PATH = re.compile(r"`([^`]+\.swift)`")
BUDGET = 61440
HEADING = re.compile(r"^#{1,6}\s+(.*?)[ \t]*$", re.MULTILINE)
LINK = re.compile(r"\]\(#([^)]*)\)")
PUNCTUATION = re.compile(r"[^\w\- ]", re.UNICODE)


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


def slug(heading):
    return PUNCTUATION.sub("", heading.replace("`", "")).lower().replace(" ", "-")


def link_problems(text):
    headings = {slug(found) for found in HEADING.findall(text)}
    return ["README.md links to #%s, which no heading of the file slugs to" % target
            for target in sorted(set(LINK.findall(text))) if target not in headings]


def budget_problems(text):
    size = len(text.encode("utf-8"))
    return [] if size <= BUDGET else ["README.md is %d bytes; the budget is %d" % (size, BUDGET)]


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
    if KEY_OPEN not in text or KEY_CLOSE not in text:
        problems.append("README.md has no %s block" % KEY_OPEN)
    else:
        documented = table_keys(text)
        known, _cases = key_cases(root)
        if documented != known:
            problems.append("configuration table and Config.swift disagree: only in README %s, only in Config.swift %s" % (
                sorted(set(documented) - set(known)), sorted(set(known) - set(documented))))
    problems += link_problems(text)
    problems += budget_problems(text)
    print("structure table: %d files of the tree, %d missing, %d stale, %d twice" % (
        len(files), len(missing), len(stale), len(repeated)))
    print("configuration table: %d keys" % (len(table_keys(text)) if KEY_OPEN in text else 0))
    print("in-page links: %d links, %d without a heading" % (len(set(LINK.findall(text))), len(link_problems(text))))
    print("size: %d bytes; the budget is %d" % (len(text.encode("utf-8")), BUDGET))
    if problems:
        for problem in problems:
            print("FAIL " + problem)
        return 1
    print("README tables: PASS")
    return 0


def readme_keys(readme):
    with open(readme, encoding="utf-8") as handle:
        text = handle.read()
    return text[text.index(KEY_OPEN):text.index(KEY_CLOSE)]


def write(root, readme, config=None):
    with open(readme, encoding="utf-8") as handle:
        text = handle.read()
    keys = 0
    if config:
        keys = len(usage_rows(config))
        text = replace_block(text, KEY_OPEN, KEY_CLOSE, key_block(usage_rows(config)))
    with open(readme, "w", encoding="utf-8") as handle:
        handle.write(text)
    print("wrote the configuration table (%d keys)" % keys)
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
| `Engine/KeyBindings.swift` | key bindings |
| `CLI/main.swift` | entry |
| `OverflowSelfTests/ProbeTests.swift` | tests unit |
| `Alpha/Plugin.swift` / `Alpha/Deep/Extra.swift` | plugin |
| `tests/Probe.swift` | tests |

<!-- config-keys -->
<!-- /config-keys -->

## nix で使う

### nixの`settings`引数

## 入力

[設定](#nixのsettings引数)、[nix](#nix-で使う)、[入力](#入力)、[同じ](#nixのsettings引数)。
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

FIXTURE_BINDINGS = """import Carbon.HIToolbox

enum KeyNames {
    private static let codes: [String: Int] = [
        "a": kVK_ANSI_A, "h": kVK_ANSI_H, "caps-lock": kVK_CapsLock,
    ]
}

enum KeyBindings {
    static let `default`: [Chord: Ipc.Request] = [
        chord(kVK_ANSI_H, [.command]): request("focus", ["left"]),
        chord(kVK_ANSI_A, [.command, .shift]): request("close"),
    ]
}
"""
FIXTURE_BINDING_ROWS = """enum DefaultChordFixture {
    static let rows: [(chord: String, flags: CGEventFlags, keyCode: UInt16, request: Ipc.Request)] = [
        ("cmd+h", .maskCommand, 4, Ipc.Request(command: "focus", args: ["left"])),
        ("cmd+shift+a", [.maskCommand, .maskShift], 0, Ipc.Request(command: "close")),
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
    FIXTURE_CORE + "/Engine/KeyBindings.swift": "enum KeyBindings {}\\n",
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
        checks = []
        checks.append(write(root, readme, os.path.join(root, "config")) == 0 and check(root, readme) == 0)
        text = open(readme, encoding="utf-8").read()
        clean = text
        checks.append("| `layout.inner-gap` | `innerGap` | 2 |" in text
                      and "| `plugin.alpha.width` | `AlphaSettings.width` | 1 |" in text)
        keys_block = text[text.index(KEY_OPEN):text.index(KEY_CLOSE)]
        os.rename(os.path.join(root, "config", "config-usage.tsv"), os.path.join(root, "config", "moved.tsv"))
        checks.append(write(root, readme) == 0 and check(root, readme) == 0 and readme_keys(readme) == keys_block)
        os.rename(os.path.join(root, "config", "moved.tsv"), os.path.join(root, "config", "config-usage.tsv"))
        files, missing, stale, repeated = structure(FIXTURE_README, root)
        checks.append(sorted(files) == ["Alpha/Deep/Extra.swift", "Alpha/Plugin.swift", "CLI/main.swift", "Engine/KeyBindings.swift",
                                        "Low/One.swift", "Low/Two.swift", "Low/TwoMore.swift", "OverflowSelfTests/ProbeTests.swift",
                                        "Support/Config.swift", "tests/Probe.swift"]
                      and missing == [] and stale == [] and repeated == []
                      and [path for path in structure(FIXTURE_README.replace("| `CLI/main.swift` | entry |\n", ""), root)[1]]
                      == ["CLI/main.swift"])
        checks.append(key_cases(root)[0] == ["layout.inner-gap", "panel.bundle-identifier", "plugin.alpha.width"])
        os.makedirs(os.path.join(root, "external", "Beta"))
        with open(os.path.join(root, "external", "Beta", "Plugin.swift"), "w", encoding="utf-8") as handle:
            handle.write("enum Beta {}\n")
        checks.append(sorted(source_files(root)) == sorted(files) and check(root, readme) == 0)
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
                handle.write(clean.replace(*change))
            return check(root, readme) == 1

        checks.append(rewrite(("`Low/TwoMore.swift`", "`Low/Gone.swift`")))
        checks.append(rewrite(("| `CLI/main.swift` | entry |", "| `main.swift` | entry |")))
        checks.append(rewrite(("| `layout.inner-gap` | `innerGap` | 2 |\n", "")))
        checks.append(rewrite(("| `layout.extra-key` | `extra` | 1 |\n", "")) == 0)
        checks.append(rewrite(("| `layout.inner-gap` | `innerGap` | 2 |",
                               "| `layout.inner-gap` | `innerGap` | 2 |\n| `layout.extra-key` | `extra` | 1 |")))
        checks.append(rewrite(("| `plugin.alpha.width` | `AlphaSettings.width` | 1 |\n", "")))

        checks.append([slug("nixの`settings`引数"), slug("nix で使う"), slug("Status bar (`bar`コマンド)")]
                      == ["nixのsettings引数", "nix-で使う", "status-bar-barコマンド"])
        checks.append(set(LINK.findall(FIXTURE_README)) == {"nixのsettings引数", "nix-で使う", "入力"}
                      and link_problems(FIXTURE_README) == [])
        checks.append(rewrite(("](#入力)", "](#入力x)"))
                      and link_problems(open(readme, encoding="utf-8").read())
                      == ["README.md links to #入力x, which no heading of the file slugs to"])
        with open(readme, "w", encoding="utf-8") as handle:
            handle.write(clean)
        checks.append(write(root, readme, os.path.join(root, "config")) == 0 and check(root, readme) == 0)

        def at_budget(source, extra):
            return source + "\n" + "x" * (BUDGET + extra - len(source.encode("utf-8")) - 1)

        sized = os.path.join(root, "Budget.md")
        with open(sized, "w", encoding="utf-8") as handle:
            handle.write(at_budget(clean, 0))
        checks.append(check(root, sized) == 0 and budget_problems(open(sized, encoding="utf-8").read()) == [])
        with open(sized, "w", encoding="utf-8") as handle:
            handle.write(at_budget(clean, 1))
        checks.append(check(root, sized) == 1
                      and budget_problems(open(sized, encoding="utf-8").read())
                      == ["README.md is %d bytes; the budget is %d" % (BUDGET + 1, BUDGET)])

        with open(os.path.join(root, FIXTURE_CORE, "Low", "Three.swift"), "w", encoding="utf-8") as handle:
            handle.write("enum Three {}\n")
        with open(readme, "w", encoding="utf-8") as handle:
            handle.write(clean)
        checks.append(check(root, readme) == 1)
        checks.append(rewrite(("| `Low/Two.swift` / `Low/TwoMore.swift` | two |",
                               "| `Low/Two.swift` / `Low/TwoMore.swift` / `Low/Three.swift` | two |")) == 0)
        checks.append(write(root, readme, os.path.join(root, "config")) == 0 and check(root, readme) == 0)
        if not all(checks):
            print("SELF-TEST FAILED: %s" % checks)
            return 1
        print("SELF-TEST PASSED: %d checks; a file without a row fails, a stale row fails, a key without a row fails, "
              "a bare file name is a stale row, a plugin file, the CLI and a file of the tests unit are listed under the "
              "name of their unit, a plugin under external/ adds no file and no row, a plugin's accessor call is a key "
              "of the table with the property it is assigned to as its field, --write leaves the key table alone "
              "without --config, an anchor resolves to a heading slugged the GitHub way, a link that names no heading "
              "fails with its anchor, a README of exactly 61440 bytes passes and one byte more fails with its size"
              % len(checks))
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
        return write(args.package, readme, args.config)
    if args.list:
        if not args.config:
            parser.error("--list needs --config DIR")
        return listing(args.package, args.config, args.list)
    return check(args.package, readme)


if __name__ == "__main__":
    sys.exit(main())
