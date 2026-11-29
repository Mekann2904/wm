#!/usr/bin/env python3

import argparse
import base64
import contextlib
import io
import itertools
import os
import re
import shutil
import sys
import tempfile

NUMBER = re.compile(r"[-+]?(?:\d*\.\d+|\d+\.?)(?:[eE][-+]?\d+)?")
PLUGIN_ROOTS = ("plugins", "external")
TARGETS = (
    ("AgentMonitor",
     "AgentAssets",
     (("pi", "#000=#fff"), ("codex", "currentColor=#fff"))),
    ("Dns",
     "DnsAssets",
     (("cloudflare", "currentColor=#fff"), ("google", "currentColor=#fff"))),
)
HEADER = (
    "import AppKit",
    "import Foundation",
    "",
    "enum BarAssets {",
    "    private static func svg(_ encoded: String) -> NSImage? {",
    "        guard let data = Data(base64Encoded: encoded),",
    "              let image = NSImage(data: data) else { return nil }",
    "        image.isTemplate = false",
    "        return image",
    "    }",
    "",
)


class Scanner:
    def __init__(self, text):
        self.text = text
        self.i = 0

    def skip_separators(self):
        while self.i < len(self.text) and self.text[self.i] in " \t\n\r,":
            self.i += 1

    def done(self):
        self.skip_separators()
        return self.i >= len(self.text)

    def number(self):
        self.skip_separators()
        match = NUMBER.match(self.text, self.i)
        if not match:
            return None
        self.i = match.end()
        return match.group(0)

    def flag(self):
        self.skip_separators()
        if self.i < len(self.text) and self.text[self.i] in "01":
            flag = self.text[self.i]
            self.i += 1
            return flag
        return None


def normalize_arc_data(data):
    scanner = Scanner(data)
    sets = []
    while not scanner.done():
        params = [scanner.number(), scanner.number(), scanner.number()]
        params += [scanner.flag(), scanner.flag()]
        params += [scanner.number(), scanner.number()]
        if any(param is None for param in params):
            return data
        sets.append(" ".join(params))
    return " " + " ".join(sets) + " " if sets else data


def normalize_path(path):
    parts = re.split(r"([a-zA-Z])", path)
    out = []
    i = 0
    while i < len(parts):
        part = parts[i]
        if len(part) == 1 and part.isalpha() and i + 1 < len(parts):
            data = parts[i + 1]
            if part in ("a", "A"):
                data = normalize_arc_data(data)
            out.append(part + data)
            i += 2
        else:
            out.append(part)
            i += 1
    return "".join(out)


def render(path, recolors):
    src = open(path, encoding="utf-8").read()
    for pair in recolors:
        frm, _, to = pair.partition("=")
        pattern = re.compile(re.escape(frm) + r"(?![0-9A-Fa-f])")
        src = pattern.sub(to, src)

    def fix_viewbox(match):
        tag = match.group(0)
        box = re.search(r'viewBox="0 0 ([\d.]+) ([\d.]+)"', tag)
        if not box:
            return tag
        size = box.group(1)
        tag = re.sub(r'width="[^"]*"', 'width="%s"' % size, tag)
        tag = re.sub(r'height="[^"]*"', 'height="%s"' % box.group(2), tag)
        return tag

    src = re.sub(r"<svg\b[^>]*>", fix_viewbox, src, count=1)
    src = re.sub(r'd="([^"]*)"', lambda m: 'd="%s"' % normalize_path(m.group(1)), src)
    return src


def embedded(path, recolors):
    return base64.b64encode(render(path, recolors).encode("utf-8")).decode("ascii")


def header(enum_name):
    return [("enum %s {" % enum_name) if line == "enum BarAssets {" else line for line in HEADER]


def swift_file(package_dir, asset_dir, enum_name, icons):
    lines = header(enum_name)
    for name, recolor in icons:
        lines.append("    static let %sIcon = svg(\"%s\")"
                     % (name, embedded(os.path.join(package_dir, asset_dir, name + ".svg"), [recolor])))
    lines.append("}")
    return "\n".join(lines) + "\n"


def target_paths(package_dir, module):
    for root in PLUGIN_ROOTS:
        place = os.path.join(root, module)
        if os.path.isdir(os.path.join(package_dir, place)):
            return os.path.join(place, "Assets"), os.path.join(place, "EmbeddedBarAssets.swift")
    return None


def shown(line):
    if line is None:
        return "<no line>"
    return "%s (%d characters)" % (line[:90].decode("utf-8", "replace"), len(line))


def check_one(package_dir, target):
    module, enum_name, icons = target
    paths = target_paths(package_dir, module)
    if paths is None:
        print("%s: neither %s nor %s is a directory" % (module, os.path.join("plugins", module), os.path.join("external", module)))
        return 1
    asset_dir, path = paths
    fresh = swift_file(package_dir, asset_dir, enum_name, icons).encode("utf-8")
    try:
        with open(os.path.join(package_dir, path), "rb") as handle:
            committed = handle.read()
    except FileNotFoundError:
        print("%s: missing; write it with embed-svg.py --write" % path)
        return 1
    if committed == fresh:
        print("embedded assets: PASS (%s, %d icons)" % (path, len(icons)))
        return 0
    for number, (expected, actual) in enumerate(itertools.zip_longest(committed.split(b"\n"), fresh.split(b"\n")), 1):
        if expected != actual:
            print("%s:%d: differs from a fresh render" % (path, number))
            print("   committed: %s" % shown(expected))
            print("   fresh:     %s" % shown(actual))
            return 1
    return 1


def check(package_dir, targets=TARGETS):
    return 1 if any(check_one(package_dir, target) for target in targets) else 0


def write(package_dir, targets=TARGETS):
    for module, enum_name, icons in targets:
        place = os.path.join("plugins", module)
        if not os.path.isdir(os.path.join(package_dir, place)):
            print("skipped %s: %s is not a directory; a plugin under external/ carries its generated file" % (module, place))
            continue
        path = os.path.join(place, "EmbeddedBarAssets.swift")
        with open(os.path.join(package_dir, path), "w", encoding="utf-8", newline="") as handle:
            handle.write(swift_file(package_dir, os.path.join(place, "Assets"), enum_name, icons))
        print("wrote %s" % path)
    return 0


def self_test():
    checks = []
    with tempfile.TemporaryDirectory() as scratch:
        fixtures = {
            os.path.join("plugins", "AgentMonitor", "Assets"): {
                "pi": '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16" width="24" height="24">'
                      '<path fill="#000" d="M0 0 L16 0 16 16z"/></svg>\n',
                "codex": '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 20 20" width="10" height="10">'
                         '<path fill="currentColor" d="m1 2a3 3 0 101 1"/></svg>\n',
            },
            os.path.join("plugins", "Dns", "Assets"): {
                "cloudflare": '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24">'
                              '<path fill="currentColor" d="M0 0 L24 0 24 24z"/></svg>\n',
                "google": '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24">'
                          '<path fill="currentColor" d="M0 0 L24 0 24 24z"/></svg>\n',
            },
        }
        for asset_dir, files in fixtures.items():
            os.makedirs(os.path.join(scratch, asset_dir))
            for name, text in files.items():
                with open(os.path.join(scratch, asset_dir, name + ".svg"), "w", encoding="utf-8") as handle:
                    handle.write(text)
        target = TARGETS[0]
        module, enum_name, icons = target
        asset_dir, path = target_paths(scratch, module)
        fresh = swift_file(scratch, asset_dir, enum_name, icons)
        lines = fresh.split("\n")
        checks.append(len(lines) == 15 and lines[-1] == "" and lines[:len(HEADER)] == ["enum AgentAssets {" if line == "enum BarAssets {" else line for line in HEADER]
                      and lines[11].startswith('    static let piIcon = svg("')
                      and lines[12].startswith('    static let codexIcon = svg("') and lines[13] == "}")

        def decoded(line):
            return base64.b64decode(line.split('svg("', 1)[1][:-2]).decode("utf-8")

        pi = decoded(lines[11])
        codex = decoded(lines[12])
        checks.append('fill="#fff"' in pi and 'width="16" height="16"' in pi and 'd="M0 0 L16 0 16 16z"' in pi)
        checks.append('fill="#fff"' in codex and 'width="20" height="20"' in codex and 'd="m1 2a 3 3 0 1 0 1 1 "' in codex)
        dns_asset_dir, dns_path = target_paths(scratch, TARGETS[1][0])
        dns_lines = swift_file(scratch, dns_asset_dir, TARGETS[1][1], TARGETS[1][2]).split("\n")
        checks.append(dns_lines[11].startswith('    static let cloudflareIcon = svg("')
                      and dns_lines[12].startswith('    static let googleIcon = svg("'))

        def checked(text):
            if text is not None:
                with open(os.path.join(scratch, path), "w", encoding="utf-8", newline="") as handle:
                    handle.write(text)
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                code = check(scratch, (target,))
            return code, output.getvalue()

        code, output = checked(None)
        checks.append(code == 1 and output == "%s: missing; write it with embed-svg.py --write\n" % path)
        code, output = checked(fresh)
        checks.append(code == 0 and output == "embedded assets: PASS (%s, 2 icons)\n" % path)
        start = lines[11].index('svg("') + 5
        stale = lines[11][:start] + ("Q" if lines[11][start] != "Q" else "R") + lines[11][start + 1:]
        code, output = checked(fresh.replace(lines[11], stale))
        report = output.split("\n")
        shown_committed = shown_fresh = ""
        if len(report) == 4 and report[1].startswith("   committed: ") and report[2].startswith("   fresh:     "):
            shown_committed = report[1][len("   committed: "):]
            shown_fresh = report[2][len("   fresh:     "):]
        checks.append(code == 1 and report[0] == "%s:12: differs from a fresh render" % path
                      and shown_committed[:start + 1] == stale[:start + 1]
                      and shown_fresh[:start + 1] == lines[11][:start + 1]
                      and "(%d characters)" % len(stale.encode("utf-8")) in shown_committed
                      and "(%d characters)" % len(lines[11].encode("utf-8")) in shown_fresh)
        code, output = checked(fresh + "\n")
        checks.append(code == 1 and output.startswith("%s:16: differs from a fresh render\n" % path))
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            write(scratch, (TARGETS[1],))
        code = check(scratch, (TARGETS[1],))
        checks.append(code == 0 and output.getvalue() == "wrote %s\n" % dns_path)
        os.makedirs(os.path.join(scratch, "external"))
        external = os.path.join("external", module)
        shutil.move(os.path.join(scratch, "plugins", module), os.path.join(scratch, external))
        with open(os.path.join(scratch, external, "EmbeddedBarAssets.swift"), "w", encoding="utf-8", newline="") as handle:
            handle.write(fresh)
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            code = check(scratch, (target,))
        checks.append(code == 0 and output.getvalue() == "embedded assets: PASS (%s, 2 icons)\n"
                      % os.path.join(external, "EmbeddedBarAssets.swift"))
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            skipped = write(scratch, (target,))
        checks.append(skipped == 0 and output.getvalue() ==
                      "skipped %s: %s is not a directory; a plugin under external/ carries its generated file\n"
                      % (module, os.path.join("plugins", module)))
        shutil.rmtree(os.path.join(scratch, external))
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            code = check(scratch, (target,))
        checks.append(code == 1 and output.getvalue() ==
                      "%s: neither %s nor %s is a directory\n"
                      % (module, os.path.join("plugins", module), os.path.join("external", module)))
    if all(checks):
        print("SELF-TEST PASSED: %d checks; a fixture pair of SVGs is recolored, resized to its view box and path-normalized, "
              "a matching file passes, a missing file, a hand-edited icon and an extra line each fail on their first differing line, "
              "the DNS plugin's asset file is written by --write and passes --check, a plugin under external/ passes --check "
              "at that root, --write leaves an external plugin alone, and a module in neither root fails naming both roots"
              % len(checks))
        return 0
    print("SELF-TEST FAILED: %s" % checks)
    return 1


def main():
    parser = argparse.ArgumentParser(description="Embed each module's icons as base64 in its Swift file, or check the committed ones.")
    parser.add_argument("svg", nargs="?", help="source SVG path, printed with the recolors applied")
    parser.add_argument(
        "--recolor",
        action="append",
        default=[],
        metavar="FROM=TO",
        help="plain string replacement, repeatable",
    )
    parser.add_argument("--write", action="store_true", help="write the two committed asset files from their icons")
    parser.add_argument("--check", action="store_true", help="compare the two committed asset files with fresh renders")
    parser.add_argument("--self-test", action="store_true", help="exercise the recolors, the comparison and the write on a fixture tree")
    arguments = parser.parse_args()
    package_dir = os.path.dirname(os.path.realpath(__file__))
    modes = [bool(arguments.svg), arguments.write, arguments.check, arguments.self_test]
    if sum(modes) != 1 or (arguments.recolor and not arguments.svg):
        parser.error("give exactly one of: SVG [--recolor FROM=TO], --write, --check, --self-test")
    if arguments.svg:
        sys.stdout.write(render(arguments.svg, arguments.recolor))
        return 0
    if arguments.write:
        return write(package_dir)
    if arguments.check:
        return check(package_dir)
    return self_test()


if __name__ == "__main__":
    sys.exit(main())
