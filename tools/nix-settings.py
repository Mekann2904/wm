#!/usr/bin/env python3
from __future__ import annotations

import argparse
import difflib
import importlib.util
import math
import os
import re
import sys

USAGE = """Generate the nix module that settings is evaluated against.

wm-settings.nix, in the package root, is the
evaluated module ({ lib }: lib.modules.evalModules ...) whose options.core is
a submodule of the root keys and of one submodule per section, whose
options.binds is an attrsOf str and whose options.plugin is a submodule with
one submodule per built-in plugin and attrsOf anything for any other name. One
leaf option per key carries the type and the default of that key. The keys come
from the key table of Sources/WmCore/Support/Config.swift and from the
PluginSettings accessor calls under plugins/, both read through
tools/config-usage.py; the defaults from the property declarations the key
paths and the default: arguments name, the ranges from validate (atLeast,
inside and a !(a...b).contains check) and from a call's `in: low...high`
argument; a table a plugin reads with tables(under:) is a listOf submodule. An
alias in Config.sectionAliases adds a copy of its plugin's options under
core.<alias>, for a file written before the plugin read its own section, with
OLDER_LISTS naming a list as that spelling did; the lists that are tables leave
the module as `tables` (an empty one renders no line), and the alias with its
own name and those list names as `sectionAliases`, which wm-config.nix renders
through. A double
key is a number, because the daemon's doubleValue parses an integer too. --check
fails when the committed file differs from a fresh generation and prints the
diff; --write replaces the file. --self-test generates from a fixture tree in a
temporary directory, compares the text with the expected module and fails on a
hand-edited row. The file is evaluated by tools/config-render-check.py; nix is
not needed here.

    python3 tools/nix-settings.py [--write | --check | --self-test] [--root DIR] [--schema FILE]"""

TOOLS = os.path.dirname(os.path.realpath(__file__))
SCHEMA = "wm-settings.nix"
PARSERS = {"boolValue": "bool", "intValue": "int", "doubleValue": "double", "stringValue": "string", "stringArrayValue": "strings",
           "workspaceSwitchValue": "switch"}
ACCESSORS = {"bool": "bool", "int": "int", "double": "double", "string": "string", "stringArray": "strings"}
SWIFT_TYPES = {"Bool": "bool", "Int": "int", "Double": "double", "String": "string", "[String]": "strings"}
LEAF_TYPES = {
    "bool": "types.bool",
    "int": "types.int",
    "double": "types.number",
    "string": "string",
    "strings": "types.listOf types.str",
    "switch": 'types.enum [ "cover" "drain" ]',
}
ENUM_CASE = re.compile(r"\w+\.(\w+)$")
ESCAPES = {"\\": "\\", '"': '"', "n": "\n", "t": "\t", "r": "\r"}
KEYWORDS = {"if", "then", "else", "assert", "with", "let", "inherit", "in", "rec", "or"}
MODIFIERS = r"(?:(?:public|private|fileprivate|internal|package|static|final|open|weak|lazy)\s+)*"
STRING = re.compile(r'"(?:[^"\\]|\\.)*"')
DECLARATION = re.compile(r"^\s*" + MODIFIERS + r"(?:struct|class|enum|actor)\s+(\w+)[^{=]*\{\s*$")
PROPERTY = re.compile(r"^\s*" + MODIFIERS + r"(?:let|var)\s+(\w+)\s*(?::\s*([^=]+?))?\s*=\s*(.+?)\s*$")
CONSTRUCTED = re.compile(r"(\w+)\s*\(\s*\)$")
QUOTED = re.compile(r'"((?:[^"\\]|\\.)*)"$')
WHOLE = re.compile(r"-?\d+$")
NUMBER = re.compile(r"-?\d+(?:\.\d+)?$")
# `default:` up to a following `, in:` or the end of the call.
DEFAULT_LABEL = re.compile(r"\bdefault:\s*(.+?)(?:,\s*in:\s*|$)", re.S)
RANGE_LABEL = re.compile(r"\bin:\s*(-?\d+(?:\.\d+)?)\.\.\.(-?\d+(?:\.\d+)?)(?:\s*\)|\s*$)")
ALIASES = re.compile(r"static let sectionAliases:\s*\[String:\s*String\]\s*=\s*\[([^\]]*)\]")
ALIAS = re.compile(r'"([^"]+)"\s*:\s*"([^"]+)"')
# The nix spelling of an aliased section, written before the plugin read its own, named a
# plugin's list differently: `core.panel.apps` is `plugin.panel.app`.
OLDER_LISTS = {"app": "apps"}
HELPER_RANGE = re.compile(
    r'^\s*(?:atLeast|inside)\("([^"]*)", "([^"]+)",\s*[^,]+,\s*(-?\d+(?:\.\d+)?)(?:\.\.\.(-?\d+(?:\.\d+)?))?,\s*\\', re.M)
DIRECT_RANGE = re.compile(
    r'if !\((-?\d+(?:\.\d+)?)\.\.\.(-?\d+(?:\.\d+)?)\)\.contains\([^\n]*\)\s*\{\n(?:[^\n]*\n){0,2}?\s*fail\("([^"]*)", "([^"]+)"')
WILDCARD_VALUE = re.compile(r"\b(\w+)\(value\)")
WILDCARD_FIELD = re.compile(r"\bconfig\.(\w+(?:\.\w+)*)\[\w+\]\s*=\s*parsed")
BARE = re.compile(r"[A-Za-z_][A-Za-z0-9_'-]*$")


def tool(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), os.path.join(TOOLS, name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


usage = tool("config-usage")


def refuse(where, detail):
    raise SystemExit("nix settings: %s: %s" % (where, detail))


def label(section, key):
    return ".".join(part for part in (section, key or "*") if part)


def declarations(text):
    props = {}
    owners = []
    stack = []
    depth = 0
    for line in text.split("\n"):
        code = STRING.sub('""', line)
        while stack and stack[-1][1] > depth:
            stack.pop()
        owners.append(stack[-1][0] if stack else "")
        declared = DECLARATION.match(code)
        if declared:
            props.setdefault(declared.group(1), {})
            stack.append((declared.group(1), depth + 1))
        elif stack and stack[-1][1] == depth:
            property = PROPERTY.match(line)
            if property:
                name, annotation, initializer = property.groups()
                props[stack[-1][0]][name] = (annotation.strip() if annotation else "", initializer.strip())
        depth += code.count("{") - code.count("}")
    return props, owners


def unquote(text, where):
    text = text.strip()
    found = QUOTED.fullmatch(text)
    if not found:
        refuse(where, "the default `%s` is not a string literal" % text)
    out, index = [], 0
    body = found.group(1)
    while index < len(body):
        if body[index] != "\\":
            out.append(body[index])
            index += 1
        elif index + 1 < len(body) and body[index + 1] in ESCAPES:
            out.append(ESCAPES[body[index + 1]])
            index += 2
        else:
            refuse(where, "the default %s has an escape this tool cannot read" % text)
    return "".join(out)


def literal(text, kind, where):
    text = text.strip()
    if kind == "int" and WHOLE.fullmatch(text):
        return int(text)
    if kind == "double" and NUMBER.fullmatch(text):
        return float(text)
    if kind == "bool" and text in ("true", "false"):
        return text == "true"
    if kind == "string":
        return unquote(text, where)
    if kind == "switch":
        case = ENUM_CASE.fullmatch(text)
        if case:
            return case.group(1)
    if kind == "strings" and text.startswith("[") and text.endswith("]"):
        if re.fullmatch(r"[\s,]*", STRING.sub("", text[1:-1])):
            return [unquote(item, where) for item in STRING.findall(text[1:-1])]
    refuse(where, "the default `%s` is not a %s literal this tool can read" % (text, kind))


def property_of(props, owner, part, where):
    if owner not in props or part not in props[owner]:
        refuse(where, "%s declares no property %s" % (owner, part))
    return props[owner][part]


def member(props, owner, path, where):
    for part in path[:-1]:
        annotation, initializer = property_of(props, owner, part, where)
        constructed = CONSTRUCTED.search(initializer)
        owner = annotation or (constructed.group(1) if constructed else "")
        if not owner:
            refuse(where, "%s has no declared type this tool can read" % ".".join(path[:-1]))
    return property_of(props, owner, path[-1], where)


def ranges_of(text):
    found = {}
    for section, key, low, high in HELPER_RANGE.findall(text):
        found["" if section == "root" else section, key] = (low, high or None)
    for low, high, section, key in DIRECT_RANGE.findall(text):
        found["" if section == "root" else section, key] = (low, high)
    return found


def nix_float(value):
    if not math.isfinite(value):
        raise SystemExit("nix settings: %r is not a finite number" % value)
    text = repr(value)
    if "e" in text:
        mantissa, exponent = text.split("e")
        return (mantissa if "." in mantissa else mantissa + ".0") + "e" + exponent
    return text if "." in text else text + ".0"


def nix_string(text):
    if any(ord(char) < 32 and char not in "\n\t\r" for char in text):
        raise SystemExit("nix settings: %r has a control character this tool cannot write" % text)
    for char, escaped in (("\\", "\\\\"), ('"', '\\"'), ("${", "\\${"), ("\n", "\\n"), ("\t", "\\t"), ("\r", "\\r")):
        text = text.replace(char, escaped)
    return '"' + text + '"'


def nix_value(value):
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, int):
        return str(value)
    if isinstance(value, float):
        return nix_float(value)
    if isinstance(value, str):
        return nix_string(value)
    if value:
        return "[ %s ]" % " ".join(nix_string(item) for item in value)
    return "[ ]"


def attr(name):
    return name if BARE.fullmatch(name) and name not in KEYWORDS else nix_string(name)


def leaf_type(kind, bound):
    if kind not in ("int", "double") or bound is None:
        return LEAF_TYPES[kind]
    low, high = bound
    if high is not None:
        return "types.%s.between %s %s" % ("ints" if kind == "int" else "numbers", low, high)
    if float(low) == 0:
        return "types.%s.%s" % ("ints" if kind == "int" else "numbers", "unsigned" if kind == "int" else "nonnegative")
    return LEAF_TYPES[kind]


def leaf(section, name, type_text, default_text):
    return {"shape": "leaf", "section": section, "name": name, "type": type_text, "default": default_text}


def group(section, name, shape, options, freeform=None):
    return {"shape": shape, "section": section, "name": name, "options": options, "freeform": freeform}


def core_options(text):
    where = os.path.join(usage.layout.CORE, "Support", "Config.swift")
    props, _owners = declarations(text)
    ranges = ranges_of(text)
    rows = []
    for names, fields, body in usage.config_cases(text):
        (section, key), = names
        at = "%s: %s" % (where, label(section, key))
        if key is None:
            parsed = WILDCARD_VALUE.search(body)
            assigned = WILDCARD_FIELD.search(body)
            if not parsed or not assigned:
                refuse(at, "a section that takes any key parses with one <kind>Value(value) call and assigns config.<path>[name]")
            _annotation, initializer = member(props, "Config", assigned.group(1).split("."), at)
            if initializer != "[:]":
                refuse(at, "the default of %s is `%s`, not the empty dictionary" % (assigned.group(1), initializer))
            rows.append(leaf("", section, "types.attrsOf %s" % leaf_type(PARSERS[parsed.group(1)], None), "{ }"))
            continue
        if len(fields) != 1 or usage.ENTRY.match(body) is None:
            refuse(at, "its row is not one key(...) entry writing one field")
        kind = PARSERS.get(usage.ENTRY.match(body).group(4))
        if kind is None:
            refuse(at, "its row parses with a function this tool does not know")
        _annotation, initializer = member(props, "Config", fields[0].split("."), at)
        rows.append(leaf(section, key, leaf_type(kind, ranges.get((section, key))), nix_value(literal(initializer, kind, at))))
    return rows


def call_arguments(text, start):
    depth = 1
    for index in range(start, len(text)):
        if text[index] == "(":
            depth += 1
        elif text[index] == ")":
            depth -= 1
            if depth == 0:
                return text[start:index]
    raise SystemExit("nix settings: the accessor call that starts at offset %d is not closed" % start)


def plugin_default(expr, scope, kind, at, seen=()):
    expr = expr.strip()
    named = re.fullmatch(r"(?:Self\.)?(\w+)", expr)
    if named and named.group(1) in scope and expr not in seen:
        return plugin_default(scope[named.group(1)][1], scope, kind, at, seen + (expr,))
    return literal(expr, kind, at)


def plugin_options(package):
    layout = usage.layout
    plugins = {layout.plugin_name(module): [] for module in sorted(layout.repo_plugins(package))}
    tables = {}
    for module, place in sorted(layout.repo_plugins(package).items()):
        for directory, _, names in os.walk(os.path.join(package, place)):
            for name in sorted(names):
                if not name.endswith(".swift"):
                    continue
                path = os.path.join(directory, name)
                relative = os.path.relpath(path, package)
                with open(path, encoding="utf-8") as handle:
                    text = handle.read()
                (props, owners) = declarations(text)
                for call, section, key, number, start in usage.accessor_calls(text, module):
                    at = "%s: %s.%s" % (relative, section, key)
                    arguments = call_arguments(text, start + call.end())
                    labeled = DEFAULT_LABEL.search(arguments)
                    if not labeled:
                        refuse(at, "its accessor call has no `default:` argument")
                    owner = owners[number - 1]
                    if owner not in props:
                        refuse(at, "its accessor call is outside every type of the file")
                    kind = ACCESSORS[call.group(2)]
                    bounds = RANGE_LABEL.search(arguments)
                    row = leaf(section, key, leaf_type(kind, bounds.groups() if bounds else None),
                               nix_value(plugin_default(labeled.group(1), props[owner], kind, at)))
                    parts = section.split(".")
                    if len(parts) == 2:
                        plugins[parts[1]].append(row)
                    else:
                        tables.setdefault(section, []).append(row)
    for section, rows in tables.items():
        _plugin, name, table = section.split(".", 2)
        plugins[name].append(group("plugin." + name, table, "list", rows))
    return sorted(plugins.items())


def section_aliases(text):
    declared = ALIASES.search(text)
    return ALIAS.findall(declared.group(1) if declared else "")


def alias_options(text, plugins):
    """A copy of an aliased plugin's options under `core.<alias>`, its lists under their older names."""
    rows = []
    for alias, target in section_aliases(text):
        options = [options for name, options in plugins if "plugin." + name == target]
        if not options:
            continue

        def older(row):
            if row["shape"] == "leaf":
                return leaf(alias, row["name"], row["type"], row["default"])
            return group(alias, OLDER_LISTS.get(row["name"], row["name"]), row["shape"], [older(option) for option in row["options"]])
        rows += [older(option) for option in options[0]]
    return rows


def row_lines(row, depth):
    pad = "  " * depth
    name = attr(row["name"])
    if row["shape"] == "leaf":
        if row["default"] is None:
            return ["%s%s = mkOption { type = %s; };" % (pad, name, row["type"])]
        return ["%s%s = mkOption { type = %s; default = %s; };" % (pad, name, row["type"], row["default"])]
    if row["shape"] == "list":
        head = ["%s%s = mkOption {" % (pad, name), "%s  type = types.listOf (types.submodule {" % pad]
        tail = ["%s  });" % pad, "%s  default = [ ];" % pad, "%s};" % pad]
    else:
        head = ["%s%s = mkOption {" % (pad, name), "%s  type = types.submodule {" % pad]
        if row["freeform"]:
            head.append("%s    freeformType = %s;" % (pad, row["freeform"]))
        tail = ["%s  };" % pad, "%s  default = { };" % pad, "%s};" % pad]
    if not row["options"]:
        return head + ["%s    options = { };" % pad] + tail
    inner = ["%s    options = {" % pad]
    inner += [line for option in row["options"] for line in row_lines(option, depth + 3)]
    return head + inner + ["%s    };" % pad] + tail


def core_tree(rows):
    entries = []
    sections = {}
    for row in rows:
        if row["shape"] == "leaf" and not row["section"]:
            entries.append(row)
            continue
        if row["section"] not in sections:
            sections[row["section"]] = group("", row["section"], "section", [])
            entries.append(sections[row["section"]])
        sections[row["section"]]["options"].append(row)
    return entries


def leaves(rows):
    return [row for row in rows if row["shape"] == "leaf"] + [
        leaf for row in rows if row["shape"] != "leaf" for leaf in leaves(row["options"])]


def table_sections(plugins):
    """The option paths of the lists that are tables, `plugin.<name>.<table>`."""
    return sorted("plugin.%s.%s" % (name, row["name"]) for name, options in plugins for row in options if row["shape"] == "list")


def module_text(rows, plugins, aliases=()):
    plugin = group("", "plugin", "section", [group("", name, "section", options) for name, options in plugins], "types.attrsOf types.anything")
    top = [group("", "core", "section", core_tree(rows)), leaf("", "binds", "types.attrsOf types.str", "{ }"), plugin]
    lines = [
        "{ lib }:",
        "let",
        "  inherit (lib) mkOption types;",
        "  string = types.either types.str types.path;",
        "in",
        "(lib.modules.evalModules {",
        "  modules = [",
        "    ({ ... }: {",
        "      options = {",
    ]
    lines += [line for row in top for line in row_lines(row, 4)]
    lines += ["      };", "    })", "  ];", "})"]
    tables = table_sections(plugins)
    if any(row["section"] == "window" and row["shape"] == "list" for row in rows):
        tables.append("window.rule")
    lines += [
        "// {",
        "  # The lists that are tables: one [plugin.<name>.<table>.<n>] per entry, and no line when empty.",
        "  tables = [%s ];" % "".join(" " + nix_string(table) for table in tables),
    ]
    if aliases:
        renames = sorted({older + " = " + nix_string(table) + ";" for table, older in OLDER_LISTS.items()})
        lines += [
            "  # The sections a file wrote under a plugin's alias (Config.sectionAliases), for wm-config.nix:",
            "  # `core.<name>` renders [<name>] under `own`, and `lists` names each table as the older spelling did.",
            "  sectionAliases = [",
        ] + ["    { name = %s; own = %s; lists = { %s }; }" % (nix_string(alias), nix_string(target), " ".join(renames))
             for alias, target in aliases]
        lines += ["  ];"]
    lines += ["}"]
    return "\n".join(lines) + "\n"


def generate(package):
    with open(os.path.join(package, usage.layout.CORE, "Support", "Config.swift"), encoding="utf-8") as handle:
        config = handle.read()
        rows = core_options(config)
    if "var windowRules:" in config:
        selectors = [leaf("window.rule", name, "types.str", '""')
                     for name in ("app-id", "owner", "title-contains")]
        action = leaf("window.rule", "action", 'types.enum [ "tile" "float" "ignore" ]', None)
        rows.append(group("window", "rule", "list", selectors + [action]))
    plugins = plugin_options(package)
    rows += alias_options(config, plugins)
    return module_text(rows, plugins, section_aliases(config)), (
        len(leaves(rows)), sum(len(options) for _name, options in plugins), len(plugins))


def schema_file(package, given):
    return given or os.path.join(os.path.abspath(package), SCHEMA)


def shown(package, path):
    path = os.path.abspath(path)
    if os.path.commonpath([path, os.path.abspath(package)]) == os.sep:
        return path
    return os.path.relpath(path, TOOLS)


def compare(package, path, write=False):
    fresh, counts = generate(package)
    summary = "%d core options, %d plugin options, %d plugins" % counts
    name = shown(package, path)
    committed = None
    if os.path.exists(path):
        with open(path, encoding="utf-8") as handle:
            committed = handle.read()
    if committed == fresh:
        print("nix settings: PASS (%s)" % summary)
        return 0
    if write:
        with open(path, "w", encoding="utf-8") as handle:
            handle.write(fresh)
        print("nix settings: wrote %s (%s)" % (name, summary))
        return 0
    if committed is None:
        print("nix settings: FAIL (there is no committed %s; --write writes it)" % name)
        return 1
    sys.stdout.writelines(difflib.unified_diff(
        committed.splitlines(keepends=True), fresh.splitlines(keepends=True), fromfile=name, tofile="generated"))
    print("nix settings: FAIL (the committed module differs from a fresh generation; --write replaces it)")
    return 1


FIXTURE_CONFIG = r'''import Foundation

public enum WorkspaceSwitch: String {
    case cover, drain
}

public struct Config {
    public var visibleColumns: Int = 2
    public var innerGap: Double = 8
    public var label = "none"
    public var hosts: [String] = []
    public var workspaceSwitch = WorkspaceSwitch.cover
    public var radii: [String: Double] = [:]

    public static let sectionAliases: [String: String] = ["side": "plugin.alpha"]

    public init() {}

    private static func key<Value>(
        _ section: String,
        _ key: String,
        _ path: WritableKeyPath<Config, Value>,
        _ parse: @escaping (String) -> Value?
    ) -> KeySpec {
        KeySpec(section, key) { _, value, config in
            config[keyPath: path] = parse(value)!
            return true
        }
    }

    private static let schema: [KeySpec] = [
        key("", "visible-columns", \Config.visibleColumns, intValue),
        key("layout", "inner-gap", \Config.innerGap, doubleValue),
        key("layout", "label", \Config.label, stringValue),
        key("bar", "remote-agent-hosts", \Config.hosts, stringArrayValue),
        key("animation", "workspace-switch", \Config.workspaceSwitch, workspaceSwitchValue),
        KeySpec("border.corner-radius-overrides", nil) { key, value, config in
            guard let name = unquoted(key), let parsed = doubleValue(value) else { return false }
            config.radii[name] = parsed
            return true
        },
    ]

    private static func workspaceSwitchValue(_ text: String) -> WorkspaceSwitch? {
        stringValue(text).flatMap(WorkspaceSwitch.init(rawValue:))
    }

    private mutating func validate(_ lines: [String: [String: Int]], _ slots: [String]) -> [ConfigIssue] {
        var issues: [ConfigIssue] = []
        func fail(_ section: String, _ key: String, _ detail: String) {
            issues.append(ConfigIssue(line: 0, section: section, message: detail))
        }
        func atLeast(_ section: String, _ key: String, _ value: Double, _ minimum: Double, _ path: Field<Double>) {
            guard value < minimum else { return }
            fail(section, key, "is below \(minimum)")
        }
        func inside(
            _ section: String, _ key: String, _ value: Double, _ bounds: ClosedRange<Double>, _ path: Field<Double>
        ) {
            guard !bounds.contains(value) else { return }
            fail(section, key, "is outside")
        }
        if !(1...3).contains(visibleColumns) {
            let value = String(visibleColumns)
            fail("root", "visible-columns", "= \(value) is outside 1...3")
        }
        atLeast("layout", "inner-gap", innerGap, 0, \.innerGap)
        return issues
    }
}
'''
FIXTURE_PLUGIN = '''import WmCore

struct Screen {
    var place = ""
}

struct AlphaSettings {
    static let fallback = "a ${x} \\"q\\"\"

    var width: Double = 320
    var name = fallback
    var screens: [Screen] = []

    init(_ settings: PluginSettings) {
        width = settings.double("width", default: width, in: 100...800)
        name = settings.string("name", default: Self.fallback)
        screens = settings.tables(under: "app").map { table in
            var screen = Screen()
            screen.place = table.string("place", default: "")
            return screen
        }
    }
}
'''''
FIXTURE_SOURCES = {
    "Sources/WmCore/Support/Config.swift": FIXTURE_CONFIG,
    "plugins/Alpha/AlphaSettings.swift": FIXTURE_PLUGIN,
    "plugins/Beta/Plugin.swift": "enum Beta {}\n",
}
EXPECTED = r"""{ lib }:
let
  inherit (lib) mkOption types;
  string = types.either types.str types.path;
in
(lib.modules.evalModules {
  modules = [
    ({ ... }: {
      options = {
        core = mkOption {
          type = types.submodule {
            options = {
              visible-columns = mkOption { type = types.ints.between 1 3; default = 2; };
              layout = mkOption {
                type = types.submodule {
                  options = {
                    inner-gap = mkOption { type = types.numbers.nonnegative; default = 8.0; };
                    label = mkOption { type = string; default = "none"; };
                  };
                };
                default = { };
              };
              bar = mkOption {
                type = types.submodule {
                  options = {
                    remote-agent-hosts = mkOption { type = types.listOf types.str; default = [ ]; };
                  };
                };
                default = { };
              };
              animation = mkOption {
                type = types.submodule {
                  options = {
                    workspace-switch = mkOption { type = types.enum [ "cover" "drain" ]; default = "cover"; };
                  };
                };
                default = { };
              };
              "border.corner-radius-overrides" = mkOption { type = types.attrsOf types.number; default = { }; };
              side = mkOption {
                type = types.submodule {
                  options = {
                    width = mkOption { type = types.numbers.between 100 800; default = 320.0; };
                    name = mkOption { type = string; default = "a \${x} \"q\""; };
                    apps = mkOption {
                      type = types.listOf (types.submodule {
                        options = {
                          place = mkOption { type = string; default = ""; };
                        };
                      });
                      default = [ ];
                    };
                  };
                };
                default = { };
              };
            };
          };
          default = { };
        };
        binds = mkOption { type = types.attrsOf types.str; default = { }; };
        plugin = mkOption {
          type = types.submodule {
            freeformType = types.attrsOf types.anything;
            options = {
              alpha = mkOption {
                type = types.submodule {
                  options = {
                    width = mkOption { type = types.numbers.between 100 800; default = 320.0; };
                    name = mkOption { type = string; default = "a \${x} \"q\""; };
                    app = mkOption {
                      type = types.listOf (types.submodule {
                        options = {
                          place = mkOption { type = string; default = ""; };
                        };
                      });
                      default = [ ];
                    };
                  };
                };
                default = { };
              };
              beta = mkOption {
                type = types.submodule {
                  options = { };
                };
                default = { };
              };
            };
          };
          default = { };
        };
      };
    })
  ];
})
// {
  # The lists that are tables: one [plugin.<name>.<table>.<n>] per entry, and no line when empty.
  tables = [ "plugin.alpha.app" ];
  # The sections a file wrote under a plugin's alias (Config.sectionAliases), for wm-config.nix:
  # `core.<name>` renders [<name>] under `own`, and `lists` names each table as the older spelling did.
  sectionAliases = [
    { name = "side"; own = "plugin.alpha"; lists = { apps = "app"; }; }
  ];
}
"""


def self_test():
    import io
    import tempfile
    with tempfile.TemporaryDirectory(prefix="nix-settings-probe-") as scratch:
        package = os.path.join(scratch, "package")
        for name, text in FIXTURE_SOURCES.items():
            path = os.path.join(package, name)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w", encoding="utf-8") as handle:
                handle.write(text)
        schema = os.path.join(scratch, SCHEMA)
        fresh, counts = generate(package)
        if fresh != EXPECTED:
            sys.stdout.writelines(difflib.unified_diff(
                EXPECTED.splitlines(keepends=True), fresh.splitlines(keepends=True), fromfile="expected", tofile="fixture"))
            print("SELF-TEST FAILED: the fixture tree does not generate the expected module")
            return 1
        codes, outputs = [], []
        real_stdout = sys.stdout
        sys.stdout = printed = io.StringIO()
        row = "inner-gap = mkOption { type = types.numbers.nonnegative; default = 8.0; };"
        try:
            for write in (False, True, False, True):
                codes.append(compare(package, schema, write=write))
                outputs.append(printed.getvalue())
                printed.seek(0)
                printed.truncate()
            with open(schema, encoding="utf-8") as handle:
                written = handle.read()
            with open(schema, "w", encoding="utf-8") as handle:
                handle.write(written.replace(row, row.replace("types.numbers.nonnegative", "types.number")))
            codes.append(compare(package, schema))
            outputs.append(printed.getvalue())
        finally:
            sys.stdout = real_stdout
        with open(os.path.join(package, "Sources/WmCore/Support/Config.swift"), "w", encoding="utf-8") as handle:
            handle.write(FIXTURE_CONFIG.replace("public var innerGap: Double = 8", "public var innerGap: Double = gap"))
        try:
            generate(package)
            refused = ""
        except SystemExit as error:
            refused = str(error)
    missing, wrote, passed, rewrote, edited = outputs
    if counts != (9, 3, 2) or codes != [1, 0, 0, 0, 1]:
        print("".join(outputs))
        print("SELF-TEST FAILED: a missing file, --write, --check, a second --write and a hand-edited row exit %s, not 1, 0, 0, 0 and 1 "
              "(%d core options, %d plugin options, %d plugins)" % (codes, *counts))
        return 1
    if ("FAIL (there is no committed" not in missing or "wrote " not in wrote or "PASS (9 core options, 3 plugin options, 2 plugins)" not in passed
            or not re.search(r"^-+\s*" + re.escape(row.replace("types.numbers.nonnegative", "types.number")) + r"$", edited, re.M)
            or not re.search(r"^\++\s*" + re.escape(row) + r"$", edited, re.M)
            or "FAIL (the committed module differs" not in edited or written != EXPECTED):
        print("".join(outputs))
        print("SELF-TEST FAILED: a missing file, --write, a passing check or a hand-edited row does not print its own line, "
              "or a second --write changed the file")
        return 1
    if "Config.swift: layout.inner-gap: the default `gap` is not a double literal" not in refused:
        print("SELF-TEST FAILED: a default this tool cannot read was not refused naming the key: %r" % refused)
        return 1
    store = "/nix/store/00000000000000000000000000000000-wm-settings.nix"
    names = (shown(package, schema), shown(package, store))
    if names[1] != store or names[0] != os.path.relpath(schema, TOOLS):
        print("SELF-TEST FAILED: a schema file inside the tree is not shown relative to tools/ and a store path is not shown as itself: %r" % (names,))
        return 1
    if 'tables = [ "plugin.alpha.app" ];' not in EXPECTED or "own = \"plugin.alpha\"; lists = { apps = \"app\"; }" not in EXPECTED:
        print("SELF-TEST FAILED: the expected module names the plugin's table list and the alias's own name and list names")
        return 1
    print("SELF-TEST PASSED: a fixture tree with a root key, a section, a dotted section, a list, a plugin key with a range, "
          "a plugin table, an alias of that plugin's section and a plugin without settings generates the expected module, "
          "which names its table lists and the alias; "
          "a missing file fails, --write writes it, --check passes, "
          "a second --write leaves it, a hand-edited row fails with its diff, an unreadable default is refused, "
          "and the file is named relative to tools/ inside the tree and as itself from the store")
    return 0


def main():
    parser = argparse.ArgumentParser(description="generate the nix module that settings is evaluated against", usage=USAGE)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--write", action="store_true")
    mode.add_argument("--check", action="store_true")
    mode.add_argument("--self-test", action="store_true")
    parser.add_argument("--root", default=os.path.dirname(TOOLS))
    parser.add_argument("--schema", metavar="FILE")
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    return compare(args.root, schema_file(args.root, args.schema), write=args.write)


if __name__ == "__main__":
    sys.exit(main())
