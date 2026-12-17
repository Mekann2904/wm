#!/usr/bin/env python3
import argparse, os, re, shutil, sys, tempfile

TOOLS = os.path.dirname(os.path.realpath(__file__))
TABLE = "tools/ports.tsv"
COLUMNS = ["port", "member", "symbol", "note"]
# The files that ask a port, and the port they ask. A slice that moves a read behind a port adds
# the directory it emptied here.
BEHIND = (
    ("Sources/WmKernel/Engine/", "PlatformPort"),
    ("Sources/WmKernel/Engine/", "WindowWriter"),
    ("Sources/WmKernel/Engine/", "PicturePort"),
    ("Sources/WmKernel/Engine/", "WindowWatch"),
    ("Sources/WmKernel/Windows/WindowCatalog.swift", "PlatformPort"),
)
# A file inside a scope may wait for the slice that moves what it still reads behind a port, with
# the ports and the reason. The gate leaves those ports' symbols alone and reports the wait as over
# when the file names none of any port's; what it reads behind another port is reported as usual.
WAITING = {}
# Where each port's protocol is declared. Its requirements are the members a row must name.
PROTOCOLS = {
    "PlatformPort": "Sources/WmKernel/Port/PlatformPort.swift",
    "WindowWriter": "Sources/WmKernel/Port/WindowWriter.swift",
    "PicturePort": "Sources/WmKernel/Port/PicturePort.swift",
    "WindowWatch": "Sources/WmKernel/Port/KernelInbox.swift",
}
COMMENT = re.compile(r"//[^\n]*|/\*.*?\*/", re.S)
REQUIREMENT = re.compile(r"^\s*(?:var|func)\s+([A-Za-z_][A-Za-z0-9_]*)", re.M)

USAGE = """machine-gate.py: a file behind a port names none of the machine the port stands for

tools/ports.tsv gives each read a port answers the machine symbols it stands for: one row per
symbol, an extended regular expression. A file in a scope of BEHIND may not name a symbol of the
port it asks: the answer comes through the port, or the file is not behind it yet. A comment does
not count; a string does, because the Dock is named by its bundle identifier. A file of a scope
may wait in WAITING for the slice that moves its reads behind its ports, with the reason; the gate
reports the wait as over when it names none of any port's symbols any more, what it reads behind
another port as usual, and a waiting file outside every scope.

The table cannot drift silently. A row whose symbol names no file of Sources/ or plugins/ is
stale, a requirement of the port's protocol without a row is a read the gate does not see, a row
for a member the protocol does not require is stale too, a scope that holds no Swift file is
empty, and a port no scope is behind has a table nobody reads.

  --check      report every disagreement; exit 1 when there is one
  --self-test  seed one known-bad case per check and confirm each is reported
  --root DIR   package root (default: the parent of tools/)

    python3 tools/machine-gate.py [--check | --self-test] [--root DIR]
"""


class Fail(Exception):
    pass


def read_tsv(path, columns):
    if not os.path.exists(path):
        raise Fail("%s is missing" % os.path.basename(path))
    with open(path, encoding="utf-8") as handle:
        lines = [line.rstrip("\n") for line in handle]
    while lines and not lines[-1].strip():
        lines.pop()
    if not lines:
        raise Fail("%s is empty" % path)
    header = lines[0].split("\t")
    if header != columns:
        raise Fail("%s:1: the header is %s, expected %s" % (path, header, columns))
    rows = []
    for n, line in enumerate(lines[1:], 2):
        cells = line.split("\t")
        if len(cells) != len(columns):
            raise Fail("%s:%d: %d cells, expected %d" % (path, n, len(cells), len(columns)))
        for c in cells:
            if not c.strip():
                raise Fail("%s:%d: an empty cell; write - for a value that does not apply" % (path, n))
        rows.append(dict(zip(columns, cells)))
        rows[-1]["_line"] = n
    return rows


def swift_files(root, prefix):
    path = os.path.join(root, prefix)
    if os.path.isfile(path):
        return [prefix] if prefix.endswith(".swift") else []
    found = []
    for directory, subdirectories, names in os.walk(path):
        subdirectories.sort()
        for name in sorted(names):
            if name.endswith(".swift"):
                found.append(os.path.relpath(os.path.join(directory, name), root))
    return found


def read(root, path):
    with open(os.path.join(root, path), encoding="utf-8") as handle:
        return handle.read()


def protocol_body(text, port):
    start = text.find("protocol %s" % port)
    if start < 0:
        return None
    opening = text.index("{", start)
    depth = 0
    for index in range(opening, len(text)):
        if text[index] == "{":
            depth += 1
        elif text[index] == "}":
            depth -= 1
            if depth == 0:
                return text[opening:index]
    return None


def problems(root, rows, behind, waiting=WAITING):
    found = []
    corpus = [read(root, path) for base in ("Sources", "plugins") for path in swift_files(root, base)]
    symbols, members = {}, {}
    for row in rows:
        where = "%s:%d" % (TABLE, row["_line"])
        try:
            re.compile(row["symbol"])
        except re.error:
            found.append("%s: symbol %r is not a regular expression" % (where, row["symbol"]))
            continue
        if not any(re.search(row["symbol"], text) for text in corpus):
            found.append("%s: %r names no file of Sources/ or plugins/; the row is stale" % (where, row["symbol"]))
        symbols.setdefault(row["port"], []).append(row)
        members.setdefault(row["port"], set()).add(row["member"])
    for port in sorted(set(symbols) | {p for _, p in behind}):
        if port not in PROTOCOLS:
            found.append("%s: %s has no entry in PROTOCOLS" % (TABLE, port))
    for port, path in PROTOCOLS.items():
        if not os.path.exists(os.path.join(root, path)):
            found.append("%s: the protocol of %s is not there" % (path, port))
            continue
        body = protocol_body(COMMENT.sub("", read(root, path)), port)
        if body is None:
            found.append("%s: the body of protocol %s is not found" % (path, port))
            continue
        required = set(REQUIREMENT.findall(body))
        for name in sorted(required - members.get(port, set())):
            found.append("%s: %s requires %s and %s has no row for it" % (path, port, name, TABLE))
        for name in sorted(members.get(port, set()) - required):
            found.append("%s: %s: a row names %s and the protocol has no such requirement; the row is stale" % (
                TABLE, port, name))
    scoped = {}
    for port in sorted(PROTOCOLS):
        if port in symbols and not any(scope_port == port for _, scope_port in behind):
            found.append("no file is behind %s: the rows of a port no scope asks are read by nobody" % port)
    for prefix, port in behind:
        files = swift_files(root, prefix)
        if not files:
            found.append("%s: no Swift file is behind %s here" % (prefix, port))
            continue
        for path in files:
            scoped.setdefault(path, []).append(port)
    for path, reason in sorted(waiting.items()):
        if path not in scoped:
            found.append("%s: waits (%s) and is in no scope of a port" % (path, reason[1]))
    for path, ports in sorted(scoped.items()):
        text = COMMENT.sub(lambda match: re.sub(r"[^\n]", " ", match.group(0)), read(root, path))
        hits = [(port, "%s:%d: %s is %s.%s's to answer" % (
                    path, number, row["symbol"], port, row["member"]))
                for port in ports
                for number, line in enumerate(text.split("\n"), 1)
                for row in symbols.get(port, []) if re.search(row["symbol"], line)]
        if path in waiting:
            excused, reason = waiting[path]
            if not hits:
                found.append("%s: waits for %s and names none of %s's symbols; the wait is over" % (
                    path, reason, " or ".join(excused)))
            found.extend(hit for port, hit in hits if port not in excused)
            continue
        found.extend(hit for _, hit in hits)
    return found


def run(out, root, behind=BEHIND, waiting=WAITING):
    try:
        rows = read_tsv(os.path.join(root, TABLE), COLUMNS)
        found = problems(root, rows, behind, waiting)
    except Fail as error:
        rows, found = [], [str(error)]
    for line in found:
        out.write("%s\n" % line)
    if found:
        out.write("machine gate: FAIL (%d)\n" % len(found))
        return 1
    out.write("machine gate: PASS (%d scopes, %d rows)\n" % (len(behind), len(rows)))
    return 0


class Sink:
    def __init__(self):
        self.text = ""

    def write(self, text):
        self.text += text


def self_test():
    real = os.path.dirname(TOOLS)
    scratch = tempfile.mkdtemp(prefix="machine-gate-")
    check = []
    try:
        root = os.path.join(scratch, "root")
        os.makedirs(os.path.join(root, "tools"))
        table = read_tsv(os.path.join(TOOLS, "ports.tsv"), COLUMNS)
        protocol = read(real, PROTOCOLS["PlatformPort"])
        monitors = "    func monitors() -> [MonitorInfo]"
        assert protocol.count(monitors) == 1

        def gate(rows, behind, protocol_text, waiting=WAITING):
            path = os.path.join(root, PROTOCOLS["PlatformPort"])
            with open(path, "w", encoding="utf-8") as handle:
                handle.write(protocol_text)
            with open(os.path.join(root, TABLE), "w", encoding="utf-8") as handle:
                handle.write("\t".join(COLUMNS) + "\n")
                for row in rows:
                    handle.write("\t".join(row[c] for c in COLUMNS) + "\n")
            sink = Sink()
            return run(sink, root, behind, waiting), sink.text

        def expect(name, code, text, want):
            passed = code == (0 if want is None else 1) and (want is None or want in text) \
                and ("machine gate: PASS" in text if want is None else "machine gate: FAIL" in text)
            check.append(name if passed else "NOT REPORTED: %s: %s" % (name, text.strip()))

        def write(path, text):
            full = os.path.join(root, path)
            os.makedirs(os.path.dirname(full), exist_ok=True)
            with open(full, "w", encoding="utf-8") as handle:
                handle.write(text)

        def row(member, symbol, line):
            return dict(port="PlatformPort", member=member, symbol=symbol, note="-", _line=line)

        for path in PROTOCOLS.values():
            write(path, read(real, path))
        write("Sources/WmKernel/Engine/Scope.swift", "enum Scope {}\n")
        write("Sources/WmKernel/Windows/WindowCatalog.swift", "enum WindowCatalog {}\n")
        corpus = [read(real, path) for base in ("Sources", "plugins") for path in swift_files(real, base)]
        hits = []
        for item in table:
            try:
                pattern = re.compile(item["symbol"])
            except re.error:
                continue
            for text in corpus:
                hit = next((line for line in text.splitlines() if pattern.search(line)), None)
                if hit is not None:
                    hits.append(hit)
                    break
        write("Sources/WmCore/Fixture.swift", "\n".join(hits) + "\n")

        code, text = gate(table, BEHIND, protocol)
        expect("a clean tree passes", code, text, None)
        probe = "Sources/WmKernel/Engine/MachineProbe.swift"
        write(probe, 'enum MachineProbe { static let a = MonitorInfo.all()\n'
                    '    // NSScreen.screens in a comment\n'
                    '    static let s = "com.apple.dock" /* CGSessionCopyCurrentDictionary */ }\n')
        code, text = gate(table, BEHIND, protocol)
        expect("a read behind the port", code, text,
               "Sources/WmKernel/Engine/MachineProbe.swift:1: MonitorInfo\\.all\\( is PlatformPort.monitors's to answer")
        check.append("a string behind the port" if "MachineProbe.swift:3: com\\.apple\\.dock is PlatformPort.isSystemPicker's to answer" in text
                     else "NOT REPORTED: the Dock's bundle identifier in a string")
        check.append("a comment behind the port is free" if text.count("MachineProbe.swift:") == 2
                     else "NOT FREE: a comment behind the port: %s" % text)
        waiting = dict(WAITING, **{probe: (("PlatformPort",), "a later slice")})
        code, text = gate(table, BEHIND, protocol, waiting)
        expect("a waiting file is free", code, text, None)
        write(probe, "enum MachineProbe { static let a = 1 }\n")
        code, text = gate(table, BEHIND, protocol, waiting)
        expect("a wait that is over", code, text,
               "Sources/WmKernel/Engine/MachineProbe.swift: waits for a later slice and names none of PlatformPort's symbols; the wait is over")
        os.remove(os.path.join(root, probe))
        outside = "Sources/WmKernel/Spaces/OutsideProbe.swift"
        write(outside, "enum OutsideProbe { static let a = MonitorInfo.all() }\n")
        code, text = gate(table, BEHIND, protocol)
        expect("a file outside the scope is free", code, text, None)
        os.remove(os.path.join(root, outside))
        code, text = gate(table + [row("monitors", "NoSuchSymbol\\(", 99)], BEHIND, protocol)
        expect("a stale symbol", code, text, "names no file of Sources/ or plugins/; the row is stale")
        code, text = gate(table + [row("monitors", "MonitorInfo.all(", 99)], BEHIND, protocol)
        expect("a symbol that is not a regular expression", code, text, "is not a regular expression")
        code, text = gate(table, BEHIND, protocol.replace(monitors, monitors + "\n    func newRead() -> Int"))
        expect("a requirement without a row", code, text,
               "requires newRead and tools/ports.tsv has no row for it")
        code, text = gate(table, BEHIND, protocol.replace(monitors, ""))
        expect("a row without a requirement", code, text,
               "tools/ports.tsv: PlatformPort: a row names monitors and the protocol has no such requirement")
        code, text = gate(table, BEHIND + (("Sources/WmKernel/Nothing/", "PlatformPort"),), protocol)
        expect("an empty scope", code, text, "Sources/WmKernel/Nothing/: no Swift file is behind PlatformPort here")
        code, text = gate(table, tuple(scope for scope in BEHIND if scope[1] != "WindowWriter"), protocol)
        expect("a port nothing is behind", code, text,
               "no file is behind WindowWriter: the rows of a port no scope asks are read by nobody")
        code, text = gate(table, BEHIND, protocol, dict(WAITING, **{outside: (("PlatformPort",), "a later slice")}))
        expect("a waiting file outside every scope", code, text,
               "Sources/WmKernel/Spaces/OutsideProbe.swift: waits (a later slice) and is in no scope of a port")
        lane = "Sources/WmKernel/Engine/LaneProbe.swift"
        write(lane, "enum LaneProbe { static let lane = ApplicationLane.of(pid: 1) }\n")
        code, text = gate(table, BEHIND, protocol)
        expect("a write behind the writer", code, text,
               "Sources/WmKernel/Engine/LaneProbe.swift:1: ApplicationLane\\.of\\( is WindowWriter.lane's to answer")
        write(lane, "enum LaneProbe { static let lane = ApplicationLane.of(pid: 1); static let all = MonitorInfo.all() }\n")
        code, text = gate(table, BEHIND, protocol, dict(WAITING, **{lane: (("WindowWriter",), "a later slice")}))
        expect("a file waiting for the writer still answers for the platform", code, text,
               "Sources/WmKernel/Engine/LaneProbe.swift:1: MonitorInfo\\.all\\( is PlatformPort.monitors's to answer")
        check.append("a wait excuses its own port alone" if "ApplicationLane" not in text
                     else "NOT EXCUSED: a waiting file's write is reported: %s" % text)
        code, text = gate(table, BEHIND, protocol, dict(WAITING, **{lane: (("PlatformPort",), "a later slice")}))
        expect("a wait for another port excuses no write", code, text,
               "Sources/WmKernel/Engine/LaneProbe.swift:1: ApplicationLane\\.of\\( is WindowWriter.lane's to answer")
        os.remove(os.path.join(root, lane))
        picture = "Sources/WmKernel/Engine/PictureProbe.swift"
        write(picture, "enum PictureProbe { static let pictures = DarwinPictures(); static let image = SCShareableContent() }\n")
        code, text = gate(table, BEHIND, protocol)
        expect("the kernel builds no picture machine", code, text,
               "Sources/WmKernel/Engine/PictureProbe.swift:1: DarwinPictures\\b is PicturePort.want's to answer")
        check.append("a picture read behind the port" if "PictureProbe.swift:1: SCShareableContent is PicturePort.want's to answer" in text
                     else "NOT REPORTED: an enumeration behind the picture port: %s" % text)
        os.remove(os.path.join(root, picture))
        watch = "Sources/WmKernel/Engine/WatchProbe.swift"
        write(watch, "enum WatchProbe { static let observer = WindowObserver(); static let ax: AXUIElement? = nil }\n")
        code, text = gate(table, BEHIND, protocol)
        expect("the kernel builds no watch machine", code, text,
               "Sources/WmKernel/Engine/WatchProbe.swift:1: WindowObserver\\b is WindowWatch.start's to answer")
        check.append("an AX element behind the watch port" if "WatchProbe.swift:1: AXUIElement\\b is WindowWatch.observeApplication's to answer" in text
                     else "NOT REPORTED: an AX element behind the watch port: %s" % text)
        os.remove(os.path.join(root, watch))
        code, text = gate(table + [dict(port="GhostPort", member="ask", symbol="MonitorInfo\\.all\\(", note="-", _line=99)], BEHIND, protocol)
        expect("a port with no PROTOCOLS entry", code, text,
               "tools/ports.tsv: GhostPort has no entry in PROTOCOLS")
        os.rename(os.path.join(root, TABLE), os.path.join(root, TABLE + ".kept"))
        sink = Sink()
        code = run(sink, root)
        expect("a missing table", code, sink.text, "ports.tsv is missing")
        os.rename(os.path.join(root, TABLE + ".kept"), os.path.join(root, TABLE))
        empty = os.path.join(scratch, "empty.tsv")
        with open(empty, "w", encoding="utf-8") as handle:
            handle.write("\t".join(COLUMNS) + "\nPlatformPort\tmonitors\tMonitorInfo\\.all(\t\n")
        try:
            read_tsv(empty, COLUMNS)
            check.append("NOT REFUSED: an empty cell")
        except Fail as error:
            check.append("an empty cell" if "an empty cell" in str(error) else "NOT REFUSED: an empty cell: %s" % error)
    finally:
        shutil.rmtree(scratch, ignore_errors=True)
    bad = [c for c in check if c.startswith(("NOT REPORTED", "NOT REFUSED", "NOT FREE"))]
    if bad:
        raise SystemExit("SELF-TEST FAILED: %s" % bad)
    return "SELF-TEST PASSED: %d checks; a clean tree passes, a read behind the port is reported and a " \
           "comment is not, a string is a read, a file outside the scope is free, a waiting file is free until it " \
           "reads no more and one outside every scope is refused, a stale symbol, a symbol that " \
           "is not a regular expression, a requirement without a row, a row without a requirement, an empty " \
           "scope, a missing table and an empty cell are each refused, a file behind two ports answers" \
           " to both, a wait excuses the ports it names and no other, and a kernel file that names the " \
           "machine's own answer or one of its reads behind the picture or watch port, or a port missing from PROTOCOLS, is refused" % len(check)


def main():
    if "--self-test" in sys.argv[1:]:
        print(self_test())
        return
    parser = argparse.ArgumentParser(usage=USAGE)
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--root", default=os.path.dirname(TOOLS))
    args = parser.parse_args()
    sys.exit(run(sys.stdout, args.root))


if __name__ == "__main__":
    main()
