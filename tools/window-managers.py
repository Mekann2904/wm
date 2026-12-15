#!/usr/bin/env python3
import argparse, csv, os, re, shutil, subprocess, sys, tempfile

MD = "docs/other-window-managers.md"
SOURCES = "docs/window-manager-sources.tsv"
APIS = "docs/window-manager-apis.tsv"
BEHAVIOUR = "docs/window-manager-behaviour.tsv"
SOURCE_COLUMNS = ["project", "name", "language", "repository", "commit", "committed", "license", "license_file", "root"]
API_COLUMNS = ["kind", "family", "project", "used", "api", "binding", "symbols", "role", "permission", "sip", "used_by", "flow", "edge", "evidence", "note"]
BEHAVIOUR_COLUMNS = ["aspect", "project", "claim", "kind", "evidence", "anchors", "note"]
ASPECTS = ["processes", "sip", "spaces", "permissions", "layout", "motion", "input", "own-windows"]
ASPECT_LABELS = {
    "processes": "Language and processes",
    "sip": "SIP",
    "spaces": "macOS Spaces",
    "permissions": "Permissions",
    "layout": "Layout",
    "motion": "Motion",
    "input": "Input",
    "own-windows": "Own windows",
}
BEHAVIOUR_TABLES = [
    ("The channels", ["processes", "sip", "spaces", "permissions"]),
    ("The behaviour", ["layout", "motion", "input", "own-windows"]),
]
KINDS = ["source", "doc", "url", "absence"]
FAMILIES = [
    ("ax-read", "Accessibility reads", "public"),
    ("ax-write", "Accessibility writes and actions", "public"),
    ("ax-observe", "Accessibility notifications", "public"),
    ("ax-trust", "Accessibility permission", "public"),
    ("cg-window-list", "The window list", "public"),
    ("cg-event-tap", "Event tap", "public"),
    ("cg-event-post", "Posted events and the pointer", "public"),
    ("nsevent-monitor", "NSEvent monitors", "public"),
    ("carbon-events", "Carbon events and hotkeys", "public"),
    ("workspace-notes", "Workspace and screen notifications", "public"),
    ("session-notes", "Session notifications", "public"),
    ("display-info", "Display geometry", "public"),
    ("app-activation", "Running applications", "public"),
    ("display-link", "Display link", "public"),
    ("pixels", "Window pixels", "public"),
    ("screen-recording", "Screen Recording permission", "public"),
    ("own-windows", "Windows of its own", "public"),
    ("process-list", "Process list", "public"),
    ("service", "launchd", "public"),
    ("ipc", "CLI transport", "public"),
    ("spawn", "Starting other programs", "public"),
    ("ax-private", "Private Accessibility symbols", "private"),
    ("cgs-private", "Private CoreGraphics symbols (CGS)", "private"),
    ("sls-private", "Private SkyLight symbols (SLS, SLPS)", "private"),
    ("multitouch-private", "Private multitouch and haptics", "private"),
    ("injection-host", "Code inside an Apple process", "private"),
]
FAMILY = {f: (t, s) for f, t, s in FAMILIES}
BINDINGS = {
    "direct": "declared by the project",
    "package": "through a package",
    "crate": "through a crate",
    "dlsym": "resolved by name at run time",
    "linked": "private framework linked",
    "addition": "loaded into an Apple process",
}
PERMISSIONS = ["accessibility", "screen-recording", "none"]
PERMISSION_NAMES = {"accessibility": "Accessibility", "screen-recording": "Screen Recording", "none": "none"}
SIPS = ["unchanged", "either", "partly disabled"]
FLOWS = ["read", "write", "both", "observe"]
MARKERS = ["wm-matrix", "wm-private", "wm-sources", "wm-behaviour"]


class Fail(Exception):
    pass


def read_tsv(path, columns):
    if not os.path.exists(path):
        raise Fail("%s is missing" % path)
    with open(path, encoding="utf-8") as h:
        lines = [line.rstrip("\n") for line in h]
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


OWN = ("Sources/", "plugins/", "tools/", "tests/", "docs/", "accessibility-host/", "Package.swift")


def api_tokens(r):
    """The terms an API row's evidence line names one of: the runs of four or more letters and digits
    of its symbols and its note."""
    return [t for t in re.split(r"[^A-Za-z0-9]+", r["symbols"] + " " + r["note"]) if len(t) >= 4]


def own_evidence(where, evidence, root, own, tokens):
    """A path:line of this repository's own files is read in the working tree under the rules
    --verify-source applies to another project at its commit: the file has the line, the line is not
    a comment, and it names one of the row's terms. This repository's commit in the sources table is
    where the comparison began, not a tree to verify against: every --check holds its rows to the tree.
    """
    path, _, line = evidence.rpartition(":")
    if not own or not path.startswith(OWN):
        return
    full = os.path.join(root, path)
    if not os.path.isfile(full):
        raise Fail("%s: evidence %s names no file of this repository; a moved or renamed file leaves a stale anchor" % (
            where, evidence))
    with open(full, encoding="utf-8") as h:
        text = h.read()
    lines = text.split("\n")
    count = len(lines) - (1 if text.endswith("\n") else 0)
    n = int(line)
    if n > count:
        raise Fail("%s: evidence %s: %s has %d lines" % (where, evidence, path, count))
    if is_comment(lines[n - 1]):
        raise Fail("%s: evidence %s is a comment line" % (where, evidence))
    if not any(t in lines[n - 1] for t in tokens):
        raise Fail("%s: evidence %s names none of %s" % (where, evidence, ", ".join(tokens[:4])))


def validate_behaviour(rows, by_project, root):
    seen = {}
    for r in rows:
        where = "%s:%d" % (BEHAVIOUR, r["_line"])
        if r["project"] not in by_project:
            raise Fail("%s: project %s is not in %s" % (where, r["project"], SOURCES))
        if r["aspect"] not in ASPECTS:
            raise Fail("%s: aspect %r is not one of %s" % (where, r["aspect"], ", ".join(ASPECTS)))
        if (r["project"], r["aspect"]) in seen:
            raise Fail("%s: %s has a second row for %s" % (where, r["project"], r["aspect"]))
        seen[(r["project"], r["aspect"])] = r
        if "|" in r["claim"]:
            raise Fail("%s: the claim holds a |, which ends a table cell" % where)
        if r["kind"] not in KINDS:
            raise Fail("%s: kind %r is not one of %s" % (where, r["kind"], ", ".join(KINDS)))
        if r["kind"] in ("source", "doc"):
            for e in [x.strip() for x in r["evidence"].split(";")]:
                if not re.fullmatch(r"[A-Za-z0-9_./-]+:\d+", e) or int(e.rsplit(":", 1)[1]) < 1:
                    raise Fail("%s: evidence %r is not path:line" % (where, e))
                own_evidence(where, e, root, by_project[r["project"]]["sources"]["repository"] == "-",
                             r["anchors"].split(" "))
            for t in r["anchors"].split(" "):
                if not re.fullmatch(r"[A-Za-z0-9]{4,}", t):
                    raise Fail("%s: anchor %r is not a run of 4 or more letters and digits" % (where, t))
        elif r["kind"] == "url":
            for u in [x.strip() for x in r["evidence"].split(";")]:
                if not u.startswith("https://") or " " in u:
                    raise Fail("%s: evidence %r is not an https:// URL" % (where, u))
            if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", r["anchors"]):
                raise Fail("%s: anchors %r is not an access date" % (where, r["anchors"]))
        else:
            if ";" in r["evidence"] or not r["evidence"].strip():
                raise Fail("%s: absence evidence is one extended regular expression" % where)
            if r["anchors"] != "-":
                for p in r["anchors"].split(" "):
                    if not re.fullmatch(r"[A-Za-z0-9_./-]+", p):
                        raise Fail("%s: search path %r" % (where, p))
    for p in by_project:
        for aspect in ASPECTS:
            if (p, aspect) not in seen:
                raise Fail("%s: %s has no row for %s" % (BEHAVIOUR, p, aspect))
    return [seen[(p, aspect)] for p in by_project for aspect in ASPECTS]


def validate(sources, apis, behaviour, root):
    projects = []
    for s in sources:
        where = "%s:%d" % (SOURCES, s["_line"])
        if s["project"] in projects:
            raise Fail("%s: project %s is listed twice" % (where, s["project"]))
        if not re.fullmatch(r"[a-z0-9][a-z0-9-]*", s["project"]):
            raise Fail("%s: project id %r" % (where, s["project"]))
        projects.append(s["project"])
        if not re.fullmatch(r"[0-9a-f]{40}", s["commit"]):
            raise Fail("%s: commit %r is not a full hash" % (where, s["commit"]))
        if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", s["committed"]):
            raise Fail("%s: committed %r is not a date" % (where, s["committed"]))
        if s["license"] == "-":
            raise Fail("%s: the license is required; write none declared when the project has none" % where)
        if s["license_file"] == "-" and not s["license"].startswith("none declared"):
            raise Fail("%s: license file is required when a license is declared" % where)
        if s["repository"] != "-" and not s["repository"].startswith("https://"):
            raise Fail("%s: repository %r" % (where, s["repository"]))
    by_project = {p: {"sources": s, "api": {}, "process": {}} for p, s in zip(projects, sources)}
    for r in sorted(apis, key=lambda r: r["kind"] != "process"):
        where = "%s:%d" % (APIS, r["_line"])
        if r["project"] not in by_project:
            raise Fail("%s: project %s is not in %s" % (where, r["project"], SOURCES))
        entry = by_project[r["project"]]
        if r["kind"] == "process":
            if r["family"] != "process" or r["used"] != "yes":
                raise Fail("%s: a process row has family process and used yes" % where)
            if not re.fullmatch(r"[a-z][a-z0-9-]*", r["symbols"]):
                raise Fail("%s: process id %r" % (where, r["symbols"]))
            if r["symbols"] in entry["process"]:
                raise Fail("%s: process %s is listed twice" % (where, r["symbols"]))
            for c in ["api", "binding", "used_by", "edge", "evidence"]:
                if r[c] != "-":
                    raise Fail("%s: %s is %r, expected -" % (where, c, r[c]))
            if r["flow"] not in ("-", "gated"):
                raise Fail("%s: flow %r; a process row has - or gated" % (where, r["flow"]))
            if r["note"] != "-" and (not r["note"].startswith("started by ") or r["note"][len("started by "):] not in FAMILY):
                raise Fail("%s: note %r; a process row has - or started by <family>" % (where, r["note"]))
            if r["permission"] != "none" or r["sip"] != "unchanged":
                raise Fail("%s: a process row has permission none and sip unchanged" % where)
            entry["process"][r["symbols"]] = r
            continue
        if r["kind"] != "api":
            raise Fail("%s: kind %r" % (where, r["kind"]))
        if r["family"] not in FAMILY:
            raise Fail("%s: family %r is not one of the %d families" % (where, r["family"], len(FAMILIES)))
        if r["family"] in entry["api"]:
            raise Fail("%s: family %s is listed twice for %s" % (where, r["family"], r["project"]))
        entry["api"][r["family"]] = r
        if r["used"] not in ("yes", "no"):
            raise Fail("%s: used %r" % (where, r["used"]))
        if r["used"] == "no":
            for c in ["api", "binding", "symbols", "role", "used_by", "flow", "edge", "evidence"]:
                if r[c] != "-":
                    raise Fail("%s: %s is %r on a row that says the family is not used" % (where, c, r[c]))
            if r["permission"] != "none" or r["sip"] != "unchanged":
                raise Fail("%s: a row that is not used has permission none and sip unchanged" % where)
            continue
        if r["api"] not in ("public", "private"):
            raise Fail("%s: api %r" % (where, r["api"]))
        if FAMILY[r["family"]][1] == "private" and r["api"] != "private":
            raise Fail("%s: %s is a private family and cannot be api %s" % (where, r["family"], r["api"]))
        if r["binding"] not in BINDINGS:
            raise Fail("%s: binding %r is not one of %s" % (where, r["binding"], ", ".join(BINDINGS)))
        for c in ["symbols", "role", "edge", "note", "used_by"]:
            if re.search(r"[A-Za-z0-9_]/[^ ]*:\d+", r[c]) or re.search(r"\b[a-z_]+\.(rs|swift|c|m|h|py|toml|lock):\d+", r[c]):
                raise Fail("%s: %s holds a path:line; evidence belongs in the evidence column" % (where, c))
        if r["permission"] not in PERMISSIONS:
            raise Fail("%s: permission %r" % (where, r["permission"]))
        if r["sip"] not in SIPS:
            raise Fail("%s: sip %r" % (where, r["sip"]))
        if r["flow"] not in FLOWS:
            raise Fail("%s: flow %r" % (where, r["flow"]))
        users = [u.strip() for u in r["used_by"].split(",")]
        if not users or users == ["-"]:
            raise Fail("%s: used_by is required on a row that says the family is used" % where)
        process = by_project[r["project"]]["process"]
        for u in users:
            if u not in process:
                raise Fail("%s: used_by %r is not a process row of %s" % (where, u, r["project"]))
        evidence = [e.strip() for e in r["evidence"].split(";")]
        if not evidence or evidence == ["-"]:
            raise Fail("%s: evidence is required on a row that says the family is used" % where)
        for e in evidence:
            if not re.fullmatch(r"[A-Za-z0-9_./-]+:\d+", e):
                raise Fail("%s: evidence %r is not path:line" % (where, e))
            if int(e.rsplit(":", 1)[1]) < 1:
                raise Fail("%s: evidence %r" % (where, e))
            own_evidence(where, e, root, by_project[r["project"]]["sources"]["repository"] == "-", api_tokens(r))
    for p in projects:
        entry = by_project[p]
        for node, r in entry["process"].items():
            started = r["note"].startswith("started by ") and entry["api"][r["note"][len("started by "):]]["used"] == "yes"
            if r["flow"] != "gated" and not started and not any(node in [u.strip() for u in a["used_by"].split(",")] for a in entry["api"].values() if a["used"] == "yes"):
                raise Fail("%s: process %s of %s is used by no row and is not gated or started; name it in a used_by, or mark it gated or started by a family" % (APIS, node, p))
        missing = [f for f, _, _ in FAMILIES if f not in entry["api"]]
        if missing:
            raise Fail("%s: %s has no row for %s" % (SOURCES, p, ", ".join(missing)))
        if len(entry["process"]) < 2:
            raise Fail("%s: %s has %d process rows, expected at least a daemon and a CLI" % (SOURCES, p, len(entry["process"])))
    rows = validate_behaviour(behaviour, by_project, root)
    return {"order": projects, "projects": by_project, "behaviour": {(r["project"], r["aspect"]): r for r in rows}}


def esc(v):
    return str(v).replace("|", "\\|").replace("\n", " ")


def evidence_text(source, evidence):
    parts = []
    for e in [x.strip() for x in evidence.split(";")]:
        path, line = e.rsplit(":", 1)
        if source["repository"] == "-":
            parts.append("`%s`" % e)
        else:
            parts.append("[%s](%s/blob/%s/%s#L%s)" % (e, source["repository"], source["commit"], path, line))
    return "; ".join(parts)


def cell(row, key):
    return row[key] if row[key] != "-" else "—"


def behaviour_evidence(source, row):
    if row["kind"] in ("source", "doc"):
        return evidence_text(source, row["evidence"])
    if row["kind"] == "url":
        urls = [u.strip() for u in row["evidence"].split(";")]
        return "%s; read %s" % ("; ".join("[%d](%s)" % (n, u) for n, u in enumerate(urls, 1)), row["anchors"])
    text = "no match for `%s`" % row["evidence"]
    return text if row["anchors"] == "-" else "%s in `%s`" % (text, row["anchors"])


def behaviour_text(model):
    lines = []
    for title, aspects in BEHAVIOUR_TABLES:
        lines += ["**%s**" % title, "",
                  "| | " + " | ".join(model["projects"][p]["sources"]["name"] for p in model["order"]) + " |",
                  "|---|" + "---|" * len(model["order"])]
        for aspect in aspects:
            cells = []
            for p in model["order"]:
                r = model["behaviour"][(p, aspect)]
                cells.append("%s<br>%s" % (esc(r["claim"]), behaviour_evidence(model["projects"][p]["sources"], r)))
            lines.append("| %s | %s |" % (ASPECT_LABELS[aspect], " | ".join(cells)))
        lines.append("")
    return "\n".join(lines).rstrip()


def family_label(family):
    return "%s (`%s`)" % (FAMILY[family][0], family)


def diagram_path(project):
    return "docs/diagrams/%s-and-macos.mmd" % project


GROUPS = [
    ("AX", "Accessibility", ["ax-read", "ax-write", "ax-observe", "ax-trust", "ax-private"]),
    ("CG", "CoreGraphics reads", ["cg-window-list", "display-info", "display-link"]),
    ("INPUT", "Input", ["cg-event-tap", "cg-event-post", "nsevent-monitor", "carbon-events", "multitouch-private"]),
    ("NOTES", "Notifications and state", ["workspace-notes", "session-notes", "app-activation", "process-list"]),
    ("PIXELS", "Pixels", ["pixels", "screen-recording"]),
    ("OWN", "Windows of its own", ["own-windows"]),
    ("CGS", "The private window server", ["cgs-private", "sls-private"]),
    ("HOST", "launchd, code in an Apple process", ["injection-host", "service"]),
    ("IPC", "CLI transport", ["ipc"]),
    ("RUN", "Starting other programs", ["spawn"]),
]
WINDOW_SERVER_GROUPS = ("CG", "PIXELS", "OWN", "CGS")
GROUP_OF = {f: gid for gid, _, fams in GROUPS for f in fams}
if sorted(f for _, _, fams in GROUPS for f in fams) != sorted(f for f, _, _ in FAMILIES):
    raise Fail("GROUPS must cover every family exactly once")


def diagram_text(model, project):
    entry = model["projects"][project]
    source = entry["sources"]
    permissions = []
    nodes = []
    for gid, title, fams in GROUPS:
        rows = [entry["api"][f] for f in fams if entry["api"][f]["used"] == "yes"]
        if not rows:
            continue
        shown = [r["symbols"].split(";")[0].strip() + (" (private)" if r["api"] == "private" else "") for r in rows]
        if len(shown) > 4:
            shown = shown[:3] + ["+%d more" % (len(shown) - 3)]
        nodes.append((gid, title, rows, shown))
        for r in rows:
            if r["permission"] != "none" and r["permission"] not in permissions:
                permissions.append(r["permission"])
    tcc = "Privacy (TCC)<br>" + (" and ".join(PERMISSION_NAMES[p] for p in permissions) if permissions else "nothing to grant")
    lines = ["flowchart TB", '    subgraph mac["macOS"]',
             '        WS["WindowServer<br>the real frames, the Spaces, the menu bar"]',
             '        APP["Apps<br>their windows and their Accessibility trees"]',
             '        TCC["%s"]' % tcc, "    end",
             '    subgraph api["Apple\'s APIs: the channels %s is a client of"]' % source["name"]]
    for gid, title, rows, shown in nodes:
        lines.append('        %s["%s<br>%s"]' % (gid, title, "<br>".join(shown)))
    lines += ["    end", '    subgraph proj["%s (%s)"]' % (source["name"], source["language"])]
    for node, r in entry["process"].items():
        lines.append('        P_%s["%s"]' % (node.replace("-", "_"), r["role"].replace('"', "'")))
    lines += ["    end", '    APP -->|"owns the frames of"| WS']
    if any(gid == "AX" for gid, _, _, _ in nodes):
        lines.append('    APP -->|"exposes the tree of"| AX')
    for node, r in entry["process"].items():
        if r["flow"] == "gated":
            lines.append('    TCC -.->|"gates"| P_%s' % node.replace("-", "_"))
        if r["note"].startswith("started by ") and entry["api"][r["note"][len("started by "):]]["used"] == "yes":
            lines.append('    %s -.->|"starts"| P_%s' % (GROUP_OF[r["note"][len("started by "):]], node.replace("-", "_")))
    for gid, title, rows, shown in nodes:
        users = []
        labels = []
        flows = set()
        for r in rows:
            for u in r["used_by"].split(","):
                if u.strip() not in users:
                    users.append(u.strip())
            if r["edge"] not in labels:
                labels.append(r["edge"])
            flows.add(r["flow"])
        label = ", ".join(labels[:2]) + (" +%d" % (len(labels) - 2) if len(labels) > 2 else "")
        label = label.replace('"', "'")
        arrow = "<-->" if flows & {"write", "both"} else "-->"
        for u in users:
            lines.append('    %s %s|"%s"| P_%s' % (gid, arrow, label, u.replace("-", "_")))
        if any(r["family"] == "injection-host" for r in rows):
            for r in rows:
                if r["family"] == "injection-host":
                    for u in r["used_by"].split(","):
                        lines.append('    %s -.->|"loads"| P_%s' % (gid, u.strip().replace("-", "_")))
        gates = []
        for r in rows:
            if r["permission"] != "none" and r["permission"] not in gates:
                gates.append(r["permission"])
        if gates:
            lines.append('    TCC -.->|"gates"| %s' % gid)
        if gid in WINDOW_SERVER_GROUPS:
            lines.append('    %s -->|"window server"| WS' % gid)
    return "\n".join(lines) + "\n"


def blocks(model):
    out = {}
    for p in model["order"]:
        s = model["projects"][p]["sources"]
        out["wm-diagram-" + p] = "![%s and Apple's window server](diagrams/%s-and-macos.svg)\n\n%s, %s, read at `%s` on %s. Every arrow is a row of the table below." % (
            s["name"], p, s["name"], s["language"], s["commit"][:10], s["committed"])

    matrix = []
    for status, heading in (("public", "Public APIs"), ("private", "Private APIs")):
        matrix += ["**%s**" % heading, "", "| Family | " + " | ".join(model["projects"][p]["sources"]["name"] for p in model["order"]) + " |",
                   "|---|" + "---|" * len(model["order"])]
        for family, title, st in FAMILIES:
            if st != status:
                continue
            cells = []
            for p in model["order"]:
                r = model["projects"][p]["api"][family]
                if r["used"] == "no":
                    cells.append("—")
                elif st == "public" and r["api"] == "private":
                    cells.append("private")
                elif st == "private":
                    cells.append(r["binding"])
                else:
                    cells.append("yes")
            matrix.append("| %s | %s |" % (family_label(family), " | ".join(cells)))
        matrix.append("")
    out["wm-matrix"] = "\n".join(matrix).rstrip()

    for p in model["order"]:
        entry = model["projects"][p]
        s = entry["sources"]
        table = ["| Family | Used by | Symbols | Role | Permission | SIP | Binding | Evidence |", "|---|---|---|---|---|---|---|---|"]
        for family, _, _ in FAMILIES:
            r = entry["api"][family]
            if r["used"] == "no":
                table.append("| %s | not used | — | %s | — | — | — | — |" % (family_label(family), cell(r, "note")))
            else:
                table.append("| %s | %s | %s | %s | %s | %s | %s | %s |" % (
                    family_label(family), r["used_by"].replace(",", ", "), cell(r, "symbols"), cell(r, "role"),
                    cell(r, "permission"), cell(r, "sip"), BINDINGS[r["binding"]], evidence_text(s, r["evidence"])))
        out["wm-detail-" + p] = "\n".join(table)

    table = ["| Project | Family | Symbols | Binding | SIP | Used by | Note |", "|---|---|---|---|---|---|---|"]
    for p in model["order"]:
        entry = model["projects"][p]
        for family, _, st in FAMILIES:
            r = entry["api"][family]
            if r["used"] == "yes" and r["api"] == "private":
                table.append("| %s | %s | %s | %s | %s | %s | %s |" % (
                    entry["sources"]["name"], family_label(family), cell(r, "symbols"), BINDINGS[r["binding"]],
                    cell(r, "sip"), r["used_by"].replace(",", ", "), cell(r, "note")))
    out["wm-private"] = "\n".join(table)

    table = ["| Project | Language | Repository | Commit | Date | License | License file |", "|---|---|---|---|---|---|---|"]
    for p in model["order"]:
        s = model["projects"][p]["sources"]
        repo = "[%s](%s)" % (s["repository"].replace("https://", ""), s["repository"]) if s["repository"] != "-" else "this repository"
        commit = "`%s`" % s["commit"] if s["repository"] != "-" else "the working tree (`--check`)"
        table.append("| %s | %s | %s | %s | %s | %s | `%s` |" % (
            s["name"], s["language"], repo, commit, s["committed"], esc(s["license"]), s["license_file"]))
    out["wm-sources"] = "\n".join(table)
    out["wm-behaviour"] = behaviour_text(model)
    return out


def all_markers(model):
    return MARKERS + [k for p in model["order"] for k in ("wm-diagram-" + p, "wm-detail-" + p)]


def replace_block(text, marker, block):
    opener, closer = "<!-- %s -->" % marker, "<!-- /%s -->" % marker
    if opener not in text or closer not in text:
        raise Fail("%s has no %s ... %s block" % (MD, opener, closer))
    start = text.index(opener) + len(opener)
    end = text.index(closer, start)
    return text[:start] + "\n" + block + "\n" + text[end:]


def current_blocks(text, markers):
    out = {}
    for marker in markers:
        opener, closer = "<!-- %s -->" % marker, "<!-- /%s -->" % marker
        if opener not in text or closer not in text:
            raise Fail("%s has no %s ... %s block" % (MD, opener, closer))
        start = text.index(opener) + len(opener)
        end = text.index(closer, start)
        out[marker] = text[start:end].strip("\n")
    return out


def load(package):
    return validate(read_tsv(os.path.join(package, SOURCES), SOURCE_COLUMNS),
                    read_tsv(os.path.join(package, APIS), API_COLUMNS),
                    read_tsv(os.path.join(package, BEHAVIOUR), BEHAVIOUR_COLUMNS), package)


def check(package):
    model = load(package)
    wanted = blocks(model)
    problems = []
    md_path = os.path.join(package, MD)
    if not os.path.exists(md_path):
        return model, ["%s is missing" % MD]
    with open(md_path, encoding="utf-8") as h:
        text = h.read()
    try:
        have = current_blocks(text, all_markers(model))
    except Fail as e:
        return model, [str(e)]
    for marker in all_markers(model):
        if have[marker] != wanted[marker]:
            problems.append("%s: the %s block is stale; run with --write" % (MD, marker))
    for p in model["order"]:
        path = os.path.join(package, diagram_path(p))
        if not os.path.exists(path):
            problems.append("%s is missing; run with --write" % diagram_path(p))
        elif open(path, encoding="utf-8").read() != diagram_text(model, p):
            problems.append("%s is stale; run with --write" % diagram_path(p))
    return model, problems


def write(package, model):
    md_path = os.path.join(package, MD)
    if not os.path.exists(md_path):
        raise Fail("%s is missing" % MD)
    text = open(md_path, encoding="utf-8").read()
    for marker, block in blocks(model).items():
        text = replace_block(text, marker, block)
    with open(md_path, "w", encoding="utf-8") as h:
        h.write(text)
    changed = [MD]
    for p in model["order"]:
        path = os.path.join(package, diagram_path(p))
        os.makedirs(os.path.dirname(path), exist_ok=True)
        content = diagram_text(model, p)
        if not os.path.exists(path) or open(path, encoding="utf-8").read() != content:
            with open(path, "w", encoding="utf-8") as h:
                h.write(content)
            changed.append(diagram_path(p))
    return changed


def is_comment(line):
    s = line.strip()
    return s.startswith(("//", "/*", "*", "///", "# ", "--")) and not s.startswith("#[")


def verify_sources(model, mapping):
    problems = []
    checked = 0
    for p, source_dir in mapping.items():
        if p not in model["projects"]:
            problems.append("%s is not a project of %s" % (p, SOURCES))
            continue
        s = model["projects"][p]["sources"]
        if s["repository"] == "-":
            problems.append("%s is this repository: --check reads its anchors in the working tree" % p)
            continue
        head = subprocess.run(["git", "-C", source_dir, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
        if head != s["commit"]:
            problems.append("%s: %s is at %s, the table says %s" % (p, source_dir, head or "no commit", s["commit"]))
            continue
        for family, _, _ in FAMILIES:
            r = model["projects"][p]["api"][family]
            if r["used"] != "yes":
                continue
            tokens = api_tokens(r)
            for e in [x.strip() for x in r["evidence"].split(";")]:
                path, line = e.rsplit(":", 1)
                full = os.path.join(s["root"], path) if s["root"] != "-" else path
                fp = os.path.join(source_dir, full)
                text = open(fp, encoding="utf-8", errors="replace").read() if os.path.exists(fp) else None
                checked += 1
                where = "%s:%d (%s %s)" % (APIS, r["_line"], p, family)
                if text is None:
                    problems.append("%s: %s does not exist" % (where, e))
                    continue
                lines = text.split("\n")
                n = int(line)
                if n > len(lines):
                    problems.append("%s: %s is beyond the end of the file" % (where, e))
                elif is_comment(lines[n - 1]):
                    problems.append("%s: %s is a comment line" % (where, e))
                elif not any(t in lines[n - 1] for t in tokens):
                    problems.append("%s: %s names none of %s" % (where, e, ", ".join(tokens[:4])))
        for aspect in ASPECTS:
            r = model["behaviour"][(p, aspect)]
            where = "%s:%d (%s %s)" % (BEHAVIOUR, r["_line"], p, aspect)
            if r["kind"] == "url":
                continue
            if r["kind"] == "absence":
                paths = [] if r["anchors"] == "-" else r["anchors"].split(" ")
                args = ["git", "-C", source_dir, "grep", "-I", "-c", "-E", r["evidence"], s["commit"]]
                if paths:
                    args += ["--"] + paths
                got = subprocess.run(args, capture_output=True, text=True)
                checked += 1
                if got.returncode != 1 or got.stdout.strip():
                    problems.append("%s: the pattern %s matches %s" % (where, r["evidence"], got.stdout.strip().split("\n")[0] if got.stdout.strip() else got.stderr.strip()))
                continue
            tokens = r["anchors"].split(" ")
            for e in [x.strip() for x in r["evidence"].split(";")]:
                path, line = e.rsplit(":", 1)
                full = os.path.join(s["root"], path) if s["root"] != "-" else path
                fp = os.path.join(source_dir, full)
                text = open(fp, encoding="utf-8", errors="replace").read() if os.path.exists(fp) else None
                checked += 1
                if text is None:
                    problems.append("%s: %s does not exist" % (where, e))
                    continue
                lines = text.split("\n")
                n = int(line)
                if n > len(lines):
                    problems.append("%s: %s is beyond the end of the file" % (where, e))
                elif is_comment(lines[n - 1]):
                    problems.append("%s: %s is a comment line" % (where, e))
                elif not any(t in lines[n - 1] for t in tokens):
                    problems.append("%s: %s names none of %s" % (where, e, ", ".join(tokens[:4])))
    return checked, problems


def self_test():
    checks = 0
    tmp = tempfile.mkdtemp()
    os.makedirs(os.path.join(tmp, "docs", "diagrams"))
    md = "# Compare\n\nintro\n\n<!-- wm-diagram-alpha -->\nold\n<!-- /wm-diagram-alpha -->\n\n<!-- wm-diagram-beta -->\nold\n<!-- /wm-diagram-beta -->\n\n<!-- wm-matrix -->\nold\n<!-- /wm-matrix -->\n\n<!-- wm-detail-alpha -->\nold\n<!-- /wm-detail-alpha -->\n\n<!-- wm-detail-beta -->\nold\n<!-- /wm-detail-beta -->\n\n<!-- wm-private -->\nold\n<!-- /wm-private -->\n\n<!-- wm-sources -->\nold\n<!-- /wm-sources -->\n\n<!-- wm-behaviour -->\nold\n<!-- /wm-behaviour -->\n"
    open(os.path.join(tmp, MD), "w").write(md)
    os.makedirs(os.path.join(tmp, "Sources"))
    open(os.path.join(tmp, "Sources", "A.swift"), "w").write(
        "func AXUIElementCopyAttributeValue() {}\n// AXUIElementCopyAttributeValue\nimport Foundation\n")
    clone = os.path.join(tmp, "clone")
    os.makedirs(os.path.join(clone, "src"))
    open(os.path.join(clone, "src", "a.c"), "w").write("int x;\n// AXUIElementCopyAttributeValue in a comment\nint f(void) { return AXUIElementCopyAttributeValue(0); }\n")
    subprocess.run(["git", "init", "-q", clone], check=True)
    subprocess.run(["git", "-C", clone, "-c", "user.email=t@t", "-c", "user.name=t", "add", "."], check=True)
    subprocess.run(["git", "-C", clone, "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "-m", "one"], check=True)
    head = subprocess.run(["git", "-C", clone, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
    sources = [["project", "name", "language", "repository", "commit", "committed", "license", "license_file", "root"],
               ["alpha", "Alpha", "C", "https://github.com/x/alpha", head, "2026-01-01", "MIT", "LICENSE", ""],
               ["beta", "Beta", "Swift", "-", "0" * 40, "2026-01-02", "none declared", "LICENSE", ""]]
    no_row = ["api", "FAMILY", "PROJECT", "no", "-", "-", "-", "-", "none", "unchanged", "-", "-", "-", "-", "-"]
    rows = [["kind", "family", "project", "used", "api", "binding", "symbols", "role", "permission", "sip", "used_by", "flow", "edge", "evidence", "note"]]
    for p in ("alpha", "beta"):
        rows.append(["process", "process", p, "yes", "-", "-", "server", "the server", "none", "unchanged", "-", "-", "-", "-", "-"])
        rows.append(["process", "process", p, "yes", "-", "-", "cli", "the CLI", "none", "unchanged", "-", "-", "-", "-", "-"])
        for family, _, status in FAMILIES:
            r = [c.replace("FAMILY", family).replace("PROJECT", p) for c in no_row]
            if family == "ax-read":
                evidence = "src/a.c:3" if p == "alpha" else "-"
                r = ["api", family, p, "yes", status, "direct", "AXUIElementCopyAttributeValue", "reads", "accessibility", "unchanged", "server,cli", "read", "reads", evidence if evidence != "-" else "-", "-"]
                if p == "beta":
                    r[13] = "Sources/A.swift:1"
            rows.append(r)
    behaviour = [["aspect", "project", "claim", "kind", "evidence", "anchors", "note"]]
    for aspect in ASPECTS:
        behaviour.append([aspect, "alpha", "alpha on %s" % aspect,
                          "absence" if aspect == "sip" else ("url" if aspect == "input" else "source"),
                          "zzz_no_such_word" if aspect == "sip" else ("https://example.com/%s" % aspect if aspect == "input" else "src/a.c:3"),
                          "-" if aspect == "sip" else ("2026-01-01" if aspect == "input" else "AXUIElementCopyAttributeValue"),
                          "-"])
        behaviour.append([aspect, "beta", "beta on %s" % aspect, "source" if aspect == "layout" else "url",
                          "Sources/A.swift:1" if aspect == "layout" else "https://example.com/beta/%s" % aspect,
                          "AXUIElementCopyAttributeValue" if aspect == "layout" else "2026-01-02", "-"])
    def run(rows_, expect_ok, sources_=None, md_=None, step="setup", behaviour_=None):
        nonlocal checks
        shutil.rmtree(os.path.join(tmp, "docs", "window-manager-sources.tsv"), ignore_errors=True)
        with open(os.path.join(tmp, SOURCES), "w") as h:
            for r in sources_ or sources:
                h.write("\t".join(c or "-" for c in r) + "\n")
        with open(os.path.join(tmp, BEHAVIOUR), "w") as h:
            for r in behaviour if behaviour_ is None else behaviour_:
                h.write("\t".join(r) + "\n")
        with open(os.path.join(tmp, APIS), "w") as h:
            for r in rows_:
                h.write("\t".join(r) + "\n")
        if md_ is not None:
            open(os.path.join(tmp, MD), "w").write(md_)
        try:
            model, problems = check(tmp)
        except Fail as e:
            model, problems = None, [str(e)]
        ok = not problems
        checks += 1
        if ok != expect_ok:
            import traceback
            stack = [f.name for f in traceback.extract_stack()[-4:-1]]
            print("SELF-TEST FAILED at %s (%s): expected %s, got %s %s" % ("/".join(stack), step, "ok" if expect_ok else "a failure", "ok" if ok else "a failure", problems[:2]))
            sys.exit(1)
        return model, problems
    run(rows, expect_ok=False)
    for p in ("alpha", "beta"):
        d = os.path.join(tmp, diagram_path(p))
        open(d, "w").write("flowchart TB\n")
    run(rows, expect_ok=False)
    model, problems = run(rows, expect_ok=False)
    if model is None:
        print("SELF-TEST FAILED: the fixture's tables did not validate: %s" % problems)
        sys.exit(1)
    write(tmp, model)
    run(rows, expect_ok=True)
    checks += 1
    def mutation(name, change, expect):
        nonlocal checks
        rows_ = [list(r) for r in rows]
        change(rows_)
        run(rows_, expect_ok=False, step=name)
        checks += 1
    def drop(rows_):
        rows_.pop(10)
    mutation("a missing family row", drop, False)
    def dup(rows_):
        rows_.insert(10, list(rows_[10]))
    mutation("a duplicated family row", dup, False)
    def noevidence(rows_):
        rows_[:] = [r if r[:3] != ["api", "ax-read", "alpha"] else r[:13] + ["-"] + r[14:] for r in rows_]
    mutation("a used row without evidence", noevidence, False)
    def gonewhole(rows_):
        rows_[:] = [r if r[:3] != ["api", "ax-read", "beta"] else r[:13] + ["Sources/Gone.swift:1"] + r[14:] for r in rows_]
    mutation("an own anchor that names a file the repository no longer has", gonewhole, False)
    def pastend(rows_):
        rows_[:] = [r if r[:3] != ["api", "ax-read", "beta"] else r[:13] + ["Sources/A.swift:2"] + r[14:] for r in rows_]
    mutation("an own anchor past the last line of its file", pastend, False)
    def api_mutation(name, change, contains):
        nonlocal checks
        rows_ = [list(r) for r in rows]
        change(rows_)
        model_, problems = run(rows_, expect_ok=False, step=name)
        checks += 1
        if not any(contains in p for p in problems):
            print("SELF-TEST FAILED at %s: %r is not in %s" % (name, contains, problems[:2]))
            sys.exit(1)
    def owncomment(rows_):
        rows_[:] = [r if r[:3] != ["api", "ax-read", "beta"] else r[:13] + ["Sources/A.swift:2"] + r[14:] for r in rows_]
    api_mutation("an own anchor on a comment line", owncomment, "comment line")
    def ownterms(rows_):
        rows_[:] = [r if r[:3] != ["api", "ax-read", "beta"] else r[:13] + ["Sources/A.swift:3"] + r[14:] for r in rows_]
    api_mutation("an own anchor that names none of the row's terms", ownterms, "names none")
    def badenum(rows_):
        rows_[:] = [r if r[:3] != ["api", "ax-read", "alpha"] else r[:5] + ["dlopen"] + r[6:] for r in rows_]
    mutation("an unknown binding", badenum, False)
    def badnode(rows_):
        rows_[:] = [r if r[:3] != ["api", "ax-read", "alpha"] else r[:10] + ["ghost"] + r[11:] for r in rows_]
    mutation("a used_by that names no process", badnode, False)
    def oneprocess(rows_):
        rows_.pop(1)
    mutation("one process row", oneprocess, False)
    def orphan(rows_):
        rows_.insert(2, ["process", "process", "alpha", "yes", "-", "-", "helper", "a helper", "none", "unchanged", "-", "-", "-", "-", "-"])
    mutation("a process no row uses", orphan, False)
    def badnote(rows_):
        rows_.insert(2, ["process", "process", "alpha", "yes", "-", "-", "helper", "a helper", "none", "unchanged", "-", "-", "-", "-", "started by nowhere"])
    mutation("a process started by an unknown family", badnote, False)
    def badflow(rows_):
        rows_.insert(2, ["process", "process", "alpha", "yes", "-", "-", "helper", "a helper", "none", "unchanged", "-", "both", "-", "-", "-"])
    mutation("a process row with a flow", badflow, False)
    def started(rows_):
        rows_.insert(2, ["process", "process", "alpha", "yes", "-", "-", "helper", "a helper", "none", "unchanged", "-", "-", "-", "-", "started by spawn"])
    mutation("a process started by a family the project does not use", started, False)
    rows_helper = [list(r) for r in rows]
    rows_helper.insert(2, ["process", "process", "alpha", "yes", "-", "-", "helper", "a helper", "none", "unchanged", "-", "gated", "-", "-", "-"])
    model, problems = run(rows_helper, expect_ok=False)
    if model is None:
        print("SELF-TEST FAILED: a gated process should validate: %s" % problems)
        sys.exit(1)
    write(tmp, model)
    run(rows_helper, expect_ok=True)
    checks += 1
    rows_spawn = [list(r) for r in rows]
    rows_spawn.insert(2, ["process", "process", "alpha", "yes", "-", "-", "helper", "a helper", "none", "unchanged", "-", "-", "-", "-", "started by spawn"])
    rows_spawn = [r if r[:3] != ["api", "spawn", "alpha"] else ["api", "spawn", "alpha", "yes", "public", "direct", "Process", "runs", "none", "unchanged", "server", "write", "runs", "src/a.c:3", "-"] for r in rows_spawn]
    model, problems = run(rows_spawn, expect_ok=False)
    if model is None:
        print("SELF-TEST FAILED: a process started by a used family should validate: %s" % problems)
        sys.exit(1)
    write(tmp, model)
    run(rows_spawn, expect_ok=True)
    checks += 1
    def publicprivate(rows_):
        rows_[:] = [r if r[:3] != ["api", "cgs-private", "alpha"] else ["api", "cgs-private", "alpha", "yes", "public", "direct", "CGSMainConnectionID", "reads", "none", "unchanged", "server", "read", "reads", "src/a.c:3", "-"] for r in rows_]
    mutation("a private family marked public", publicprivate, False)
    run(rows, expect_ok=False, sources_=[sources[0], sources[1][:4] + ["abc"] + sources[1][5:], sources[2]])
    checks += 1
    run(rows, expect_ok=False, sources_=[sources[0], sources[1][:7] + ["MIT"] + sources[1][8:], sources[2]])
    checks += 1
    run(rows, expect_ok=False, sources_=[sources[0], sources[1][:6] + ["-"] + sources[1][7:], sources[2]])
    checks += 1
    def emptycell(rows_):
        rows_[:] = [r if r[:3] != ["api", "ax-write", "alpha"] else r[:14] + [""] for r in rows_]
    mutation("an empty cell", emptycell, False)
    rows_ = [list(rows[0][:-1])] + rows[1:]
    run(rows_, expect_ok=False)
    checks += 1
    model, problems = run(rows, expect_ok=False)
    if model is None:
        print("SELF-TEST FAILED: the fixture's tables did not validate: %s" % problems)
        sys.exit(1)
    write(tmp, model)
    run(rows, expect_ok=True)
    checked, problems = verify_sources(model, {"alpha": clone})
    checks += 1
    if checked != 8 or problems:
        print("SELF-TEST FAILED: the code lines and the absent pattern should verify: %s" % problems)
        sys.exit(1)
    checked, problems = verify_sources(model, {"beta": clone})
    checks += 1
    if checked != 0 or not any("is this repository" in p for p in problems):
        print("SELF-TEST FAILED: this repository's rows are read in the tree, not against a commit: %s" % problems)
        sys.exit(1)
    rows_ = [list(r) for r in rows]
    for r in rows_:
        if r[:3] == ["api", "ax-read", "alpha"]:
            r[13] = "src/a.c:2"
    with open(os.path.join(tmp, APIS), "w") as h:
        for r in rows_:
            h.write("\t".join(r) + "\n")
    checked, problems = verify_sources(load(tmp), {"alpha": clone})
    checks += 1
    if not any("comment line" in p for p in problems):
        print("SELF-TEST FAILED: a comment line should not verify: %s" % problems)
        sys.exit(1)
    for r in rows_:
        if r[:3] == ["api", "ax-read", "alpha"]:
            r[13] = "src/a.c:1"
    with open(os.path.join(tmp, APIS), "w") as h:
        for r in rows_:
            h.write("\t".join(r) + "\n")
    checked, problems = verify_sources(load(tmp), {"alpha": clone})
    checks += 1
    if not any("names none" in p for p in problems):
        print("SELF-TEST FAILED: a line without the symbol should not verify: %s" % problems)
        sys.exit(1)
    def behaviour_mutation(name, change, contains):
        nonlocal checks
        behaviour_ = [list(r) for r in behaviour]
        change(behaviour_)
        model_, problems = run(rows, expect_ok=False, step=name, behaviour_=behaviour_)
        checks += 1
        if not any(contains in p for p in problems):
            print("SELF-TEST FAILED at %s: %r is not in %s" % (name, contains, problems[:2]))
            sys.exit(1)
    def drop_aspect(behaviour_):
        behaviour_.pop(1)
    behaviour_mutation("a missing aspect row", drop_aspect, "no row for")
    def bad_kind(behaviour_):
        behaviour_[:] = [r if r[:2] != ["layout", "alpha"] else r[:3] + ["photo"] + r[4:] for r in behaviour_]
    behaviour_mutation("an unknown kind", bad_kind, "photo")
    def no_date(behaviour_):
        behaviour_[:] = [r if r[:2] != ["input", "alpha"] else r[:5] + ["-"] + r[6:] for r in behaviour_]
    behaviour_mutation("a url row without a date", no_date, "access date")
    def offown(behaviour_):
        behaviour_[:] = [r if r[:2] != ["layout", "beta"] else r[:5] + ["NopeAnchor"] + r[6:] for r in behaviour_]
    behaviour_mutation("an own behaviour anchor that is not on the line", offown, "names none")
    run(rows, expect_ok=True)
    with open(os.path.join(tmp, APIS), "w") as h:
        for r in rows:
            h.write("\t".join(r) + "\n")
    weak = [list(r) for r in behaviour]
    weak = [r if r[:2] != ["sip", "alpha"] else r[:4] + ["int"] + r[5:] for r in weak]
    with open(os.path.join(tmp, BEHAVIOUR), "w") as h:
        for r in weak:
            h.write("\t".join(r) + "\n")
    checked, problems = verify_sources(load(tmp), {"alpha": clone})
    checks += 1
    if not any("matches" in p for p in problems):
        print("SELF-TEST FAILED: an absence pattern that matches should not verify: %s" % problems)
        sys.exit(1)
    off_line = [list(r) for r in behaviour]
    off_line = [r if r[:2] != ["spaces", "alpha"] else r[:5] + ["NopeAnchor"] + r[6:] for r in off_line]
    with open(os.path.join(tmp, BEHAVIOUR), "w") as h:
        for r in off_line:
            h.write("\t".join(r) + "\n")
    checked, problems = verify_sources(load(tmp), {"alpha": clone})
    checks += 1
    if not any("names none" in p for p in problems):
        print("SELF-TEST FAILED: an anchor that is not on the line should not verify: %s" % problems)
        sys.exit(1)
    current = open(os.path.join(tmp, MD)).read()
    model_, problems = run(rows, expect_ok=False, md_=current.replace("Language and processes", "Processes"), step="a stale wm-behaviour block")
    checks += 1
    if not any("wm-behaviour" in p for p in problems):
        print("SELF-TEST FAILED: a stale wm-behaviour block should not pass: %s" % problems[:2])
        sys.exit(1)
    stale = current.replace("![Alpha and Apple's window server]", "![Alpha]")
    run(rows, expect_ok=False, md_=stale)
    checks += 1
    shutil.rmtree(tmp)
    return checks


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--package", default=".")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--write", action="store_true")
    ap.add_argument("--verify-source", action="append", default=[], metavar="PROJECT=DIR")
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args()
    if args.self_test:
        n = self_test()
        print("SELF-TEST PASSED: %d checks; every project has one row per family and per aspect, a used or cited row cites a code line, an own anchor names a file and a line it has that is no comment and names a term of its row, a behaviour row with a missing aspect or an unknown kind fails, a url row without an access date, a stale block or diagram, an absence pattern that matches, an anchor that is not on the line and a request to verify this repository against a commit all fail" % n)
        return 0
    if not args.check and not args.write:
        ap.error("pass --check or --write (or --self-test)")
    try:
        if args.write:
            model = load(args.package)
            changed = write(args.package, model)
            for c in changed:
                print("wrote %s" % c)
        model, problems = check(args.package)
        if problems:
            for p in problems:
                print("window managers: FAIL %s" % p)
            return 1
        used = sum(1 for p in model["order"] for f, _, _ in FAMILIES if model["projects"][p]["api"][f]["used"] == "yes")
        print("window managers: PASS (%d projects, %d families, %d rows, %d used, %d diagrams, %d behaviour rows)" % (
            len(model["order"]), len(FAMILIES), len(model["order"]) * len(FAMILIES), used, len(model["order"]), len(model["behaviour"])))
        if args.verify_source:
            mapping = dict(m.split("=", 1) for m in args.verify_source)
            checked, problems = verify_sources(model, mapping)
            if problems:
                for p in problems:
                    print("window managers: FAIL %s" % p)
                return 1
            print("window managers: %d evidence lines verified against %d trees" % (checked, len(mapping)))
        return 0
    except Fail as e:
        print("window managers: FAIL %s" % e)
        return 1


if __name__ == "__main__":
    sys.exit(main())
