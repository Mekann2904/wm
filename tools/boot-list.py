#!/usr/bin/env python3
"""List what the daemon starts for a feature at boot, and refuse an unlisted one.

The composition root boots a floor (the engine, the IPC server, input, and the plugins'
own start and prewarm) and no feature of its own: the overview and the side panel
moved to their plugins. This gate keeps it that way. Every use of a feature component anywhere in the daemon's boot body, and every
method of the daemon that the boot body calls as a statement of its own, is a row of
tools/boot-list.tsv. A use without a row fails, and a row without a use fails as stale,
so the list only shrinks, and each shrink is a reviewed diff. A row that says what it
starts and which unit removes it is the review: `--write` adds a row as UNREVIEWED and
`--check` refuses it until it is written.

A feature component is a stored property of the daemon whose type is a class declared
under an in-tree module of tools/targets.tsv, other than the floor's. A Timer, a struct and a class the daemon file declares are not
components. A closure the boot body hands away (to input, to a
timer) is feature wiring and counts; a daemon method such a closure calls runs when the
closure runs, not at boot, and does not.

    python3 tools/boot-list.py --check
    python3 tools/boot-list.py --write
    python3 tools/boot-list.py --list
    python3 tools/boot-list.py --self-test [--root DIR]
"""
import argparse
import os
import re
import sys

TOOLS_DIR = os.path.dirname(os.path.realpath(__file__))
PACKAGE_DIR = os.path.dirname(TOOLS_DIR)
DAEMON = os.path.join("Sources", "WmKernel", "Daemon", "DaemonMain.swift")
LIST = os.path.join("tools", "boot-list.tsv")
CLASS = "DaemonDelegate"
BOOT = "applicationDidFinishLaunching"
# The floor's components, by property name: the kernel, the IPC server, input, the plugins.
FLOOR = {"engine", "server", "input", "plugins"}
# The floor's own calls, and the kernel's restore when the socket cannot be taken.
FLOOR_CALLS = {("engine", "start"), ("server", "start"), ("input", "start"), ("engine", "shutdownRestore")}
UNREVIEWED = "UNREVIEWED"

PROPERTY = re.compile(
    r"^ {4}(?:(?:private|fileprivate|internal|public|package)\s+)*(?:var|let)\s+(\w+)"
    r"\s*(?::\s*([^\n=]+?))?\s*(?:=\s*(.+))?$")
CLASS_DECLARATION = re.compile(r"^\s*(?:@\w+\s+)*(?:(?:open|public|internal|final|package)\s+)*class\s+(\w+)")
USE = re.compile(r"(?<!\w)(?:self\s*\??\.\s*)?(\w+)\s*\??\.\s*(\w+)")
# A method of the daemon called as a statement of the boot body, bare or through self.
OWN_CALL = re.compile(r"(?<![\w.])(?:self\s*\??\.\s*)?(\w+)\s*\(")


def read(path):
    with open(path, encoding="utf-8") as handle:
        return handle.read()


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)


def braced(text, start):
    """The body between the braces that open at or after `start`, and the index after it."""
    opening = text.index("{", start)
    depth = 0
    for index in range(opening, len(text)):
        if text[index] == "{":
            depth += 1
        elif text[index] == "}":
            depth -= 1
            if depth == 0:
                return text[opening + 1:index], index + 1
    raise ValueError("unbalanced braces")


def functions(text):
    """The direct functions of a type body: name -> body."""
    found = {}
    pos = 0
    pattern = re.compile(r"\bfunc\s+(\w+)\s*(?:[^(])*\(")
    while True:
        hit = pattern.search(text, pos)
        if not hit:
            return found
        body, end = braced(text, hit.end() - 1)
        found[hit.group(1)] = body
        pos = end


def module_paths(root):
    """The directories of the in-tree modules, as tools/targets.tsv names them."""
    paths = []
    for line in read(os.path.join(root, "tools", "targets.tsv")).splitlines():
        cells = line.split("\t")
        if len(cells) > 1 and cells[0] != "name":
            paths.append(cells[1])
    return paths


def core_classes(root):
    """The non-private classes declared under the in-tree modules, by name."""
    names = set()
    for module in module_paths(root):
        base = os.path.join(root, module)
        for directory, _, files in os.walk(base):
            for name in sorted(files):
                if not name.endswith(".swift"):
                    continue
                if os.path.relpath(os.path.join(directory, name), root) == DAEMON:
                    continue
                for line in read(os.path.join(directory, name)).splitlines():
                    if "private" in line:
                        continue
                    hit = CLASS_DECLARATION.match(line)
                    if hit:
                        names.add(hit.group(1))
    return names


def components(class_body, classes):
    """The daemon's stored properties that hold a module's class: name -> type name."""
    found = {}
    depth = 0
    for line in class_body.splitlines():
        hit = PROPERTY.match(line) if depth == 0 else None
        if hit:
            name, declared, rhs = hit.groups()
            if declared:
                words = re.findall(r"\w+", declared)
            elif rhs and re.match(r"\w+\s*\(", rhs.strip()):
                words = [re.match(r"(\w+)", rhs.strip()).group(1)]
            else:
                words = []
            if words and words[-1] in classes:
                found[name] = words[-1]
        depth += line.count("{") - line.count("}")
    return found


def boot_uses(class_body, found):
    """What the boot body names outside the floor, as sorted (kind, call) pairs: a
    component's use anywhere in the body ('use'), or a daemon method the body calls as a
    statement of its own ('own')."""
    boot = functions(class_body).get(BOOT)
    if boot is None:
        raise ValueError("the daemon has no %s" % CLASS and BOOT)
    own = set(functions(class_body))
    uses = set()
    depth = 0
    for line in boot.splitlines():
        for hit in OWN_CALL.finditer(line):
            prefix = line[:hit.start()]
            inside = depth + prefix.count("{") - prefix.count("}")
            if inside == 0 and hit.group(1) in own:
                uses.add(("own", "self.%s" % hit.group(1)))
        for first, member in USE.findall(line):
            if first == "plugins" or (first, member) in FLOOR_CALLS:
                continue
            if first in FLOOR or first in found:
                uses.add(("use", "%s.%s" % (first, member)))
        depth += line.count("{") - line.count("}")
    return sorted(uses)


def rows_from(text):
    rows = []
    for line in text.splitlines():
        if not line.strip() or line.startswith("call\t"):
            continue
        fields = line.split("\t")
        rows.append((fields[0], fields[1] if len(fields) > 1 else "", fields[2] if len(fields) > 2 else ""))
    return rows


def scan(root):
    classes = core_classes(root)
    text = read(os.path.join(root, DAEMON))
    start = re.search(r"\bclass\s+%s\b" % CLASS, text)
    if not start:
        raise ValueError("the daemon file has no class %s" % CLASS)
    class_body, _ = braced(text, start.end())
    found = components(class_body, classes)
    return found, boot_uses(class_body, found)


def run(root, write_list=False, check=True, show=False):
    found, uses = scan(root)
    calls = [call for _, call in uses]
    path = os.path.join(root, LIST)
    listed = rows_from(read(path)) if os.path.exists(path) else []
    if write_list:
        kept = [row for row in listed if row[0] in calls]
        added = [(call, UNREVIEWED, UNREVIEWED) for call in calls if call not in {row[0] for row in listed}]
        text = "call\tstarts\tunit\n" + "".join("\t".join(row) + "\n" for row in sorted(kept + added))
        if not os.path.exists(path) or read(path) != text:
            write(path, text)
        print("boot-list: wrote %s: %d rows, %d new as %s"
              % (LIST, len(kept) + len(added), len(added), UNREVIEWED))
        return 0
    if show:
        for kind, call in uses:
            print("%-4s %s" % (kind, call))
        return 0
    by_call = {row[0]: row for row in listed}
    missing = [call for call in calls if call not in by_call]
    stale = [row[0] for row in listed if row[0] not in calls]
    unreviewed = [row[0] for row in listed if UNREVIEWED in row[1:]]
    for call in missing:
        print("boot-list: the daemon's %s names %s outside the floor and %s"
              % (BOOT, call, LIST))
        owner = call.split(".", 1)[1].split(".")[0] if call.startswith("self.") else call.split(".")[0]
        what = found.get(owner, "a method of the daemon" if call.startswith("self.") else owner)
        print("boot-list: %s is %s: start it in the feature that wants it, or add a reviewed row" % (owner, what))
    for call in stale:
        print("boot-list: %s names %s, which the daemon's %s no longer does: delete the row"
              % (LIST, call, BOOT))
    for call in unreviewed:
        print("boot-list: the row %s is %s: say what it starts and which unit removes it" % (call, UNREVIEWED))
    if missing or stale or unreviewed:
        return 1
    print("boot-list: PASS (%d rows outside the floor: %s)"
          % (len(listed), ", ".join(row[0] for row in listed)))
    return 0


def self_test(root):
    import contextlib
    import io
    import tempfile

    checks = 0

    def quiet(*args, **kwargs):
        with contextlib.redirect_stdout(io.StringIO()):
            return run(*args, **kwargs)

    def expect(name, condition):
        nonlocal checks
        checks += 1
        if not condition:
            sys.exit("boot-list: self-test: " + name)

    daemon = (
        "final class %s: NSObject {\n" % CLASS
        + "    let engine = Engine()\n"
        + "    public let overlay: OverviewCoordinator\n"
        + "    private let button = SidePanelButtonController()\n"
        + "    let server: Ipc.Server\n"
        + "    var liveTimer: Timer?\n"
        + "    var flags = false\n"
        + "    private let box = HandlerBox()\n"
        + "    var report = Report()\n"
        + "    let plugins: [(name: String, plugin: any WmPlugin)] = []\n\n"
        + "    private final class HandlerBox {}\n\n"
        + "    func %s(_ notification: Notification) {\n" % BOOT
        + "        guard engine.start() else { NSApp.terminate(nil); return }\n"
        + "        guard server.start() else { engine.shutdownRestore(); return }\n"
        + "        input.start { [weak self] request in self?.perform(request) }\n"
        + "        for installed in plugins { installed.plugin.start() }\n"
        + "        self.overlay.onOpennessChanged = { [weak self] open in\n"
        + "            guard let self, self.liveTimer == nil else { return }\n"
        + "            if self?.overlay.isOpen { self.overlay.refresh() }\n"
        + "        }\n"
        + "        button.start(onToggle: {})\n"
        + "        engine.panelChanged.add { _ in }\n"
        + "        refreshButton()\n"
        + "        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in\n"
        + "            self?.overlay.prewarm()\n"
        + "            self?.plugins.forEach { $0.plugin.prewarm() }\n"
        + "        }\n"
        + "        let text = \"chord \\(b) failed\"\n"
        + "    }\n\n"
        + "    func refreshButton() { button.refresh() }\n\n"
        + "    func perform(_ request: Int) { engine.perform(request) }\n"
        + "}\n"
    )
    rows = [
        ("engine.panelChanged", "the button's refresh on a panel change", "U8"),
        ("overlay.onOpennessChanged", "the overview's refresh timer while it is open", "U8"),
        ("overlay.isOpen", "the overview's refresh timer while it is open", "U8"),
        ("overlay.prewarm", "the overview's panels, drawn once at alpha 0", "U8"),
        ("overlay.refresh", "the overview's refresh timer while it is open", "U8"),
        ("button.start", "the side panel's edge button", "U8"),
        ("self.refreshButton", "the side panel's edge button", "U8"),
    ]
    rows = sorted(rows)
    full = "call\tstarts\tunit\n" + "".join("\t".join(row) + "\n" for row in rows)

    with tempfile.TemporaryDirectory() as scratch:
        write(os.path.join(scratch, "Sources", "WmCore", "Engine", "Engine.swift"),
              "public final class Engine {\n    func perform(_ request: Int) {}\n}\n")
        write(os.path.join(scratch, "Sources", "WmCore", "Engine", "Ipc.swift"),
              "public enum Ipc {\n    public final class Server {}\n}\n")
        write(os.path.join(scratch, "Sources", "WmCore", "UI", "Input.swift"), "final class InputController {}\n")
        write(os.path.join(scratch, "Sources", "WmCore", "UI", "Overlay.swift"),
              "public final class OverviewCoordinator {}\npublic struct Report {}\n")
        write(os.path.join(scratch, "Sources", "WmCore", "UI", "SidePanel.swift"),
              "public final class SidePanelButtonController {}\n")
        write(os.path.join(scratch, "Sources", "WmCore", "Plugin", "PluginHost.swift"),
              "final class PluginHostHandle {}\nprotocol WmPlugin {}\n")
        path = os.path.join(scratch, DAEMON)
        write(path, daemon)
        write(os.path.join(scratch, "tools", "targets.tsv"),
              "name\tpath\tdepends\tflags\twhen\nWmCore\tSources/WmCore\t-\t\talways\n"
              "WmKernel\tSources/WmKernel\tWmCore\t\talways\n")
        write(os.path.join(scratch, "Sources", "WmElsewhere", "Elsewhere.swift"), "public final class Elsewhere {}\n")
        write(path, daemon.replace("    let engine = Engine()\n", "    let engine = Engine()\n    let elsewhere = Elsewhere()\n"))
        expect("a class of a directory the table does not name is not a component",
               "elsewhere" not in scan(scratch)[0] and scan(scratch)[0]["engine"] == "Engine")
        write(path, daemon.replace("    let engine = Engine()\n",
                                   "    package let engine = Engine()\n"))
        expect("a package property of a module's class is a component",
               scan(scratch)[0].get("engine") == "Engine")
        write(path, daemon.replace("    private let box = HandlerBox()\n",
                                   "    package let box = HandlerBox()\n")
                         .replace("    private final class HandlerBox {}\n",
                                  "    package final class HandlerBox {}\n"))
        expect("a class the daemon file declares is not a feature component", "box" not in scan(scratch)[0])
        write(path, daemon)
        found, uses = scan(scratch)
        expect("components are the daemon's classes of the table's modules by type",
               found == {"engine": "Engine", "overlay": "OverviewCoordinator", "button": "SidePanelButtonController",
                         "server": "Server"})
        expect("the boot body names the feature uses and its own statements, not the floor nor a closure's calls",
               uses == sorted({("use", row[0]) for row in rows if not row[0].startswith("self.")}
                              | {("own", "self.refreshButton")}))
        write(path, daemon.replace("        refreshButton()\n", "        refreshButton()\n        perform(1)\n"))
        expect("a daemon method the boot calls as a statement is named", "self.perform" in {call for _, call in scan(scratch)[1]})
        write(path, daemon)
        write(os.path.join(scratch, LIST), full)
        expect("a complete list passes", quiet(scratch, check=True) == 0)
        write(os.path.join(scratch, LIST), full.replace("button.start\t", "moved.start\t"))
        expect("a use without a row fails", quiet(scratch, check=True) == 1)
        write(os.path.join(scratch, LIST), full + "engine.prewarmWallpapers\tthe pictures\tU4\n")
        expect("a row without a use fails", quiet(scratch, check=True) == 1)
        write(os.path.join(scratch, LIST), full.replace(
            "button.start\tthe side panel's edge button\tU8", "button.start\t" + UNREVIEWED + "\tU8"))
        expect("an unreviewed row fails", quiet(scratch, check=True) == 1)
        write(os.path.join(scratch, LIST), full)
        quiet(scratch, write_list=True)
        expect("write keeps a reviewed list as it is", read(os.path.join(scratch, LIST)) == full)
        write(path, daemon.replace("        refreshButton()\n",
                                   "        refreshButton()\n        engine.prewarmWallpapers()\n"))
        expect("a new start fails the check", quiet(scratch, check=True) == 1)
        quiet(scratch, write_list=True)
        written = rows_from(read(os.path.join(scratch, LIST)))
        expect("write adds the new row as UNREVIEWED and keeps the reviewed ones",
               written == sorted(rows + [("engine.prewarmWallpapers", UNREVIEWED, UNREVIEWED)]))
        expect("the check refuses it until it is reviewed", quiet(scratch, check=True) == 1)
        write(path, daemon.replace("        button.start(onToggle: {})\n", "")
               .replace("        refreshButton()\n", ""))
        write(os.path.join(scratch, LIST), "call\tstarts\tunit\n" + "".join(
            "\t".join(row) + "\n" for row in rows
            if row[0] not in ("button.start", "self.refreshButton")))
        expect("once the unit moved the button out, the shorter list passes and the long one is stale",
               quiet(scratch, check=True) == 0
               and (write(os.path.join(scratch, LIST), full), quiet(scratch, check=True))[1] == 1)
    print("boot-list: self-test passed (%d checks)" % checks)
    return 0


def main():
    parser = argparse.ArgumentParser(description="List and refuse the daemon's feature starts at boot.")
    parser.add_argument("--root", default=PACKAGE_DIR, help="the package to read (default: this one)")
    parser.add_argument("--check", action="store_true", help="compare the daemon with the list")
    parser.add_argument("--write", action="store_true",
                        help="add the daemon's new rows as UNREVIEWED and drop the stale ones")
    parser.add_argument("--list", action="store_true", help="print what the daemon names outside the floor")
    parser.add_argument("--self-test", action="store_true", help="check the scan on a fixture tree")
    args = parser.parse_args()
    if args.self_test:
        return self_test(args.root)
    if not (args.check or args.write or args.list):
        parser.error("pass --check, --write, --list or --self-test")
    return run(args.root, write_list=args.write, check=args.check or not args.list, show=args.list)


if __name__ == "__main__":
    sys.exit(main())
