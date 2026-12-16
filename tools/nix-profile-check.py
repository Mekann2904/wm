#!/usr/bin/env python3
"""nix-profile-check.py: one profile value, one package, by evaluation

Evaluates wm-profile.nix, default.nix, lib.nix and verify.nix with the nixpkgs of
NIX_PATH and no build, and holds the profile to its rules: the package is the
deployment check for every argument, settings render apart from the Swift build
and never rebuild it, the order of a selection is kept, the matrix is the same
derivation whatever the profile says, and the three entries return that one
package. flake.nix returns the same derivations from the same files, and the
nixpkgs of its lock is the one NIX_PATH names (the flake is read as the clean
Git tree the judge reads; a dirty tree makes the pin rules false). The Home
Manager module (home-manager/darwin.nix) is evaluated with the locked
home-manager: what it installs, builds first and starts, and each of its
refusals by the option's name. Then it passes each bad argument and
requires the evaluation to stop with a message that names the argument.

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
  locked = builtins.getFlake ("git+file://" + toString ./.);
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
    home-manager = locked.inputs.home-manager;
  };
  # The tree NIX_PATH names, held to the lock's hash: `builtins.path` with the lock's narHash is the
  # store path of that content, where an import of the search path would copy the tree under another
  # name and another hash.
  nixpkgsHere = builtins.path { path = <nixpkgs>; name = "source"; sha256 = locked.inputs.nixpkgs.sourceInfo.narHash; };
  # The Home Manager module, with the locked home-manager: a home is read by its result.
  home = extra: (locked.inputs.home-manager.lib.homeManagerConfiguration {
    pkgs = pkgs;
    modules = [
      flake.darwinHomeManagerModules.default
      { home.username = "example"; home.homeDirectory = "/Users/example"; home.stateVersion = "26.05"; }
      extra
    ];
  }).config;
  on = settings: { services.wm = { enable = true; } // settings; };
  zenPackage = root { plugins = [ "Zen" ]; };
  clockPackage = root { plugins = [ "BarClock" ]; };
  zenProfile = mk { plugins = [ "Zen" ]; };
  cli = homes.plain.home.profileDirectory + "/bin/wm";
  # Home Manager installs two packages of its own beside the modules' (the manual page and the
  # session variables): the rules read what came from wm, by name.
  ours = home: builtins.filter (p: builtins.match "wm.*" (p.pname or "") != null) home.home.packages;
  broker = "/Users/example/Applications/Home Manager Apps/wm-accessibility-host.app/Contents/MacOS/wm-accessibility-host";
  legacy = "mac-overflow-overview/config.toml";
  # The generation's stamp as the module writes it, and the two blocks' order of calls: x before y.
  stamp = package: executable: hostPackage: "package ${package}\nexecutable ${executable}\nhost ${hostPackage}";
  block = home: name: home.home.activation.${name}.data;
  # The texts carry the store paths they call: the context is dropped for a comparison of letters.
  plainText = builtins.unsafeDiscardStringContext;
  has = needle: haystack: pkgs.lib.hasInfix (plainText needle) (plainText haystack);
  before = x: y: text:
    let parts = builtins.split "(${x})" (plainText text); in
    builtins.length parts >= 3 && !has y (builtins.head parts);
  handover = block homes.plain "wmHandover";
  start = block homes.plain "wmStart";
  homes = rec {
    off = home { services.wm.enable = false; };
    plain = home (on { });
    empty = home (on { plugins = [ ]; });
    zen = home (on { plugins = [ "Zen" ]; });
    configuredPackage = root { plugins = [ "Fixture" "Overview" ]; pluginSources.Fixture = fixture; settings = three; };
    configured = home (on { plugins = [ "Fixture" "Overview" ]; pluginSources.Fixture = fixture; settings = three; });
    replaced = home (on { package = zenPackage; verification = "deployment"; });
    replacedBar = home (on { package = clockPackage; verification = "deployment"; });
    fromProfile = home (on { profile = zenProfile; });
    unchecked = home (on { verification = "none"; });
    checked = home (on { verification = "deployment"; });
    host = plain.services.wm.accessibilityHost;
  };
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
    builtins.attrNames plain.package.passthru == [ "bare" "config" "selection" ]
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
  "the module disabled installs nothing, starts nothing and checks nothing" =
    ours homes.off == [ ] && homes.off.home.checks == [ ] && homes.off.launchd.agents == { };
  "the module builds the root's package and installs it beside the accessibility host" =
    ours homes.plain == [ plain.package homes.host ] && homes.host.pname == "wm-accessibility-host"
    && builtins.attrNames homes.plain.launchd.agents == [ "wm" "wm-bar" ]
    && ours homes.empty == [ (mk { plugins = [ ]; }).package homes.host ]
    && ours homes.replaced == [ zenPackage homes.host ];
  "the checks a switch builds are the profile's: the matrix beside the package, the package alone, or nothing" =
    homes.plain.home.checks == [ plain.checks.matrix plain.package ]
    && homes.checked.home.checks == [ plain.package ] && homes.unchecked.home.checks == [ ]
    && homes.replaced.home.checks == [ zenPackage ]
    && homes.fromProfile.home.checks == [ zenProfile.checks.matrix zenProfile.package ];
  "the daemon job runs the accessibility host of the Applications folder with the home's wm" =
    (homes.plain.launchd.agents ? wm) && homes.plain.launchd.agents.wm.config.ProgramArguments == [ broker cli ]
    && homes.plain.launchd.agents.wm.config.RunAtLoad && homes.plain.launchd.agents.wm.config.KeepAlive.SuccessfulExit == false
    && (homes.replaced.launchd.agents ? wm) && homes.replaced.launchd.agents.wm.config.ProgramArguments == [ broker cli ];
  "the bar job follows the halves of the selection, not the host alone" =
    (homes.plain.launchd.agents ? wm-bar) && homes.plain.launchd.agents.wm-bar.config.ProgramArguments == [ cli "bar" ]
    && !(homes.empty.launchd.agents ? wm-bar) && !(homes.zen.launchd.agents ? wm-bar)
    && !(homes.replaced.launchd.agents ? wm-bar) && (homes.replacedBar.launchd.agents ? wm-bar)
    && homes.replacedBar.launchd.agents.wm-bar.config.ProgramArguments == [ cli "bar" ]
    && (homes.configured.launchd.agents ? wm-bar) && !(homes.off.launchd.agents ? wm-bar);
  "the legacy path links the configuration the package carries, and is left alone without one" =
    (homes.configured.xdg.configFile ? ${legacy})
    && homes.configured.xdg.configFile.${legacy}.source == "${homes.configuredPackage}/share/wm/config.toml"
    && !(homes.plain.xdg.configFile ? ${legacy});
  "the flake's homeManager check reads homes built from the module, and its module is the file" =
    flake.darwinHomeManagerModules.default == ./home-manager/darwin.nix
    && builtins.attrNames flake.checks.${system}.homeManager.passthru.homes
    == [ "bare" "configured" "example" "otherHost" "otherUser" ]
    && (flake.checks.${system}.activation ? outPath);
  "the check reads a home of another user where a Home Manager under nix-darwin installs it" =
    flake.checks.${system}.homeManager.passthru.homes.otherUser.config.home.profileDirectory
    == "/etc/profiles/per-user/wm-other"
    && flake.checks.${system}.homeManager.passthru.homes.example.config.home.profileDirectory
    == "/Users/wm-example/.nix-profile";
  "the generation stamps what it runs, for the next activation: the installed package, its binary and the host" =
    has "printf '%s\\n' '${stamp plain.package "${plain.package}/bin/wm" homes.host}' > \"$out/wm.stamp\""
      homes.plain.home.extraBuilderCommands
    && has "package ${homes.configuredPackage}\nexecutable ${homes.configuredPackage.passthru.bare}/bin/wm\n"
      homes.configured.home.extraBuilderCommands
    && has "package ${zenPackage}\n" homes.replaced.home.extraBuilderCommands
    && !has "wm.stamp" homes.off.home.extraBuilderCommands;
  "the handover sits before setupLaunchAgents and after the write boundary, the start after it; off, neither is there" =
    (homes.plain.home.activation ? wmHandover) && homes.plain.home.activation.wmHandover.before == [ "setupLaunchAgents" ]
    && homes.plain.home.activation.wmHandover.after == [ "writeBoundary" ]
    && (homes.plain.home.activation ? wmStart) && homes.plain.home.activation.wmStart.after == [ "setupLaunchAgents" ]
    && homes.plain.home.activation.wmStart.before == [ ] && (homes.plain.home.activation ? setupLaunchAgents)
    && !(homes.off.home.activation ? wmHandover) && !(homes.off.home.activation ? wmStart);
  "the handover compares the stamps, asks prepare-restart, waits for the socket to close, and kicks hard only after" =
    has "cmp -s \"$oldGenPath/wm.stamp\" \"$newGenPath/wm.stamp\"" handover
    && has "*\"cannot connect\"" handover
    && has "launchctl' print" handover && has "launchctl' kickstart -k" handover
    && before "prepare-restart" "launchctl' print" handover
    && before "launchctl' print" "launchctl' kickstart -k" handover
    && !has "launchctl' kickstart \"" handover
    && !has "bootstrap" handover;
  "the handover says what it saw: a daemon no job holds, with the command to run, and a daemon still answering after launchd's restart" =
    has "is still there (" handover
    && has "no job named ${homes.plain.launchd.agents.wm.config.Label} holds it. Stop it, then run: launchctl kickstart gui/$UID/${homes.plain.launchd.agents.wm.config.Label}" handover
    && has "launchd was asked to restart ${homes.plain.launchd.agents.wm.config.Label}; " handover
    && before "launchd was asked to restart" "is still there" handover
    && !has "did not end (" handover;
  "the start asks the daemon before any launchctl, trusts its answer over kickstart's, and names the job when none comes" =
    has "launchctl' print" start && has "launchctl' kickstart \"" start && has "launchctl' kickstart -k" start
    && has "no daemon of this generation answers after $wmTarget was started" start
    && before "wmUp; then" "launchctl' print" start
    && before "launchctl' print" "launchctl' kickstart \"" start
    && before "launchctl' kickstart \"" "launchctl' kickstart -k" start
    && before "launchctl' kickstart -k" "no daemon of this generation answers after $wmTarget was started" start
    && has "launchctl' bootstrap \"gui/$UID\" \"$HOME/Library/LaunchAgents/" start
    && !has "prepare-restart" start;
  "the bar is kicked hard where the selection has a bar job, and nowhere else" =
    has "launchctl' kickstart -k \"gui/$UID/${homes.plain.launchd.agents.wm-bar.config.Label}\"" start
    && has "wm-bar" (block homes.configured "wmStart")
    && !has "wm-bar" (block homes.empty "wmStart") && !has "wm-bar" (block homes.replaced "wmStart");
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

# The Home Manager module: each configuration must stop the evaluation with the option's name.
HOME = [
    ("package = (pkgs.callPackage ./default.nix { plugins = [ \"Zen\" ]; }); settings = {};",
     "services.wm.package is set and services.wm.settings with it"),
    ("package = (pkgs.callPackage ./default.nix { plugins = [ \"Zen\" ]; });",
     "services.wm.verification is all and services.wm.package names no matrix"),
    ("package = (pkgs.callPackage ./default.nix { plugins = [ \"Zen\" ]; }); barHost = false; verification = \"deployment\";",
     "services.wm.package is set and services.wm.barHost with it"),
    ("profile = (pkgs.callPackage ./lib.nix { }).mkProfile { plugins = [ \"Zen\" ]; }; plugins = [ \"Zen\" ];",
     "services.wm.profile is set and services.wm.plugins with it"),
    ("package = (pkgs.callPackage ./default.nix { plugins = [ \"Zen\" ]; }); profile = (pkgs.callPackage ./lib.nix { }).mkProfile { plugins = [ \"Zen\" ]; }; verification = \"deployment\";",
     "services.wm.package and services.wm.profile are both set"),
    ("package = pkgs.hello; verification = \"deployment\";",
     "services.wm.package was not built by this repository"),
    ("plugins = [ \"Zen\" ]; barHost = true;", "barHost is true and no selected plugin has a bar half"),
]
# What the module needs of the rest of the home, each refused by the option's name.
HOME_AT = [
    ("targets.darwin.copyApps.enable = false;", "services.wm needs targets.darwin.copyApps.enable"),
    ("launchd.enable = false;", "services.wm needs launchd.enable"),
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
    # Each rule is evaluated on its own (builtins.tryEval): a rule that throws is false and is named
    # beside the others. tryEval catches throw and assert alone (Lix 2.94): a rule that mis-types or
    # selects a missing attribute fails the whole evaluation, red with no rule named; a rule about
    # absence asks with `?` first.
    return [(name, row["success"] and row["value"] is True) for name, row in sorted(facts.items())]


def refusal(arguments):
    expression = ("let pkgs = import <nixpkgs> {}; mk = (pkgs.callPackage ./wm-profile.nix { }).mkProfile;\n"
                  "in (mk { %s }).package.drvPath" % arguments)
    code, out, err = nix(expression)
    return code, err


def home_refusal(configuration, at=()):
    expression = (
        "let pkgs = import <nixpkgs> {}; locked = builtins.getFlake (%s + toString ./.); in "
        "(locked.inputs.home-manager.lib.homeManagerConfiguration { pkgs = pkgs; modules = ["
        "  locked.darwinHomeManagerModules.default"
        "  { home.username = \"example\"; home.homeDirectory = \"/Users/example\"; home.stateVersion = \"26.05\"; }"
        "  { services.wm = { enable = true; %s }; %s }"
        "]; }).config.home.activationPackage.drvPath" % ('"git+file://"', configuration, "".join(at)))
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


def run(evaluate=evaluate_facts, refuse=refusal, refuse_home=home_refusal):
    facts = evaluate()
    problems = verdict(facts)
    for arguments, expected in NEGATIVE:
        problem = refused(refuse(arguments), expected)
        if problem:
            problems.append("%s: %s" % (expected.split(";")[0], problem))
    for configuration, expected in HOME:
        problem = refused(refuse_home(configuration), expected)
        if problem:
            problems.append("%s: %s" % (expected.split(";")[0], problem))
    for at, message in HOME_AT:
        problem = refused(refuse_home("", at), message)
        if problem:
            problems.append("%s: %s" % (message, problem))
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

    def fake_refuse(*asked):
        key = asked[0] or asked[1]
        calls.append(key)
        table = dict(NEGATIVE)
        table.update(dict(HOME))
        table.update(dict(HOME_AT))
        return (1, "error: " + table[key]) if key != NEGATIVE[0][0] else (0, "")

    global nix
    real_nix = nix
    nix = lambda expression: (0, '{"x": {"success": false, "value": null}, "y": {"success": true, "value": true}}', "")
    checks.append(("a rule that throws is false and is named beside the others",
                   evaluate_facts() == [("x", False), ("y", True)]))
    nix = real_nix
    count, problems = run(evaluate=lambda: [("r", True)], refuse=fake_refuse, refuse_home=fake_refuse)
    checks.append(("every bad argument is asked for, and a lost one is reported with its rule",
                   count == 1 and len(calls) == len(NEGATIVE) + len(HOME) + len(HOME_AT)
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
        print("profile PASS: %d rules hold and %d bad arguments are refused by name"
              % (rules, len(NEGATIVE) + len(HOME) + len(HOME_AT)))
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
