#!/usr/bin/env python3
from __future__ import annotations

import argparse
import glob
import importlib.util
import os
import re
import shutil
import sys
import tempfile

USAGE = """Keep docs/files.md's structure table and README.md's generated block in
step with the tree, and check the links and the size of three files.

The structure table of docs/files.md has one row per directory, as a
backticked directory whose last components name one directory the tree holds:
Model/, Sources/CLI/, plugins/<Name>/, tests/. The other cell of the row names
every Swift file of that directory once, as a backticked name followed by a role
of at most 60 characters. --check fails when a file of Sources/, plugins/ or
tests/ is missing from the table, when a listed file does not exist, when a row
names no directory or names one twice, when a file appears twice, when a role is
empty or over the limit, when the configuration table of README.md disagrees with
the keys of Sources/WmCore/Support/Config.swift and of the PluginSettings
accessor calls under plugins/, when a link does not resolve, or when a file is
over its budget: README.md 32768 bytes, docs/development.md 65536 bytes and docs/files.md
32768 bytes. The three are in the package's source; a document outside it (migration.md) is
scanned for Sources paths when the tree has it, and has no budget. --check also fails when a
document names on the host a member the host refuses (PluginHost.dispatchFrame, raise,
parkFrame(for:), detachOwnedWindow, add(pointer:)); docs/migration.md alone may, since it says
what was removed. A budget stops a document from growing without end; it does not make a writer
leave out what a reader needs to find a check.
The tree is this repository's: Sources/, plugins/ and the Swift files directly
under tests/ (layout.REPO_ROOTS). external/, where the nix build copies the
plugin sources the operator passed in, is not read, so the tables do not change
with an external plugin in the tree.

One block is generated, and it lives in README.md. The configuration table lists
every key with the fields its key table entry writes, or the plugin settings
property a plugin's accessor call is assigned to, and the number of product files
that read those fields; --write --config DIR fills it from tools/config-usage.py
output, --write alone leaves it, and --write never writes docs/development.md
or docs/files.md.
--list KEY prints the files of one key. --check compares only the key names with
Config.swift and the accessor calls, so it runs in the nix sandbox where xref
cannot.

The link check holds each anchor against the headings of its own file. A link
that names another file of the package, as docs/development.md#anchor in
README.md does, is held against that file's headings. A heading is slugged the
way GitHub slugs it: lowercase, spaces to hyphens, other punctuation dropped.

The source-path check reads every Markdown file of the package: a
Sources/...swift path a document names is a file of the tree once the folder
under Sources/ is one of the tree's. A document may cite another project's
tree, whose folders under Sources/ are not this tree's.

    python3 tools/readme-tables.py [--check | --write [--config DIR] | --list KEY --config DIR] [--package DIR] [--self-test]"""

TOOLS = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location("layout", os.path.join(TOOLS, "layout.py"))
layout = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(layout)
README = "README.md"
DEVELOPMENT = os.path.join("docs", "development.md")
FILES = os.path.join("docs", "files.md")
DOCUMENTS = (README, DEVELOPMENT, FILES)
BUDGETS = {README: 32768, DEVELOPMENT: 65536, FILES: 32768}
DIRECTORY_HEADER = "| Directory | Files and roles |"
KEY_OPEN, KEY_CLOSE = "<!-- config-keys -->", "<!-- /config-keys -->"
KEY_HEADER = "| Key | Field | Files that read it |"
PATH = re.compile(r"`([^`]+\.swift)`")
ROLE_LIMIT = 60
HEADING = re.compile(r"^#{1,6}\s+(.*?)[ \t]*$", re.MULTILINE)
LINK = re.compile(r"\]\(#([^)]*)\)")
CROSS = re.compile(r"\]\(([^)\s#]*\.md)#([^)]*)\)")
PUNCTUATION = re.compile(r"[^\w\- ]", re.UNICODE)


def tool(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), os.path.join(TOOLS, name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def read(path):
    with open(path, encoding="utf-8") as handle:
        return handle.read()


def write_text(path, text):
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)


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
                files[place[1] + "/" + os.path.relpath(path, os.path.join(root, layout.directory(root, path)))] = os.path.relpath(path, root)
    tests = os.path.join(root, "tests")
    if os.path.isdir(tests):
        for name in sorted(os.listdir(tests)):
            if name.endswith(".swift"):
                files["tests/" + name] = os.path.join("tests", name)
    return files


def row_directory(label, directories):
    wanted = label.rstrip("/")
    found = set()
    for directory in directories:
        relative = directory.replace(os.sep, "/").rstrip("/")
        if relative == wanted or relative.endswith("/" + wanted):
            found.add(directory)
    return sorted(found)


def structure(text, root, name=FILES):
    files = source_files(root)
    directories = {os.path.dirname(place) for place in files.values()}
    lines = text.split("\n")
    start = next((index for index, line in enumerate(lines) if line.strip() == DIRECTORY_HEADER), None)
    if start is None:
        raise SystemExit("%s has no structure table (%s)" % (name, DIRECTORY_HEADER))
    problems, listed = [], []
    index = start + 2
    while index < len(lines) and lines[index].startswith("|"):
        cells = lines[index].split("|")
        index += 1
        if len(cells) < 3:
            problems.append("%s's structure table has a row without a directory and a file cell" % name)
            continue
        label = cells[1].strip()
        found = re.match(r"^`([^`]+)`$", label)
        if not found:
            problems.append("%s's structure table row %s has no backticked directory" % (name, label))
            continue
        directory = found.group(1)
        matches = row_directory(directory, directories)
        if len(matches) != 1:
            problems.append("%s's structure table row `%s` names %s of the tree" % (
                name, directory, "no directory" if not matches else "more than one directory"))
            continue
        body = cells[2]
        spans = [(found.start(), found.end(), found.group(1)) for found in PATH.finditer(body)]
        if not spans:
            problems.append("%s's structure table row `%s` names no Swift file" % (name, directory))
        for position, (begin, end, name) in enumerate(spans):
            role = body[end:spans[position + 1][0] if position + 1 < len(spans) else len(body)].strip()
            path = os.path.join(matches[0], name)
            place = None if path.startswith("tests" + os.sep) else layout.unit(root, os.path.join(root, path))
            key = path.replace(os.sep, "/") if place is None else place[1] + "/" + os.path.relpath(
                path, layout.directory(root, os.path.join(root, path))).replace(os.sep, "/")
            listed.append(key)
            if not os.path.exists(os.path.join(root, path)):
                problems.append("%s's structure table names `%s`, which no file has" % (name, key))
                continue
            if not role:
                problems.append("%s's structure table gives `%s` no role" % (name, key))
            elif len(role) > ROLE_LIMIT:
                problems.append("%s's structure table gives `%s` a role of %d characters; the limit is %d" % (
                    name, key, len(role), ROLE_LIMIT))
    missing = sorted(set(files) - set(listed))
    stale = sorted({path for path in listed if path not in files})
    repeated = sorted({path for path in listed if listed.count(path) > 1})
    return files, missing, stale, repeated, problems


def slug(heading):
    return PUNCTUATION.sub("", heading.replace("`", "")).lower().replace(" ", "-")


def gloss(text):
    return {slug(found) for found in HEADING.findall(text)}


def link_problems(text, name, base, documents):
    own = documents[os.path.normpath(name)]
    problems = ["%s links to #%s, which no heading of that file slugs to" % (name, target)
                for target in sorted(set(LINK.findall(text))) if target not in own]
    for target, anchor in CROSS.findall(text):
        path = os.path.normpath(os.path.join(base, target))
        if path not in documents:
            continue
        if anchor not in documents[path]:
            problems.append("%s links to %s#%s, which no heading of %s slugs to" % (name, target, anchor, path))
    return problems


def budget_problems(name, text):
    size = len(text.encode("utf-8"))
    return [] if size <= BUDGETS[name] else ["%s is %d bytes; the budget is %d" % (name, size, BUDGETS[name])]


def key_cases(root):
    usage = tool("config-usage")
    cases = usage.config_cases(read(os.path.join(root, layout.CORE, "Support", "Config.swift"))) + usage.plugin_cases(root)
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
        fields = ", ".join("`%s`" % name for name in entry["fields"]) or "(none)"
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


# A path a revision is named before (`d68fc88:Sources/…/Ipc.swift`) is that revision's: docs/migration.md names
# what is gone on purpose, and tools/breaking-changes.py holds each pointer at its revision.
# The members the host refuses a plugin: the frame boundary wm-build.nix probes, and the pointer
# profile 835b835 deleted. A document that names one on the host says what is no longer so.
HOSTLESS = re.compile(r"\b(?:host|PluginHost|PluginHostHandle)\.(?:applyFrame|dispatchFrame|raise|parkFrame\(for:|detachOwnedWindow|add\(pointer)")
MIGRATION = os.path.join("docs", "migration.md")
SOURCE_PATH = re.compile(r"(?<![0-9a-f]{7}:)(?<![A-Za-z0-9_./-])(Sources/[A-Za-z0-9_./-]+\.swift)")


def source_folders(root):
    """The folders under Sources/, by their exact names: the disk may be case-insensitive, the tree is not."""
    try:
        return set(os.listdir(os.path.join(root, "Sources")))
    except OSError:
        return set()


def source_path_problems(root, name, text):
    """A Sources/…swift path a document names is a file of this tree when the folder under Sources/ is one of its
    own. docs/other-window-managers.md cites other projects' trees, which share no folder under Sources/ with this one."""
    problems = []
    for number, line in enumerate(text.split("\n"), 1):
        for found in SOURCE_PATH.finditer(line):
            path = found.group(1)
            parts = path.split("/")
            if len(parts) > 2 and parts[1] in source_folders(root) \
                    and not os.path.isfile(os.path.join(root, path)):
                problems.append("%s:%d names %s, which is not a file of this tree" % (name, number, path))
    return problems


def hostless_problems(name, text):
    """A line that names on the host a member the host refuses. docs/migration.md is the one document that
    may: it says what was removed, from the sheet tools/breaking-changes.py holds. The others say what is."""
    return ["%s:%d names %s on the host, which has no such member" % (name, number, found.group(0))
            for number, line in enumerate(text.split("\n"), 1) for found in HOSTLESS.finditer(line)]


def check(root):
    texts = {name: read(os.path.join(root, name)) for name in DOCUMENTS}
    documents = {name: gloss(text) for name, text in texts.items()}
    problems = []
    others = sorted(os.path.relpath(path, root) for path in glob.glob(os.path.join(root, "docs", "*.md"))
                    if os.path.relpath(path, root) not in DOCUMENTS)
    named = 0
    paths = []
    refused = []
    for name in DOCUMENTS + tuple(others):
        text = texts[name] if name in texts else read(os.path.join(root, name))
        named += len(SOURCE_PATH.findall(text))
        paths += source_path_problems(root, name, text)
        if name != MIGRATION:
            refused += hostless_problems(name, text)
    print("source paths: %d named in %d documents, %d not a file of this tree; %d lines name on the host a member it refuses" % (
        named, len(DOCUMENTS) + len(others), len(paths), len(refused)))
    problems += paths + refused
    files, missing, stale, repeated, rows = structure(texts[FILES], root)
    problems += rows
    if missing:
        problems.append("%s's structure table does not list: %s" % (FILES, ", ".join(missing)))
    if repeated:
        problems.append("%s's structure table names files twice: %s" % (FILES, ", ".join(repeated)))
    if KEY_OPEN not in texts[README] or KEY_CLOSE not in texts[README]:
        problems.append("%s has no %s block" % (README, KEY_OPEN))
    else:
        documented = table_keys(texts[README])
        known, _cases = key_cases(root)
        if documented != known:
            problems.append("%s's configuration table and Config.swift disagree: only in README %s, only in Config.swift %s" % (
                README, sorted(set(documented) - set(known)), sorted(set(known) - set(documented))))
    for name in DOCUMENTS:
        links = link_problems(texts[name], name, os.path.dirname(name), documents)
        print("links of %s: %d of %d anchors resolve" % (
            name, len(LINK.findall(texts[name])) + len(CROSS.findall(texts[name])) - len(links),
            len(LINK.findall(texts[name])) + len(CROSS.findall(texts[name]))))
        problems += links
        problems += budget_problems(name, texts[name])
    print("structure table: %d files of the tree, %d missing, %d stale, %d twice" % (
        len(files), len(missing), len(stale), len(repeated)))
    print("configuration table: %d keys" % (len(table_keys(texts[README])) if KEY_OPEN in texts[README] else 0))
    print("size: %s" % ", ".join("%s %d bytes (budget %d)" % (
        name, len(texts[name].encode("utf-8")), BUDGETS[name]) for name in DOCUMENTS))
    if problems:
        for problem in problems:
            print("FAIL " + problem)
        return 1
    print("README tables: PASS")
    return 0


def readme_keys(root):
    text = read(os.path.join(root, README))
    return text[text.index(KEY_OPEN):text.index(KEY_CLOSE)]


def write(root, config=None):
    text = read(os.path.join(root, README))
    keys = 0
    if config:
        keys = len(usage_rows(config))
        text = replace_block(text, KEY_OPEN, KEY_CLOSE, key_block(usage_rows(config)))
    write_text(os.path.join(root, README), text)
    print("wrote the configuration table (%d keys)" % keys)
    return 0


def listing(config, key):
    merged = usage_rows(config)
    if key not in merged:
        print("no key %s; keys are %s" % (key, ", ".join(sorted(merged))))
        return 1
    print("%s: %s" % (key, ", ".join(merged[key]["fields"]) or "(no field)"))
    for name in sorted(merged[key]["files"]):
        print("  " + name)
    return 0


FIXTURE_README = """# probe

<!-- config-keys -->
<!-- /config-keys -->

## 入力

[設定](#入力)、[開発](docs/development.md#pluginを書く)、[構成](docs/files.md#構成)。
"""

FIXTURE_DEVELOPMENT = """# 開発

## pluginを書く

[README](../README.md#入力)、[構成](files.md#構成)。
"""

FIXTURE_FILES = """# ファイル

## 構成

| Directory | Files and roles |
|---|---|
| `Low/` | `One.swift` one。 `Two.swift` two。 `TwoMore.swift` two more。 |
| `Support/` | `Config.swift` config。 |
| `Engine/` | `KeyBindings.swift` key bindings。 |
| `CLI/` | `main.swift` entry。 |
| `WmSelfTests/` | `ProbeTests.swift` tests unit。 |
| `plugins/Alpha/` | `Plugin.swift` plugin。 `Deep/Extra.swift` plugin deep。 |
| `tests/` | `Probe.swift` tests。 |

[README](../README.md#入力)、[開発](development.md#pluginを書く)。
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

FIXTURE_PLUGIN = """import WmCore

struct AlphaSettings {
    var width = 0

    init(_ settings: PluginSettings) {
        width = settings.double("width", default: 320)
    }
}
"""
FIXTURE_CORE = "Sources/WmCore"
FIXTURE_SOURCES = {
    FIXTURE_CORE + "/Low/One.swift": "enum One {}\n",
    FIXTURE_CORE + "/Low/Two.swift": "enum Two {}\n",
    FIXTURE_CORE + "/Low/TwoMore.swift": "enum TwoMore {}\n",
    "Sources/CLI/main.swift": "print(1)\n",
    FIXTURE_CORE + "/Support/Config.swift": FIXTURE_CONFIG,
    FIXTURE_CORE + "/Engine/KeyBindings.swift": "enum KeyBindings {}\n",
    "Sources/WmSelfTests/ProbeTests.swift": "enum ProbeTests {}\n",
    "plugins/Alpha/Plugin.swift": FIXTURE_PLUGIN,
    "plugins/Alpha/Deep/Extra.swift": "enum Extra {}\n",
    "tests/Probe.swift": "enum Probe {}\n",
}

FIXTURE_USAGE = """key\twildcard\tfield\tdeclared_in\tline\tproduct_files\tselftest_files\tused_by_product\tused_by_selftests
layout.inner-gap\t\tinnerGap\tSources/WmCore/Support/Config.swift\t6\t3\t0\tSources/WmCore/Low/One.swift,Sources/WmCore/Low/Two.swift\t
panel.bundle-identifier\t\t\t?\t0\t0\t0\t\t
plugin.alpha.width\t\tAlphaSettings.width\tplugins/Alpha/Plugin.swift\t4\t1\t0\tplugins/Alpha/Deep/Extra.swift\t
"""


def self_test():
    with tempfile.TemporaryDirectory(prefix="readme-tables-probe-") as root:
        for name, text in FIXTURE_SOURCES.items():
            path = os.path.join(root, name)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            write_text(path, text)
        os.makedirs(os.path.join(root, "config"))
        os.makedirs(os.path.join(root, "docs"))
        write_text(os.path.join(root, "config", "config-usage.tsv"), FIXTURE_USAGE)
        write_text(os.path.join(root, "docs", "development.md"), FIXTURE_DEVELOPMENT)
        write_text(os.path.join(root, "docs", "files.md"), FIXTURE_FILES)
        write_text(os.path.join(root, README), FIXTURE_README)
        checks = []
        checks.append(write(root, os.path.join(root, "config")) == 0 and check(root) == 0)
        block = readme_keys(root)
        keys_block = block + KEY_CLOSE
        checks.append("| `layout.inner-gap` | `innerGap` | 2 |" in block
                      and "| `plugin.alpha.width` | `AlphaSettings.width` | 1 |" in block)
        os.rename(os.path.join(root, "config", "config-usage.tsv"), os.path.join(root, "config", "moved.tsv"))
        checks.append(write(root) == 0 and check(root) == 0 and readme_keys(root) == block
                      and read(os.path.join(root, DEVELOPMENT)) == FIXTURE_DEVELOPMENT
                      and read(os.path.join(root, FILES)) == FIXTURE_FILES)
        os.rename(os.path.join(root, "config", "moved.tsv"), os.path.join(root, "config", "config-usage.tsv"))
        files, missing, stale, repeated, rows = structure(FIXTURE_FILES, root)
        checks.append(sorted(files) == ["Alpha/Deep/Extra.swift", "Alpha/Plugin.swift", "CLI/main.swift", "Engine/KeyBindings.swift",
                                        "Low/One.swift", "Low/Two.swift", "Low/TwoMore.swift", "Support/Config.swift",
                                        "WmSelfTests/ProbeTests.swift", "tests/Probe.swift"]
                      and missing == [] and stale == [] and repeated == [] and rows == [])
        checks.append(structure(FIXTURE_FILES.replace("| `CLI/` | `main.swift` entry。 |\n", ""), root)[1] == ["CLI/main.swift"])
        checks.append(structure(FIXTURE_FILES.replace("`TwoMore.swift` two more。", ""), root)[1] == ["Low/TwoMore.swift"])
        checks.append(key_cases(root)[0] == ["layout.inner-gap", "panel.bundle-identifier", "plugin.alpha.width"])
        os.makedirs(os.path.join(root, "external", "Beta"))
        write_text(os.path.join(root, "external", "Beta", "Plugin.swift"), "enum Beta {}\n")
        checks.append(sorted(source_files(root)) == sorted(files) and check(root) == 0)
        shutil.rmtree(os.path.join(root, "external"))
        merged = usage_rows(os.path.join(root, "config"))
        checks.append(sorted(merged) == ["layout.inner-gap", "panel.bundle-identifier", "plugin.alpha.width"]
                      and merged["layout.inner-gap"]["fields"] == ["innerGap"]
                      and len(merged["layout.inner-gap"]["files"]) == 2 and merged["panel.bundle-identifier"]["files"] == set()
                      and merged["plugin.alpha.width"]["fields"] == ["AlphaSettings.width"]
                      and merged["plugin.alpha.width"]["files"] == {"plugins/Alpha/Deep/Extra.swift"})
        checks.append("| `layout.inner-gap` | `innerGap` | 2 |" in key_block(merged)
                      and "| `panel.bundle-identifier` | (none) | 0 |" in key_block(merged)
                      and "| `plugin.alpha.width` | `AlphaSettings.width` | 1 |" in key_block(merged))

        def rewrite(name, old, new):
            text = read(os.path.join(root, name))
            write_text(os.path.join(root, name), text.replace(old, new, 1))
            failed = check(root) == 1
            return failed

        def restore():
            write_text(os.path.join(root, README), FIXTURE_README)
            write_text(os.path.join(root, DEVELOPMENT), FIXTURE_DEVELOPMENT)
            write_text(os.path.join(root, FILES), FIXTURE_FILES)

        checks.append(rewrite(FILES, "`TwoMore.swift`", "`Gone.swift`"))
        restore()
        checks.append(rewrite(FILES, "| `CLI/` | `main.swift` entry。 |\n", "")
                      and structure(FIXTURE_FILES.replace("| `CLI/` | `main.swift` entry。 |\n", ""), root)[1] == ["CLI/main.swift"])
        restore()
        checks.append(rewrite(FILES, "| `CLI/` | `main.swift` entry。 |", "| `main.swift` | entry。 |"))
        restore()
        checks.append(rewrite(FILES, "`One.swift` one。 ", "`One.swift` " + "あ" * 61 + "。"))
        restore()
        checks.append(rewrite(FILES, "`One.swift` one。 ", "`One.swift` "))
        restore()
        checks.append(rewrite(FILES, "`Plugin.swift` plugin。", "`Plugin.swift` plugin。 `Plugin.swift` plugin。"))
        restore()
        checks.append(rewrite(README, "| `layout.inner-gap` | `innerGap` | 2 |\n", ""))
        restore()
        checks.append(rewrite(README, "| `plugin.alpha.width` | `AlphaSettings.width` | 1 |\n", ""))
        restore()
        checks.append(rewrite(README, "| `layout.inner-gap` | `innerGap` | 2 |",
                              "| `layout.inner-gap` | `innerGap` | 2 |\n| `layout.extra-key` | `extra` | 1 |"))
        restore()

        checks.append([slug("nixの`settings`引数"), slug("nix で使う"), slug("Status bar (`bar`コマンド)")]
                      == ["nixのsettings引数", "nix-で使う", "status-bar-barコマンド"])
        documents = {name: gloss(read(os.path.join(root, name))) for name in DOCUMENTS}
        checks.append(link_problems(FIXTURE_README, README, "", documents) == []
                      and link_problems(FIXTURE_DEVELOPMENT, DEVELOPMENT, "docs", documents) == []
                      and link_problems(FIXTURE_FILES, FILES, "docs", documents) == [])
        checks.append(rewrite(README, "](#入力)", "](#入力x)")
                      and link_problems(read(os.path.join(root, README)), README, "", documents)
                      == ["README.md links to #入力x, which no heading of that file slugs to"])
        restore()
        checks.append(rewrite(README, "docs/files.md#構成", "docs/files.md#構成x")
                      and link_problems(read(os.path.join(root, README)), README, "", documents)
                      == ["README.md links to docs/files.md#構成x, which no heading of docs/files.md slugs to"])
        restore()
        checks.append(rewrite(DEVELOPMENT, "../README.md#入力", "../README.md#入力x")
                      and link_problems(read(os.path.join(root, DEVELOPMENT)), DEVELOPMENT, "docs", documents)
                      == ["docs/development.md links to ../README.md#入力x, which no heading of README.md slugs to"])
        restore()
        checks.append(rewrite(FILES, "development.md#pluginを書く", "development.md#pluginを書くx")
                      and link_problems(read(os.path.join(root, FILES)), FILES, "docs", documents)
                      == ["docs/files.md links to development.md#pluginを書くx, which no heading of docs/development.md slugs to"])
        restore()

        write(root, os.path.join(root, "config"))
        clean_readme, clean_development = read(os.path.join(root, README)), read(os.path.join(root, DEVELOPMENT))
        clean_files = read(os.path.join(root, FILES))

        def pad(name, clean, extra):
            size = len(clean.encode("utf-8"))
            write_text(os.path.join(root, name), clean + "\n" + "x" * (BUDGETS[name] + extra - size - 1))

        pad(README, clean_readme, 0)
        checks.append(check(root) == 0 and budget_problems(README, read(os.path.join(root, README))) == [])
        pad(README, clean_readme, 1)
        checks.append(check(root) == 1
                      and budget_problems(README, read(os.path.join(root, README)))
                      == ["README.md is %d bytes; the budget is %d" % (BUDGETS[README] + 1, BUDGETS[README])])
        write_text(os.path.join(root, README), clean_readme)
        pad(DEVELOPMENT, clean_development, 0)
        checks.append(check(root) == 0 and budget_problems(DEVELOPMENT, read(os.path.join(root, DEVELOPMENT))) == [])
        pad(DEVELOPMENT, clean_development, 1)
        checks.append(check(root) == 1
                      and budget_problems(DEVELOPMENT, read(os.path.join(root, DEVELOPMENT)))
                      == ["docs/development.md is %d bytes; the budget is %d" % (BUDGETS[DEVELOPMENT] + 1, BUDGETS[DEVELOPMENT])])
        write_text(os.path.join(root, DEVELOPMENT), clean_development)
        pad(FILES, clean_files, 0)
        checks.append(check(root) == 0 and budget_problems(FILES, read(os.path.join(root, FILES))) == [])
        pad(FILES, clean_files, 1)
        checks.append(check(root) == 1
                      and budget_problems(FILES, read(os.path.join(root, FILES)))
                      == ["docs/files.md is %d bytes; the budget is %d" % (BUDGETS[FILES] + 1, BUDGETS[FILES])])
        write_text(os.path.join(root, FILES), clean_files)

        write_text(os.path.join(root, FIXTURE_CORE, "Low", "Three.swift"), "enum Three {}\n")
        checks.append(check(root) == 1)
        checks.append(rewrite(FILES, "`TwoMore.swift` two more。", "`TwoMore.swift` two more。 `Three.swift` three。") is False
                      and check(root) == 0)
        os.makedirs(os.path.join(root, "Sources", "WmExtra"))
        os.makedirs(os.path.join(root, "tools"))
        write_text(os.path.join(root, "Sources", "WmExtra", "Widget.swift"), "enum Widget {}\n")
        write_text(os.path.join(root, layout.MODULE_TABLE), "name\tpath\tdepends\tflags\twhen\nWmCore\tSources/WmCore\t-\tpublic\talways\n"
                    "WmExtra\tSources/WmExtra\tWmCore\tpublic\talways\n")
        layout._module_cache.pop(root, None)
        checks.append(structure(read(os.path.join(root, FILES)), root)[1] == ["WmExtra/Widget.swift"])
        rewrite(FILES, "`Three.swift` three。", "`Three.swift` three。\n| `WmExtra/` | `Widget.swift` the widget plugins share. |")
        checks.append(structure(read(os.path.join(root, FILES)), root)[1] == [] and check(root) == 0)
        development = read(os.path.join(root, DEVELOPMENT))
        checks.append(source_path_problems(root, DEVELOPMENT, development) == []
                      and source_path_problems(root, DEVELOPMENT,
                                               "See `%s/Gone.swift` and `Sources/OtherProject/Gone.swift`.\n" % FIXTURE_CORE)
                      == ["%s:1 names %s/Gone.swift, which is not a file of this tree" % (DEVELOPMENT, FIXTURE_CORE)])
        checks.append(source_path_problems(root, DEVELOPMENT, "See `d68fc88:%s/Gone.swift`.\n" % FIXTURE_CORE) == [])
        checks.append(rewrite(DEVELOPMENT, development, development + "See `%s/Gone.swift`.\n" % FIXTURE_CORE))
        write_text(os.path.join(root, DEVELOPMENT), development)
        checks.append(check(root) == 0)
        checks.append(hostless_problems(DEVELOPMENT, "The engine's `applyFrame`, the `OwnedWindow.applyFrame` a claim answers and `operation.raise`.\n") == [])
        checks.append([problem.rsplit(" names ", 1)[1] for problem in hostless_problems(
            DEVELOPMENT, "Through `PluginHost.dispatchFrame`, `host.raise` and `PluginHostHandle.add(pointer:)`.\n")]
            == ["PluginHost.dispatchFrame on the host, which has no such member", "host.raise on the host, which has no such member",
                "PluginHostHandle.add(pointer on the host, which has no such member"])
        write_text(os.path.join(root, MIGRATION), "`PluginHost.applyFrame` wrote any window's frame; `host.add(pointer:)` answered.\n")
        checks.append(check(root) == 0)
        checks.append(rewrite(DEVELOPMENT, development, development + "Reached through `PluginHost.dispatchFrame`.\n"))
        os.remove(os.path.join(root, MIGRATION))
        write_text(os.path.join(root, DEVELOPMENT), development)
        checks.append(check(root) == 0)
        if not all(checks):
            print("SELF-TEST FAILED: check(s) %s of %d" % (
                [index for index, held in enumerate(checks) if not held], len(checks)))
            return 1
        print("SELF-TEST PASSED: %d checks; a file without a row fails, a stale name fails, a row without a directory "
              "fails, a role over 60 characters fails, a file without a role fails, a key without a row fails, "
              "a plugin file, the CLI, a file of the tests unit and a file of a module the target table names are listed under the name of their unit, "
              "a plugin under external/ adds no file and no row, a plugin's accessor call is a key of the table "
              "with the property it is assigned to as its field, --write leaves the key table alone without "
              "--config and never writes docs/development.md or docs/files.md, an anchor resolves to a heading slugged the GitHub "
              "way in its own file, a link that names the other file resolves against that file's headings and "
              "fails with its anchor, a README of exactly 32768 bytes passes and one byte more fails with its "
              "size, and the same for docs/development.md at 65536 and docs/files.md at 32768; a Sources path a document "
              "names is a file of this tree once the folder under Sources/ is one, another project's is left alone, and one a revision is named before is that revision's; a line that names on the host a member the host refuses fails in every document but the migration one" % len(checks))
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
    args = parser.parse_args()
    if args.write:
        return write(args.package, args.config)
    if args.list:
        if not args.config:
            parser.error("--list needs --config DIR")
        return listing(args.config, args.list)
    return check(args.package)


if __name__ == "__main__":
    sys.exit(main())
