#!/usr/bin/env python3
from __future__ import annotations

import argparse
import importlib.util
import json
import os
import queue
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from collections import Counter, defaultdict

TOOLS = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location("layout", os.path.join(TOOLS, "layout.py"))
layout = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(layout)

USAGE = """Type-resolved cross references from SourceKit-LSP.

Opens every Swift file of a package, asks the language server for each declared
symbol and for the places that use it, and writes symbol, file and directory
edges plus the strongly connected components of both graphs. Each symbol also
records where it is declared and which references sit inside which declaration,
so a symbol move can be replayed afterwards; references inside the declaring
file are kept in xref-local-edges.tsv with the symbol they refer to.
xref-symbol-edges.tsv has one row per declaring symbol, with the container it
is declared in. xref-declarations.tsv also lists the symbols whose name appears
in no other file; they get no reference query, but the references written
inside them are attributed to them.

    python3 tools/xref.py --out DIR [--package DIR] [--sources DIR ...] [--skip DIR ...] [--self-test]

--skip DIR keeps the files under DIR closed. They are still scanned and the
references written inside them still count through the index store, but their
symbols get no query.

SourceKit crashes on some files of another target that reach a lazy or internal
member through @testable import (measured on Xcode 27.2 with a crash report in
SynthesizeAccessorRequest). A request that crashes the service gets a new server
and one more try; a file that crashes it again is asked no further. Its failure is
tolerated like a file that is not part of any target: the exit status stays 0, and
what the file names still counts, through the index store, when those names are
queried at their declarations.

The index store under .build/index-build is built from nothing on every run: a
store left by an interrupted index build answers some references with silence,
the same every run, and nothing else shows it.

A server that has just started answers a reference query with nothing, without
an error and without waiting, until it has loaded the index store (measured
2026-12-17 on this repository: up to 1.1 s after initialize, 1.8 s under load;
the one reference of a CLI function was missing, the same in every run). While
a server is new, an empty answer is asked again until one query finds something;
after ten seconds without an answer the empty answer is taken as it is.

--sources defaults to this repository's roots, Sources/ and plugins/, and tests/.
external/, where the nix build copies the plugin sources the operator passed in,
is scanned only when it is named."""

TYPE_KINDS = {5, 10, 11, 23}
EXTENSION_KIND = 3
FUNCTION_KINDS = {6, 9, 12}
KIND_NAMES = {5: "class", 6: "method", 7: "property", 8: "field", 9: "init", 10: "enum", 11: "protocol",
              12: "function", 13: "variable", 14: "let", 22: "case", 23: "struct", 26: "typealias"}
IDENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
ERROR_LINE = re.compile(r"^.*? (?=(?:/|<)[^ ]*?(?::\d+:\d+)?: error: )")
# What a request answers when the SourceKit service behind the server crashed on it.
# A failure the run tolerates: the exit status is 0 while every failure is one of these.
TOLERATED = re.compile(r"not part of any target|crashes SourceKit")
CRASHED = re.compile(r"connectionInterrupted|requestFailed|Failed to find snapshot")
# How long into a server's life an empty reference answer is asked again (see LanguageServer.references).
INDEX_WAIT = 10
DECL_KEYWORD = re.compile(r"(class|struct|enum|protocol|typealias|actor)\s+$")
EXTENSION_KEYWORD = re.compile(r"extension\s+$")


class LanguageServer:
    def __init__(self, root, log_path):
        self.root = root
        self.log_path = log_path
        self.start()

    def start(self):
        self.log = open(self.log_path, "ab")
        self.process = subprocess.Popen(["sourcekit-lsp"], cwd=self.root, stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, stderr=self.log)
        self.messages = queue.Queue()
        threading.Thread(target=self.read, args=(self.messages, self.process.stdout), daemon=True).start()
        self.next_id = 0
        self.answered, self.index_deadline = False, time.time() + INDEX_WAIT
        self.request("initialize", {
            "processId": os.getpid(),
            "rootUri": "file://" + self.root,
            "capabilities": {"textDocument": {"documentSymbol": {"hierarchicalDocumentSymbolSupport": True}}},
            "workspaceFolders": [{"uri": "file://" + self.root, "name": "root"}],
        })
        self.notify("initialized", {})

    def restart(self):
        """A new server. SourceKit crashes on some requests; the server that saw it answers
        everything after with requestFailed, so the rest of the run needs a new one."""
        self.process.kill()
        self.process.wait()
        self.log.close()
        self.start()

    @staticmethod
    def read(messages, output):
        while True:
            headers = {}
            while True:
                line = output.readline()
                if not line:
                    return
                line = line.decode("utf-8").strip()
                if not line:
                    break
                key, value = line.split(":", 1)
                headers[key.lower()] = value.strip()
            messages.put(json.loads(output.read(int(headers["content-length"]))))

    def send(self, message):
        body = json.dumps(message).encode("utf-8")
        self.process.stdin.write(("Content-Length: %d\r\n\r\n" % len(body)).encode("ascii") + body)
        self.process.stdin.flush()

    def notify(self, method, params):
        self.send({"jsonrpc": "2.0", "method": method, "params": params})

    def request(self, method, params, timeout=600):
        self.next_id += 1
        request_id = self.next_id
        self.send({"jsonrpc": "2.0", "id": request_id, "method": method, "params": params})
        deadline = time.time() + timeout
        while True:
            try:
                message = self.messages.get(timeout=max(deadline - time.time(), 0.001))
            except queue.Empty:
                raise RuntimeError("%s timed out after %d seconds" % (method, timeout))
            if message.get("id") == request_id:
                if "error" in message:
                    raise RuntimeError(message["error"].get("message", str(message["error"])))
                return message["result"]

    def open(self, path):
        with open(path, encoding="utf-8") as handle:
            text = handle.read()
        self.notify("textDocument/didOpen", {"textDocument": {
            "uri": "file://" + path, "languageId": "swift", "version": 1, "text": text}})

    def document_uri(self, path):
        return {"uri": "file://" + path}

    def symbols(self, path):
        return self.request("textDocument/documentSymbol", {"textDocument": self.document_uri(path)}) or []

    def references(self, path, position):
        params = {"textDocument": self.document_uri(path), "position": position,
                  "context": {"includeDeclaration": False}}
        found = self.request("textDocument/references", params) or []
        # An empty answer from a new server may be the index store not loaded yet. One that finds
        # something ends the asking, and so does the wait running out without an answer.
        while not found and not self.answered and time.time() < self.index_deadline:
            time.sleep(0.1)
            found = self.request("textDocument/references", params) or []
        self.answered = True
        return found

    def close_document(self, path):
        self.notify("textDocument/didClose", {"textDocument": self.document_uri(path)})

    def close(self):
        self.process.kill()
        self.process.wait()
        self.log.close()


def swift_files(root, subdirectories):
    files = []
    for subdirectory in subdirectories:
        base = os.path.join(root, subdirectory)
        for directory, _, names in os.walk(base):
            if ".build" in directory.split(os.sep):
                continue
            files += [os.path.realpath(os.path.join(directory, n)) for n in sorted(names) if n.endswith(".swift")]
    return sorted(files)


def flatten(symbols, depth=0, inside_function=False, parent=""):
    for symbol in symbols:
        function = inside_function or symbol.get("kind") in FUNCTION_KINDS
        yield depth, symbol, inside_function, parent
        if not function:
            yield from flatten(symbol.get("children") or [], depth + 1, False, symbol["name"])


def line_text(path, line):
    with open(path, encoding="utf-8") as handle:
        for index, text in enumerate(handle):
            if index == line:
                return text.split("\n")[0]
    return ""


def is_extension_header(path, symbol):
    if symbol.get("kind") not in TYPE_KINDS and symbol.get("kind") != EXTENSION_KIND:
        return False
    start = symbol["selectionRange"]["start"]
    line = line_text(path, start["line"])
    prefix = line[: start["character"]]
    named = re.search(r"\bextension\s+%s\b" % re.escape(symbol["name"]), line)
    return bool(EXTENSION_KEYWORD.search(prefix) or named) and not DECL_KEYWORD.search(prefix)


def name_key(name):
    match = IDENT.match(name) or IDENT.search(name)
    return match.group(0) if match else name


def build_index(root, report):
    # The index store is built from nothing. A store left by an interrupted index build
    # answers the references of the files it did not finish with silence, and the next
    # build keeps it because its own record says the units are up to date (measured
    # 2026-12-10: four references of the core missing for eight hours, the same every run).
    shutil.rmtree(os.path.join(root, ".build", "index-build"), ignore_errors=True)
    log_path = os.path.join(report, "sourcekit-lsp.index.log")
    with open(log_path, "ab") as log:
        started = time.time()
        finished = subprocess.run(["sourcekit-lsp", "debug", "index", "--project", root], stdout=log, stderr=subprocess.STDOUT)
    with open(log_path, encoding="utf-8", errors="replace") as log:
        errors = sorted({ERROR_LINE.sub("", line.strip()) for line in log if ERROR_LINE.match(line)})
    return finished.returncode, errors, time.time() - started


def under(path, root, directories):
    relative = os.path.relpath(path, root)
    return any(relative == d or relative.startswith(d + os.sep) for d in directories)


def collect(root, files, report, skip=()):
    identifiers = {}
    for path in files:
        with open(path, encoding="utf-8") as handle:
            identifiers[path] = set(IDENT.findall(handle.read()))
    code, index_errors, seconds = build_index(root, report)
    if code != 0:
        raise RuntimeError("sourcekit-lsp debug index exited %d (see %s)" % (code, report))
    if index_errors:
        raise RuntimeError("the index build reported %d compile error(s); references would be incomplete, e.g. %s" % (
            len(index_errors), index_errors[0]))
    server = LanguageServer(root, os.path.join(report, "sourcekit-lsp.stderr.log"))
    declarations, edges, failures, unhandled, headers, local, unqueried = [], [], [], [], [], [], []
    restarts = 0

    def ask(path, request):
        """One request for the open document `path`. A crashed SourceKit service gets a new
        server, the document again and one more try; None and the failure otherwise."""
        nonlocal restarts
        try:
            return request(), None
        except RuntimeError as error:
            first = str(error)
            if not CRASHED.search(first):
                return None, first
        restarts += 1
        server.restart()
        server.open(path)
        try:
            return request(), None
        except RuntimeError as error:
            second = str(error)
            return None, "crashes SourceKit: " + (first if CRASHED.search(first) else second)

    started = time.time()
    for done, path in enumerate([f for f in files if not under(f, root, skip)], 1):
        others = set().union(*(identifiers[o] for o in files if o != path)) if len(files) > 1 else set()
        server.open(path)
        symbols, failure = ask(path, lambda: server.symbols(path))
        if failure is not None:
            if "No language service" in failure:
                unhandled.append(path)
            else:
                failures.append((path, failure))
        if symbols is not None:
            for _, symbol, inside_function, parent in flatten(symbols):
                if inside_function:
                    continue
                if is_extension_header(path, symbol):
                    span = symbol["range"]
                    headers.append((path, "extension", symbol["name"], parent, span["start"]["line"], span["end"]["line"]))
                    continue
                if name_key(symbol["name"]) not in others:
                    span = symbol["range"]
                    unqueried.append((path, span["start"]["line"] + 1, KIND_NAMES.get(symbol.get("kind"), str(symbol.get("kind"))),
                                      symbol["name"], parent, span["start"]["line"], span["end"]["line"]))
                    continue
                start = symbol["selectionRange"]["start"]
                references, failure = ask(path, lambda: server.references(
                    path, {"line": start["line"], "character": start["character"]}))
                if failure is not None:
                    failures.append((path, symbol["name"] + ": " + failure))
                    # Every request that crashes the service waits for the crash to be noticed
                    # (about five seconds); a file that crashes once is not asked again. What it
                    # names still counts, through the index store, when the names are queried.
                    if failure.startswith("crashes SourceKit"):
                        failures.append((path, "the rest of the file is not asked: it crashes SourceKit"))
                        break
                    continue
                uses = Counter()
                locations = []
                for reference in references:
                    target = os.path.realpath(reference["uri"].replace("file://", "", 1))
                    if target == path:
                        local.append((path, symbol["name"], parent, reference["range"]["start"]["line"]))
                        continue
                    uses[target] += 1
                    locations.append((target, reference["range"]["start"]["line"]))
                span = symbol["range"]
                declarations.append((path, start["line"] + 1, KIND_NAMES.get(symbol.get("kind"), str(symbol.get("kind"))),
                                     symbol["name"], uses, locations, span["start"]["line"], span["end"]["line"], parent))
                edges += [(target, path, count) for target, count in uses.items()]
        server.close_document(path)
        if done % 10 == 0 or done == len(files):
            print("xref: %d/%d files, %d declarations, %d edges, %.0fs" % (
                done, len(files), len(declarations), len(edges), time.time() - started), file=sys.stderr, flush=True)
    server.close()
    return (declarations, edges, failures + [(p, "not part of any target") for p in unhandled], headers, local,
            unqueried, time.time() - started, restarts)


def directory_of(root, path):
    return layout.directory(root, path)


def strongly_connected(nodes, edges):
    graph = defaultdict(set)
    for a, b in edges:
        graph[a].add(b)
    index, low, stack, on_stack, components, counter = {}, {}, [], set(), [], [0]

    def visit(node):
        work = [(node, iter(graph[node]))]
        index[node] = low[node] = counter[0]
        counter[0] += 1
        stack.append(node)
        on_stack.add(node)
        while work:
            current, neighbours = work[-1]
            advanced = False
            for neighbour in neighbours:
                if neighbour not in index:
                    index[neighbour] = low[neighbour] = counter[0]
                    counter[0] += 1
                    stack.append(neighbour)
                    on_stack.add(neighbour)
                    work.append((neighbour, iter(graph[neighbour])))
                    advanced = True
                    break
                if neighbour in on_stack:
                    low[current] = min(low[current], index[neighbour])
            if not advanced:
                work.pop()
                if work:
                    parent = work[-1][0]
                    low[parent] = min(low[parent], low[current])
                if low[current] == index[current]:
                    component = []
                    while True:
                        member = stack.pop()
                        on_stack.discard(member)
                        component.append(member)
                        if member == current:
                            break
                    if len(component) > 1:
                        components.append(sorted(component))

    for node in nodes:
        if node not in index:
            visit(node)
    return sorted(components, key=lambda c: (-len(c), c))


def tsv(path, header, rows):
    with open(path, "w", encoding="utf-8") as handle:
        handle.write("\t".join(header) + "\n")
        for row in rows:
            handle.write("\t".join(str(cell) for cell in row) + "\n")


def innermost(ranges, line):
    best = None
    for start, end, name, container in ranges:
        if start <= line <= end and (best is None or start > best[0] or (start == best[0] and end < best[1])):
            best = (start, end, name, container)
    return best


def declaration_ranges(declarations, headers, unqueried=()):
    ranges = defaultdict(list)
    for path, _line, _kind, _name, _uses, _locations, start, end, container in declarations:
        ranges[path].append((start, end, _name, container))
    for path, _kind, name, container, start, end in headers:
        ranges[path].append((start, end, name, container))
    for path, _line, _kind, name, container, start, end in unqueried:
        ranges[path].append((start, end, name, container))
    return ranges


def body_edges(root, declarations, headers, unqueried=()):
    ranges = declaration_ranges(declarations, headers, unqueried)
    edges = Counter()
    for path, _line, _kind, name, _uses, locations, *_ in declarations:
        for target, line in locations:
            found = innermost(ranges[target], line)
            if found is not None:
                edges[(target, found[2], found[3], path, name)] += 1
    return edges


def analyze(root, files, declarations, edges, headers, local, unqueried, out):
    relative = lambda p: os.path.relpath(p, root)
    ranges = declaration_ranges(declarations, headers, unqueried)
    local_rows = Counter()
    for path, name, target, line in local:
        found = innermost(ranges[path], line)
        if found is not None:
            local_rows[(path, found[2], found[3], name, target)] += 1
    tsv(os.path.join(out, "xref-local-edges.tsv"), ["file", "from_symbol", "container", "to_symbol", "to_container", "refs"],
        sorted((relative(p), source, container, name, target, count)
               for (p, source, container, name, target), count in local_rows.items()))
    symbol_rows = [(relative(p), line, kind, name, sum(uses.values()), len(uses),
                    ",".join(sorted(relative(t) for t in uses))) for p, line, kind, name, uses, *_ in declarations]
    tsv(os.path.join(out, "xref-declarations.tsv"),
        ["file", "line", "kind", "symbol", "container", "start_line", "end_line"],
        sorted((relative(p), line, kind, name, container, start + 1, end + 1)
               for p, line, kind, name, _uses, _locations, start, end, container in declarations)
        + [(relative(p), start + 1, kind, name, container, start + 1, end + 1)
           for p, kind, name, container, start, end in headers]
        + [(relative(p), line, kind, name, container, line, end)
           for p, line, kind, name, container, _start, end in unqueried])
    body = body_edges(root, declarations, headers, unqueried)
    tsv(os.path.join(out, "xref-body-edges.tsv"), ["from_file", "from_symbol", "container", "to_file", "to_symbol", "refs"],
        sorted((relative(source), name, container, relative(target), referenced, count)
               for (source, name, container, target, referenced), count in body.items()))
    tsv(os.path.join(out, "xref-symbols.tsv"),
        ["file", "line", "kind", "symbol", "refs", "files", "used_in"], symbol_rows)
    file_edges, symbol_edges = Counter(), Counter()
    file_symbols = defaultdict(set)
    for path, _line, kind, name, uses, _locations, _start, _end, container in declarations:
        for target, count in uses.items():
            a, b = relative(target), relative(path)
            file_edges[(a, b)] += count
            file_symbols[(a, b)].add(name)
            symbol_edges[(a, b, name, kind, container)] += count
    tsv(os.path.join(out, "xref-file.tsv"), ["from_file", "to_file", "refs", "symbols"],
        sorted((a, b, n, len(file_symbols[(a, b)])) for (a, b), n in file_edges.items()))
    tsv(os.path.join(out, "xref-symbol-edges.tsv"), ["from_file", "to_file", "symbol", "kind", "refs", "container"],
        sorted((a, b, name, kind, n, container) for (a, b, name, kind, container), n in symbol_edges.items()))
    dirs = sorted({directory_of(root, p) for p in files})
    dir_edges = Counter()
    dir_symbols = defaultdict(set)
    for source, target, count in edges:
        a, b = directory_of(root, source), directory_of(root, target)
        if a != b:
            dir_edges[(a, b)] += count
            dir_symbols[(a, b)] |= file_symbols[(relative(source), relative(target))]
    tsv(os.path.join(out, "xref-dir.tsv"), ["from_dir", "to_dir", "refs", "symbols"],
        sorted((a, b, n, len(dir_symbols[(a, b)])) for (a, b), n in dir_edges.items()))
    dir_symbol_refs = Counter()
    for path, _line, _kind, _name, uses, *_ in declarations:
        for target, count in uses.items():
            dir_symbol_refs[(directory_of(root, target), directory_of(root, path), relative(path), _name)] += count
    tsv(os.path.join(out, "xref-dir-symbols.tsv"), ["from_dir", "to_dir", "declared_in", "symbol", "refs"],
        sorted((a, b, f, n, c) for (a, b, f, n), c in dir_symbol_refs.items()))
    short = {d: layout.label(d) for d in dirs}
    with open(os.path.join(out, "xref-dir-matrix.txt"), "w", encoding="utf-8") as handle:
        handle.write("rows use the symbols declared in the column directory (reference count)\n")
        width = max(len(short[d]) for d in dirs) + 2
        column = max(width - 1, 9)
        handle.write(" " * width + "".join(short[d].rjust(column) for d in dirs) + "\n")
        for a in dirs:
            cells = "".join((str(dir_edges[(a, b)]) if dir_edges[(a, b)] else ".").rjust(column) for b in dirs)
            handle.write(short[a].ljust(width) + cells + "\n")
    file_pairs = set(file_edges)
    dir_pairs = set(dir_edges)
    cross_pairs = {(a, b) for a, b in file_pairs
                   if directory_of(root, os.path.join(root, a)) != directory_of(root, os.path.join(root, b))}
    with open(os.path.join(out, "xref-cycles.txt"), "w", encoding="utf-8") as handle:
        handle.write("directory cycles (strongly connected components, %d)\n" % len(strongly_connected(dirs, dir_pairs)))
        for component in strongly_connected(dirs, dir_pairs):
            handle.write("  %d members: %s\n" % (len(component), ", ".join(short[c] for c in component)))
            inner = sorted((a, b, n) for (a, b), n in dir_edges.items() if a in component and b in component)
            for a, b, n in inner:
                handle.write("    %s -> %s refs=%d\n" % (short[a], short[b], n))
        components = strongly_connected(sorted({f for pair in file_pairs for f in pair}), file_pairs)
        handle.write("file cycles (strongly connected components, %d)\n" % len(components))
        for component in components:
            handle.write("  %d members: %s\n" % (len(component), ", ".join(component)))
        components = strongly_connected(sorted({f for pair in cross_pairs for f in pair}), cross_pairs)
        handle.write("file cycles across directories (edges inside one directory removed, %d)\n" % len(components))
        for component in components:
            members = set(component)
            handle.write("  %d members: %s\n" % (len(members), ", ".join(component)))
            inner = sorted((a, b, file_edges[(a, b)], len(file_symbols[(a, b)]))
                           for a, b in cross_pairs if a in members and b in members)
            for a, b, n, k in sorted(inner, key=lambda row: (row[3], -row[2])):
                handle.write("    %s -> %s refs=%d symbols=%d\n" % (a, b, n, k))
    uses_of = defaultdict(set)
    for a, b in cross_pairs:
        uses_of[a].add(b)
    reach = {}
    for start in uses_of:
        seen, frontier = set(), [start]
        while frontier:
            node = frontier.pop()
            for neighbour in uses_of.get(node, ()):
                if neighbour not in seen:
                    seen.add(neighbour)
                    frontier.append(neighbour)
        reach[start] = seen
    on_cycle = {(a, b) for a, b in cross_pairs if a in reach.get(b, ())}
    def closing_uses(uses, path):
        return {t: n for t, n in uses.items() if (relative(t), relative(path)) in on_cycle}

    tsv(os.path.join(out, "xref-cycle-edges.tsv"), ["from_file", "to_file", "refs", "symbols"],
        sorted((a, b, file_edges[(a, b)], len(file_symbols[(a, b)])) for a, b in on_cycle))
    tsv(os.path.join(out, "xref-cycle-symbols.tsv"), ["file", "line", "kind", "symbol", "cycle_refs", "cycle_files", "used_by_cycle_files"],
        sorted((relative(p), line, kind, name, sum(n for t, n in closing_uses(uses, p).items()), len(closing_uses(uses, p)),
                ",".join(sorted(relative(t) for t in closing_uses(uses, p))))
               for p, line, kind, name, uses, *_ in declarations if closing_uses(uses, p)))
    fan_in, fan_out = Counter(), Counter()
    for (a, b), n in dir_edges.items():
        fan_out[a] += n
        fan_in[b] += n
    tsv(os.path.join(out, "xref-dir-fan.tsv"), ["dir", "outgoing_refs", "incoming_refs"],
        sorted((d, fan_out[d], fan_in[d]) for d in dirs))


def write_report(out, root, files, declarations, edges, headers, failures, seconds, skip=(), restarts=0):
    by_file = Counter(p for p, *_ in declarations)
    with open(os.path.join(out, "xref-summary.txt"), "w", encoding="utf-8") as handle:
        handle.write("package: %s\n" % root)
        opened = [p for p in files if not under(p, root, skip)]
        handle.write("swift files opened: %d of %d\n" % (len(opened), len(files)))
        if skip:
            handle.write("files kept closed: %d under %s\n" % (len(files) - len(opened), ", ".join(skip)))
        handle.write("symbols queried: %d (%d with cross-file uses)\n" % (
            len(declarations), sum(1 for d in declarations if d[4])))
        handle.write("file edges: %d  reference uses: %d\n" % (len({(a, b) for a, b, _ in edges}), sum(e[2] for e in edges)))
        handle.write("files with no queried symbol: %s\n" % ", ".join(
            sorted(os.path.relpath(f, root) for f in files if f not in by_file)) or "(none)")
        with open(os.path.join(out, "xref-cycle-edges.tsv"), encoding="utf-8") as edges_file:
            cycle_edges = sum(1 for _ in edges_file) - 1
        handle.write("cross-directory file edges on a cycle: %d\n" % cycle_edges)
        handle.write("failures: %d in %d files (a file that is not part of any target, or that crashes SourceKit, is known)\n" % (
            len(failures), len({f[0] for f in failures})))
        handle.write("server restarts after a SourceKit crash: %d\n" % restarts)
        for failure in failures[:50]:
            handle.write("  %s: %s\n" % (os.path.relpath(failure[0], root), failure[1]))
        handle.write("reference queries took %.0fs\n" % seconds)


def run(args):
    root = os.path.realpath(args.package)
    out = os.path.realpath(args.out)
    os.makedirs(out, exist_ok=True)
    files = swift_files(root, args.sources)
    if not files:
        sys.exit("no swift files under %s" % root)
    declarations, edges, failures, headers, local, unqueried, seconds, restarts = collect(root, files, out, args.skip)
    analyze(root, files, declarations, edges, headers, local, unqueried, out)
    write_report(out, root, files, declarations, edges, headers, failures, seconds, args.skip, restarts)
    print("xref: %d files, %d symbols queried, %d file edges, failures %d, restarts %d -> %s" % (
        len(files), len(declarations), len({(a, b) for a, b, _ in edges}), len(failures), restarts, out))
    return 1 if any(not TOLERATED.search(f[1]) for f in failures) else 0


SELF_TEST_PACKAGE = """// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "XrefProbe",
    targets: [
        .target(name: "Probe", path: "Sources/Core", exclude: ["Ignored.swift"]),
        .target(name: "Middle", dependencies: ["Probe"], path: "Sources/Middle"),
        .executableTarget(name: "xrefprobe", dependencies: ["Middle"], path: "Sources/CLI"),
        .testTarget(name: "ProbeTests", dependencies: ["Probe"], path: "Tests/ProbeTests"),
    ]
)
"""
SELF_TEST_SOURCES = {
    "Sources/Core/Leaf.swift": 'public struct Leaf {\n    public static let limit = 3\n    public init() {}\n    public func doubled() -> Int { Self.limit * 2 }\n}\n\n'
                              + 'extension Leaf {\n    public func tripled() -> Int { Self.limit * 3 }\n}\n',
    "Sources/Core/Ignored.swift": "struct Ignored { func unused() {} }\n",
    "Sources/Middle/Middle.swift": "import Probe\n\npublic enum Middle {\n    public static func run(_ leaf: Leaf) -> Int { leaf.doubled() + leaf.tripled() }\n}\n",
    "Sources/CLI/main.swift": 'import Middle\nimport Probe\n\nprint(Middle.run(Leaf()))\n',
    "Tests/ProbeTests/ProbeTests.swift": 'import XCTest\n@testable import Probe\n\nfinal class ProbeTests: XCTestCase {\n'
                                         + '    func testLimit() { XCTAssertEqual(Leaf.limit, 3) }\n}\n',
}


def write_probe(root, sources):
    for name, text in sources.items():
        path = os.path.join(root, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as handle:
            handle.write(text)
    with open(os.path.join(root, "Package.swift"), "w", encoding="utf-8") as handle:
        handle.write(SELF_TEST_PACKAGE)


PROBE_EDGES = {
    ("Sources/CLI/main.swift", "Sources/Core/Leaf.swift"),
    ("Sources/CLI/main.swift", "Sources/Middle/Middle.swift"),
    ("Sources/Middle/Middle.swift", "Sources/Core/Leaf.swift"),
    ("Tests/ProbeTests/ProbeTests.swift", "Sources/Core/Leaf.swift"),
}


def self_test():
    server = LanguageServer.__new__(LanguageServer)
    server.answered, server.index_deadline = False, time.time() + 10
    asks = []

    def first_two_empty(method, params, timeout=600):
        asks.append(method)
        return [{"uri": "file:///use.swift"}] if len(asks) >= 3 else []
    server.request = first_two_empty
    position = {"line": 0, "character": 0}
    found = server.references("/probe/Sources/A/Decl.swift", position)
    if found != [{"uri": "file:///use.swift"}] or asks != ["textDocument/references"] * 3:
        print("SELF-TEST FAILED: a new server expected to ask a reference query that came back empty again until one "
              "answered (three asks here), got %d ask(s) and %s" % (len(asks), found))
        return 1
    server.request = lambda method, params, timeout=600: asks.append(method) or []
    found = server.references("/probe/Sources/A/Decl.swift", position)
    if found != [] or len(asks) != 4:
        print("SELF-TEST FAILED: a server that was answered once expected to take an empty answer as it is (one ask), "
              "got %d ask(s) and %s" % (len(asks) - 3, found))
        return 1
    server.answered, server.index_deadline = False, time.time() - 1
    found = server.references("/probe/Sources/A/Decl.swift", position)
    if found != [] or len(asks) != 5:
        print("SELF-TEST FAILED: a server past its wait expected to take an empty answer as it is (one ask), "
              "got %d ask(s) and %s" % (len(asks) - 4, found))
        return 1
    print("probe 5 passed: a new server asks a reference query that came back empty again until one answers, "
          "then takes an empty answer as it is")
    with tempfile.TemporaryDirectory(prefix="xref-probe-") as temporary:
        root = os.path.realpath(temporary)
        write_probe(root, SELF_TEST_SOURCES)
        files = swift_files(root, ["Sources", "Tests"])
        out = tempfile.mkdtemp(prefix="xref-probe-out-")
        declarations, edges, failures, headers, local, unqueried, _, _ = collect(root, files, out)
        got = {(os.path.relpath(a, root), os.path.relpath(b, root)) for a, b, _ in edges}
        print("probe edges: %s" % sorted(got))
        print("probe failures: %s" % failures)
        analyze(root, files, declarations, edges, headers, local, unqueried, out)
        with open(os.path.join(out, "xref-dir-matrix.txt"), encoding="utf-8") as handle:
            header = handle.read().split("\n")[1]
        if got != PROBE_EDGES or failures or header != "            " + "        CLI       Core     Middle ProbeTests":
            print("SELF-TEST FAILED: expected exactly %s and the label ProbeTests in full in the matrix header, got %s %r" % (
                sorted(PROBE_EDGES), sorted(got), header))
            return 1
        print("probe 1 passed: %d edges exactly as declared; the ignored file adds no edge; the extension header adds no edge to Middle; "
              "the matrix header prints ProbeTests in full" % len(got))
        declarations, edges, failures, _headers, _local, _unqueried, _, _ = collect(
            root, files, tempfile.mkdtemp(prefix="xref-probe-out-"), ["Sources/Middle"])
        got = {(os.path.relpath(a, root), os.path.relpath(b, root)) for a, b, _ in edges}
        names = {d[3] for d in declarations}
        closed = PROBE_EDGES - {("Sources/CLI/main.swift", "Sources/Middle/Middle.swift")}
        if got != closed or failures or not {"doubled()", "tripled()"} <= names or any(n.startswith("run") for n in names):
            print("SELF-TEST FAILED: with Middle closed expected exactly %s and no Middle declaration, got %s %s" % (
                sorted(closed), sorted(got), sorted(names)))
            return 1
        print("probe 3 passed: with Sources/Middle closed the references written inside it still count, "
              "the references to its symbols and its declarations are gone")
        matrix_root = os.path.join(temporary, "matrix")
        store = os.path.join(matrix_root, "Sources", "Persistence", "Store.swift")
        overlay = os.path.join(matrix_root, "Sources", "PluginCapsOverlay", "Overlay.swift")
        lock = os.path.join(matrix_root, "Sources", "PluginCapsLock", "Lock.swift")
        out = tempfile.mkdtemp(prefix="xref-probe-out-")
        analyze(matrix_root, [store, overlay, lock],
                [(store, 1, "struct", "Store", {overlay: 2, lock: 3}, [(overlay, 0), (lock, 0)], 0, 2, "")],
                [(overlay, store, 2), (lock, store, 3)], [], [], [], out)
        with open(os.path.join(out, "xref-dir-matrix.txt"), encoding="utf-8") as handle:
            matrix = handle.read().split("\n")
        rows = {line.split()[0]: line.split()[1:] for line in matrix[2:] if line}
        if (matrix[1] != " " * 19 + "       Persistence    PluginCapsLock PluginCapsOverlay"
                or rows != {"Persistence": [".", ".", "."], "PluginCapsLock": ["3", ".", "."],
                            "PluginCapsOverlay": ["2", ".", "."]}):
            print("SELF-TEST FAILED: expected every label in full and a column one wider than the longest label, got %r %s" % (
                matrix[1], rows))
            return 1
        print("probe 4 passed: Persistence and two labels sharing their first 8 characters each print in full, in a column of their own")
    broken = dict(SELF_TEST_SOURCES)
    broken["Sources/Middle/Middle.swift"] = broken["Sources/Middle/Middle.swift"].replace("leaf.doubled()", "leaf.missing()")
    with tempfile.TemporaryDirectory(prefix="xref-probe-") as temporary:
        root = os.path.realpath(temporary)
        write_probe(root, broken)
        try:
            collect(root, swift_files(root, ["Sources", "Tests"]), tempfile.mkdtemp(prefix="xref-probe-out-"))
        except RuntimeError as error:
            if "compile error" not in str(error):
                raise
            print("probe 2 passed: a probe that does not compile is refused (%s)" % str(error).split("e.g. ", 1)[1][:110])
            return 0
        print("SELF-TEST FAILED: a probe with a type error produced references instead of an error")
        return 1


def main():
    parser = argparse.ArgumentParser(description=USAGE, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--package", default=os.getcwd(), help="package root that holds Package.swift")
    parser.add_argument("--sources", nargs="*", default=[*layout.REPO_ROOTS, "tests"], help="subdirectories to scan")
    parser.add_argument("--out", help="output directory for the TSV and text reports")
    parser.add_argument("--skip", nargs="*", default=[], metavar="DIR",
                        help="directories whose files stay closed; references written inside them still count")
    parser.add_argument("--self-test", action="store_true", help="run against a generated probe package")
    args = parser.parse_args()
    if shutil.which("sourcekit-lsp") is None:
        # Nothing is checked without the service. Said so, with a status of its own: a traceback
        # would read as a failure of the sources, and silence as a pass.
        print("xref: SKIP, sourcekit-lsp is not on PATH; nothing was checked", file=sys.stderr)
        return 3
    if args.self_test:
        return self_test()
    if not args.out:
        parser.error("--out is required")
    return run(args)


if __name__ == "__main__":
    sys.exit(main())
