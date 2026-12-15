#!/usr/bin/env python3
"""nix-profile-check.py: one profile value, one package, by evaluation

Evaluates wm-profile.nix, default.nix, lib.nix and verify.nix with the nixpkgs of
NIX_PATH and no build, and holds the profile to its rules: the package is the
deployment check for every argument, settings render apart from the Swift build
and never rebuild it, the order of a selection is kept, the matrix is the same
derivation whatever the profile says, and the three entries return that one
package. flake.nix returns the same derivations from the same files, and the
nixpkgs of its lock is the one NIX_PATH names (the flake is read as the clean
Git tree the judge reads; a dirty tree makes the pin rules false). Then it
passes each bad argument and requires the evaluation to stop with a message
that names the argument.

    python3 tools/nix-profile-check.py
    python3 tools/nix-profile-check.py --self-test

Exit status is 0 when every rule holds, and 1 with the broken rules named.
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys

TOOLS = os.path.dirname(os.path.realpath(__file__))
PACKAGE = os.path.dirname(TOOLS)

POSITIVE = r'''
let
  pkgs = import <nixpkgs> {};
  mk = (pkgs.callPackage ./wm-profile.nix { }).mkProfile;
  drv = profile: profile.package.drvPath;
  three = { core.visible-columns = 3; };
  four = { core.visible-columns = 4; };
  fixture = ./tests/fixture-plugin;
  plain = mk { };
  empty = mk { settings = { }; };
  withThree = mk { settings = three; };
  withFour = mk { settings = four; };
  first = mk { plugins = [ "Overview" "Wallpaper" ]; };
  second = mk { plugins = [ "Wallpaper" "Overview" ]; };
  extended = mk {
    plugins = [ "Fixture" "Overview" ];
    pluginSources.Fixture = fixture;
    settings = three;
  };
  asset = mk { settings = { plugin.wallpaper.directory = fixture; }; };
  named = mk { settings = { plugin.wallpaper.directory = "/Users/nobody/Pictures"; }; };
  zenOnly = mk { plugins = [ "Zen" ]; };
  noBar = mk { plugins = [ "Zen" ]; barHost = false; };
  # callPackage fills an argument it is not given from pkgs when pkgs has a name of it: no argument of
  # the two entries called through it may be an attribute of pkgs (`pkgs.bar` is a package, so not `bar`).
  injected = entries:
    builtins.filter (name: pkgs ? ${name})
      (builtins.filter (name: name != "callPackage") (builtins.attrNames (builtins.functionArgs (import entries))));
  render = (import ./wm-config.nix { inherit (pkgs) lib; }).toConfigText;
  assetText = render { plugin.wallpaper.directory = fixture; };
  # The dependency itself is proven by a build in judge.sh (stage `asset`): a derivation's
  # inputs are not visible to nix-instantiate --eval.
  source = builtins.head (builtins.attrNames (builtins.getContext assetText));
  store = builtins.match ".+-fixture-plugin" source != null
    && builtins.match ".*directory = \"${source}\".*" assetText != null;
  root = args: pkgs.callPackage ./default.nix args;
  verify = args: pkgs.callPackage ./verify.nix args;
  lib = pkgs.callPackage ./lib.nix { };
  # flake.nix: its outputs function over this pkgs, and the flake as its lock holds it.
  system = builtins.currentSystem;
  flake = (import ./flake.nix).outputs {
    self = { outPath = ./.; };
    nixpkgs = { legacyPackages.${system} = pkgs; lib = pkgs.lib; outPath = pkgs.path; source = pkgs.path; };
  };
  locked = builtins.getFlake ("git+file://" + toString ./.);
  # The tree NIX_PATH names, held to the lock's hash: `builtins.path` with the lock's narHash is the
  # store path of that content, where an import of the search path would copy the tree under another
  # name and another hash.
  nixpkgsHere = builtins.path { path = <nixpkgs>; name = "source"; sha256 = locked.inputs.nixpkgs.sourceInfo.narHash; };
in builtins.mapAttrs (_: fact: builtins.tryEval (builtins.deepSeq fact fact)) {
  "the package is the deployment check: no settings" = plain.package == plain.checks.deployment;
  "the package is the deployment check: empty settings" = empty.package == empty.checks.deployment;
  "the package is the deployment check: a partial selection" = first.package == first.checks.deployment;
  "the package is the deployment check: external, settings" = extended.package == extended.checks.deployment;
  "without settings the package is the build and nothing is rendered" =
    plain.package == plain.bare && plain.config == null;
  "empty settings render a configuration and wrap the build" =
    empty.config != null && empty.package != empty.bare && empty.package.name == "wm-config";
  "settings do not rebuild the Swift product, and do change the package" =
    withThree.bare == plain.bare && withFour.bare == plain.bare && withThree.package != withFour.package
    && withThree.package != plain.package;
  "a selection keeps its order" = drv first != drv second && first.plugins == [ "Overview" "Wallpaper" ];
  "barHost unset follows the selection: null, true and the default are one build" =
    drv (mk { barHost = null; }) == drv plain && drv (mk { barHost = true; }) == drv plain;
  "barHost false is another build of the same selection, and leaves the matrix alone" =
    drv noBar != drv zenOnly && noBar.plugins == [ "Zen" ] && noBar.checks.matrix == plain.checks.matrix;
  "no argument of default.nix or verify.nix is an attribute of pkgs" =
    injected ./default.nix == [ ] && injected ./verify.nix == [ ];
  "the three entries take barHost" =
    (root { plugins = [ "Zen" ]; barHost = false; }).drvPath == noBar.package.drvPath
    && (lib.mkProfile { plugins = [ "Zen" ]; barHost = false; }).bare == noBar.bare
    && (verify { plugins = [ "Zen" ]; barHost = false; }).personal == noBar.package;
  "an external plugin with settings is another build" =
    drv extended != drv plain && extended.plugins == [ "Fixture" "Overview" ];
  "the matrix is one derivation whatever the profile says" =
    withThree.checks.matrix == plain.checks.matrix && extended.checks.matrix == plain.checks.matrix
    && extended.checks.matrix == first.checks.matrix;
  "default.nix returns the package, and its passthru the build and the configuration" =
    (root { }).drvPath == plain.package.drvPath && (root { }).passthru.bare == plain.bare
    && (root { }).passthru.config == null
    && (root { settings = three; }).drvPath == withThree.package.drvPath
    && (root { settings = three; }).passthru.config == withThree.config;
  "lib.nix is the other entry to the same profile" =
    (lib.mkProfile { settings = three; }).package.drvPath == withThree.package.drvPath
    && (lib.mkProfile { }).bare == plain.bare;
  "two evaluations of one profile compare equal, and end" = (mk { }).package == plain.package
    && (mk { settings = three; }).package == withThree.package;
  "nothing in a package's passthru reaches a profile" =
    builtins.attrNames plain.package.passthru == [ "bare" "config" ]
    && builtins.attrNames plain.checks.matrix.passthru == [ "cells" ];
  "a path value goes into the store and the file names it there with its store reference kept" =
    asset.config != null && store;
  "a string value is copied nowhere" =
    builtins.attrNames (builtins.getContext (render { plugin.wallpaper.directory = "/Users/nobody/Pictures"; })) == [ ]
    && named.config != asset.config;
  "a float is written in its shortest form, not cut to six decimals" =
    builtins.match ".*outer-gap = 4e-07.*" (render { core.layout.outer-gap = 0.0000004; }) != null;
  "verify.nix shows the profile: personal is its package, the cells and the matrix are its own" =
    (verify { settings = three; }).personal == withThree.package
    && (verify { }).minimal == (mk { plugins = [ ]; }).package && (verify { }).default == plain.package
    && (verify { }).fixture == (mk { plugins = [ "Fixture" ]; pluginSources.Fixture = fixture; }).package
    && (verify { }).matrix == plain.checks.matrix;
  "flake.nix's default is the root's package, its minimal and fixture the verification's" =
    flake.packages.${system}.default == root { } && flake.packages.${system}.minimal == (verify { }).minimal
    && flake.packages.${system}.fixture == (verify { }).fixture;
  "flake.nix's checks are the profile's matrix and deployment check" =
    flake.checks.${system}.matrix == plain.checks.matrix && flake.checks.${system}.deployment == plain.package;
  "flake.nix's lib.wm.mkProfile is lib.nix's" =
    (flake.lib.wm.mkProfile pkgs { settings = three; }).package == withThree.package;
  "the locked flake returns the root's package from the nixpkgs NIX_PATH names" =
    nixpkgsHere == locked.inputs.nixpkgs.outPath && locked.packages.${system}.default == root { };
}
'''

NEGATIVE = [
    ("plugins = \"Overview\";", "plugins is a string; it is null for every plugin, or a list of plugin names"),
    ("plugins = [ 7 ];", "plugins[0] is an integer; a plugin is named by a string"),
    ("plugins = [ \"Overview\" 7 ];", "plugins[1] is an integer; a plugin is named by a string"),
    ("plugins = [ \"Nope\" ];", "plugins names Nope, which is neither a directory of plugins/ nor a name of pluginSources"),
    ("plugins = [ \"Overview\" \"Overview\" ];", "plugins names Overview twice"),
    ("plugins = [ \"Overview\" ]; pluginSources.Fixture = ./tests/fixture-plugin;",
     "pluginSources names Fixture, which is not in plugins"),
    ("pluginSources = [ ];", "pluginSources is a list; it is an attribute set of plugin name to directory"),
    ("pluginSources = { \"9bad\" = ./tests/fixture-plugin; };", "pluginSources name '9bad' is not a Swift identifier"),
    ("pluginSources = { Fixture = 42; };", "pluginSources.Fixture is neither a path nor a derivation"),
    ("pluginSources = { Overview = ./tests/fixture-plugin; };",
     "plugin Overview exists as both a built-in and an external source"),
    ("settings = [ ];", "settings is a list; it is an attribute set of core, binds and plugin, or null"),
    ("barHost = 1;", "barHost is an integer; it is null, true or false"),
    ("barHost = false;", "barHost is false and plugins names BarClock, which has a bar half"),
    ("plugins = [ \"Fixture\" \"Zen\" ]; pluginSources.Fixture = ./tests/fixture-plugin; barHost = false;",
     "barHost is false and plugins names Fixture, which has a bar half"),
    ("plugins = [ \"Zen\" ]; barHost = true;", "barHost is true and no selected plugin has a bar half"),
    ("plugins = [ ]; barHost = true;", "barHost is true and no selected plugin has a bar half"),
    ("plugins = [ \"Zen\" ]; barHost = false; settings = { plugin.bar-clock.format = 1; };",
     "barHost is false and settings.plugin.bar-clock configures a plugin with a bar half"),
    ("settings = { core.visible-columns = 9; };", "core.visible-columns"),
    ("settings = { plugin.wallpaper.directory = [ ./tests/fixture-plugin ]; };", "is not of type"),
]


def nix(expression):
    try:
        done = subprocess.run(["nix-instantiate", "--eval", "--strict", "--json", "-E", expression], cwd=PACKAGE,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=120)
    except subprocess.TimeoutExpired:
        return 3, "", "error: the evaluation did not end within 120 s"
    return done.returncode, done.stdout, done.stderr


def evaluate_facts():
    code, out, err = nix(POSITIVE)
    if code != 0:
        raise RuntimeError("the positive evaluation failed: %s" % err.strip()[-600:])
    facts = json.loads(out)
    # Each rule is evaluated on its own (builtins.tryEval): a rule that could not be evaluated is
    # false and is named beside the others, where one throwing rule used to hide the rest.
    return [(name, row["success"] and row["value"] is True) for name, row in sorted(facts.items())]


def refusal(arguments):
    expression = ("let pkgs = import <nixpkgs> {}; mk = (pkgs.callPackage ./wm-profile.nix { }).mkProfile;\n"
                  "in (mk { %s }).package.drvPath" % arguments)
    code, out, err = nix(expression)
    return code, err


def verdict(facts):
    return ["%s: false" % name for name, held in facts if not held]


def refused(outcome, expected):
    """One problem line when the evaluation did not stop with `expected` in its message."""
    code, err = outcome
    if code == 0:
        return "evaluated; the rule that stops it is gone"
    if expected not in err:
        return "stopped with another message: %s" % " ".join(err.strip().split()[-16:])
    return None


def run(evaluate=evaluate_facts, refuse=refusal):
    facts = evaluate()
    problems = verdict(facts)
    for arguments, expected in NEGATIVE:
        problem = refused(refuse(arguments), expected)
        if problem:
            problems.append("%s: %s" % (expected.split(";")[0], problem))
    return len(facts), problems


def self_test():
    checks = []
    facts = [("a rule", True), ("another rule", False)]
    checks.append(("a false rule is named and a true one is not", verdict(facts) == ["another rule: false"]
                   and verdict([("a rule", True)]) == []))
    checks.append(("an argument that evaluates is a lost rule",
                   refused((0, ""), "plugins is a string") == "evaluated; the rule that stops it is gone"))
    checks.append(("a message without the argument's name does not count",
                   refused((1, "error: something else\n"), "plugins is a string").startswith("stopped with another message")))
    checks.append(("the expected message in a failed evaluation passes",
                   refused((1, "error: plugins is a string; it is null\n"), "plugins is a string") is None))
    calls = []

    def fake_refuse(arguments):
        calls.append(arguments)
        return (1, "error: " + dict(NEGATIVE)[arguments]) if arguments != NEGATIVE[0][0] else (0, "")

    global nix
    real_nix = nix
    nix = lambda expression: (0, '{"x": {"success": false, "value": null}, "y": {"success": true, "value": true}}', "")
    checks.append(("a rule whose evaluation fails is false and is named beside the others",
                   evaluate_facts() == [("x", False), ("y", True)]))
    nix = real_nix
    count, problems = run(evaluate=lambda: [("r", True)], refuse=fake_refuse)
    checks.append(("every bad argument is asked for, and a lost one is reported with its rule",
                   count == 1 and len(calls) == len(NEGATIVE)
                   and problems == ["plugins is a string: evaluated; the rule that stops it is gone"]))
    failed = [name for name, held in checks if not held]
    if failed:
        print("SELF-TEST FAILED: %s" % "; ".join(failed))
        return 1
    print("SELF-TEST PASSED: %d checks" % len(checks))
    return 0


def main():
    parser = argparse.ArgumentParser(description="the nix profile by evaluation: one value, one package")
    parser.add_argument("--self-test", action="store_true")
    arguments = parser.parse_args()
    if arguments.self_test:
        return self_test()
    try:
        rules, problems = run()
    except RuntimeError as error:
        print("profile FAIL: %s" % error)
        return 1
    for problem in problems:
        print("profile FAIL: %s" % problem)
    if not problems:
        print("profile PASS: %d rules hold and %d bad arguments are refused by name" % (rules, len(NEGATIVE)))
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
