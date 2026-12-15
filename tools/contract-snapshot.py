#!/usr/bin/env python3
"""contract-snapshot.py: what a build answers on the command line, as text to diff

For each `LABEL=PATH` (the wm of one build, bare or behind the settings wrapper)
the snapshot holds the usage text, the exit status and the answer of every
command name any given build lists (and `usage` itself), the exit status the
build gives a command of the default build it does not have, the refusal of a
surplus word, and the answers of the `check-config` forms. No daemon is needed and none is reached: every probe runs
under a temporary home, and a preflight `status` must fail on that home's
socket, or the tool stops before it sends anything. `daemon` and `bar` are never
run. The first section digests tools/plugin-api.tsv, the surface a plugin
compiles against.

A build that changes an answer changes the snapshot. Update the committed one in
the same commit and say there which answer changed and why.

    python3 tools/contract-snapshot.py --out FILE LABEL=PATH...
    python3 tools/contract-snapshot.py --compare FILE LABEL=PATH...
    python3 tools/contract-snapshot.py --self-test

Exit status is 0 when the snapshot equals FILE and 1 on a difference, on a build
that is not an executable, or on a build whose `status` reaches a daemon.
"""
from __future__ import annotations

import argparse
import difflib
import hashlib
import os
import stat
import subprocess
import sys
import tempfile

TOOLS = os.path.dirname(os.path.realpath(__file__))
RECORD = os.path.join(TOOLS, "plugin-api.tsv")
NEVER_RUN = {"daemon", "bar"}
CHECKS = [
    ("check-config", ["check-config"]),
    ("--config EMPTY check-config", ["--config", "$EMPTY", "check-config"]),
    ("--config MISSING check-config", ["--config", "$MISSING", "check-config"]),
    ("check-config --config MISSING", ["check-config", "--config", "$MISSING"]),
    ("--config", ["--config"]),
    ("--config EMPTY --config EMPTY check-config", ["--config", "$EMPTY", "--config", "$EMPTY", "check-config"]),
    ("status extra", ["status", "extra"]),
    ("panel on off", ["panel", "on", "off"]),
]
# Commands of the default build, asked of every build: a build without the plugin that owns
# one answers 2, not the daemon's connection error.
FOREIGN = sorted(["fullscreen", "launcher:double-tap", "measure-corners", "overview", "wallpaper:toggle", "zen"])
FAKE = r"""#!/bin/bash
echo "$*" >> "$MARKER"
case "$1" in
  status) if [ "$#" -gt 1 ]; then echo "usage: wm [daemon | bar | <command> ...]"; exit 2; fi
          if [ -n "$REACHABLE" ]; then echo '{"ok":true}'; exit 0; fi
          echo "cannot connect to $CFFIXED_USER_HOME/Library/Application Support/mac-overflow-overview/ipc.sock"; exit 1;;
  usage) echo "usage: wm [daemon | bar | <command> ...]" >&2
         echo "commands:" >&2; echo "  status" >&2; echo "  $EXTRA  close <x>" >&2; echo "  daemon" >&2; echo "  bar" >&2; exit 2;;
  close) echo "closed $2"; exit 0;;
  check-config) echo "config: $ANSWER"; exit "$RC";;
  *) echo "usage: wm [daemon | bar | <command> ...]"; exit 2;;
esac
"""
RECORD_FIXTURE = ("module\tunit\taudience\tkind\tname\tsignature\n"
                 "WmCore\tModel\tplugin\ttype\tBox\tstruct\nWmCore\tContract\tplugin\ttype\tPluginContext\tstruct\n"
                 "WmCore\tDaemon\tcli\ttype\tApp\tenum\nWmSelfTests\tKit\tsuite\tfunc\tcheck\tpublic func check()\n")


def run(binary, arguments, home, environment=None):
    variables = dict(os.environ, CFFIXED_USER_HOME=home)
    variables.update(environment or {})
    try:
        done = subprocess.run(
            [binary] + arguments, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
            timeout=30, env=variables,
        )
    except subprocess.TimeoutExpired:
        return 2, "TIMEOUT after 30 s\n"
    except OSError as error:
        raise SystemExit("contract-snapshot: %s could not be run: %s" % (binary, error.strerror or error))
    return done.returncode, done.stdout


def isolated(binary, home, environment=None):
    """True when `status` cannot reach a daemon: the answer names this home's socket."""
    code, output = run(binary, ["status"], home, environment)
    return code == 1 and "cannot connect to %s/" % home in output


def normalize(output, binary, home, paths):
    for name, path in paths.items():
        output = output.replace(path, name)
    return output.replace(home, "$HOME").replace(binary, "$0")


def command_names(usage):
    names, listing = [], False
    for line in usage.splitlines():
        if line == "commands:":
            listing = True
        elif listing and line.startswith("  "):
            names.append(line.strip().split(" ")[0])
        elif listing:
            listing = False
    return names


def pairs(values):
    for value in values:
        if "=" not in value:
            raise SystemExit("contract-snapshot: %r is not LABEL=PATH" % value)
        yield tuple(value.split("=", 1))


def api_section(text):
    rows = [line.split("\t") for line in text.splitlines()[1:]]
    plugin = sorted(row[4] for row in rows if row[2] == "plugin")
    counts = {}
    for row in rows:
        counts[(row[0], row[2])] = counts.get((row[0], row[2]), 0) + 1
    return [
        "[api]",
        "plugin rows: %d" % len(plugin),
        "plugin names sha256: %s" % hashlib.sha256("\n".join(plugin).encode()).hexdigest(),
        "; ".join("%s %s %d" % (module, audience, counts[(module, audience)])
                  for module, audience in sorted(counts)),
    ]


def snapshot(builds, record=RECORD, environment=None):
    lines = ["# contract snapshot: generated by tools/contract-snapshot.py"] + api_section(
        open(record, encoding="utf-8").read())
    with tempfile.TemporaryDirectory() as scratch:
        empty = os.path.join(scratch, "empty.toml")
        open(empty, "w").close()
        paths = {"$EMPTY": empty, "$MISSING": os.path.join(scratch, "missing.toml")}
        for label, path in pairs(builds):
            real = os.path.realpath(path)
            if not os.path.isfile(real) or not os.access(real, os.X_OK):
                raise SystemExit("contract-snapshot: %s is not an executable" % path)
            home = os.path.join(scratch, "home-" + label)
            os.mkdir(home)
            if not isolated(real, home, environment):
                raise SystemExit("contract-snapshot: %s reaches a daemon outside %s; no probe was sent"
                                 % (label, home))
            code, usage = run(real, ["usage"], home, environment)
            lines.append("[%s]" % label)
            lines.append("usage: %d" % code)
            lines.extend(normalize(usage, real, home, paths).rstrip("\n").splitlines())
            names = sorted((set(command_names(usage)) | {"usage"}) - NEVER_RUN)
            lines.append("commands:")
            for name in names:
                code, output = run(real, [name], home, environment)
                lines.append("%s\t%d\t%s" % (
                    name, code, normalize(output, real, home, paths).splitlines()[0]))
            lines.append("commands of other builds:")
            for name in FOREIGN:
                code, output = run(real, [name], home, environment)
                lines.append("%s\t%d\t%s" % (
                    name, code, normalize(output, real, home, paths).splitlines()[0]))
            lines.append("check-config:")
            for title, arguments in CHECKS:
                code, output = run(real, arguments, home, environment)
                first = normalize(output, real, home, paths).rstrip("\n").splitlines()
                lines.append("%s\t%d\t%s" % (title, code, " | ".join(first)))
    return "\n".join(lines) + "\n"


def self_test():
    checks = []
    with tempfile.TemporaryDirectory() as root:
        fake, marker = os.path.join(root, "wm"), os.path.join(root, "calls")
        record = os.path.join(root, "plugin-api.tsv")
        open(fake, "w").write(FAKE)
        open(record, "w").write(RECORD_FIXTURE)
        os.chmod(fake, os.stat(fake).st_mode | stat.S_IXUSR)
        environment = {"MARKER": marker, "ANSWER": "no issues (2 plugins linked)", "RC": "0"}

        def take(builds, environment=environment):
            open(marker, "w").close()
            return snapshot(builds, record, environment), open(marker).read().splitlines()

        text, calls = take(["one=" + fake])
        checks.append(("the snapshot holds the api digest, the usage, each command's answer and check-config's",
                       text.startswith("# contract snapshot")
                       and "plugin rows: 2\nplugin names sha256: " in text
                       and "WmCore cli 1; WmCore plugin 2; WmSelfTests suite 1" in text
                       and "\n[one]\nusage: 2\nusage: wm [daemon | bar | <command> ...]\ncommands:\n" in text
                       and "\nclose\t0\tclosed \n" in text and "\nstatus\t1\tcannot connect to $HOME/Library" in text
                       and "\nusage\t2\tusage: wm [daemon | bar | <command> ...]\n" in text
                       and "check-config\t0\tconfig: no issues (2 plugins linked)" in text
                       and "--config MISSING check-config\t2\tusage: wm" in text
                       and "\ncommands of other builds:\nfullscreen\t2\tusage: wm [daemon | bar | <command> ...]\n" in text
                       and "status extra\t2\tusage: wm" in text and "panel on off\t2\tusage: wm" in text))
        checks.append(("daemon and bar are never run", "daemon" not in calls and "bar" not in calls
                       and "status" in calls and "close" in calls))
        base, _ = take(["one=" + fake])
        same, _ = take(["one=" + fake])
        checks.append(("the same build gives the same text", base == same))
        other, _ = take(["one=" + fake], dict(environment, ANSWER="1 issue(s)", RC="1"))
        checks.append(("another answer is another text", other != base
                       and "check-config\t1\tconfig: 1 issue(s)" in other))
        original = api_section(RECORD_FIXTURE)
        renamed = api_section(RECORD_FIXTURE.replace("PluginContext", "PluginFormer"))
        checks.append(("a renamed plugin name changes the digest alone",
                       renamed[1:2] == original[1:2] and renamed[2] != original[2] and renamed[3:] == original[3:]))
        moved = api_section(RECORD_FIXTURE.replace("\tsuite\t", "\tplugin\t"))
        checks.append(("a suite row counted as a plugin's changes the digest, the count and the line of modules",
                       moved[1:3] != original[1:3] and moved[3].endswith("WmSelfTests plugin 1")
                       and original[3].endswith("WmSelfTests suite 1")))
        wider, calls = take(["one=" + fake], dict(environment, EXTRA="zz"))
        checks.append(("a command one more build lists is asked of every build",
                       "zz\t2\tusage: wm" in wider and "zz" in calls))
        refused = ""
        try:
            snapshot(["one=" + root], record, environment)
        except SystemExit as error:
            refused = str(error)
        checks.append(("a path that is not an executable file is refused by name", "is not an executable" in refused))
        stopped = ""
        try:
            take(["one=" + fake], dict(environment, REACHABLE="1"))
        except SystemExit as error:
            stopped = str(error)
        checks.append(("a build that reaches a daemon stops the tool before any probe",
                       "reaches a daemon outside" in stopped and open(marker).read().splitlines() == ["status"]))
    for name, held in checks:
        if not held:
            print("SELF-TEST FAILED: %s" % name)
            return 1
    print("SELF-TEST PASSED: %d checks; a snapshot holds the api digest, the usage, each command's answer "
          "and check-config's, daemon and bar are never run, the same build gives the same text, another answer "
          "is another text, a renamed plugin name changes the digest alone, a command another build lists "
          "is asked of every build, a path that is not an executable file is refused by name, and a reachable "
          "daemon stops the tool before any probe" % len(checks))
    return 0


def main():
    parser = argparse.ArgumentParser(description="write or compare the command line contract of wm builds")
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--out", metavar="FILE")
    action.add_argument("--compare", metavar="FILE")
    action.add_argument("--self-test", action="store_true")
    parser.add_argument("builds", nargs="*", metavar="LABEL=PATH")
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    if not args.builds:
        parser.error("give at least one LABEL=PATH")
    text = snapshot(args.builds)
    if args.out:
        open(args.out, "w", encoding="utf-8").write(text)
        print("contract snapshot written: %s (%d lines)" % (args.out, text.count("\n")))
        return 0
    committed = open(args.compare, encoding="utf-8").read()
    if committed == text:
        print("contract snapshot: PASS (%s)" % ", ".join(label for label, _ in pairs(args.builds)))
        return 0
    sys.stdout.writelines(difflib.unified_diff(
        committed.splitlines(True), text.splitlines(True), args.compare, "this build", n=1))
    print("contract snapshot: FAIL (the answers above differ from %s)" % args.compare)
    return 1


if __name__ == "__main__":
    sys.exit(main())
