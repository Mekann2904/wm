#!/usr/bin/env python3
import argparse
import ast
import bisect
import io
import os
import re
import subprocess
import sys
import tempfile
import tokenize

COMMENT = "comment"
STRING = "string"

TOOLS_DIR = os.path.dirname(os.path.realpath(__file__))
PACKAGE_DIR = os.path.dirname(TOOLS_DIR)
HELPER_SOURCE = os.path.join(TOOLS_DIR, "swift-comment-spans.swift")
HELPER_BINARY = os.path.join(PACKAGE_DIR, ".build", "comment-gate", "swift-comment-spans")
SKIPPED_DIRECTORIES = {".build", ".git", "node_modules"}
LANGUAGE_BY_SUFFIX = (
    (".swift", "swift"),
    (".c", "c"), (".h", "c"), (".m", "c"), (".mm", "c"),
    (".py", "python"),
    (".sh", "bash"), (".bash", "bash"),
    (".ts", "typescript"), (".tsx", "typescript"), (".js", "typescript"), (".jsx", "typescript"), (".mjs", "typescript"),
    (".nix", "nix"),
    (".tla", "tla"), (".cfg", "tla"),
    (".yml", "yaml"), (".yaml", "yaml"),
    (".svg", "xml"), (".xml", "xml"), (".html", "xml"), (".htm", "xml"),
)
KEPT_COMMENTS = {"Package.swift": "// swift-tools-version:"}
PRECISE_KINDS = {"line", "block", "doc", "docblock", "docstring", "embedded-script", "embedded-bash"}
CJK = re.compile(r"[\u3000-\u30ff\u4e00-\u9fff\uff00-\uffef]")
SHELL_WORDS = set(" \t\n;|&(){}<>")
HEREDOC = re.compile(r"<<-?[ \t]*(\\?)(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\2")
SCRIPT_SHEBANG = re.compile(r"\A#![^\n]*\b(?:ba|z|da|k)?sh\b")
IDENTIFIER = re.compile(r"[A-Za-z_$][A-Za-z0-9_$]*")
XML_COMMENT = re.compile(r"<!--.*?-->", re.S)
XML_CDATA = re.compile(r"<!\[CDATA\[.*?\]\]>", re.S)
PUNCTUATION = re.compile(r"===|!==|\*\*=|<<=|>>=|>>>=|&&=|\|\|=|\?\?=|=>|==|!=|<=|>=|&&|\|\||\?\?|\?\.|\+\+|--|\+=|-=|\*=|/=|%=|&=|\|=|\^=|<<|>>|\*\*|\S")
REGEX_PRECEDERS = {
    "", "(", ",", "=", ":", "[", "!", "&", "|", "?", "{", "}", ";", "=>", "==", "===", "!=", "!==",
    "+", "-", "*", "%", "<", ">", "<=", ">=", "&&", "||", "??", "~", "^",
    "+=", "-=", "*=", "%=", "&&=", "||=", "??=",
    "return", "typeof", "instanceof", "in", "of", "new", "delete", "void", "case", "do", "else", "yield", "await", "throw",
}
YAML_BLOCK = re.compile(r":[+-]?[ \t]*[|>][0-9]*[+-]?[ \t]*$")
PRIVATE_REFERENCES = [re.compile(pattern) for pattern in (
    r"(?<![A-Za-z0-9])ADRs?(?![A-Za-z0-9])",
    r"(?<![A-Za-z])[iI]ssue ?#\d+",
    r"\s報告[:：]",
    r"modules/home/",
    r"Home Manager",
    r"home-manager",
    r"(?<![A-Za-z])HM(?![A-Za-z])",
    r"(?<![A-Za-z0-9_])wayle(?![A-Za-z0-9_])",
    r"sketchybar",
    r"mac-launcher",
    r"hyprland-overflow-overview",
    r"mekann",
    r"/Users/[A-Za-z0-9_.-]+",
    r"/home/[A-Za-z0-9_.-]+",
    r"darwinConfigurations",
    r"nixos-config",
    r"rlm-ttd",
    r"pi-extensions",
)]
WORKSHEET_HEADER = "path\tfirst_line\tlast_line\tkind\tform\tlang\tanchor\ttext\n"


def line_starts(text):
    starts = [0]
    for match in re.finditer("\n", text):
        starts.append(match.end())
    return starts


def row_of(starts, position):
    return min(bisect.bisect_right(starts, position) - 1, len(starts) - 1)


def byte_to_char(text):
    mapping = {}
    offset = 0
    for index, char in enumerate(text):
        mapping[offset] = index
        offset += len(char.encode("utf-8"))
    mapping[offset] = len(text)
    return mapping


def read_text(path):
    with open(path, encoding="utf-8") as handle:
        return handle.read()


def language_of(path):
    for suffixes, language in LANGUAGE_BY_SUFFIX:
        if path.endswith(suffixes):
            return language
    return None


def walk(root, suffix=None):
    for directory, subdirectories, filenames in os.walk(root):
        subdirectories[:] = sorted(name for name in subdirectories if name not in SKIPPED_DIRECTORIES)
        for name in sorted(filenames):
            path = os.path.join(directory, name)
            if suffix is None or name.endswith(suffix):
                yield path


def sources(root):
    for path in walk(root):
        language = language_of(path)
        if language:
            yield path, language


def is_kept(path, text, span):
    body = text[span[1]:span[2]]
    if span[1] == 0 and body.startswith("#!"):
        return True
    prefix = KEPT_COMMENTS.get(os.path.basename(path))
    return prefix is not None and body.startswith(prefix)


def swift_helper():
    if os.path.exists(HELPER_BINARY) and os.path.getmtime(HELPER_BINARY) >= os.path.getmtime(HELPER_SOURCE):
        return HELPER_BINARY
    located = subprocess.run(["xcrun", "--find", "swiftc"], capture_output=True, text=True)
    sdk = subprocess.run(["xcrun", "--sdk", "macosx", "--show-sdk-path"], capture_output=True, text=True)
    if located.returncode != 0 or sdk.returncode != 0:
        sys.exit("xcrun cannot locate swiftc or the macOS SDK: cannot inspect Swift comments")
    compiler = located.stdout.strip()
    host = os.path.abspath(os.path.join(os.path.dirname(compiler), "..", "lib", "swift", "host"))
    os.makedirs(os.path.dirname(HELPER_BINARY), exist_ok=True)
    temporary = HELPER_BINARY + ".tmp"
    built = subprocess.run(
        [compiler, "-O", "-sdk", sdk.stdout.strip(), "-I", host, "-L", host, "-lSwiftSyntax", "-lSwiftParser",
         "-Xlinker", "-rpath", "-Xlinker", host, HELPER_SOURCE, "-o", temporary],
        stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True,
    )
    if built.returncode != 0:
        sys.exit("building %s failed:\n%s" % (HELPER_SOURCE, built.stderr))
    os.replace(temporary, HELPER_BINARY)
    return HELPER_BINARY


def run_helper(mode, paths):
    run = subprocess.run([swift_helper(), mode] + list(paths), capture_output=True, text=True)
    if run.returncode != 0:
        sys.exit(run.stderr)
    return [line.split("\t") for line in run.stdout.splitlines() if line]


def swift_annotated(paths):
    paths = list(paths)
    if not paths:
        return []
    texts = {path: read_text(path) for path in paths}
    mappings = {}
    spans = {path: [] for path in paths}
    for path, kind, subtype, start, length in run_helper("spans", paths):
        if path not in mappings:
            mappings[path] = byte_to_char(texts[path])
        mapping = mappings[path]
        begin = mapping[int(start)]
        spans[path].append((kind, begin, mapping[int(start) + int(length)], subtype))
    return [(path, texts[path], spans[path]) for path in paths]


def swift_fingerprints(paths):
    paths = list(paths)
    return {path: digest for path, digest in run_helper("fingerprint", paths)} if paths else {}


def lex_c(text):
    spans = []
    limit = len(text)
    position = 0
    while position < limit:
        char = text[position]
        pair = text[position:position + 2]
        if pair == "//":
            end = text.find("\n", position)
            while end > 0 and text[end - 1] == "\\":
                end = text.find("\n", end + 1)
            end = limit if end < 0 else end
            spans.append((COMMENT, position, end, "line"))
            position = end
        elif pair == "/*":
            end = text.find("*/", position + 2)
            end = limit if end < 0 else end + 2
            spans.append((COMMENT, position, end, "block"))
            position = end
        elif char in "\"'":
            cursor = position + 1
            while cursor < limit and text[cursor] not in char + "\n":
                cursor += 2 if text[cursor] == "\\" else 1
            stop = min(cursor + (1 if cursor < limit and text[cursor] == char else 0), limit)
            spans.append((STRING, position, stop, "quoted"))
            position = stop
        else:
            position += 1
    return spans


def lex_python(text):
    starts = line_starts(text)

    def offset(row, column):
        return starts[row - 1] + column

    spans = []
    for token in tokenize.generate_tokens(io.StringIO(text).readline):
        name = tokenize.tok_name[token.type]
        if name == "COMMENT":
            spans.append((COMMENT, offset(*token.start), offset(*token.end), "line"))
        elif name in ("STRING", "FSTRING_MIDDLE"):
            spans.append((STRING, offset(*token.start), offset(*token.end), "quoted"))
    raw_lines = text.encode("utf-8").split(b"\n")

    def column(row, byte_column):
        return len(raw_lines[row - 1][:byte_column].decode("utf-8"))

    for node in ast.walk(ast.parse(text)):
        body = getattr(node, "body", None)
        if not isinstance(node, (ast.Module, ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)) or not body:
            continue
        statement = body[0]
        value = getattr(statement, "value", None)
        if not isinstance(statement, ast.Expr) or not isinstance(value, ast.Constant) or not isinstance(value.value, str):
            continue
        spans.append((COMMENT, offset(statement.lineno, column(statement.lineno, statement.col_offset)),
                      offset(statement.end_lineno, column(statement.end_lineno, statement.end_col_offset)), "docstring"))
    return spans


def close_quoted(text, start, stop):
    spans = [(STRING, start, stop, "quoted")]
    if "\n" in text[start + 1:stop - 1]:
        spans.extend(embedded_spans(text[start + 1:stop - 1], start + 1))
    return spans


def embedded_spans(body, base):
    if SCRIPT_SHEBANG.match(body):
        return [(kind, base + begin, base + end, "embedded-script") for kind, begin, end, _ in lex_bash(body)
                if (kind == COMMENT and begin > 0) or (kind == STRING and "\n" in body[begin:end])]
    out = []
    offset = 0
    for line in body.split("\n"):
        stripped = line.lstrip()
        if stripped.startswith(("#", "//", "/*", "\\*")) and not (offset == 0 and stripped.startswith("#!")):
            out.append((COMMENT, base + offset + len(line) - len(stripped), base + offset + len(line), "embedded"))
        offset += len(line) + 1
    return out


def lex_bash(text):
    spans = []
    limit = len(text)
    stack = []
    heredocs = []
    position = 0
    while position < limit:
        if heredocs and not stack and (position == 0 or text[position - 1] == "\n"):
            delimiter, dashed = heredocs.pop(0)
            cursor = position
            while True:
                line_end = text.find("\n", cursor)
                candidate = text[cursor:] if line_end < 0 else text[cursor:line_end]
                if line_end < 0 or (candidate.lstrip("\t") if dashed else candidate) == delimiter:
                    break
                cursor = line_end + 1
            stop = limit if line_end < 0 else line_end + 1
            spans.append((STRING, position, stop, "heredoc"))
            spans.extend(embedded_spans(text[position:stop], position))
            position = stop
            continue
        char = text[position]
        following = text[position + 1:position + 2]
        kind = stack[-1][0] if stack else "code"
        if kind == "single":
            if char == "'":
                spans.extend(close_quoted(text, stack.pop()[1], position + 1))
            position += 1
        elif kind in ("ansi", "backtick"):
            if char == "\\":
                position += 2
            elif (kind == "ansi" and char == "'") or (kind == "backtick" and char == "`"):
                spans.append((STRING, stack.pop()[1], position + 1, "quoted"))
                position += 1
            else:
                position += 1
        elif kind == "double":
            if char == "\\":
                position += 2
            elif char == '"':
                spans.extend(close_quoted(text, stack.pop()[1], position + 1))
                position += 1
            elif char == "`":
                stack.append(("backtick", position))
                position += 1
            elif char == "$" and text[position + 1:position + 3] == "((":
                stack.append(("arithmetic", position, 2))
                position += 3
            elif char == "$" and following == "(":
                stack.append(("command", position, 1))
                position += 2
            elif char == "$" and following == "{":
                stack.append(("brace", position, None))
                position += 2
            else:
                position += 1
        elif kind == "arithmetic":
            if char == "(":
                stack[-1] = ("arithmetic", stack[-1][1], stack[-1][2] + 1)
            elif char == ")":
                depth = stack[-1][2] - 1
                if depth == 0:
                    stack.pop()
                else:
                    stack[-1] = ("arithmetic", stack[-1][1], depth)
            position += 1
        elif kind == "brace":
            quote = stack[-1][2]
            if quote:
                if char == quote:
                    stack[-1] = ("brace", stack[-1][1], None)
                elif char == "\\" and quote == '"':
                    position += 1
            elif char in "\"'":
                stack[-1] = ("brace", stack[-1][1], char)
            elif char == "$" and text[position + 1:position + 3] == "((":
                stack.append(("arithmetic", position, 2))
                position += 3
                continue
            elif char == "$" and following == "(":
                stack.append(("command", position, 1))
                position += 2
                continue
            elif char == "$" and following == "{":
                stack.append(("brace", position, None))
                position += 2
                continue
            elif char == "}":
                stack.pop()
            position += 1
        else:
            if char == "\\":
                position += 2
                continue
            if char == "'":
                stack.append(("single", position))
            elif char == '"':
                stack.append(("double", position))
            elif char == "`":
                stack.append(("backtick", position))
            elif char == "$" and text[position + 1:position + 3] == "((":
                stack.append(("arithmetic", position, 2))
                position += 3
                continue
            elif char == "$" and following == "(":
                stack.append(("command", position, 1))
                position += 2
                continue
            elif char == "$" and following == "{":
                stack.append(("brace", position, None))
                position += 2
                continue
            elif char == "$" and following == "'":
                stack.append(("ansi", position))
                position += 2
                continue
            elif char == "$" and following == '"':
                stack.append(("double", position + 1))
                position += 2
                continue
            elif char == "<" and following == "<":
                match = HEREDOC.match(text, position)
                if match:
                    heredocs.append((match.group(3), match.group(0).startswith("<<-")))
                    position = match.end()
                else:
                    position += 2
                continue
            elif char == ")" and kind == "command" and stack[-1][2] == 1:
                stack.pop()
            elif char == "(" and kind == "command":
                stack[-1] = ("command", stack[-1][1], stack[-1][2] + 1)
            elif char == "#" and (position == 0 or text[position - 1] in SHELL_WORDS):
                end = text.find("\n", position)
                end = limit if end < 0 else end
                spans.append((COMMENT, position, end, "line"))
                position = end
                continue
            position += 1
    return spans


def lex_typescript(text):
    spans = []
    limit = len(text)
    stack = []
    lasts = [""]
    position = 0
    while position < limit:
        char = text[position]
        if stack and stack[-1][0] == "template":
            if char == "\\":
                position += 2
            elif char == "`":
                spans.append((STRING, stack.pop()[1], position + 1, "template"))
                position += 1
            elif char == "$" and text[position + 1:position + 2] == "{":
                stack.append(("substitution", 0))
                lasts.append("")
                position += 2
            else:
                position += 1
            continue
        pair = text[position:position + 2]
        if pair == "//":
            end = text.find("\n", position)
            end = limit if end < 0 else end
            spans.append((COMMENT, position, end, "line"))
            position = end
        elif pair == "/*":
            end = text.find("*/", position + 2)
            end = limit if end < 0 else end + 2
            spans.append((COMMENT, position, end, "block"))
            position = end
        elif char in "\"'":
            cursor = position + 1
            while cursor < limit and text[cursor] not in char + "\n":
                cursor += 2 if text[cursor] == "\\" else 1
            stop = min(cursor + (1 if cursor < limit and text[cursor] == char else 0), limit)
            spans.append((STRING, position, stop, "quoted"))
            position = stop
        elif char == "`":
            stack.append(("template", position))
            position += 1
        elif char == "/" and lasts[-1] in REGEX_PRECEDERS:
            cursor = position + 1
            in_class = False
            while cursor < limit:
                current = text[cursor]
                if current == "\\":
                    cursor += 2
                    continue
                if current == "[":
                    in_class = True
                elif current == "]":
                    in_class = False
                elif current == "/" and not in_class:
                    cursor += 1
                    break
                elif current == "\n":
                    break
                cursor += 1
            if cursor <= limit and cursor > position + 1 and text[cursor - 1] == "/":
                while cursor < limit and text[cursor].isalpha():
                    cursor += 1
                lasts[-1] = "literal"
            else:
                lasts[-1] = "/"
            position = cursor
        elif char == "}" and stack and stack[-1][0] == "substitution":
            if stack[-1][1] == 0:
                stack.pop()
                lasts.pop()
            else:
                stack[-1] = ("substitution", stack[-1][1] - 1)
            lasts[-1] = "}"
            position += 1
        elif char == "{" and stack and stack[-1][0] == "substitution":
            stack[-1] = ("substitution", stack[-1][1] + 1)
            lasts[-1] = "{"
            position += 1
        else:
            match = IDENTIFIER.match(text, position) or PUNCTUATION.match(text, position)
            if match:
                lasts[-1] = match.group()
                position = match.end()
            else:
                position += 1
    return spans


def lex_nix(text):
    spans = []
    stack = [("code", 0, 0)]
    limit = len(text)
    position = 0
    while position < limit:
        kind, start, depth = stack[-1]
        char = text[position]
        following = text[position + 1:position + 2]
        if kind == "code":
            if char == "#":
                end = text.find("\n", position)
                end = limit if end < 0 else end
                spans.append((COMMENT, position, end, "line"))
                position = end
            elif char == "/" and following == "*":
                end = text.find("*/", position + 2)
                end = limit if end < 0 else end + 2
                spans.append((COMMENT, position, end, "block"))
                position = end
            elif char == '"':
                stack.append(("quoted", position, 0))
                position += 1
            elif char == "'" and following == "'":
                stack.append(("indented", position, 0))
                position += 2
            elif char == "$" and following == "{":
                stack.append(("code", position, 0))
                position += 2
            elif char == "{":
                stack[-1] = ("code", start, depth + 1)
                position += 1
            elif char == "}":
                if depth == 0 and len(stack) > 1:
                    stack.pop()
                else:
                    stack[-1] = ("code", start, max(depth - 1, 0))
                position += 1
            else:
                position += 1
        elif kind == "quoted":
            if char == "\\":
                position += 2
            elif char == '"':
                spans.append((STRING, start, position + 1, "quoted"))
                stack.pop()
                position += 1
            elif char == "$" and following == "{":
                stack.append(("code", position, 0))
                position += 2
            else:
                position += 1
        elif text.startswith("''$", position) or text.startswith("'''", position) or text.startswith("''\\", position):
            position += 3
        elif char == "'" and following == "'":
            spans.append((STRING, start, position + 2, "indented"))
            stack.pop()
            position += 2
        elif char == "$" and following == "{":
            stack.append(("code", position, 0))
            position += 2
        else:
            position += 1
    embedded = []
    for span in spans:
        if span[0] == STRING and span[3] == "indented":
            for inner in lex_bash(text[span[1] + 2:span[2] - 2]):
                offset = span[1] + 2
                if inner[0] == COMMENT:
                    embedded.append((COMMENT, offset + inner[1], offset + inner[2], inner[3] if inner[3] == "embedded" else "embedded-bash"))
                elif inner[0] == STRING and "\n" in text[offset + inner[1]:offset + inner[2]]:
                    embedded.append((STRING, offset + inner[1], offset + inner[2], "embedded-bash"))
    return spans + embedded


def lex_tla(text):
    spans = []
    limit = len(text)
    position = 0
    while position < limit:
        pair = text[position:position + 2]
        if pair == "\\*":
            end = text.find("\n", position)
            end = limit if end < 0 else end
            spans.append((COMMENT, position, end, "line"))
            position = end
        elif pair == "(*":
            depth = 1
            cursor = position + 2
            while cursor < limit and depth:
                if text[cursor:cursor + 2] == "(*":
                    depth += 1
                    cursor += 2
                elif text[cursor:cursor + 2] == "*)":
                    depth -= 1
                    cursor += 2
                else:
                    cursor += 1
            spans.append((COMMENT, position, cursor, "block"))
            position = cursor
        elif pair[0] == '"':
            end = text.find('"', position + 1)
            end = limit if end < 0 else end + 1
            spans.append((STRING, position, end, "quoted"))
            position = end
        else:
            position += 1
    return spans


def lex_yaml(text):
    spans = []
    starts = line_starts(text)
    rows = text.split("\n")
    block_indent = None
    for row, line in enumerate(rows):
        offset = starts[row]
        indent = len(line) - len(line.lstrip(" "))
        if block_indent is not None and (not line.strip() or indent > block_indent):
            spans.append((STRING, offset, offset + len(line), "block"))
            continue
        block_indent = None
        quote = None
        for column, char in enumerate(line):
            if quote:
                if char == quote:
                    quote = None
            elif char in "\"'":
                quote = char
            elif char == "#" and (column == 0 or line[column - 1] in " \t"):
                spans.append((COMMENT, offset + column, offset + len(line), "line"))
                break
        if YAML_BLOCK.search(line):
            block_indent = indent
    return spans


def lex_xml(text):
    cdata = [match.span() for match in XML_CDATA.finditer(text)]
    return [(COMMENT, start, end, "block") for start, end in (match.span() for match in XML_COMMENT.finditer(text))
            if not any(first <= start < last for first, last in cdata)]


def lex(text, language, path):
    if language == "swift":
        return [spans for candidate, _, spans in swift_annotated([path]) if candidate == path][0]
    lexer = {"c": lex_c, "python": lex_python, "bash": lex_bash, "typescript": lex_typescript,
             "nix": lex_nix, "tla": lex_tla, "yaml": lex_yaml, "xml": lex_xml}[language]
    try:
        return lexer(text)
    except (SyntaxError, tokenize.TokenError, IndentationError, ValueError) as error:
        sys.exit("%s: %s does not parse: %s" % (path, language, error))


def gluable(char):
    return char.isalnum() or char == "_"


def remove_inline(text, start, end, spans):
    out = []
    cursor = start
    for span in spans:
        out.append(text[cursor:span[1]])
        if gluable(out[-1][-1:]) and gluable(text[span[2]:span[2] + 1]):
            out.append(" ")
        cursor = max(cursor, span[2])
    out.append(text[cursor:end])
    return "".join(out)


def plan(text, spans):
    starts = line_starts(text)
    rows = text.split("\n")
    final_newline = text.endswith("\n")
    if final_newline:
        rows.pop()
    comments = sorted((span for span in spans if span[0] == COMMENT), key=lambda span: span[1])
    strings = [span for span in spans if span[0] == STRING
               and not any(span[1] <= comment[1] and comment[2] <= span[2] for comment in comments)]

    def protected(start, end):
        return any(span[1] < end and start < span[2] for span in strings)

    edited = {}
    dead = set()
    forms = []
    by_row = {}
    for span in comments:
        by_row.setdefault(row_of(starts, span[1]), []).append(span)
    for row, here in by_row.items():
        start = starts[row]
        end = start + len(rows[row])
        first = here[0][1]
        last = here[-1][2]
        before = text[start:first]
        after = text[last:end]
        if not before.strip() and not after.strip() and not protected(start, end):
            first_row = row_of(starts, first) if first >= start else row
            last_row = row_of(starts, max(first, last - 1))
            dead.update(range(first_row, last_row + 1))
            if first >= start:
                forms.extend((span, "own", first_row, last_row) for span in here)
        elif not after.strip() and not protected(first, end):
            edited[row] = before.rstrip()
            forms.extend((span, "trailing", row, row) for span in here)
        else:
            edited[row] = remove_inline(text, start, end, here)
            forms.extend((span, "inline", row, row) for span in here)
    flagged = set()

    def blank(row):
        start = starts[row]
        return not edited.get(row, rows[row]).strip() and not protected(start, start + len(rows[row]))

    ordered = sorted(dead)
    index = 0
    while index < len(ordered):
        stop = index
        while stop + 1 < len(ordered) and ordered[stop + 1] == ordered[stop] + 1:
            stop += 1
        above = ordered[index] - 1
        below = ordered[stop] + 1
        while above >= 0 and above not in dead and blank(above):
            flagged.add(above)
            above -= 1
        while below < len(rows) and below not in dead and blank(below):
            flagged.add(below)
            below += 1
        index = stop + 1
    return rows, edited, dead, flagged, forms, final_newline


def rebuild(text, layout):
    rows, edited, dead, flagged, _, final_newline = layout
    out = []
    pending = 0
    for row, content in enumerate(rows):
        if row in dead:
            continue
        if row in flagged:
            pending += 1
            continue
        if pending and out:
            out.append("")
        pending = 0
        out.append(edited.get(row, content))
    if not out:
        return ""
    return "\n".join(out) + ("\n" if final_newline or len(rows) - 1 in dead else "")


def blanked(text, comments):
    for span in sorted(comments, key=lambda span: span[1], reverse=True):
        text = text[:span[1]] + " " + text[span[2]:]
    return text


def squashed(text):
    return "".join(text.split())


def language_of_text(body):
    if CJK.search(body):
        return "JA"
    return "EN" if body.isascii() else "SYM"


def indentation(line):
    return line[:len(line) - len(line.lstrip())]


def worksheet_rows(path, text, forms):
    starts = line_starts(text)
    rows = text.split("\n")
    if text.endswith("\n"):
        rows.pop()
    out = []
    own = sorted(((span, first_row, last_row) for span, form, first_row, last_row in forms if form == "own"),
                 key=lambda item: item[1])
    dead_rows = {row for _, first_row, last_row in own for row in range(first_row, last_row + 1)}
    index = 0
    while index < len(own):
        stop = index
        while stop + 1 < len(own) and own[stop + 1][1] == own[stop][2] + 1 \
                and indentation(rows[own[stop + 1][1]]) == indentation(rows[own[index][1]]):
            stop += 1
        first_row, last_row = own[index][1], own[stop][2]
        pad = indentation(rows[first_row])
        kinds = []
        for span, _, _ in own[index:stop + 1]:
            if span[3] not in kinds:
                kinds.append(span[3])
        body = "\n".join(rows[row][len(pad):].rstrip() for row in range(first_row, last_row + 1))
        anchor = next((rows[row].strip() for row in range(last_row + 1, len(rows))
                       if rows[row].strip() and row not in dead_rows), "")
        out.append((path, first_row + 1, last_row + 1, "+".join(kinds), "own", language_of_text(body), anchor[:160], body))
        index = stop + 1
    for span, form, first_row, last_row in forms:
        if form == "own":
            continue
        body = text[span[1]:span[2]].strip()
        anchor = rows[first_row][:span[1] - starts[first_row]].strip() if form == "trailing" else rows[first_row].strip()
        out.append((path, first_row + 1, last_row + 1, span[3], form, language_of_text(body), anchor[:160], body))
    out.sort(key=lambda row: (row[1], row[2]))
    return [(row[0], row[1], row[2], row[3], row[4], row[5], row[6], row[7].replace("\t", " ").replace("\n", "\\n")) for row in out]


def display(path, root):
    return os.path.relpath(path, root).replace(os.sep, "/")


def findings_for(root):
    findings = []
    swift_paths = []
    for path, language in sources(root):
        if language == "swift":
            swift_paths.append(path)
            continue
        text = read_text(path)
        for span in lex(text, language, path):
            if span[0] == COMMENT and not is_kept(path, text, span):
                findings.append("%s:%d: %s comment: %s" % (display(path, root), text.count("\n", 0, span[1]) + 1, span[3],
                                                          text[span[1]:span[2]].strip().replace("\n", " ")[:90]))
    for path, text, spans in swift_annotated(swift_paths):
        for span in spans:
            if span[0] == COMMENT and not is_kept(path, text, span):
                findings.append("%s:%d: %s comment: %s" % (display(path, root), text.count("\n", 0, span[1]) + 1, span[3],
                                                          text[span[1]:span[2]].strip()[:90]))
    for path in walk(root, ".md"):
        text = read_text(path)
        for number, line in enumerate(text.split("\n"), 1):
            for pattern in PRIVATE_REFERENCES:
                if pattern.search(line):
                    findings.append("%s:%d: private reference /%s/: %s" % (display(path, root), number, pattern.pattern, line.strip()[:90]))
    return findings


def proposals(root):
    items = []
    swift_paths = []
    for path, language in sources(root):
        if language == "swift":
            swift_paths.append(path)
        else:
            text = read_text(path)
            items.append((path, language, text, lex(text, language, path)))
    items.extend((path, "swift", text, spans) for path, text, spans in swift_annotated(swift_paths))
    pending = []
    records = []
    stats = {}
    manual = []
    for path, language, text, spans in items:
        spans = [span for span in spans if not is_kept(path, text, span)]
        manual.extend((path, text, span) for span in spans if span[0] == COMMENT and span[3] not in PRECISE_KINDS)
        spans = [span for span in spans if span[0] != COMMENT or span[3] in PRECISE_KINDS]
        comments = [span for span in spans if span[0] == COMMENT]
        if not comments:
            continue
        layout = plan(text, spans)
        new_text = rebuild(text, layout)
        if squashed(blanked(text, comments)) != squashed(new_text):
            sys.exit("%s: non-comment text would change" % path)
        if language != "swift":
            leftover = [span for span in lex(new_text, language, path)
                        if span[0] == COMMENT and span[3] in PRECISE_KINDS and not is_kept(path, new_text, span)]
            if leftover:
                sys.exit("%s: %d comment(s) would survive" % (path, len(leftover)))
        pending.append((path, language, new_text))
        rows = worksheet_rows(display(path, root), text, layout[4])
        records.extend(rows)
        counts = stats.setdefault(language, [0, 0, 0, 0, 0])
        counts[0] += 1
        counts[1] += len(layout[2])
        counts[2] += sum(1 for _, form, _, _ in layout[4] if form == "trailing")
        counts[3] += sum(1 for _, form, _, _ in layout[4] if form == "inline")
        counts[4] += sum(1 for row in rows if row[5] == "JA")
    return pending, records, stats, manual


def strip(root, worksheet, apply_changes):
    pending, records, stats, manual = proposals(root)
    originals = swift_fingerprints(path for path, language, _ in pending if language == "swift")
    if originals:
        with tempfile.TemporaryDirectory() as scratch:
            copies = {}
            for index, (path, _, new_text) in enumerate(pending):
                if path in originals:
                    copies[os.path.join(scratch, "%03d.swift" % index)] = path
                    with open(os.path.join(scratch, "%03d.swift" % index), "w", encoding="utf-8") as handle:
                        handle.write(new_text)
            for copy, digest in swift_fingerprints(copies).items():
                if digest != originals[copies[copy]]:
                    sys.exit("%s: Swift tokens would change" % copies[copy])
            for copy in copies:
                text = read_text(copy)
                mapping = byte_to_char(text)
                for row in run_helper("spans", [copy]):
                    if row[1] != "comment":
                        continue
                    start = mapping[int(row[3])]
                    span = (COMMENT, start, mapping[int(row[3]) + int(row[4])], row[2])
                    if not is_kept(copies[copy], text, span):
                        sys.exit("%s: Swift comment would survive: %s" % (copies[copy], text[span[1]:span[2]].strip()[:90]))
    if apply_changes:
        for path, _, new_text in pending:
            with open(path, "w", encoding="utf-8", newline="") as handle:
                handle.write(new_text)
        with open(worksheet, "w", encoding="utf-8", newline="") as handle:
            handle.write(WORKSHEET_HEADER + "".join("\t".join(map(str, row)) + "\n" for row in sorted(records)))
    for path, text, span in manual:
        print("left for a human (heuristic only): %s:%d: %s" % (display(path, root), text.count("\n", 0, span[1]) + 1,
                                                              text[span[1]:span[2]].strip()[:90]))
    for language, (files, removed, trailing, inline, japanese) in sorted(stats.items()):
        print("%-10s files %3d  comment lines %6d  trailing %4d  inline %d  Japanese blocks %d"
              % (language, files, removed, trailing, inline, japanese))
    print("%s: %d files, %d worksheet rows -> %s" % ("stripped" if apply_changes else "dry run", len(pending), len(records), worksheet))
    return 0


def default_root():
    top = subprocess.run(["git", "-C", PACKAGE_DIR, "rev-parse", "--show-toplevel"], capture_output=True, text=True)
    return top.stdout.strip() if top.returncode == 0 else os.path.dirname(os.path.dirname(PACKAGE_DIR))


def main():
    parser = argparse.ArgumentParser(description="Refuse comments in sources and private references in Markdown.")
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("check", "strip"):
        subparser = commands.add_parser(name)
        subparser.add_argument("--root")
        if name == "strip":
            subparser.add_argument("--worksheet", required=True)
            subparser.add_argument("--dry-run", action="store_true")
    arguments = parser.parse_args()
    arguments.root = arguments.root or default_root()
    if arguments.command == "check":
        findings = findings_for(arguments.root)
        for line in findings[:200]:
            print(line)
        print("%d finding(s)%s" % (len(findings), ", showing the first 200" if len(findings) > 200 else ""))
        return 1 if findings else 0
    return strip(arguments.root, arguments.worksheet, not arguments.dry_run)


if __name__ == "__main__":
    sys.exit(main())
