#!/usr/bin/env python3
"""Refuse a transition provider's unscoped frame operations.

A plugin that implements TransitionExtension writes every frame and raise of a
transition through its TransitionOperation, so the kernel can refuse them once it
ended the transition. The host handle's applyFrame, dispatchFrame and raise carry no
operation: a transition provider must not call them. Other plugins keep them.

The check reads source text, so it holds the receiver of a frame operation inside a
transition provider to the name `operation`; a bare call, on an implicit self, is refused
too. The plugins read are the directories under plugins/, the fixture plugin of the
matrix (tests/fixture-plugin) and the external plugins a build copied to external/,
each name once.

    python3 tools/transition-scope.py --check
    python3 tools/transition-scope.py --self-test [--root DIR]
"""
import argparse
import importlib.util
import os
import re
import shutil
import sys

TOOLS_DIR = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location("plugin_manifest", os.path.join(TOOLS_DIR, "plugin_manifest.py"))
plugin_manifest = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(plugin_manifest)
PACKAGE_DIR = os.path.dirname(TOOLS_DIR)
PLUGINS_DIR = os.path.join(PACKAGE_DIR, "plugins")

CONFORMANCE = re.compile(
    r"^\s*(?:@\w+\s+)*(?:(?:public|internal|final|private|fileprivate)\s+)*"
    r"(?:class|struct|enum|extension)\s+\w+[^\{]*?:[^\{]*?\bTransitionExtension\b",
    re.M,
)
FRAME_OPERATION = re.compile(
    r"(?<![\w.])(?:(\w+(?:\??\.[\w\[\]]+)*)\s*\.\s*)?(applyFrame|dispatchFrame|raise)\s*\(")
ALLOWED_RECEIVER = "operation"


def plugin_sources(plugin_dir):
    """The product of a plugin: its Swift files outside Tests/, as its manifest places them."""
    return plugin_manifest.product_files(plugin_dir)


def implements_transition(text):
    return CONFORMANCE.search(text) is not None


def violations_in(text):
    found = []
    for number, line in enumerate(text.splitlines(), 1):
        for match in FRAME_OPERATION.finditer(line):
            receiver = match.group(1) or ""
            if receiver != ALLOWED_RECEIVER:
                found.append((number, match.group(0).strip()))
    return found


def plugin_directories(root):
    """The plugin directories of a package: every directory under plugins/, the fixture
    plugin of the matrix (Fixture), and every external plugin a build copied to
    external/."""
    directories = []
    for base in ("plugins", os.path.join("tests", "fixture-plugin"), "external"):
        path = os.path.join(root, base)
        if base == os.path.join("tests", "fixture-plugin"):
            if os.path.isdir(path):
                directories.append(("Fixture", path))
            continue
        if not os.path.isdir(path):
            continue
        directories += [(name, os.path.join(path, name)) for name in sorted(os.listdir(path))
                        if os.path.isdir(os.path.join(path, name))]
    return directories


def scan(root):
    """Returns (implementers, violations): the transition providers among the plugin
    directories, and every unscoped frame operation in their product sources as
    (relative path, line, call). A plugin name is read once, from the first
    directory that holds it."""
    implementers, violations = [], []
    seen = set()
    for name, plugin_dir in plugin_directories(root):
        if name in seen:
            continue
        seen.add(name)
        sources = plugin_sources(plugin_dir)
        if not any(implements_transition(read(path)) for path in sources):
            continue
        implementers.append(name)
        for path in sources:
            for number, call in violations_in(read(path)):
                violations.append((os.path.relpath(path, root), number, call))
    return implementers, violations


def read(path):
    with open(path, encoding="utf-8") as handle:
        return handle.read()


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)


def self_test(root):
    checks = [
        ("a final class conforms", "final class Controller: TransitionExtension {", True),
        ("a public extension conforms", "public extension Feature: TransitionExtension {", True),
        ("a conformance after another protocol", "final class X: PluginHost, TransitionExtension {", True),
        ("a parameter type is no conformance", "func claim(_ provider: any TransitionExtension) -> Bool {", False),
        ("a variable type is no conformance", "let port: (any TransitionExtension)? = nil", False),
    ]
    for name, text, expected in checks:
        if implements_transition(text) != expected:
            sys.exit("transition-scope: self-test: conformance misread: " + name)
    allowed = [
        "operation.applyFrame(entry.id, frame)",
        "operation.dispatchFrame(id, frame, forceSize: again)",
        "operation.raise(windows.sorted())",
        "host.windowDecorations.facts(for: id).lastAppliedFrame",
        "let frames = plan.steps.map(Animator.Entry.init)",
    ]
    refused = [
        "host.applyFrame(entry.id, frame, on: monitor, forceSize: forceSize)",
        "writer.dispatchFrame(id, frame)",
        "context.host.raise([id])",
        "self.raise(windows)",
        "applyFrame(id, frame, on: monitor, forceSize: false)",
    ]
    for text in allowed:
        if violations_in(text):
            sys.exit("transition-scope: self-test: refused an operation's frame: " + text)
    for text in refused:
        if not violations_in(text):
            sys.exit("transition-scope: self-test: missed an unscoped frame: " + text)

    import tempfile

    with tempfile.TemporaryDirectory() as scratch:
        write(os.path.join(scratch, "plugins", "Transitions", "Controller.swift"),
              "final class Controller: TransitionExtension {\n"
              "    func f(host: any PluginHost, operation: any TransitionOperation) {\n"
              "        operation.applyFrame(1, .zero)\n"
              "        host.raise([1])\n"
              "    }\n}\n")
        write(os.path.join(scratch, "plugins", "Transitions", "plugin.json"), '{"entry": {"daemon": "Controller"}}\n')
        write(os.path.join(scratch, "plugins", "Transitions", "Tests", "SelfTestTransitions.swift"),
              "func rule(_ host: any PluginHost) { host.raise([2]) }\n")
        write(os.path.join(scratch, "plugins", "Maximize", "Main.swift"),
              "final class Feature: WmPlugin, BarPlugin {\n"
              "    func f(host: any PluginHost) { host.applyFrame(3, .zero, on: 1, forceSize: false) }\n}\n")
        implementers, violations = scan(scratch)
        if implementers != ["Transitions"]:
            sys.exit("transition-scope: self-test: implementers misread: %r" % implementers)
        if violations != [("plugins/Transitions/Controller.swift", 4, "host.raise(")]:
            sys.exit("transition-scope: self-test: violations misread: %r" % (violations,))
        write(os.path.join(scratch, "plugins", "Transitions", "Controller.swift"),
              "final class Controller: TransitionExtension {\n"
              "    func f(operation: any TransitionOperation) { operation.raise([1]) }\n}\n")
        implementers, violations = scan(scratch)
        if violations:
            sys.exit("transition-scope: self-test: a clean provider reports: %r" % (violations,))
        write(os.path.join(scratch, "tests", "fixture-plugin", "Provider.swift"),
              "final class Provider: TransitionExtension {\n"
              "    func f(host: any PluginHost) { host.applyFrame(5, .zero, on: 1, forceSize: false) }\n}\n")
        write(os.path.join(scratch, "tests", "fixture-plugin", "plugin.json"), '{"entry": {"daemon": "Provider"}}\n')
        write(os.path.join(scratch, "tests", "fixture-plugin", "Tests", "SelfTestProvider.swift"),
              "func rule(_ host: any PluginHost) { host.raise([5]) }\n")
        write(os.path.join(scratch, "external", "Fixture", "Provider.swift"),
              "final class Provider: TransitionExtension {\n"
              "    func f(host: any PluginHost) { host.applyFrame(6, .zero, on: 1, forceSize: false) }\n}\n")
        implementers, violations = scan(scratch)
        if implementers != ["Transitions", "Fixture"]:
            sys.exit("transition-scope: self-test: implementers misread: %r" % (implementers,))
        if [v[:2] for v in violations] != [("tests/fixture-plugin/Provider.swift", 2)]:
            sys.exit("transition-scope: self-test: the fixture plugin is misread: %r" % (violations,))
        shutil.rmtree(os.path.join(scratch, "tests", "fixture-plugin"))
        implementers, violations = scan(scratch)
        if [v[:2] for v in violations] != [("external/Fixture/Provider.swift", 2)]:
            sys.exit("transition-scope: self-test: an external plugin is misread: %r" % (violations,))
    print("transition-scope: self-test passed (%d conformance, %d frame rules)" % (len(checks), len(allowed) + len(refused)))
    return 0


def main():
    parser = argparse.ArgumentParser(description="Refuse a transition provider's unscoped frame operations.")
    parser.add_argument("--root", default=PACKAGE_DIR, help="the package to read (default: this one)")
    parser.add_argument("--check", action="store_true", help="scan the plugins and fail on a violation")
    parser.add_argument("--self-test", action="store_true", help="check the scan on a fixture tree")
    args = parser.parse_args()
    if args.self_test:
        return self_test(args.root)
    if not args.check:
        parser.error("pass --check or --self-test")
    implementers, violations = scan(args.root)
    if not implementers:
        sys.exit("transition-scope: no plugin implements TransitionExtension: the check is vacuous")
    for path, number, call in violations:
        operation = call.split("(")[0].split(".")[-1]
        print("transition-scope: %s:%d: %s: a transition provider's frames and raises go through its operation"
              % (path, number, operation))
    print("transition-scope: %d transition provider(s) checked: %s; %d unscoped frame operation(s)"
          % (len(implementers), ", ".join(implementers), len(violations)))
    return 1 if violations else 0


if __name__ == "__main__":
    sys.exit(main())
