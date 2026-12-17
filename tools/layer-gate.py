#!/usr/bin/env python3
import argparse
import importlib.util
import os
import re
import shutil
import subprocess
import sys
import tempfile
from collections import Counter
from concurrent.futures import ThreadPoolExecutor

TOOLS = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location("layout", os.path.join(TOOLS, "layout.py"))
layout = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(layout)

USAGE = """layer-gate.py: reject references that point up the layer order

A directory may use the directories above it only as far as the baseline lists.
The gate fails on a directory pair that points up the order and is not in the
baseline, on a baseline line whose pair no longer points up the order, and on a
directory outside the order.

The gate reads this repository's files, Sources/ and plugins/. external/, where
the nix build copies the plugin sources the operator passed in, is not read: an
external plugin is refused by its compile and by tools/plugin-list.py, and a
tree that holds one gives the same report.

The references come from the SIL of the library targets of Package.swift
(swiftc -emit-sil -wmo, one compile per target, a wave of targets that depend on none of
its own at once, here unless --sil or --text-only is given) plus the type names each file writes. A
SIL block belongs to the directory that declares its outermost type or function
at column 0, and it uses every directory named by the mangled symbols, member
references and type names inside it. A constant the compiler folds away is not
in the SIL; the written name of its type is. A mangled name is read as the module
identifier and then the identifier of the column-0 declaration: a leading 0 takes
letters that each index a word of the module name (SelfTest of WmSelfTests
is 0B4Test), a leading 00 is a punycode identifier, and a relative reference
inside another target's SIL abbreviates its module the same way ($s0A3Kit3BoxV
is WmCore.Box). With --xref the references are the rows of
xref-symbol-edges.tsv instead.

  --layers LOW,MID|PEER,HIGH  directory order from the bottom; directories joined by | share a rank
  --root DIR                  package root (default: the parent of tools/)
  --sil FILE                  read this SIL file instead of compiling the targets
  --text-only                 written type names only, no SIL
  --xref DIR                  references from xref-symbol-edges.tsv written by tools/xref.py
  --baseline FILE             known violating pairs: from_dir, to_dir and a note per line
  --compare-xref DIR          print the directory pairs where the references and xref disagree
  --self-test                 check the gate on a fixture tree

Exit status is 0 when the gate passes and 1 when it rejects.
"""

# WmWidgets is the module of a widget plugins share: it names the core and the kit and the plugins name it.
CORE_LAYERS = ("Model", "Support", "Spaces", "Windows|Persistence", "Contract", "Engine", "UI")
# A folder of a module tools/targets.tsv names is the unit <module>/<folder>. The kernel's folders keep
# the order the core's folders have, above all of them; nothing of the core imports the kernel. The kernel
# alone has Port, what it asks of the machine and the machine's answers: above the Spaces it names,
# below the Windows that answer it and the Engine that asks.
KERNEL_LAYERS = tuple("WmKernel/" + group.replace("|", "|WmKernel/") for group in CORE_LAYERS[:3]) \
    + ("WmKernel/Port",) \
    + tuple("WmKernel/" + group.replace("|", "|WmKernel/") for group in CORE_LAYERS[3:])
LAYERS = ",".join(CORE_LAYERS + KERNEL_LAYERS + ("Daemon|WmKernel/Daemon|WmDarwin|WmRuntime|WmWidgets|WmBarHost|WmSelfTests", "Plugins", "CLI"))
DECLARATION = re.compile(r"^(?:@[A-Za-z_][A-Za-z0-9_.]*(?:\((?:[^()\n]|\([^()\n]*\))*\))?\s+)*"
                         r"(?:(?:public|package|internal|final|private|fileprivate|indirect|open|required|nonisolated)\s+)*"
                         r"(class|struct|enum|protocol|actor|typealias|func|let|var)\s+(`[^`]+`|[A-Za-z_][A-Za-z0-9_]*)")
TYPE_KINDS = ("class", "struct", "enum", "protocol", "actor", "typealias")
SYMBOL = re.compile(r"\$s[0-9A-Za-z_]+")
BLOCK = re.compile(r"(?m)^(?=sil(?!_stage\b)[_a-z]* )")
FILE_PRIVATE = re.compile(r"swift_[0-9A-Za-z]+$")
TARGET = re.compile(r"\.(target|executableTarget|testTarget|macro|plugin)\s*\(")
IDENTIFIER = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
MEMBER = re.compile(r"#([A-Z][A-Za-z0-9_]*)\.[A-Za-z_!]")
STRING = re.compile(r'"(?:\\.|[^"\\\n])*"')
COMMENT = re.compile(r"//[^\n]*")


def words(names):
    if not names:
        return None
    alternation = "|".join(sorted((re.escape(name) for name in names), key=len, reverse=True))
    return re.compile(r"(?<![A-Za-z0-9_])(?:%s)(?![A-Za-z0-9_])" % alternation)


def rank_of(layers):
    rank = {}
    for index, group in enumerate(layers.split(",")):
        for name in group.split("|"):
            if name in rank:
                raise SystemExit("directory %s is listed twice in the layer order" % name)
            rank[name] = index
    return rank


def plugin_directories(root, directories):
    return sorted(set(layout.repo_plugins(root)) & set(directories))


def expand_layers(layers, plugins):
    groups = []
    for group in layers.split(","):
        groups.append("|".join(plugins) if group == "Plugins" else group)
    return ",".join(group for group in groups if group)


def declarations(root):
    owner, kinds, files = {}, {}, {}
    duplicates = set()
    plugins = set(layout.repo_plugins(root))
    for base in layout.REPO_ROOTS:
        for directory, subdirectories, names in os.walk(os.path.join(root, base)):
            subdirectories.sort()
            for name in sorted(names):
                if not name.endswith(".swift"):
                    continue
                path = os.path.join(directory, name)
                place = layout.unit(root, path)
                if place is None:
                    raise SystemExit("%s is an orphan: no core, tests, cli or plugin unit holds it" % os.path.relpath(path, root))
                files[path] = place[1]
                with open(path, encoding="utf-8") as handle:
                    for line in handle:
                        match = DECLARATION.match(line)
                        if match:
                            kind, ident = match.group(1), match.group(2).strip("`")
                            if ident in owner and owner[ident] != place[1]:
                                if owner[ident] in plugins and place[1] in plugins:
                                    duplicates.add(ident)
                                    continue
                                raise SystemExit("%s is declared at column 0 in the directories %s and %s" % (
                                    ident, owner[ident], place[1]))
                            owner.setdefault(ident, place[1])
                            kinds.setdefault(ident, kind)
    for ident in duplicates:
        kinds.pop(ident, None)
    for directory in sorted(set(files.values())):
        if directory in plugins:
            owner.setdefault(directory, directory)
    return owner, kinds, files


def natural(text, pos):
    if pos >= len(text) or not "1" <= text[pos] <= "9":
        return None, pos
    end = pos
    while end < len(text) and text[end].isdigit():
        end += 1
    return int(text[pos:end]), end


def identifier(text, pos, table=()):
    if pos >= len(text):
        return None
    name = ""
    if text[pos] == "0":
        pos += 1
        if pos < len(text) and text[pos] == "0":
            pos += 1
        else:
            while pos < len(text) and text[pos].isalpha():
                index = ord(text[pos].lower()) - 97
                if index >= len(table):
                    return None
                name += table[index]
                pos += 1
            if not name:
                return None
    length, pos = natural(text, pos)
    if length is None or len(text) < pos + length:
        return None
    return name + text[pos:pos + length], pos + length


def words_of(name):
    return [w for w in re.split(r"(?<=[a-z0-9])(?=[A-Z])", name) if w]


def as_set(modules):
    return {modules} if isinstance(modules, str) else set(modules)


def parse_root(mangled, module, known=None):
    body = mangled[2:]
    head = identifier(body, 0, words_of(module))
    if not head or head[0] not in (as_set(known) if known else as_set(module)):
        return None
    second = identifier(body, head[1], words_of(head[0]))
    return (head[0], FILE_PRIVATE.sub("", second[0])) if second else None


def root_of(mangled, module, known=None):
    root = parse_root(mangled, module, known)
    return root[1] if root else None


def table_context(head, module):
    body = head.split(" ", 1)[1]
    tokens = [token for token in body.split() if token[0].isupper() or token[0] == "`"]
    if " module " in body and body.rsplit(" module ", 1)[1].rstrip(" {") not in as_set(module):
        return None
    if not tokens:
        return None
    parts = tokens[0].rstrip(":{").split(".")
    if parts[0] in as_set(module):
        parts = parts[1:]
    return parts[0] if parts else None


def listed(key, body):
    found = re.search(r"\b%s:\s*\[([^\]]*)\]" % key, body)
    return re.findall(r'"([^"]+)"', found.group(1)) if found else []


def imported(root, path, modules, excluded=("Tests",)):
    """The modules of `modules` that a Swift file under root/path, outside `excluded`, imports."""
    found = []
    for directory, _, names in os.walk(os.path.join(root, path)):
        if os.path.relpath(directory, os.path.join(root, path)) in excluded:
            continue
        for name in sorted(names):
            if name.endswith(".swift"):
                with open(os.path.join(directory, name), encoding="utf-8") as handle:
                    for line in handle:
                        if line.strip() in {"import " + module for module in modules}:
                            found.append(line.strip()[len("import "):])
    return sorted(set(found))


def package_targets(root, plugins=()):
    with open(os.path.join(root, "Package.swift"), encoding="utf-8") as handle:
        text = handle.read()
    targets = []
    for match in TARGET.finditer(text):
        depth, index = 1, match.end()
        while depth and index < len(text):
            depth += {"(": 1, ")": -1}.get(text[index], 0)
            index += 1
        body = text[match.end():index - 1]
        name = re.search(r"\bname:\s*\"([^\"]+)\"", body)
        path = re.search(r"\bpath:\s*\"([^\"]+)\"", body)
        if not name or not IDENTIFIER.fullmatch(name.group(1)):
            continue  # a target Package.swift computes from plugins/ is added below
        targets.append({"name": name.group(1), "path": path.group(1) if path else os.path.join(layout.SOURCES, name.group(1)),
                        "kind": match.group(1), "testing": "-enable-testing" in body,
                        "exclude": listed("exclude", body), "dependencies": listed("dependencies", body)})
    if not targets:
        raise SystemExit("no target found in the Package.swift under %s" % root)
    directories = layout.repo_plugins(root)
    plugins = tuple(plugins) or sorted(directories)
    # Package.swift lists no plugin by name: it computes two targets per directory. The product excludes
    # Tests/ and depends on the core alone; the suite is the target <Name>Tests.
    computed = [(plugin, layout.plugins(root).get(plugin, os.path.join(layout.PLUGIN_ROOTS[0], plugin))) for plugin in plugins]
    sdk = sorted(layout.modules(root))
    for name, path in computed:
        # A half depends on the core and on each module of the table its files import.
        targets.append({"name": name, "path": path, "kind": "target", "exclude": ["Tests"],
                        "dependencies": ["WmCore"] + imported(root, path, sdk)})
        suite = os.path.join(path, "Tests")
        if any(name.endswith(".swift") for _, _, names in os.walk(os.path.join(root, suite)) for name in names):
            targets.append({"name": name + "Tests", "path": suite, "kind": "target", "exclude": [],
                            "dependencies": [name, "WmSelfTests"] + imported(root, suite, sdk)})
    for target in targets:
        if target["name"] == "WmCore":
            target["exclude"] += [plugin for plugin in plugins if plugin not in target["exclude"]]
    return targets


def library_order(targets):
    order, pending = [], [t for t in targets if t["kind"] == "target"]
    names = {t["name"] for t in pending}
    while pending:
        done = [t["name"] for t in order]
        ready = sorted((t for t in pending if all(d in done for d in t["dependencies"] if d in names)),
                       key=lambda t: t["name"])
        if not ready:
            raise SystemExit("library targets depend on each other in a circle: %s" % ", ".join(sorted(t["name"] for t in pending)))
        order += ready
        pending = [t for t in pending if t not in ready]
    return order


def target_files(root, target):
    base = os.path.join(root, target["path"])
    files = []
    for directory, _, names in os.walk(base):
        relative = os.path.relpath(directory, base)
        if any(relative == e or relative.startswith(e + os.sep) for e in target["exclude"]):
            continue
        files += [os.path.join(directory, name) for name in sorted(names) if name.endswith(".swift")]
    if not files:
        raise SystemExit("target %s has no Swift file under %s" % (target["name"], target["path"]))
    return sorted(files)


def swiftc(command, log):
    with open(log, "w", encoding="utf-8") as handle:
        code = subprocess.call(command, stdout=handle, stderr=subprocess.STDOUT)
    if code != 0:
        raise SystemExit("swiftc exited %d, see %s" % (code, log))


def package_name(root):
    """The name every in-tree module compiles under: a `package` declaration is visible to a module of
    this name alone (the Nix build passes the same name as -package-name)."""
    with open(os.path.join(root, "Package.swift"), encoding="utf-8") as handle:
        found = re.search(r'Package\(\s*name:\s*"([^"]+)"', handle.read())
    if not found:
        raise SystemExit("Package.swift names no package")
    return found.group(1)


def sil_text(name, command, log, output):
    swiftc(command, log)
    with open(output, encoding="utf-8") as handle:
        return name, handle.read()


def compile_workers():
    """How many swiftc run at once: the cores a Nix build is given, else the machine's."""
    return int(os.environ.get("NIX_BUILD_CORES", "0")) or os.cpu_count() or 1


def compile_plan(order):
    """The compiles of a dependency order: the targets in waves, each wave the targets that depend
    on no target of it, and the targets whose module another target loads."""
    wave_of, loads, waves = {}, {}, []
    for target in order:
        depends = [name for name in target["dependencies"] if name in wave_of]
        wave_of[target["name"]] = max((wave_of[name] for name in depends), default=-1) + 1
        loads[target["name"]] = set(depends).union(*(loads[name] for name in depends))
        if wave_of[target["name"]] == len(waves):
            waves.append([])
        waves[wave_of[target["name"]]].append(target)
    return waves, set().union(*loads.values())


def compile_sil(root, scratch, plugins=()):
    """The name and SIL of each library target, in dependency order. The targets compile in waves,
    all of a wave at once; a target whose module another target loads is emitted as a module before
    the next wave begins, and every target is compiled once with -emit-sil -wmo."""
    order = library_order(package_targets(root, plugins))
    identity = ["-package-name", package_name(root)]
    waves, loaded = compile_plan(order)
    texts = {}
    with ThreadPoolExecutor(max_workers=compile_workers()) as pool:
        try:
            for wave in waves:
                modules, sil = [], []
                for target in wave:
                    files = target_files(root, target)
                    # A plugin's product is compiled for testing, for its suite; no in-tree module is.
                    testing = [] if target["path"].startswith(layout.SOURCES + "/") else ["-enable-testing"]
                    flags = ["-parse-as-library", "-module-name", target["name"], "-swift-version", "5"] + identity \
                        + ["-I", scratch]
                    if target["name"] in loaded:
                        modules.append(pool.submit(
                            swiftc, ["swiftc"] + testing + flags
                            + ["-emit-module", "-emit-module-path", os.path.join(scratch, target["name"] + ".swiftmodule")] + files,
                            os.path.join(scratch, target["name"] + "-module.log")))
                    output = os.path.join(scratch, target["name"] + ".sil")
                    sil.append(pool.submit(
                        sil_text, target["name"], ["swiftc"] + testing + ["-emit-sil", "-wmo"] + flags + ["-o", output] + files,
                        os.path.join(scratch, target["name"] + "-sil.log"), output))
                for job in modules:
                    job.result()
                for job in sil:
                    texts.update([job.result()])
        except BaseException:
            pool.shutdown(wait=False, cancel_futures=True)
            raise
    return [(target["name"], texts[target["name"]]) for target in order]


def sil_edges(text, owner, kinds, module, known=None, plugins=()):
    roots = {}
    for mangled in set(SYMBOL.findall(text)):
        root = parse_root(mangled, module, known)
        if root is not None:
            roots[mangled] = root
    plugin_modules = set(plugins)
    # The suite of a plugin is compiled as the module <Name>Tests and belongs to the plugin.
    home = module if module in plugin_modules else (module[:-5] if module.endswith("Tests") and module[:-5] in plugin_modules else None)

    def directory(root):
        name, declaration = root
        if name in plugin_modules:
            return name
        if name == module and home is not None:
            return home
        return owner.get(declaration)

    def named_directory(name):
        found = owner.get(name)
        if home is not None and found in plugin_modules:
            return home
        return found

    edges, unattributed = Counter(), set()
    pattern = words([name for name, kind in kinds.items() if kind in TYPE_KINDS])
    for block in BLOCK.split(text)[1:]:
        head = block.split("\n", 1)[0]
        mangled = SYMBOL.search(head)
        context = roots.get(mangled.group(0)) if mangled else None
        if context is None and head.startswith(("sil_witness_table", "sil_vtable")):
            name = table_context(head, module)
            context = (module, name) if name is not None else None
        if context is not None and directory(context) is None:
            context = next((roots[s] for s in SYMBOL.findall(block)
                            if roots.get(s) and directory(roots[s]) is not None), context)
        if context is None:
            continue
        here = directory(context)
        if here is None:
            unattributed.add(context[1])
            continue
        code = COMMENT.sub("", block)
        used = {(directory(roots[s]), roots[s][1]) for s in set(SYMBOL.findall(code)) if roots.get(s)}
        used |= {(named_directory(t), t) for t in MEMBER.findall(code) if t in owner}
        if pattern:
            used |= {(named_directory(t), t) for t in pattern.findall(code) if t in owner}
        for target, _name in used:
            if target is not None and target != here:
                edges[(here, target)] += 1
    return edges, sorted(unattributed), len(roots)


def text_edges(files, owner, kinds, plugins=()):
    names = [name for name, kind in kinds.items() if kind in TYPE_KINDS]
    names += [name for name in owner if name in plugins and owner[name] == name]
    pattern = words(names)
    edges = Counter()
    for path, directory in sorted(files.items()):
        with open(path, encoding="utf-8") as handle:
            code = COMMENT.sub("", STRING.sub('""', handle.read()))
        found = pattern.findall(code) if pattern else []
        for name in set(found):
            if owner[name] != directory:
                edges[(directory, owner[name])] += found.count(name)
    return edges


def xref_edges(directory):
    path = os.path.join(directory, "xref-symbol-edges.tsv")
    edges = Counter()
    with open(path, encoding="utf-8") as handle:
        header = handle.readline().rstrip("\n").split("\t")
        if header[:4] != ["from_file", "to_file", "symbol", "kind"]:
            raise SystemExit("unexpected header in %s: %s" % (path, header))
        for line in handle:
            cells = line.rstrip("\n").split("\t")
            a = layout.label(layout.directory(None, cells[0]))
            b = layout.label(layout.directory(None, cells[1]))
            if a != b:
                edges[(a, b)] += int(cells[4])
    return edges


def load_baseline(path):
    rows = []
    with open(path, encoding="utf-8") as handle:
        header = handle.readline().rstrip("\n").split("\t")
        if header != ["from_dir", "to_dir", "note"]:
            raise SystemExit("unexpected header in %s: %s" % (path, header))
        for line in handle:
            if line.strip():
                a, b, note = line.rstrip("\n").split("\t", 2)
                rows.append((a, b, note))
    return rows


def evaluate(edges, rank, baseline, directories, plugins=()):
    up = {pair: n for pair, n in edges.items() if pair[0] in rank and pair[1] in rank and rank[pair[0]] < rank[pair[1]]}
    known = {(a, b) for a, b, _ in baseline}
    new = sorted(pair for pair in up if pair not in known)
    stale = sorted(pair for pair in known if pair not in up)
    outside = sorted(d for d in directories if d not in rank)
    cross = sorted(pair for pair in edges if pair[0] in plugins and pair[1] in plugins and pair[0] != pair[1])
    return up, new, stale, outside, cross


def report(out, edges, rank, baseline, sources, note, directories, plugins=()):
    up, new, stale, outside, cross = evaluate(edges, rank, baseline, directories, plugins)
    out.write("references from %s\n" % sources)
    out.write("layer order (bottom to top): %s\n" % ", ".join(
        "|".join(d for d in sorted(rank) if rank[d] == i) for i in range(max(rank.values()) + 1)))
    out.write("directory pairs that point up the order: %d\n" % len(up))
    notes = {(a, b): text for a, b, text in baseline}
    for (a, b), n in sorted(up.items(), key=lambda item: (-item[1], item[0])):
        out.write("  %s uses %s: %d, %s\n" % (a, b, n, "baseline, %s" % notes[(a, b)] if (a, b) in notes else "NEW"))
    for a, b in stale:
        out.write("  baseline line %s uses %s no longer points up the order: delete it\n" % (a, b))
    for a, b in cross:
        out.write("  plugin %s uses plugin %s: %d, plugins do not see each other\n" % (a, b, edges[(a, b)]))
    for d in outside:
        out.write("  directory %s is outside the layer order\n" % d)
    if note:
        out.write(note)
    passed = not new and not stale and not outside and not cross
    out.write("layer gate: %s\n" % ("PASS" if passed else "FAIL"))
    return passed


def live_engines(root, files):
    found = []
    for listed in sorted(files):
        path = listed[2:] if listed.startswith("./") else listed
        path = os.path.relpath(path, os.path.abspath(root)) if os.path.isabs(path) else path
        place = layout.unit(None, path)
        test = place is not None and (place[0] == layout.KIND_TESTS or (
            place[0] == layout.KIND_PLUGIN and os.path.basename(path).startswith("SelfTest")))
        if not test or path.endswith("SelfTestDisplayIsolation.swift"):
            continue
        with open(os.path.join(root, path), encoding="utf-8") as handle:
            text = handle.read()
        for match in re.finditer(r"(?<![A-Za-z0-9_])Engine\(", text):
            if "ports:" not in text[match.end():match.end() + 400]:
                found.append("%s:%d" % (path, text.count("\n", 0, match.start()) + 1))
    return found


def references(root, sil, text_only, plugins, owner, kinds, files):
    notes = []
    edges = Counter()
    if not text_only:
        modules = [t["name"] for t in library_order(package_targets(root, plugins))]
        if sil:
            with open(sil, encoding="utf-8") as handle:
                texts = [(library_order(package_targets(root, plugins))[0]["name"], handle.read())]
        else:
            scratch = tempfile.mkdtemp(prefix="layer-gate-")
            texts = compile_sil(root, scratch, plugins)
            shutil.rmtree(scratch, ignore_errors=True)
        compiled, unresolved, resolved = Counter(), [], 0
        known = [name for name, _ in texts]
        for name, text in texts:
            part, unattributed, count = sil_edges(text, owner, kinds, name, known, plugins)
            compiled += part
            resolved += count
            unresolved += ["%s of %s" % (u, name) for u in unattributed]
        if unresolved:
            raise SystemExit("compiled names that are not declared at column 0 (swift demangle explains them): %s" % ", ".join(
                sorted(set(unresolved))[:12]))
        edges += compiled
        notes.append("SIL of %s: %d module symbols resolved, %d blocks that use another directory\n" % (
            ", ".join(known), resolved, sum(compiled.values())))
    written = text_edges(files, owner, kinds, plugins)
    edges += written
    notes.append("written type names: %d mentions that use another directory\n" % sum(written.values()))
    described = "SIL and written type names" if not text_only else "written type names"
    return edges, notes, described


def gate(out, root, layers, sil, text_only, xref, baseline, compare):
    owner, kinds, files = declarations(root)
    directories = sorted(set(files.values()))
    plugins = plugin_directories(root, directories)
    rank = rank_of(expand_layers(layers, plugins))
    notes = []
    edges = Counter()
    if xref:
        edges = xref_edges(xref)
        described = "xref-symbol-edges.tsv"
    else:
        edges, notes, described = references(root, sil, text_only, plugins, owner, kinds, files)
    if compare:
        other = Counter({pair: n for pair, n in xref_edges(compare).items()
                         if pair[0] in directories and pair[1] in directories})
        only_here = sorted(pair for pair in edges if pair not in other)
        only_xref = sorted(pair for pair in other if pair not in edges)
        notes.append("xref comparison: %d pairs here only %s, %d pairs xref only %s\n" % (
            len(only_here), only_here, len(only_xref), only_xref))
    passed = report(out, edges, rank, baseline, described, "".join(notes), directories, plugins)
    live = live_engines(root, {os.path.relpath(path, root): unit for path, unit in files.items()})
    if live:
        out.write("test engines that reach the window server: %s\n" % ", ".join(live))
        out.write("layer gate: FAIL\n")
    return 0 if passed and not live else 1


class Sink:
    def __init__(self):
        self.text = []

    def write(self, text):
        self.text.append(text)

    def joined(self):
        return "".join(self.text)


FIXTURE_SIL = """
sil_stage canonical

struct Mid {
  sil [transparent] @$s3Kit3MidC1fyyF : $@convention(method) (@thin Mid.Type) -> Bool
}

sil_witness_table hidden Top: Swift.Equatable module Kit {
  (protocolWitnessCard=0) method hidden @$s3Kit3MidCSHAASH9hashValueSivgTW : $@convention(witness_method: Hashable) (@guaranteed Mid) -> Int
}

sil @$s3Kit3LowC1gyyF : $@convention(method) (@thin Low.Type) -> Bool {
bb0(%0 : $@thin Low.Type):
  // function_ref Top.isEmpty
  %1 = function_ref @$s3Kit3MidC1fyyF : $@convention(method) (@thin Mid.Type) -> Bool
  %2 = struct $Bool ()
  return %2
}

sil hidden @$s3Kit3TopC7isEmptySbvg : $@convention(method) (Top) -> Bool {
bb0(%0 : @guaranteed Top):
  %1 = class_method %0, #Mid.f!function:1 : $@convention(method) (@thin Mid.Type) -> Bool
  %3 = struct_extract %0 : $Top, #Top.isEmpty!getter
  return %3
}

sil private @$s3Kit4PeerC1xyyF : $@convention(method) (@thin Peer.Type) -> () {
bb0(%0 : $@thin Peer.Type):
  %1 = function_ref @$s2So3FooC3baryyF
  return
}

sil_vtable Server {
  (method_offset=0) method hidden @$s3Kit3MidC6ServerC4stopyyF : $@convention(method) (@guaranteed Server) -> ()
  (method_offset=1) method public @$s3Kit3TopC8transport3for3get33_ABCDEFLL5 PeerCSg10IdentifierV_SitF : $@convention(method) (@guaranteed Server) -> @owned Optional<Peer>
}
"""


FIXTURE_PACKAGE = """// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "fixture",
    targets: [
        .target(
            name: "Kit",
            path: "Sources/WmCore",
            swiftSettings: [.unsafeFlags(["-DPROBE=(1)"])]
        ),
        .target(name: "FixtureTests", dependencies: ["Kit"], path: "Sources/WmSelfTests"),
        .executableTarget(
            name: "tool",
            dependencies: ["Kit", "FixtureTests"],
            path: "Sources/CLI"
        ),
    ]
)
"""


def self_test(scratch):
    root = os.path.join(scratch, "layer-gate-fixture")
    shutil.rmtree(root, ignore_errors=True)
    os.makedirs(root, exist_ok=True)
    with open(os.path.join(root, "Package.swift"), "w", encoding="utf-8") as handle:
        handle.write(FIXTURE_PACKAGE)
    os.makedirs(os.path.join(root, "Sources", "CLI"), exist_ok=True)
    with open(os.path.join(root, "Sources", "CLI", "main.swift"), "w", encoding="utf-8") as handle:
        handle.write("print(Low())\n")
    core = layout.CORE
    os.makedirs(os.path.join(root, layout.TESTS), exist_ok=True)
    with open(os.path.join(root, layout.TESTS, "LowTests.swift"), "w", encoding="utf-8") as handle:
        handle.write("import XCTest\n@testable import Kit\nfinal class LowTests: XCTestCase {}\n")
    for directory, name, body in [
            ("Low", "Low.swift", "struct Low {\n    static func g() -> Bool { Mid.f() }\n}\n"),
            ("Mid", "Mid.swift", "struct Mid {\n    static func f() -> Bool { Low() == Low() }\n}\n"),
            ("Mid", "Upward.swift", 'enum Upward {\n    static func g(_ t: Top) -> Bool { t.isEmpty && "Low" == "Mid" }\n}\n'),
            ("Top", "Top.swift", "struct Top: Equatable {\n    var isEmpty: Bool { true }\n}\n"),
            ("Peer", "Peer.swift", "struct Peer {\n}\n"),
            ("Top", "Attributed.swift", "@available(macOS 14.0, *)\n@MainActor public final class Attributed {\n    @ViewBuilder var body: Bool { true }\n}\n")]:
        os.makedirs(os.path.join(root, core, directory), exist_ok=True)
        with open(os.path.join(root, core, directory, name), "w", encoding="utf-8") as handle:
            handle.write(body)
    owner, kinds, files = declarations(root)
    dirs = sorted(set(files.values()))
    check = [owner == {"Low": "Low", "Mid": "Mid", "Upward": "Mid", "Top": "Top", "Peer": "Peer", "Attributed": "Top",
                       "LowTests": "WmSelfTests"}
             and kinds["Upward"] == "enum" and kinds["Attributed"] == "class" and len(files) == 8
             and dirs == ["CLI", "Low", "Mid", "Peer", "Top", "WmSelfTests"]]
    check.append(root_of("$s3Kit3LowC1gyyF", "Kit") == "Low" and root_of("$s3Kit3MidC1fyyF", "Kit") == "Mid"
                 and root_of("$s3Kit3MidC12withDeadline33_5E42LLyxSd_xyYaYbKctYaKs8SendableRzlFZ", "Kit") == "Mid"
                 and root_of("$s3Kit3MidC1fSbSgcfU_", "Kit") == "Mid"
                 and root_of("$s3Kit3TopC7isEmpty33_ABCDEFGHIJKLMNOPQRSTUVWX123456yyF", "Kit") == "Top"
                 and root_of("$s2So3FooC3baryyF", "Kit") is None and root_of("$s3Kit", "Kit") is None
                 and root_of("$s33_ABC3FooCyyF", "Kit") is None and root_of("$s3Kit3", "Kit") is None
                 and root_of("$s6WmCore0A6PluginC4probeyyF", "WmCore") == "WmPlugin"
                 and root_of("$s14ProbeSelfTests0A4CaseV3runyyF", "ProbeSelfTests") == "ProbeCase"
                 and root_of("$s14ProbeSelfTests0AB3LowV", "ProbeSelfTests") == "ProbeSelfLow"
                 and root_of("$s14ProbeSelfTests0E4CaseV", "ProbeSelfTests") is None
                 and root_of("$s14ProbeSelfTests05CaseV", "ProbeSelfTests") is None
                 and root_of("$s0A3Kit3LowV", "ProbeSelfTests", ["ProbeSelfTests", "ProbeKit"]) == "Low"
                 and root_of("$s0A3Kit3LowV", "ProbeSelfTests") is None)
    compiled, unattributed, resolved = sil_edges(FIXTURE_SIL, owner, kinds, "Kit")
    expected = Counter({("Low", "Mid"): 1, ("Top", "Mid"): 2, ("Mid", "Top"): 1, ("Mid", "Peer"): 1})
    check.append(unattributed == [] and resolved == 7 and compiled == expected)
    relative = FIXTURE_SIL + ("sil hidden @$s14ProbeSelfTests0A4CaseV3runyyF : $@convention(method) (@guaranteed ProbeCase) -> () {\n"
                              "bb0(%0 : @guaranteed ProbeCase):\n"
                              "  %1 = class_function_ref @$s0A3Kit3LowV3goL_yyF : $@convention(method) (@guaranteed WmCore.Probe) -> ()\n"
                              "  return\n}\n")
    widened = dict(owner, **{"ProbeCase": "Tests"})
    check.append(sil_edges(relative, widened, kinds, "ProbeSelfTests", ["ProbeSelfTests", "ProbeKit"])[0]
                 == Counter({("Tests", "Low"): 1})
                 and sil_edges(relative, widened, kinds, "ProbeSelfTests")[0] == Counter())
    duplicate_owner = {"Feature": "PluginAlpha", "Panel": "PluginBeta",
                       "PluginAlpha": "PluginAlpha", "PluginBeta": "PluginBeta"}
    duplicate_sil = ("sil hidden @$s10PluginBeta7FeatureC5startyyF : $@convention(method) (@guaranteed Feature) -> () {\n"
                     "bb0(%0 : @guaranteed Feature):\n"
                     "  %1 = alloc_global @$s10PluginBeta5PanelC\n"
                     "  return\n}\n")
    check.append(sil_edges(duplicate_sil, duplicate_owner, {"Panel": "class"}, "PluginBeta",
                           ["PluginAlpha", "PluginBeta"], {"PluginAlpha", "PluginBeta"})[0] == Counter()
)
    check.append(sil_edges(FIXTURE_SIL, owner, dict.fromkeys(owner, "let"), "Kit")[0]
                 == Counter({("Low", "Mid"): 1, ("Top", "Mid"): 2, ("Mid", "Top"): 1})
                 and sil_edges(FIXTURE_SIL, owner, kinds, "Elsewhere") == (Counter(), ["Server"], 0)
                 and table_context("sil_vtable hidden Kit.Top.Bar: Foo {", "Kit") == "Top"
                 and table_context("sil_vtable CodingAgentMonitor {", "Kit") == "CodingAgentMonitor"
                 and table_context("sil_witness_table private Box.CodingKeys: CodingKey module Kit {", "Kit") == "Box"
                 and table_context("sil_witness_table shared URLResourceKey: Hashable module Foundation {", "Kit") is None
                 and table_context("sil_witness_table Date: Equatable module Foundation", "Kit") is None
                 and root_of("$s3Kit0025WorkspaceSlideswift_jqFBgfMX", "Kit") == "WorkspaceSlide")
    written = text_edges(files, owner, kinds)
    check.append(written == Counter({("Low", "Mid"): 1, ("Mid", "Low"): 2, ("Mid", "Top"): 1, ("CLI", "Low"): 1}))
    rank = rank_of("Low,Mid|Peer,Top|WmSelfTests|CLI")
    check.append(rank == {"Low": 0, "Mid": 1, "Peer": 1, "Top": 2, "WmSelfTests": 2, "CLI": 2})
    default = rank_of(expand_layers(LAYERS, []))
    groups = LAYERS.split(",")
    check.append(groups.index("Contract") == groups.index("Windows|Persistence") + 1
                 and groups.index("Engine") == groups.index("Contract") + 1
                 and default["Model"] < default["Contract"] < default["Engine"] < default["UI"]
                 and expand_layers(LAYERS, ["PluginAlpha"]) == LAYERS.replace("Plugins", "PluginAlpha"))
    contract_edges = Counter({("Model", "Contract"): 1, ("Contract", "Model"): 1, ("Engine", "Contract"): 1})
    up, new, stale, outside, cross = evaluate(contract_edges, default, [], sorted(default))
    check.append(up == {("Model", "Contract"): 1} and new == [("Model", "Contract")]
                 and stale == [] and outside == [] and cross == [])
    plugin_layers = expand_layers("Low,Mid|Peer,Top|Tests,Plugins,CLI", ["PluginAlpha", "PluginBeta"])
    plugin_rank = rank_of(plugin_layers)
    check.append(plugin_layers == "Low,Mid|Peer,Top|Tests,PluginAlpha|PluginBeta,CLI"
                 and plugin_rank["PluginAlpha"] == 3 and plugin_rank["PluginBeta"] == 3
                 and expand_layers("Low,Plugins,CLI", []) == "Low,CLI")
    os.makedirs(os.path.join(root, "plugins", "Alpha", "Deep"))
    with open(os.path.join(root, "plugins", "Alpha", "Deep", "Plugin.swift"), "w", encoding="utf-8") as handle:
        handle.write("public final class Feature {}\n")
    check.append(plugin_directories(root, dirs + ["Alpha", "Loose"]) == ["Alpha"]
                 and expand_layers("Low,Plugins,CLI", plugin_directories(root, ["Alpha"])) == "Low,Alpha,CLI")
    os.makedirs(os.path.join(root, "external", "Beta"))
    with open(os.path.join(root, "external", "Beta", "Plugin.swift"), "w", encoding="utf-8") as handle:
        handle.write("public final class Probe { static func uses(_ top: Top) -> Bool { top.isEmpty } }\n")
    check.append(layout.unit(root, os.path.join(root, "external", "Beta", "Plugin.swift")) == (layout.KIND_PLUGIN, "Beta"))
    outside = declarations(root)
    check.append(sorted(set(outside[2].values())) == sorted(dirs + ["Alpha"])
                 and [t["name"] for t in package_targets(root)] == ["Kit", "FixtureTests", "tool", "Alpha"]
                 and plugin_directories(root, dirs + ["Alpha", "Loose", "Beta"]) == ["Alpha"])
    shutil.rmtree(os.path.join(root, "plugins"))
    try:
        rank_of("Low,Low|Top")
        duplicate = "accepted"
    except SystemExit:
        duplicate = "rejected"
    check.append(duplicate == "rejected")
    targets = package_targets(root)
    check.append([t["name"] for t in targets] == ["Kit", "FixtureTests", "tool"]
                 and targets[0]["exclude"] == [] and targets[0]["path"] == layout.CORE
                 and targets[2]["dependencies"] == ["Kit", "FixtureTests"]
                 and [t["name"] for t in library_order(targets)] == ["Kit", "FixtureTests"]
                 and len(target_files(root, targets[0])) == 6 and len(target_files(root, targets[1])) == 1
                 and os.path.basename(target_files(root, targets[1])[0]) == "LowTests.swift")
    elsewhere = os.path.join(scratch, "default-path")
    os.makedirs(os.path.join(elsewhere, "Sources", "Thing"), exist_ok=True)
    with open(os.path.join(elsewhere, "Package.swift"), "w", encoding="utf-8") as handle:
        handle.write('.target(name: "Thing")\n')
    check.append([(t["name"], t["path"]) for t in package_targets(elsewhere)] == [("Thing", "Sources/Thing")])
    widgets = os.path.join(scratch, "widgets")
    for name, text in [("Package.swift", '.target(name: "Thing")\n'),
                       ("tools/targets.tsv", "name\tpath\tdepends\tflags\twhen\nWmCore\tSources/WmCore\t-\tpublic\talways\n"
                        "WmWidgets\tSources/WmWidgets\tWmCore\tpublic optional\talways\n"),
                       ("plugins/Alpha/Plugin.swift", "import WmCore\nimport WmWidgets\nenum Alpha {}\n"),
                       ("plugins/Alpha/Tests/T.swift", "import WmSelfTests\nimport WmWidgets\nfinal class AlphaTests {}\n"),
                       ("plugins/Beta/Plugin.swift", "import WmCore\nenum Beta {}\n")]:
        path = os.path.join(widgets, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as handle:
            handle.write(text)
    check.append([(t["name"], t["dependencies"]) for t in package_targets(widgets)]
                 == [("Thing", []), ("Alpha", ["WmCore", "WmWidgets"]), ("AlphaTests", ["Alpha", "WmSelfTests", "WmWidgets"]),
                     ("Beta", ["WmCore"])]
                 and rank_of(LAYERS)["WmWidgets"] == rank_of(LAYERS)["WmBarHost"] == rank_of(LAYERS)["Daemon"] == rank_of(LAYERS)["WmSelfTests"] == rank_of(LAYERS)["Plugins"] - 1
                 and "Bar" not in rank_of(LAYERS) and "WmKernel/Bar" not in rank_of(LAYERS))
    ranks = rank_of(LAYERS)
    check.append(ranks["UI"] + 1 == ranks["WmKernel/Model"] == ranks["WmKernel/Support"] - 1
                 and all(ranks["WmKernel/" + low] < ranks["WmKernel/" + high]
                         for group, following in zip(CORE_LAYERS, CORE_LAYERS[1:])
                         for low in group.split("|") for high in following.split("|"))
                 and ranks["WmKernel/Spaces"] < ranks["WmKernel/Port"] < ranks["WmKernel/Windows"]
                 and ranks["WmKernel/Daemon"] == ranks["Daemon"] and ranks["Daemon"] + 1 == ranks["Plugins"])
    a = {"name": "A", "kind": "target", "dependencies": ["B"]}
    b = {"name": "B", "kind": "target", "dependencies": ["tool"]}
    c = {"name": "C", "kind": "target", "dependencies": ["A"]}
    check.append(library_order([a, b, c]) == [b, a, c])
    check.append(compile_plan([b, a, c]) == ([[b], [a], [c]], {"A", "B"}))
    try:
        library_order([a, {"name": "B", "kind": "target", "dependencies": ["A"]}])
        circle = "accepted"
    except SystemExit:
        circle = "rejected"
    check.append(circle == "rejected")
    edges = compiled + written
    up, new, stale, outside, cross = evaluate(edges, rank, [("Mid", "Top", "step 1")], dirs)
    check.append(up == {("Low", "Mid"): 2, ("Mid", "Top"): 2} and new == [("Low", "Mid")] and stale == []
                 and outside == [] and cross == [])
    up, new, stale, outside, cross = evaluate(edges, rank, [("Mid", "Top", "step 1"), ("Low", "Mid", "step 2")], dirs)
    check.append(up == {("Low", "Mid"): 2, ("Mid", "Top"): 2} and new == [] and stale == [] and outside == [])
    up, new, stale, outside, cross = evaluate(
        edges, rank, [("Mid", "Top", "step 1"), ("Low", "Mid", "step 2"), ("Top", "Mid", "never")], dirs)
    check.append(new == [] and stale == [("Top", "Mid")])
    up, new, stale, outside, cross = evaluate(edges, rank_of("Low,Top"), [], dirs)
    check.append(up == {} and new == [] and outside == ["CLI", "Mid", "Peer", "WmSelfTests"])
    plugin_edges = Counter({("PluginAlpha", "PluginBeta"): 2, ("Low", "PluginAlpha"): 1})
    up, new, stale, outside, cross = evaluate(plugin_edges, plugin_rank, [], ["Low", "PluginAlpha", "PluginBeta"],
                                              {"PluginAlpha", "PluginBeta"})
    check.append(up == {("Low", "PluginAlpha"): 1} and cross == [("PluginAlpha", "PluginBeta")])
    sink = Sink()
    check.append(report(sink, plugin_edges, plugin_rank, [], "fixture", "", ["Low", "PluginAlpha", "PluginBeta"],
                        {"PluginAlpha", "PluginBeta"}) is False
                 and "plugin PluginAlpha uses plugin PluginBeta: 2, plugins do not see each other" in sink.joined()
                 and "Low uses PluginAlpha: 1, NEW" in sink.joined())
    sink = Sink()
    passed = report(sink, edges, rank, [("Mid", "Top", "step 1")], "fixture", "", dirs)
    text = sink.joined()
    check.append(passed is False and "Low uses Mid: 2, NEW" in text and "Mid uses Top: 2, baseline, step 1" in text
                 and "layer gate: FAIL" in text)
    sink = Sink()
    check.append(report(sink, edges, rank, [("Mid", "Top", "step 1"), ("Low", "Mid", "step 2")], "fixture", "", dirs) is True
                 and "layer gate: PASS" in sink.joined())
    with open(os.path.join(scratch, "xref-symbol-edges.tsv"), "w", encoding="utf-8") as handle:
        handle.write("from_file\tto_file\tsymbol\tkind\trefs\tcontainer\n")
        handle.write("%s/Low/Low.swift\t%s/Mid/Mid.swift\tf\tfunc\t3\t\n" % (core, core))
        handle.write("%s/Mid/Mid.swift\t%s/Low/Low.swift\tLow\tstruct\t2\t\n" % (core, core))
        handle.write("%s/Top/Top.swift\t%s/Mid/Mid.swift\tMid\tstruct\t1\t\n" % (core, core))
    check.append(xref_edges(scratch) == Counter({("Low", "Mid"): 3, ("Mid", "Low"): 2, ("Top", "Mid"): 1}))
    baseline = os.path.join(scratch, "baseline.tsv")
    with open(baseline, "w", encoding="utf-8") as handle:
        handle.write("from_dir\tto_dir\tnote\nMid\tTop\tstep 1\n")
    rows = load_baseline(baseline)
    check.append(rows == [("Mid", "Top", "step 1")])
    sil_path = os.path.join(scratch, "fixture.sil")
    with open(sil_path, "w", encoding="utf-8") as handle:
        handle.write(FIXTURE_SIL)
    layers = "Low,Mid|Peer,Top|WmSelfTests|CLI"
    sink = Sink()
    code = gate(sink, root, layers, sil_path, False, None, rows, scratch)
    text = sink.joined()
    check.append(code == 1 and "Low uses Mid: 2, NEW" in text
                 and "xref comparison: 3 pairs here only [('CLI', 'Low'), ('Mid', 'Peer'), ('Mid', 'Top')], "
                 "0 pairs xref only []" in text)
    sink = Sink()
    check.append(gate(sink, root, layers, None, True, None, rows, None) == 1
                 and "Low uses Mid: 1, NEW" in sink.joined() and "SIL:" not in sink.joined())
    sink = Sink()
    check.append(gate(sink, root, layers, None, False, scratch, [("Low", "Mid", "x")], None) == 0
                 and "Low uses Mid: 3, baseline, x" in sink.joined() and "layer gate: PASS" in sink.joined())
    for loose_path in (os.path.join(root, core, "Loose.swift"), os.path.join(root, "Sources", "Loose.swift"),
                       os.path.join(root, "plugins", "Loose.swift")):
        os.makedirs(os.path.dirname(loose_path), exist_ok=True)
        with open(loose_path, "w", encoding="utf-8") as handle:
            handle.write("enum Loose {}\n")
        try:
            gate(Sink(), root, layers, None, True, None, [], None)
            loose = "accepted"
        except SystemExit as error:
            loose = str(error)
        check.append("%s is an orphan" % os.path.relpath(loose_path, root) in loose)
        os.remove(loose_path)
        if not os.listdir(os.path.dirname(loose_path)):
            os.rmdir(os.path.dirname(loose_path))
    os.makedirs(os.path.join(root, core, "Loose"), exist_ok=True)
    with open(os.path.join(root, core, "Loose", "Loose.swift"), "w", encoding="utf-8") as handle:
        handle.write("enum Loose {}\n")
    sink = Sink()
    code = gate(sink, root, layers, None, True, None, rows + [("Low", "Mid", "step 2")], None)
    check.append(code == 1 and "directory Loose is outside the layer order" in sink.joined()
                 and "pairs that point up the order: 2" in sink.joined() and "layer gate: FAIL" in sink.joined())
    tests = layout.TESTS
    hermetic = {tests + "/A.swift": "WmSelfTests", tests + "/B.swift": "WmSelfTests",
                tests + "/SelfTestDisplayIsolation.swift": "WmSelfTests",
                "plugins/Alpha/SelfTestA.swift": "Alpha", core + "/Daemon/DaemonMain.swift": "Daemon"}
    contents = {
        tests + "/A.swift": "let engine = Engine(config: Config(), monitors: [])\n",
        tests + "/B.swift": "let a = Self.isolatedEngine(config: Config())\nlet b = Engine(\n    ports: KernelPorts(platform: ScriptedPlatform()), config: Config()\n)\n",
        tests + "/SelfTestDisplayIsolation.swift": "Engine(ports: p, config: c, monitors: m)\n",
        "plugins/Alpha/SelfTestA.swift": "let engine = Engine(config: Config(), monitors: [])\n",
        core + "/Daemon/DaemonMain.swift": "let engine = Engine(config: config)\n",
    }
    for path, text in contents.items():
        os.makedirs(os.path.dirname(os.path.join(root, path)), exist_ok=True)
        with open(os.path.join(root, path), "w", encoding="utf-8") as handle:
            handle.write(text)
    check.append(live_engines(root, hermetic) == [tests + "/A.swift:1", "plugins/Alpha/SelfTestA.swift:1"])
    check.append(live_engines(root, {"./" + k: v for k, v in hermetic.items()}) == live_engines(root, hermetic))
    if not all(check):
        raise SystemExit("SELF-TEST FAILED: %s" % check)
    return "SELF-TEST PASSED: %d checks; a SIL block belongs to the directory of its outermost declaration, " \
           "comments and other modules add nothing, a witness table and a member reference count, " \
           "the library targets of Package.swift are read in dependency order, in waves that compile together and with a module only where another target loads it, " \
           "a written type name counts and a string does not, " \
           "a new pair rejects, a stale baseline line rejects, a directory outside the order rejects, " \
           "a plugin directory joins the Plugins rank and a plugin that uses a plugin rejects, the default order ranks " \
           "Contract above the data layers and below Engine, so Model uses Contract rejects and Engine uses Contract does not, " \
           "an orphan is refused, a plugin under external/ is a plugin for layout.py and is not read by the gate, " \
           "a half of a plugin depends on each module of the target table its files import, the default order ranks the " \
           "widget module with the kit, above every folder of the core, " \
           "and a block of a plugin's own module stays in that plugin, and a test that builds Engine without ports is reported" % len(check)


def main():
    if "--self-test" in sys.argv[1:]:
        print(self_test(os.environ.get("TMPDIR", "/tmp")))
        return
    parser = argparse.ArgumentParser(usage=USAGE)
    parser.add_argument("--layers", default=LAYERS)
    parser.add_argument("--root", default=os.path.dirname(os.path.dirname(os.path.realpath(__file__))))
    parser.add_argument("--sil")
    parser.add_argument("--text-only", action="store_true")
    parser.add_argument("--xref")
    parser.add_argument("--baseline")
    parser.add_argument("--compare-xref", metavar="DIR")
    args = parser.parse_args()
    baseline = args.baseline or os.path.join(args.root, "tools", "layer-baseline.tsv")
    rows = load_baseline(baseline) if os.path.exists(baseline) else []
    sys.exit(gate(sys.stdout, args.root, args.layers, args.sil,
                  args.text_only, args.xref, rows, args.compare_xref))


if __name__ == "__main__":
    main()
