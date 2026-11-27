#!/usr/bin/env python3
import argparse
import importlib.util
import os
import re
import subprocess
import sys
import tempfile

USAGE = """apple-api.py: one row for every Apple API constant on the surfaces a window manager uses

The snapshot tools/apple-api-sdk.tsv lists the constants of the macOS SDK headers: the
Accessibility notifications, actions, attributes, roles and subroles, and the NSWorkspace,
NSApplication and NSScreen notifications. tools/apple-api-dispositions.tsv gives each
constant one status. `handled` names the product files that use it. `covered` names a
handled constant that carries the same state. `excluded` names a rule.
tools/apple-api-undeclared.tsv lists Apple-facing names the SDK does not declare.
tools/apple-api-private.tsv lists the non-public functions the product resolves by name.
docs/apple-api.md and the README block are generated from the four tables.
The product files are this repository's: Sources/ and plugins/ (layout.REPO_ROOTS).
external/, where the nix build copies the plugin sources the operator passed in,
is not read, so the tables do not change with an external plugin in the tree.

  --update      refresh the snapshot from the SDK (needs xcrun); print what was added or removed
  --scaffold    print a dispositions skeleton with the current usage filled in as evidence
  --write-doc   rewrite docs/apple-api.md and the README block
  --check       exit 1 and name every disagreement; runs without the SDK
  --self-test   seed one known-bad case per check and confirm each is reported

    python3 tools/apple-api.py [--update | --scaffold | --write-doc | --check | --self-test] [--root DIR]
"""

TOOLS = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location("layout", os.path.join(TOOLS, "layout.py"))
layout = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(layout)
AX = "System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/Headers/"
APPKIT = "System/Library/Frameworks/AppKit.framework/Headers/"
GROUPS = [
    ("ax-notification", AX + "AXNotificationConstants.h", "define", "notification"),
    ("ax-notification-key", AX + "AXNotificationConstants.h", "define", "key"),
    ("workspace-notification", APPKIT + "NSWorkspace.h", "ns", "NSWorkspace"),
    ("application-notification", APPKIT + "NSApplication.h", "ns", "NSApplication"),
    ("screen-notification", APPKIT + "NSScreen.h", "ns", "NSScreen"),
    ("ax-action", AX + "AXActionConstants.h", "define", "any"),
    ("ax-attribute", AX + "AXAttributeConstants.h", "define", "any"),
    ("ax-role", AX + "AXRoleConstants.h", "define", "role"),
    ("ax-subrole", AX + "AXRoleConstants.h", "define", "subrole"),
    ("ax-value", AX + "AXValueConstants.h", "define", "any"),
    ("ax-option", AX + "AXUIElement.h", "extern", "any"),
    ("ax-error", AX + "AXError.h", "enum", "any"),
    ("ax-text", AX + "AXTextAttributedString.h", "extern", "any"),
    ("ax-web", AX + "AXWebConstants.h", "define", "any"),
]
SELECT = {
    "any": lambda name: True,
    "notification": lambda name: name.endswith("Notification"),
    "key": lambda name: not name.endswith("Notification"),
    "role": lambda name: name.endswith("Role"),
    "subrole": lambda name: name.endswith("Subrole"),
}
GROUP_LABEL = {
    "ax-notification": "Accessibility の通知",
    "ax-notification-key": "Accessibility の通知の userInfo key",
    "workspace-notification": "NSWorkspace の通知",
    "application-notification": "NSApplication の通知",
    "screen-notification": "NSScreen の通知",
    "ax-action": "Accessibility の action",
    "ax-attribute": "Accessibility の属性",
    "ax-role": "Accessibility の role",
    "ax-subrole": "Accessibility の subrole",
    "ax-value": "Accessibility の属性値 (向きと並び順)",
    "ax-option": "Accessibility の関数の option",
    "ax-error": "Accessibility の error code",
    "ax-text": "Accessibility の attributed text",
    "ax-web": "Accessibility の web content",
}
STATUS = ("handled", "covered", "excluded")
STATUS_LABEL = {"handled": "対応", "covered": "同一の状態を別で受理", "excluded": "対象外"}
RULES = {
    "widget": "window の中の部品に関する定数。WM は top-level の window を扱い、部品には触らない。",
    "not-window": "top-level の window ではない表面 (menu、help tag、dock item、popover など)。",
    "assistive-tech": "screen reader など支援技術のための定数。WM は支援技術ではない。",
    "file-volume": "file と volume の操作の通知。window manager の仕事ではない。",
    "own-process": "WM 自身の process の生命周期。他の app の window には影響しない。",
    "no-command": "それを起こす WM の command がない。WM は利用者の操作で window を閉じることだけをする。",
    "content": "window が開く中身 (文書、URL、識別子、file)。WM は app と subrole で扱い、中身で規則を決めない。",
    "swift-name": "Swift では enum の case として同じ値を使う。C の定数名は code に現れない。",
    "system-drawn": "描画と色は system が担う。WM は素の AppKit の描画に任せる。",
}
SNAPSHOT = ("group", "constant", "swift", "value", "abstract")
DISPOSITION = ("constant", "status", "evidence", "note")
EXTENSION = ("name", "kind", "value", "status", "evidence", "note")
PRIVATE = ("symbol", "purpose", "public", "evidence", "note")
AX_DEFINE = re.compile(r'^#define\s+(kAX[A-Za-z0-9]+)\s+CFSTR\("([^"]*)"\)', re.MULTILINE)
AX_EXTERN = re.compile(r"^\s*extern\s+CFStringRef\s+(kAX[A-Za-z0-9]+)", re.MULTILINE)
AX_ENUM = re.compile(r"^\s*(kAX[A-Za-z0-9]+)\s*=\s*[-0-9]", re.MULTILINE)
NS_DECLARE = re.compile(r"^\s*(?:APPKIT_EXTERN\s+)?NSNotificationName\s+(?:const\s+)?(NS[A-Za-z0-9]+Notification)", re.MULTILINE)
ABSTRACT = re.compile(r"@abstract\s+(.*\S)")
AX_TOKEN = re.compile(r"\b(kAX[A-Za-z0-9]+)\b")
NS_TOKEN = re.compile(r"\b(NSWorkspace|NSApplication|NSScreen)\.([A-Za-z0-9]+Notification)\b")
AX_LITERAL = re.compile(r'"(AX[A-Za-z0-9]+)"')
PRIVATE_TOKEN = re.compile(r"\b(?:SLS|CGS)[A-Z][A-Za-z0-9]+\b")
LOCAL_DEFINE = re.compile(r"^\s*(?:(?:public|internal|private|fileprivate|static)\s+)*(?:let|var)\s+((?:kAX[A-Za-z0-9]+)|(?:NS[A-Za-z0-9]+Notification))\b", re.MULTILINE)
TEST_FILE = re.compile("/%s/|/SelfTest[A-Za-z0-9]*\\.swift$" % layout.label(layout.TESTS))
DOC_OPEN, DOC_CLOSE = "<!-- apple-api-table -->", "<!-- /apple-api-table -->"
README_OPEN, README_CLOSE = "<!-- apple-api -->", "<!-- /apple-api -->"


def read(path):
    with open(path, encoding="utf-8") as handle:
        return handle.read()


def write(path, text):
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)


def tsv_rows(path, columns):
    lines = [line for line in read(path).split("\n") if line and not line.startswith("#")]
    if lines[0].split("\t") != list(columns):
        raise SystemExit("%s must start with the header %s" % (path, "\t".join(columns)))
    rows = []
    for number, line in enumerate(lines[1:], 2):
        cells = line.split("\t")
        if len(cells) != len(columns):
            raise SystemExit("%s:%d has %d cells, expected %d" % (path, number, len(cells), len(columns)))
        rows.append(dict(zip(columns, cells)))
    return rows


def tsv_text(columns, rows):
    lines = ["\t".join(columns)]
    lines += ["\t".join(row[column] for column in columns) for row in rows]
    return "\n".join(lines) + "\n"


def abstract_of(text, position):
    close = text.rfind("*/", 0, position)
    if close < 0 or re.search(r"\S", text[close + 2:position]):
        return ""
    start = text.rfind("/*", 0, close)
    if start < 0:
        return ""
    block = text[start:close]
    found = ABSTRACT.search(block)
    if found:
        return found.group(1).strip()
    lines = []
    for raw in block.split("\n"):
        line = raw.strip().strip("*").strip()
        if not line or line.startswith(("@", "/", "Value:", "Writable?", "Required", "Parameters", "--", "!", "Note")):
            if lines:
                break
            continue
        if "#" in line or ";" in line or re.match(r"^[A-Z][A-Za-z]+\??:", line):
            continue
        lines.append(line)
        if line.endswith("."):
            break
    summary = " ".join(" ".join(lines).split())
    return summary if len(summary) <= 160 else summary[:157] + "..."


def swift_name(prefix, constant):
    rest = constant[len(prefix):]
    return "%s.%s%s" % (prefix, rest[0].lower(), rest[1:])


def extract(sdk):
    rows = {}
    for group, header, kind, selector in GROUPS:
        text = read(os.path.join(sdk, header))
        if kind == "define":
            found = [(m.start(), m.group(1), m.group(2)) for m in AX_DEFINE.finditer(text)
                     if SELECT[selector](m.group(1))]
        elif kind == "ns":
            found = [(m.start(), m.group(1), None) for m in NS_DECLARE.finditer(text) if m.group(1).startswith(selector)]
        elif kind == "extern":
            found = [(m.start(), m.group(1), None) for m in AX_EXTERN.finditer(text)]
        else:
            found = [(m.start(), m.group(1), None) for m in AX_ENUM.finditer(text)]
        for position, constant, value in found:
            swift = swift_name(selector, constant) if kind == "ns" else constant
            rows.setdefault(constant, {"group": group, "constant": constant, "swift": swift,
                                       "value": value or constant, "abstract": abstract_of(text, position)})
    order = {group: index for index, (group, _, _, _) in enumerate(GROUPS)}
    return sorted(rows.values(), key=lambda row: (order[row["group"]], row["constant"]))


def sdk_path():
    try:
        return subprocess.run(["xcrun", "--sdk", "macosx", "--show-sdk-path"], capture_output=True, text=True, check=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError) as error:
        raise SystemExit("the SDK is needed for --update and xcrun did not give it: %s" % error)


def update(root):
    path = os.path.join(root, "tools", "apple-api-sdk.tsv")
    before = {row["constant"]: row for row in tsv_rows(path, SNAPSHOT)} if os.path.exists(path) else {}
    rows = extract(sdk_path())
    after = {row["constant"]: row for row in rows}
    write(path, tsv_text(SNAPSHOT, rows))
    for constant in sorted(set(before) - set(after)):
        print("removed from the SDK: %s" % constant)
    for constant in sorted(set(after) - set(before)):
        print("added in the SDK: %s (%s)" % (constant, after[constant]["group"]))
    for constant in sorted(set(after) & set(before)):
        if after[constant]["abstract"] != before[constant]["abstract"]:
            print("abstract changed: %s" % constant)
    print("snapshot: %d constants in %d groups -> %s" % (len(rows), len(GROUPS), os.path.relpath(path, root)))
    return 0


def production_sources(root):
    sources = {}
    for base in layout.REPO_ROOTS:
        for directory, _, names in os.walk(os.path.join(root, base)):
            for name in names:
                if not name.endswith(".swift"):
                    continue
                path = os.path.join(directory, name)
                place = layout.unit(root, path)
                if place is None:
                    continue
                relative = place[1] + "/" + os.path.relpath(path, os.path.join(root, layout.directory(root, path)))
                if TEST_FILE.search("/" + relative):
                    continue
                sources[relative] = read(path)
    return sources


def load(root):
    tools = os.path.join(root, "tools")
    return {
        "sdk": tsv_rows(os.path.join(tools, "apple-api-sdk.tsv"), SNAPSHOT),
        "dispositions": tsv_rows(os.path.join(tools, "apple-api-dispositions.tsv"), DISPOSITION),
        "extensions": tsv_rows(os.path.join(tools, "apple-api-undeclared.tsv"), EXTENSION),
        "private": tsv_rows(os.path.join(tools, "apple-api-private.tsv"), PRIVATE),
    }


def uses(sources, row):
    return sorted(path for path, text in sources.items() if row["swift"] in text)


def tables(root):
    data = load(root)
    dispositions = {row["constant"]: row for row in data["dispositions"]}
    extensions = {row["name"]: row for row in data["extensions"]}
    return data, dispositions, extensions


def check(root):
    findings = []
    data, dispositions, extensions = tables(root)
    sources = production_sources(root)
    constants = {row["constant"]: row for row in data["sdk"]}
    for row in data["dispositions"]:
        if row["constant"] not in constants:
            findings.append("a disposition names %s, which the SDK snapshot does not declare" % row["constant"])
        if row["status"] not in STATUS:
            findings.append("%s has status `%s`, not one of %s" % (row["constant"], row["status"], ", ".join(STATUS)))
        if not row["note"].strip():
            findings.append("%s has no note; one-to-one needs a reason on every row" % row["constant"])
    for constant in sorted(set(constants) - set(dispositions)):
        findings.append("no disposition for %s (%s)" % (constant, constants[constant]["group"]))
    renderable = not findings
    for constant, row in sorted(dispositions.items()):
        if constant not in constants:
            continue
        files = uses(sources, constants[constant])
        evidence = row["evidence"].split()
        if row["status"] == "handled":
            for path in evidence:
                if path not in sources:
                    findings.append("%s names %s, which is not a product file of a unit" % (constant, path))
            unlisted = sorted(set(files) - set(evidence))
            if unlisted:
                findings.append("%s is used in %s but the evidence does not list %s"
                                % (constant, ", ".join(evidence) or "nothing", ", ".join(unlisted)))
            listed_unused = sorted(set(evidence) - set(files))
            if listed_unused:
                findings.append("%s lists %s, which do not use it" % (constant, ", ".join(listed_unused)))
        elif row["status"] == "covered":
            for cover in evidence:
                if cover in extensions:
                    continue
                if cover not in constants:
                    findings.append("%s is covered by %s, which the SDK snapshot does not declare" % (constant, cover))
                elif cover not in dispositions or dispositions[cover]["status"] != "handled":
                    findings.append("%s is covered by %s, which is not handled" % (constant, cover))
            if not evidence:
                findings.append("%s is covered but names no handled constant" % constant)
        elif row["status"] == "excluded":
            if not evidence or evidence[0] not in RULES:
                findings.append("%s is excluded by `%s`, which is not a rule (%s)"
                                % (constant, row["evidence"], ", ".join(sorted(RULES))))
    values = {row["value"] for row in constants.values()}
    extension_values = {row["value"] for row in extensions.values()}
    for constant, row in constants.items():
        if row["value"] == row["constant"]:
            continue
        for path, text in sources.items():
            if '"%s"' % row["value"] in text:
                findings.append("%s writes the string \"%s\" that the SDK declares as %s; use the constant"
                                % (path, row["value"], constant))
    for path, text in sorted(sources.items()):
        for value in sorted(set(AX_LITERAL.findall(text))):
            if value not in values and value not in extension_values:
                findings.append("%s writes the string \"%s\" that neither the SDK nor the undeclared table declares"
                                % (path, value))
    for path, text in sorted(sources.items()):
        for token in sorted(set(AX_TOKEN.findall(text))):
            if token not in constants and token not in extensions:
                findings.append("%s uses %s, which is neither an SDK constant nor an undeclared name" % (path, token))
        for prefix, name in sorted(set(NS_TOKEN.findall(text))):
            constant = prefix + name[0].upper() + name[1:]
            if constant not in constants:
                findings.append("%s uses %s.%s, which the SDK snapshot does not declare" % (path, prefix, name))
        for name in sorted(set(LOCAL_DEFINE.findall(text))):
            if name not in extensions:
                findings.append("%s defines %s; list it in tools/apple-api-undeclared.tsv with its status" % (path, name))
    for name, row in sorted(extensions.items()):
        files = sorted(path for path, text in sources.items() if name in text or ('"%s"' % row["value"]) in text)
        if files != sorted(row["evidence"].split()):
            findings.append("undeclared %s is used in %s but the evidence says %s"
                            % (name, ", ".join(files) or "nothing", row["evidence"] or "nothing"))
        if row["value"] in values:
            findings.append("undeclared %s repeats the SDK value \"%s\"" % (name, row["value"]))
        if row["status"] not in ("legacy", "undocumented"):
            findings.append("undeclared %s has status `%s`, not legacy or undocumented" % (name, row["status"]))
    private = {row["symbol"]: row for row in data["private"]}
    for path, text in sorted(sources.items()):
        for symbol in sorted(set(PRIVATE_TOKEN.findall(text))):
            if symbol not in private:
                findings.append("%s calls %s, which tools/apple-api-private.tsv does not list" % (path, symbol))
    for symbol, row in sorted(private.items()):
        if row["public"] != "none" and row["public"] not in constants and row["public"] not in extensions:
            findings.append("%s names the public alternative %s, which is declared nowhere" % (symbol, row["public"]))
        files = sorted(path for path, text in sources.items() if symbol in text)
        if not files:
            findings.append("%s is listed but no product file names it" % symbol)
        if sorted(row["evidence"].split()) != files:
            findings.append("%s is named in %s but the evidence says %s"
                            % (symbol, ", ".join(files) or "nothing", row["evidence"] or "nothing"))
        if not row["purpose"].strip() or not row["note"].strip():
            findings.append("%s needs a purpose and a note" % symbol)
    if not renderable:
        return findings
    path = os.path.join(root, "docs", "apple-api.md")
    if not os.path.exists(path):
        findings.append("docs/apple-api.md is missing; run --write-doc")
    elif generated_block(read(path), DOC_OPEN, DOC_CLOSE) != doc_block(data, dispositions, extensions, private):
        findings.append("docs/apple-api.md is stale; run --write-doc")
    readme = read(os.path.join(root, "README.md"))
    if generated_block(readme, README_OPEN, README_CLOSE) != readme_block(data, dispositions):
        findings.append("the README apple-api block is stale; run --write-doc")
    return findings


def generated_block(text, opener, closer):
    start = text.find(opener)
    end = text.find(closer)
    if start < 0 or end < 0:
        return None
    return text[start:end + len(closer)]


def replace_block(text, opener, closer, block):
    start = text.find(opener)
    end = text.find(closer)
    if start < 0 or end < 0:
        raise SystemExit("the marker pair %s %s is missing" % (opener, closer))
    return text[:start] + block + text[end + len(closer):]


def counts(data, dispositions):
    table = {}
    for row in data["sdk"]:
        cell = table.setdefault(row["group"], {status: 0 for status in STATUS})
        status = dispositions.get(row["constant"], {}).get("status")
        cell[status if status in STATUS else "excluded"] += 1
    return table


def cell(row, dispositions):
    entry = dispositions[row["constant"]]
    detail = " ".join("`%s`" % path for path in entry["evidence"].split()) or "`%s`" % entry["evidence"]
    return "| `%s` | %s | %s | %s %s |" % (
        "`%s`" % row["swift"],
        row["abstract"] or "-",
        STATUS_LABEL[entry["status"]],
        detail,
        entry["note"])


def doc_block(data, dispositions, extensions, private):
    table = counts(data, dispositions)
    lines = [DOC_OPEN]
    lines.append("| group | 対応 | 同一の状態を別で受理 | 対象外 | 計 |")
    lines.append("|---|---|---|---|---|")
    for group, _, _, _ in GROUPS:
        cell_counts = table.get(group, {status: 0 for status in STATUS})
        total = sum(cell_counts.values())
        if total == 0:
            continue
        lines.append("| %s | %d | %d | %d | %d |" % (
            GROUP_LABEL[group], cell_counts["handled"], cell_counts["covered"], cell_counts["excluded"], total))
    lines.append("| 計 | %d | %d | %d | %d |" % tuple(
        [sum(cell_counts[status] for cell_counts in table.values()) for status in STATUS]
        + [sum(sum(cell_counts.values()) for cell_counts in table.values())]))
    lines.append("")
    lines.append("`tools/apple-api.py --check` がこの表と各 unit の製品 file を突き合わせる。SDK の定数は `tools/apple-api-sdk.tsv`、")
    lines.append("受け持ちは `tools/apple-api-dispositions.tsv`、SDK が宣言しない名前は `tools/apple-api-undeclared.tsv` にある。")
    lines.append("")
    for group, _, _, _ in GROUPS:
        rows = [row for row in data["sdk"] if row["group"] == group]
        if not rows:
            continue
        lines.append("### %s (%d)" % (GROUP_LABEL[group], len(rows)))
        lines.append("")
        lines.append("| 定数 | Apple の説明 | 状態 | WM の受け持ち |")
        lines.append("|---|---|---|---|")
        lines += [cell(row, dispositions) for row in rows]
        lines.append("")
    if extensions:
        lines.append("### SDK が宣言しない名前 (%d)" % len(extensions))
        lines.append("")
        lines.append("| 名前 | 値 | 状態 | WM の受け持ち |")
        lines.append("|---|---|---|---|")
        for name in sorted(extensions):
            row = extensions[name]
            files = " ".join("`%s`" % path for path in row["evidence"].split())
            lines.append("| `%s` | `%s` | %s | %s %s |" % (
                name, row["value"], "SDK にはないが system が出す" if row["status"] == "legacy" else "SDK にはない", files, row["note"]))
        lines.append("")
    if private:
        lines.append("### SDK が公開していない関数 (%d)" % len(private))
        lines.append("")
        lines.append("| symbol | 用途 | 公開の代替 | WM の受け持ち |")
        lines.append("|---|---|---|---|")
        for symbol in sorted(private):
            row = private[symbol]
            files = " ".join("`%s`" % path for path in row["evidence"].split())
            lines.append("| `%s` | %s | %s | %s %s |" % (symbol, row["purpose"], row["public"], files, row["note"]))
        lines.append("")
    lines.append(DOC_CLOSE)
    return "\n".join(lines)


def readme_block(data, dispositions):
    table = counts(data, dispositions)
    lines = [README_OPEN, "| group | 対応 | 同一の状態を別で受理 | 対象外 | 計 |", "|---|---|---|---|---|"]
    for group, _, _, _ in GROUPS:
        cell_counts = table.get(group, {status: 0 for status in STATUS})
        if sum(cell_counts.values()) == 0:
            continue
        lines.append("| %s | %d | %d | %d | %d |" % (
            GROUP_LABEL[group], cell_counts["handled"], cell_counts["covered"], cell_counts["excluded"],
            sum(cell_counts.values())))
    totals = [sum(cell_counts[status] for cell_counts in table.values()) for status in STATUS]
    lines.append("| 計 | %d | %d | %d | %d |" % tuple(totals + [sum(totals)]))
    lines.append("")
    lines.append("一対一の表は [docs/apple-api.md](docs/apple-api.md)。`python3 tools/apple-api.py --check` が突き合わせる。")
    lines.append(README_CLOSE)
    return "\n".join(lines)


def write_doc(root, report=True):
    data, dispositions, extensions = tables(root)
    private = {row["symbol"]: row for row in data["private"]}
    doc = os.path.join(root, "docs", "apple-api.md")
    head = "# Apple の API と WM の受け持ち (一対一)\n\n" \
        "Apple が window manager のために用意した定数の一つ一つに、WM の受け持ちを対応させる。" \
        "SDK 27.2 の header から %d 個の定数を数え、WM が使う SDK 外の名前を %d 個、SDK が公開していない関数を %d 個、表に載せる。\n\n" \
        "- `handled` (対応)。証拠の製品 file がその定数を使う。\n" \
        "- `covered` (同一の状態を別で受理)。別の handled の定数が同じ状態を運ぶ。\n" \
        "- `excluded` (対象外)。規則と理由が付く。規則は次の表の %d 個。\n\n" \
        "「Apple の説明」は SDK の header がその定数に書いた文をそのまま載せる。header が書いていないものは `-` になる。" \
        "表は `python3 tools/apple-api.py --write-doc` が書く。\n\n" \
        "| 規則 | 意味 |\n|---|---|\n" \
        % (len(data["sdk"]), len(extensions), len(private), len(RULES)) \
        + "".join("| `%s` | %s |\n" % (rule, text) for rule, text in sorted(RULES.items())) + "\n"
    if os.path.exists(doc):
        text = replace_block(read(doc), DOC_OPEN, DOC_CLOSE, doc_block(data, dispositions, extensions, private))
    else:
        os.makedirs(os.path.dirname(doc), exist_ok=True)
        text = head + doc_block(data, dispositions, extensions, private) + "\n"
    write(doc, text)
    readme = os.path.join(root, "README.md")
    text = replace_block(read(readme), README_OPEN, README_CLOSE, readme_block(data, dispositions))
    write(readme, text)
    if report:
        print("wrote docs/apple-api.md and the README block")
    return 0


def scaffold(root):
    data, dispositions, _ = tables(root)
    sources = production_sources(root)
    known = {row["constant"] for row in data["dispositions"]}
    for row in data["sdk"]:
        if row["constant"] in known:
            continue
        files = uses(sources, row)
        status = "handled" if files else "excluded"
        print("\t".join([row["constant"], status, " ".join(files) if files else "widget", ""]))
    return 0


def fixture(base):
    root = os.path.join(base, "pkgs", "mac-overflow-overview")
    os.makedirs(os.path.join(root, "tools"))
    os.makedirs(os.path.join(root, layout.CORE, "Core"))
    os.makedirs(os.path.join(root, "plugins", "Alpha"))
    os.makedirs(os.path.join(root, "docs"))
    sdk = [
        {"group": "ax-notification", "constant": "kAXWindowCreatedNotification", "swift": "kAXWindowCreatedNotification",
         "value": "AXWindowCreated", "abstract": "Notification that a window was created."},
        {"group": "ax-notification", "constant": "kAXWindowMiniaturizedNotification", "swift": "kAXWindowMiniaturizedNotification",
         "value": "AXWindowMiniaturized", "abstract": "Notification that a window was minimized."},
        {"group": "ax-subrole", "constant": "kAXStandardWindowSubrole", "swift": "kAXStandardWindowSubrole",
         "value": "AXStandardWindow", "abstract": ""},
        {"group": "workspace-notification", "constant": "NSWorkspaceDidWakeNotification", "swift": "NSWorkspace.didWakeNotification",
         "value": "NSWorkspaceDidWakeNotification", "abstract": "Posted when the machine wakes."},
    ]
    write(os.path.join(root, "tools", "apple-api-sdk.tsv"), tsv_text(SNAPSHOT, sdk))
    source = "import ApplicationServices\n\nlet names = [kAXWindowCreatedNotification as CFString]\n" \
             "if subrole == kAXStandardWindowSubrole { adopt() }\nNotificationCenter.default.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { _ in }\n"
    write(os.path.join(root, layout.CORE, "Core", "Observer.swift"), source)
    write(os.path.join(root, "plugins", "Alpha", "Panel.swift"), "if subrole == kAXStandardWindowSubrole { tile() }\n")
    write(os.path.join(root, "README.md"), "# README\n\n## API\n\n%s\n%s\n" % (README_OPEN, README_CLOSE))
    return root, sdk


def write_tables(root, dispositions, extensions=()):
    write(os.path.join(root, "tools", "apple-api-dispositions.tsv"), tsv_text(DISPOSITION, list(dispositions)))
    write(os.path.join(root, "tools", "apple-api-undeclared.tsv"), tsv_text(EXTENSION, list(extensions)))


def good_dispositions():
    return [
        {"constant": "kAXWindowCreatedNotification", "status": "handled", "evidence": "Core/Observer.swift", "note": "created"},
        {"constant": "kAXWindowMiniaturizedNotification", "status": "covered", "evidence": "kAXWindowCreatedNotification", "note": "same"},
        {"constant": "kAXStandardWindowSubrole", "status": "handled", "evidence": "Core/Observer.swift Alpha/Panel.swift", "note": "tiled"},
        {"constant": "NSWorkspaceDidWakeNotification", "status": "handled", "evidence": "Core/Observer.swift", "note": "rescan"},
    ]


def self_test():
    base = tempfile.mkdtemp(prefix="apple-api-")
    root, sdk = fixture(base)
    write_tables(root, good_dispositions())
    write(os.path.join(root, "tools", "apple-api-private.tsv"), tsv_text(PRIVATE, []))
    write_doc(root, report=False)
    checks = []

    def expect_finding(label, needle):
        found = [line for line in check(root) if needle in line]
        checks.append((label, bool(found)))

    checks.append(("clean fixture passes", check(root) == []))
    panel_path = os.path.join(root, "plugins", "Alpha", "Panel.swift")
    panel_source = read(panel_path)
    os.remove(panel_path)
    expect_finding("a plugin file is a product file of its unit", "kAXStandardWindowSubrole names Alpha/Panel.swift, which is not a product file of a unit")
    write(panel_path, panel_source)
    os.makedirs(os.path.join(root, "external", "Beta"))
    write(os.path.join(root, "external", "Beta", "Panel.swift"), "if subrole == kAXStandardWindowSubrole { tile() }\n")
    checks.append(("a file under external/ is not a product file of this repository", check(root) == []))
    rows = good_dispositions()
    del rows[1]
    write_tables(root, rows)
    expect_finding("missing disposition", "no disposition for kAXWindowMiniaturizedNotification")
    write_tables(root, good_dispositions())
    source_path = os.path.join(root, layout.CORE, "Core", "Observer.swift")
    write(os.path.join(root, layout.CORE, "Core", "Other.swift"), "let again = kAXWindowCreatedNotification\n")
    checks.append(("use outside the evidence rejects", any("Other.swift" in line for line in check(root))))
    os.remove(os.path.join(root, layout.CORE, "Core", "Other.swift"))
    good_source = read(source_path)
    write(source_path, good_source.replace("kAXWindowCreatedNotification as CFString", "\"AXWindowCreated\" as CFString"))
    expect_finding("handled symbol absent", "kAXWindowCreatedNotification lists Core/Observer.swift, which do not use it")
    expect_finding("literal duplicating the SDK value", 'writes the string "AXWindowCreated"')
    write(source_path, good_source.replace("adopt()", 'adopt(subrole: "AXUtilityWindow")'))
    expect_finding("literal neither the SDK nor an extension declares",
                   'writes the string "AXUtilityWindow" that neither the SDK nor the undeclared table declares')
    write(source_path, good_source)
    write(source_path, good_source.replace("kAXStandardWindowSubrole", "kAXUnknownSubrole") + "\nlet kAXLegacyNotification = \"AXLegacy\" as CFString\n")
    expect_finding("unknown kAX token", "uses kAXUnknownSubrole, which is neither an SDK constant nor an undeclared name")
    expect_finding("unlisted local definition", "defines kAXLegacyNotification; list it in tools/apple-api-undeclared.tsv")
    write(source_path, good_source.replace("NSWorkspace.didWakeNotification", "NSWorkspace.didHibernateNotification"))
    expect_finding("unknown NS notification", "uses NSWorkspace.didHibernateNotification, which the SDK snapshot does not declare")
    write(source_path, good_source)
    rows = good_dispositions()
    rows[1]["evidence"] = "kAXWindowMiniaturizedNotification"
    write_tables(root, rows)
    expect_finding("covered by an unhandled constant", "is covered by kAXWindowMiniaturizedNotification, which is not handled")
    rows[1]["status"] = "excluded"
    rows[1]["evidence"] = "because"
    write_tables(root, rows)
    expect_finding("unknown rule", "is excluded by `because`, which is not a rule")
    rows[1]["status"] = "pending"
    write_tables(root, rows)
    expect_finding("unknown status", "has status `pending`")
    write_tables(root, good_dispositions())
    write(os.path.join(root, "docs", "apple-api.md"), "stale\n")
    expect_finding("stale doc", "docs/apple-api.md is stale")
    data, dispositions, extensions = tables(root)
    private = {row["symbol"]: row for row in data["private"]}
    write(os.path.join(root, "docs", "apple-api.md"), doc_block(data, dispositions, extensions, private) + "\n")
    write(os.path.join(root, "README.md"), "# README\n\n## API\n\n%s\nstale\n%s\n" % (README_OPEN, README_CLOSE))
    expect_finding("stale README block", "README apple-api block is stale")
    extension = [{"name": "kAXLegacyNotification", "kind": "ax-notification", "value": "AXLegacy", "status": "legacy",
                  "evidence": "Core/Observer.swift", "note": "posted by the system"},
                 {"name": "AXUtilityWindowSubrole", "kind": "ax-subrole", "value": "AXUtilityWindow", "status": "undocumented",
                  "evidence": "Core/Observer.swift", "note": "subrole the SDK does not declare"}]
    write_tables(root, good_dispositions(), extension)
    expect_finding("undeclared name without a definition", "undeclared kAXLegacyNotification is used in nothing but the evidence says Core/Observer.swift")
    write(source_path, good_source.replace("adopt()", 'adopt(subrole: "AXUtilityWindow")')
          + "\nlet kAXLegacyNotification = \"AXLegacy\" as CFString\n")
    write_doc(root, report=False)
    checks.append(("a legacy definition and a literal the extensions declare pass", check(root) == []))
    write(source_path, good_source.replace("adopt()", 'adopt(subrole: "AXUtilityWindow")')
          + "\nlet kAXLegacyNotification = \"AXLegacy\" as CFString\n"
          + "let handle = dlsym(nil, \"SLSPrivateThing\")\n")
    expect_finding("private symbol not listed", "calls SLSPrivateThing, which tools/apple-api-private.tsv does not list")
    private = [{"symbol": "SLSPrivateThing", "purpose": "probe", "public": "none", "evidence": "Core/Observer.swift", "note": "test"}]
    write(os.path.join(root, "tools", "apple-api-private.tsv"), tsv_text(PRIVATE, private))
    write_doc(root, report=False)
    checks.append(("a listed private symbol passes", check(root) == []))
    write(os.path.join(root, "tools", "apple-api-private.tsv"),
          tsv_text(PRIVATE, [dict(private[0], evidence="Core/Other.swift")]))
    expect_finding("private evidence that does not name the symbol", "is named in Core/Observer.swift but the evidence says Core/Other.swift")
    failed = [label for label, ok in checks if not ok]
    if failed:
        raise SystemExit("SELF-TEST FAILED: %s" % failed)
    return "SELF-TEST PASSED: %d checks; a missing disposition, an unused handled symbol, an SDK value written " \
           "as a string, an unknown kAX token, an unlisted local definition, an unknown NS notification, a cover " \
           "that is not handled, an unknown rule, an unknown status, a stale doc, a stale README block, " \
           "an undeclared name without a definition, a file under external/ that changes nothing, " \
           "a literal neither the SDK nor the undeclared table declares, an unlisted " \
           "private symbol and a private row whose evidence is wrong each reject" % len(checks)


def main():
    parser = argparse.ArgumentParser(usage=USAGE)
    parser.add_argument("--root", default=os.path.dirname(TOOLS))
    parser.add_argument("--update", action="store_true")
    parser.add_argument("--scaffold", action="store_true")
    parser.add_argument("--write-doc", action="store_true")
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--self-test", action="store_true")
    options = parser.parse_args()
    if options.self_test:
        print(self_test())
        return 0
    if options.update:
        return update(options.root)
    if options.scaffold:
        return scaffold(options.root)
    if options.write_doc:
        return write_doc(options.root)
    if options.check:
        findings = check(options.root)
        for finding in findings:
            print(finding, file=sys.stderr)
        if findings:
            print("apple-api: FAIL (%d finding(s))" % len(findings))
            return 1
        data, dispositions, _ = tables(options.root)
        table = counts(data, dispositions)
        print("apple-api: PASS (%d constants, %d handled, %d covered, %d excluded, %d undeclared, %d private)" % (
            len(data["sdk"]),
            sum(cell_counts["handled"] for cell_counts in table.values()),
            sum(cell_counts["covered"] for cell_counts in table.values()),
            sum(cell_counts["excluded"] for cell_counts in table.values()),
            len(data["extensions"]), len(data["private"])))
        return 0
    print(USAGE, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
