#!/usr/bin/env python3
"""readme-examples.py: the README's four examples are copies of what the flake evaluates

README.md's "Four ways to take it" holds four fenced blocks. Each is a copy of a tracked
source, and a check of the flake builds that source:

  1. Home Manager, no argument     equal to home-manager/example.nix without its leading comment
                                   (built: the example home of the homeManager check)
  2. The flake's packages          every .#name is a name flake.nix assigns under packages
                                   (built: nix flake check builds each package)
  3. Home Manager with settings    equal to the lines of the configured home of
                                   home-manager/check.nix (built: the configured home)
  4. A plugin of one's own         equal, statement for statement, to the arguments of the
                                   fixture cell of wm-profile.nix (built: the matrix check)

A README that drifts from a source fails with the block named; a source that changes takes
its README block along, in the same commit.

    python3 tools/readme-examples.py --check [--package DIR]
    python3 tools/readme-examples.py --self-test

The self-test runs on fixture sources: the repository's flake.nix, home-manager/ and
wm-profile.nix are not in the package's source, so --check reads them from the tree.
Exit status is 0 when the four copies hold.
"""
from __future__ import annotations

import argparse
import os
import re
import sys
import textwrap

TOOLS = os.path.dirname(os.path.realpath(__file__))
ROOT = os.path.dirname(TOOLS)
HEADER = "### Four ways to take it"
LANGUAGES = ["nix", "sh", "nix", "nix"]
NAMES = ["Home Manager, no argument", "the flake's packages", "Home Manager with settings", "a plugin of one's own"]


def read(root, relative):
    with open(os.path.join(root, relative), encoding="utf-8") as handle:
        return handle.read()


def blocks(readme):
    """The fenced blocks of the section, as (language, text), up to the next heading of any level."""
    lines = readme.split("\n")
    if HEADER not in lines:
        return None
    found, current, opened = [], None, None
    for line in lines[lines.index(HEADER) + 1:]:
        if line.startswith("#"):
            break
        if opened is not None:
            if line.startswith("```"):
                found.append((opened, "\n".join(current)))
                opened = None
            else:
                current.append(line)
        elif line.startswith("```"):
            opened, current = line[3:].strip(), []
    return found


def after_comment(text):
    """A Nix file without the comment block that leads it."""
    lines = text.split("\n")
    while lines and (lines[0].startswith("#") or not lines[0].strip()):
        lines.pop(0)
    return "\n".join(lines).rstrip("\n")


def package_names(flake):
    """The names flake.nix assigns under packages, in order."""
    lines = flake.split("\n")
    start = next((i for i, line in enumerate(lines) if re.match(r"\s+packages = ", line)), None)
    if start is None:
        return None
    depth, names = 0, []
    for line in lines[start + 1:]:
        match = re.match(r"\s+inherit \(.*\) ([\w ]+);", line)
        found = match.group(1).split() if match else [m.group(1)] if (m := re.match(r"\s+(\w+) = ", line)) else []
        names += [name for name in found if name not in names]
        depth += line.count("{") - line.count("}")
        if depth == 0 and names:
            break
    return names


def home_lines(check, name):
    """The module lines of `<name> = home { ... };` in check.nix, dedented."""
    match = re.search(r"^  %s = home \{\n(.*?)^  \};" % re.escape(name), check, re.S | re.M)
    return textwrap.dedent(match.group(1)).rstrip("\n") if match else None


def statements(text):
    """`a = b; c = d;` as a list, without a space or a line break in any statement."""
    return ["".join(part.split()) for part in text.split(";") if part.strip()]


def fixture_arguments(profile):
    """The arguments of the fixture cell of wm-profile.nix, as statements."""
    match = re.search(r"fixture = mkProfile \{(.*?)\};", profile, re.S)
    return statements(match.group(1)) if match else None


def call_arguments(block):
    """The statements between the braces of a block's first `callPackage ... {`."""
    match = re.search(r"pkgs\.callPackage[^\n]*\{(.*?)\};", block, re.S)
    return statements(match.group(1)) if match else None


def compare(readme, example, flake, check, profile):
    """The problems of four blocks against their sources; none when they hold."""
    found = blocks(readme)
    if found is None:
        return ["README.md has no section '%s'" % HEADER]
    problems = []
    if len(found) != len(LANGUAGES):
        problems.append("the section holds %d blocks, not %d" % (len(found), len(LANGUAGES)))
    for index, (language, text) in enumerate(found[:len(LANGUAGES)]):
        number = index + 1
        if language != LANGUAGES[index]:
            problems.append("block %d (%s) is a %s block, not %s" % (number, NAMES[index], language or "plain", LANGUAGES[index]))
        if index == 0 and text != after_comment(example):
            problems.append("block 1 (%s) differs from home-manager/example.nix" % NAMES[index])
        if index == 1:
            names = package_names(flake)
            for name in re.findall(r"\.#(\S+)", text):
                if names is None or name not in names:
                    problems.append("block 2 (%s) names .#%s, which flake.nix does not assign under packages" % (NAMES[index], name))
        if index == 2 and text != home_lines(check, "configured"):
            problems.append("block 3 (%s) differs from the configured home of home-manager/check.nix" % NAMES[index])
        if index == 3:
            if "pkgs.callPackage" not in text:
                problems.append("block 4 (%s) does not call pkgs.callPackage" % NAMES[index])
            elif call_arguments(text) != fixture_arguments(profile):
                problems.append("block 4 (%s) differs from the arguments of the fixture cell of wm-profile.nix" % NAMES[index])
    return problems


def run(root=ROOT, report=print):
    problems = compare(read(root, "README.md"), read(root, "home-manager/example.nix"), read(root, "flake.nix"),
                       read(root, "home-manager/check.nix"), read(root, "wm-profile.nix"))
    for problem in problems:
        report("examples FAIL: %s" % problem)
    if not problems:
        report("examples PASS: 4 blocks, each a copy of what the flake evaluates")
    return 1 if problems else 0


SELF_TEST_README = """# fixture

%s

Lead-in.

```nix
{
  services.wm.enable = true;
}
```

```sh
nix build .#minimal
nix build .#default
```

```nix
services.wm.enable = true;
services.wm.settings.core.visible-columns = 3;
```

```nix
wm = pkgs.callPackage /path/to/wm {
  plugins = [ "Fixture" ];
  pluginSources.Fixture = ./tests/fixture-plugin;
};
```

## Next section
""" % HEADER
SELF_TEST_EXAMPLE = "# A comment.\n# Another.\n\n{\n  services.wm.enable = true;\n}\n"
SELF_TEST_FLAKE = """      lib.wm.mkProfile = pkgs: (pkgs.callPackage ./lib.nix { }).mkProfile;

      packages = forSystem (system:
        let pkgs = nixpkgs.legacyPackages.${system};
        in {
          default = pkgs.callPackage ./default.nix { };
          inherit (pkgs.callPackage ./verify.nix { }) minimal fixture;
        });

      checks = everySystem (system:
"""
SELF_TEST_CHECK = """  configured = home {
    services.wm.enable = true;
    services.wm.settings.core.visible-columns = 3;
  };
"""
SELF_TEST_PROFILE = "          fixture = mkProfile { plugins = [ \"Fixture\" ]; pluginSources.Fixture = ./tests/fixture-plugin; };\n"


def self_test():
    checks = []

    def holds(readme=SELF_TEST_README, example=SELF_TEST_EXAMPLE, flake=SELF_TEST_FLAKE, check=SELF_TEST_CHECK, profile=SELF_TEST_PROFILE):
        return compare(readme, example, flake, check, profile)

    def swap(old, new):
        return SELF_TEST_README.replace(old, new, 1)

    checks.append(("the four copies of their sources pass", holds() == []))
    checks.append(("a block that differs names its block",
                   [p.split(" (")[0] for p in holds(readme=swap("services.wm.enable = true;\n}\n```", "services.wm.enable = false;\n}\n```"))] == ["block 1"]
                   and holds(readme=swap("visible-columns = 3;", "visible-columns = 4;"))[0].startswith("block 3")))
    checks.append(("the comment that leads example.nix is no part of the copy",
                   holds(example="# changed\n" + SELF_TEST_EXAMPLE) == []))
    checks.append(("a name flake.nix does not assign fails, one it assigns passes",
                   holds(readme=swap(".#minimal", ".#nope"))[0].startswith("block 2")
                   and holds(readme=swap(".#minimal", ".#fixture")) == []))
    checks.append(("flake.nix without packages fails every name",
                   holds(readme=swap(".#default", ".#default"), flake="") [0].startswith("block 2")))
    checks.append(("the plugin block: spaces and line breaks are no difference, a missing or an added argument is",
                   holds(readme=swap('plugins = [ "Fixture" ];\n  pluginSources.Fixture = ./tests/fixture-plugin;',
                                     'plugins = ["Fixture"];\n\n  pluginSources.Fixture\n    = ./tests/fixture-plugin;')) == []
                   and holds(readme=swap('plugins = [ "Fixture" ];\n', ''))[0].startswith("block 4")
                   and holds(readme=swap('pluginSources.Fixture = ./tests/fixture-plugin;', 'pluginSources.Fixture = ./tests/fixture-plugin;\n  settings = { };'))[0].startswith("block 4")))
    checks.append(("a plugin block that does not call callPackage fails",
                   holds(readme=swap("pkgs.callPackage /path/to/wm {", "pkgs.fetchTarball /path/to/wm {"))[0].startswith("block 4")))
    checks.append(("a block in the wrong language, a fifth block and a missing section fail",
                   holds(readme=swap("```sh\nnix build", "```nix\nnix build"))[0].startswith("block 2")
                   and holds(readme=SELF_TEST_README.replace("## Next section", "```nix\nx = 1;\n```\n\n## Next section"))[0] == "the section holds 5 blocks, not 4"
                   and holds(readme=SELF_TEST_README.replace(HEADER, "### Other")) == ["README.md has no section '%s'" % HEADER]))
    failed = [name for name, held in checks if not held]
    if failed:
        print("SELF-TEST FAILED: %s" % "; ".join(failed))
        return 1
    print("SELF-TEST PASSED: %d checks; four blocks, each a copy of a tracked source a check of the flake builds" % len(checks))
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--check", action="store_true", help="compare README.md's four blocks with their sources")
    parser.add_argument("--package", default=ROOT, help="the repository root (default: the one this file is in)")
    parser.add_argument("--self-test", action="store_true", help="run against fixture sources and the repository's")
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    if not args.check:
        parser.error("pass --check or --self-test")
    return run(os.path.realpath(args.package))


if __name__ == "__main__":
    sys.exit(main())
