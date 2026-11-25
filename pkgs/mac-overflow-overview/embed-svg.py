#!/usr/bin/env python3

import argparse
import re
import sys

NUMBER = re.compile(r"[-+]?(?:\d*\.\d+|\d+\.?)(?:[eE][-+]?\d+)?")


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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("svg", help="source SVG path")
    parser.add_argument(
        "--recolor",
        action="append",
        default=[],
        metavar="FROM=TO",
        help="plain string replacement, repeatable",
    )
    args = parser.parse_args()

    src = open(args.svg, encoding="utf-8").read()
    for pair in args.recolor:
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
    sys.stdout.write(src)


if __name__ == "__main__":
    main()
