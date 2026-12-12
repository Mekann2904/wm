#!/usr/bin/env python3
from __future__ import annotations

import argparse
import csv
import importlib.util
import os
import re
import sys

USAGE = """Which code reads which configuration key.

Reads the key table of Sources/WmCore/Support/Config.swift, one
key("section", "key", \\Config.field, parse) entry per key and one
KeySpec("section", nil) entry for a section that takes any key, maps every TOML
key to the config fields its entry writes, and lists the files that use each
field according to xref-symbols.tsv from tools/xref.py. A key whose fields no
file outside Config.swift and WmSelfTests reads is reported as unread.
Dynamic sections such as [panel.app.N] are parsed outside the table and not
listed. Then every PluginSettings accessor call under plugins/ (settings.bool,
int, double, string, stringArray) is a row under plugin.<name>, with the name
tools/layout.py derives from the module; the field is the property the call is
assigned to inside the plugin's type, and a call nothing assigns to is a row
without a field. A call on the variable of a `for <var> in settings.tables(
under: "<table>") {` block, or of the closure `settings.tables(under: "<table>")
.map { table in`, is a key of that table, plugin.<name>.<table>.<key>; the body is a
brace block. A file under a plugin's Tests/ counts as a
test file.

    python3 tools/config-usage.py --xref DIR --out DIR [--package DIR] [--self-test]"""

TOOLS_DIR = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location("layout", os.path.join(TOOLS_DIR, "layout.py"))
layout = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(layout)
ACCESSORS = "bool|int|double|string|stringArray"
# `for table in settings.tables(under: "app") {` or `settings.tables(under: "app").map { table in`.
TABLE_LOOP = re.compile(
    r'\bfor\s+(\w+)\s+in\s+settings\.tables\(\s*under:\s*"([^"]+)"\s*\)\s*\{'
    r'|\bsettings\.tables\(\s*under:\s*"([^"]+)"\s*\)\s*\.\w+\s*\{\s*(\w+)\s+in')
CALL = re.compile(r'\b(\w+)\.(%s)\(\s*"([^"]+)"' % ACCESSORS)
ASSIGNED = re.compile(r'(\w+)\s*=\s*[^=]*?\b(\w+)\.(?:%s)\(\s*"([^"]+)"$' % ACCESSORS)
ENTRY = re.compile(
    r'^\s*key\("([^"]*)", "([^"]+)", \\Config\.([A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*), (\w+)\),?\s*$')
ANY_KEY = re.compile(r'^\s*KeySpec\("([^"]+)", nil\)')
CLOSED = re.compile(r"^\s*\},?")
FIELD = re.compile(r"\bconfig\.([A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*)")
DECL = re.compile(r"\b(?:struct|class|enum)\s+(\w+)")
TYPED = re.compile(r"\b(?:var|let)\s+(\w+)\s*(?::\s*([\w.\[\]?]+)|=\s*([\w.]+)\()")
TESTS = layout.TESTS + "/"


def config_cases(text):
    lines = text.split("\n")
    cases = []
    index = 0
    while index < len(lines):
        entry = ENTRY.match(lines[index])
        opened = ANY_KEY.match(lines[index])
        if entry:
            cases.append(([(entry.group(1), entry.group(2))], [entry.group(3)], entry.group(0)))
            index += 1
        elif opened:
            body = []
            index += 1
            while index < len(lines) and not CLOSED.match(lines[index]):
                body.append(lines[index])
                index += 1
            fields = []
            for path in FIELD.findall("\n".join(body)):
                path = path.split("[")[0].rstrip(".")
                if path not in fields:
                    fields.append(path)
            cases.append(([(opened.group(1), None)], fields, "\n".join(body)))
            index += 1
        else:
            index += 1
    return cases


def plugin_cases(package):
    cases = []
    for module, place in sorted(layout.repo_plugins(package).items()):
        for directory, _, names in os.walk(os.path.join(package, place)):
            for name in sorted(names):
                if not name.endswith(".swift"):
                    continue
                path = os.path.join(directory, name)
                with open(path, encoding="utf-8") as handle:
                    text = handle.read()
                cases += plugin_case(text, os.path.relpath(path, package), module)
    return cases


def accessor_calls(text, module):
    """Every accessor call of plugin `module`'s section, in text order: (call, section, key, line,
    start). A call on `settings` reads the plugin's own section; one on the variable of a table
    loop reads that table. The call is matched in its line; `start` is where that line begins
    in `text`."""
    calls = []
    loops = []
    depth = 0
    start = 0
    for number, line in enumerate(text.split("\n"), 1):
        for loop in TABLE_LOOP.finditer(line):
            loops.append((loop.group(1) or loop.group(4), loop.group(2) or loop.group(3), depth))
        for call in CALL.finditer(line):
            if call.group(1) == "settings":
                calls.append((call, section_name(module), call.group(3), number, start))
                continue
            tables = [table for var, table, _ in loops if var == call.group(1)]
            if tables:
                calls.append((call, section_name(module) + "." + tables[-1], call.group(3), number, start))
        depth += line.count("{") - line.count("}")
        start += len(line) + 1
        loops = [loop for loop in loops if depth > loop[2]]
    return calls


def plugin_case(text, relative, module):
    types, _owners = type_names(text)
    declared = sorted((line, label) for label, line in types.items())
    cases = []
    for call, section, key, number, _start in accessor_calls(text, module):
        line = text.split("\n")[number - 1]
        owners = [label for until, label in declared if until <= number]
        owner = owners[-1] if owners else ""
        assigned = ASSIGNED.search(line[:call.end()])
        named = assigned and assigned.group(3) == key and assigned.group(2) == call.group(1) and assigned.group(1) != "_"
        field = ".".join(part for part in (owner, assigned.group(1)) if part) if named else ""
        cases.append(([(section, key)], [field] if field else [], text, relative))
    return cases


def section_name(module):
    return "plugin." + layout.plugin_name(module)


def type_names(text):
    types = {}
    for match in DECL.finditer(text):
        types[match.group(1)] = text.count("\n", 0, match.start()) + 1
    owners = {}
    for match in TYPED.finditer(text):
        owners[match.group(1)] = match.group(2) or match.group(3)
    return types, owners


def symbol_rows(path):
    rows = []
    with open(path, encoding="utf-8") as handle:
        for row in csv.DictReader(handle, delimiter="\t"):
            rows.append((row["file"], int(row["line"]), row["kind"], row["symbol"], int(row["refs"]), row["used_in"]))
    return rows


def readers(path_field, types, owners, rows, config_file):
    parts = path_field.split(".")
    owner = "Config"
    for name in parts[:-1]:
        owner = owners.get(name, owner)
    last = parts[-1]
    candidates = [row for row in rows if row[3] == last and row[0] == config_file and row[1] > types.get(owner, 0)]
    if not candidates:
        candidates = [row for row in rows if row[3] == last]
    if not candidates:
        return None, None, []
    used = [f for f in candidates[0][5].split(",") if f]
    return candidates[0][0], candidates[0][1], used


def is_test(path):
    # Membership is location: a plugin's suite is the directory Tests/ (docs/development.md, Writing a plugin).
    return TESTS in path or "/Tests/" in path.replace(os.sep, "/")


def key_rows(name, wildcard, fields, types, owners, rows, config_file):
    table = []
    for path_field in fields:
        declared_in, line, used = readers(path_field, types, owners, rows, config_file)
        product = sorted({f for f in used if not is_test(f) and f != config_file})
        tests = sorted({f for f in used if is_test(f)})
        table.append((name, wildcard, path_field, declared_in or "?", line or 0,
                      len(product), len(tests), ",".join(product), ",".join(tests)))
    if not fields:
        table.append((name, wildcard, "", "?", 0, 0, 0, "", ""))
    return table


def report(cases, text, rows, config_file):
    types, owners = type_names(text)
    table = []
    for keys, fields, _body in cases:
        for section, key in keys:
            name = ".".join(part for part in (section, "" if key is None else key) if part)
            table += key_rows(name, "*" if key is None else "", fields, types, owners, rows, config_file)
    return table


def plugin_report(cases, rows):
    table = []
    for keys, fields, text, config_file in cases:
        types, owners = type_names(text)
        for section, key in keys:
            table += key_rows(section + "." + key, "", fields, types, owners, rows, config_file)
    return table


def write(out, table):
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, "config-usage.tsv"), "w", encoding="utf-8") as handle:
        handle.write("key\twildcard\tfield\tdeclared_in\tline\tproduct_files\tselftest_files\tused_by_product\tused_by_selftests\n")
        for row in table:
            handle.write("\t".join(str(cell) for cell in row) + "\n")
    keys = sorted({row[0] + row[1] for row in table})
    unread = sorted({row[0] + row[1] for row in table if row[2] and row[5] == 0})
    unmapped = sorted({row[0] + row[1] for row in table if not row[2]})
    with open(os.path.join(out, "config-usage-summary.txt"), "w", encoding="utf-8") as handle:
        handle.write("keys: %d\n" % len(keys))
        handle.write("keys whose fields no file outside Config.swift and WmSelfTests reads: %d\n" % len(unread))
        for key in unread:
            handle.write("  %s\n" % key)
        handle.write("keys whose case writes no config field through a plain path: %d\n" % len(unmapped))
        for key in unmapped:
            handle.write("  %s\n" % key)


PROBE_CONFIG = r'''public struct Config {
    public var border = BorderConfig()
    public var overlay: OverlayConfig
    public var legacyPanelKeysSeen = false
}

public struct BorderConfig {
    public var size: Double = 1
    public var activeGlowRadius: Double = 2
}

public struct OverlayConfig {
    public var enabled = false
    public var window = 0
}

enum Parser {
    private typealias Field<Value> = WritableKeyPath<Config, Value>

    static let schema: [KeySpec] = [
        key("border", "size", \Config.border.size, doubleValue),
        key("border", "glow-radius", \Config.border.activeGlowRadius, doubleValue),
        key("overlay", "enabled", \Config.overlay.enabled, boolValue),
        KeySpec("overlay.app", nil) { key, value, config in
            config.legacyPanelKeysSeen = true
            return true
        },
    ]
}
'''

PROBE_PLUGIN = r'''import WmCore

struct WallpaperSettings {
    var directory = ""
    var screens: [Screen] = []

    init(_ settings: PluginSettings) {
        directory = settings.string("directory", default: "")
        _ = settings.string("never-assigned", default: "")
        screens = settings.tables(under: "screen").map { table in
            var screen = Screen()
            screen.place = table.string("directory", default: "")
            _ = table.string("never-assigned", default: "")
            return screen
        }
    }
}
'''

PROBE_XREF = """file\tline\tkind\tsymbol\trefs\tfiles\tused_in
plugins/Wallpaper/WallpaperSettings.swift\t4\tproperty\tdirectory\t3\t2\tplugins/Wallpaper/Plugin.swift,plugins/Wallpaper/Tests/SelfTestWallpaperPanel.swift
Sources/WmCore/Support/Config.swift\t5\tstruct\tBorderConfig\t0\t0\t
Sources/WmCore/Support/Config.swift\t6\tproperty\tsize\t9\t2\tSources/WmCore/UI/Draw.swift,Sources/WmSelfTests/SelfTestA.swift
Sources/WmCore/Support/Config.swift\t7\tproperty\tactiveGlowRadius\t3\t1\tSources/WmCore/UI/Draw.swift
Sources/WmCore/Support/Config.swift\t12\tproperty\tenabled\t2\t1\tSources/WmSelfTests/SelfTestA.swift
Sources/WmCore/Support/Config.swift\t13\tproperty\twindow\t5\t1\tSources/WmCore/Windows/W.swift
"""


def self_test():
    import tempfile
    with tempfile.TemporaryDirectory() as scratch:
        path = os.path.join(scratch, "xref-symbols.tsv")
        with open(path, "w", encoding="utf-8") as handle:
            handle.write(PROBE_XREF)
        rows = symbol_rows(path)
        table = report(config_cases(PROBE_CONFIG), PROBE_CONFIG, rows, layout.CORE + "/Support/Config.swift")
        got = {(row[0] + row[1], row[2]): (row[5], row[6]) for row in table}
        expected = {("border.size", "border.size"): (1, 1), ("border.glow-radius", "border.activeGlowRadius"): (1, 0),
                    ("overlay.enabled", "overlay.enabled"): (0, 1), ("overlay.app*", "legacyPanelKeysSeen"): (0, 0)}
        print("probe rows: %s" % sorted(got.items()))
        if got != expected:
            print("SELF-TEST FAILED: expected %s" % sorted(expected.items()))
            return 1
        plugin = plugin_report(plugin_case(PROBE_PLUGIN, "plugins/Wallpaper/WallpaperSettings.swift", "Wallpaper"), rows)
        got = {(row[0], row[2]): (row[5], row[6], row[3]) for row in plugin}
        expected = {("plugin.wallpaper.directory", "WallpaperSettings.directory"): (1, 1, "plugins/Wallpaper/WallpaperSettings.swift"),
                    ("plugin.wallpaper.never-assigned", ""): (0, 0, "?"),
                    ("plugin.wallpaper.screen.directory", "WallpaperSettings.place"): (0, 0, "?"),
                    ("plugin.wallpaper.screen.never-assigned", ""): (0, 0, "?")}
        print("plugin rows: %s" % sorted(got.items()))
        if got != expected:
            print("SELF-TEST FAILED: expected %s" % sorted(expected.items()))
            return 1
        write(scratch, table)
        with open(os.path.join(scratch, "config-usage-summary.txt"), encoding="utf-8") as handle:
            summary = handle.read()
        if "keys: 4" not in summary or "WmSelfTests reads: 2" not in summary or "  overlay.app" not in summary or "  overlay.enabled" not in summary:
            print("SELF-TEST FAILED: the summary does not count 4 keys and 2 unread keys")
            return 1
        print("SELF-TEST PASSED: keys map to the fields their case writes, readers come from the xref table, "
              "a field without a reader outside Config.swift is reported unread, "
              "a plugin's accessor call is a row under plugin.<name> with the field it is assigned to, "
              "and a call on the variable of a table loop is a key of that table")
        return 0


def main():
    parser = argparse.ArgumentParser(description="configuration keys and the code that reads them")
    parser.add_argument("--xref")
    parser.add_argument("--out")
    parser.add_argument("--package", default=os.path.dirname(TOOLS_DIR))
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        sys.exit(self_test())
    if not args.xref or not args.out:
        sys.exit(USAGE)
    config_file = os.path.join(layout.CORE, "Support", "Config.swift")
    with open(os.path.join(args.package, config_file), encoding="utf-8") as handle:
        text = handle.read()
    rows = symbol_rows(os.path.join(args.xref, "xref-symbols.tsv"))
    table = report(config_cases(text), text, rows, config_file) + plugin_report(plugin_cases(args.package), rows)
    write(args.out, table)
    print("config-usage: %d key-field rows -> %s" % (len(table), os.path.realpath(args.out)))


if __name__ == "__main__":
    main()
