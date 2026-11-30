#!/usr/bin/env python3
import argparse
import importlib.util
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

TOOLS = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location("layout", os.path.join(TOOLS, "layout.py"))
layout = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(layout)

SWAPS = [
    ("<= ", "< "),
    (">= ", "> "),
    (" == ", " != "),
    (" != ", " == "),
    (" && ", " || "),
    (" || ", " && "),
]


def changed_ranges(base: str, files: list[str]) -> dict[str, list[tuple[int, int]]]:
    out: dict[str, list[tuple[int, int]]] = {}
    for f in files:
        if not base:
            lines = (Path(__file__).resolve().parent.parent / f).read_text().splitlines()
            out[f] = [(1, len(lines))] if lines else []
            continue
        p = subprocess.run(
            ["git", "diff", "-U0", base, "--", f],
            capture_output=True, text=True, check=True,
        ).stdout
        ranges = []
        for m in re.finditer(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@", p, re.M):
            start = int(m.group(1))
            count = int(m.group(2) or 1)
            if count:
                ranges.append((start, start + count - 1))
        out[f] = ranges
    return out


def sites_in(path: Path, ranges: list[tuple[int, int]]) -> list[tuple[int, str, str]]:
    found = []
    lines = path.read_text().splitlines(keepends=True)
    for start, end in ranges:
        for ln in range(start, min(end, len(lines)) + 1):
            text = lines[ln - 1]
            for orig, mut in SWAPS:
                stripped = text.split("//")[0]
                if orig in stripped:
                    found.append((ln, orig, mut))
                    break
    return found


def apply_swap(path: Path, line: int, orig: str, mut: str) -> None:
    lines = path.read_text().splitlines(keepends=True)
    text = lines[line - 1]
    cut = text.split("//")[0]
    idx = cut.rindex(orig)
    lines[line - 1] = text[:idx] + mut + text[idx + len(orig):]
    path.write_text("".join(lines))


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", default="",
                   help="git rev to diff against; empty sweeps whole files")
    ap.add_argument("--files", required=True)
    ap.add_argument("--workdir", default="/tmp/moo-mutation")
    args = ap.parse_args()

    root = Path(__file__).resolve().parent.parent
    files = args.files.split(",")
    ranges = changed_ranges(args.base, files)

    work = Path(args.workdir)
    if work.exists():
        shutil.rmtree(work)
    work.mkdir(parents=True)
    for item in [*layout.REPO_ROOTS, "tests", "Package.swift"]:
        src = root / item
        dst = work / item
        if src.is_dir():
            shutil.copytree(src, dst)
        elif src.exists():
            shutil.copy2(src, dst)

    def test() -> tuple[bool, str]:
        r = subprocess.run(
            ["swift", "test", "--filter", "SelfTestBridge"],
            capture_output=True, text=True, cwd=work,
        )
        return r.returncode == 0, r.stderr[-300:] if r.returncode else ""

    ok, _ = test()
    if not ok:
        print("BASELINE FAILS, aborting")
        return 1
    print("baseline: pass")

    total = killed = 0
    for f in files:
        rel = Path(f)
        targets = sites_in(root / rel, ranges[f])
        print(f"# {f}: {len(targets)} candidate sites", flush=True)
        for ln, orig, mut in targets:
            apply_swap(work / rel, ln, orig, mut)
            ok, err = test()
            (work / rel).write_text((root / rel).read_text())
            total += 1
            if not ok:
                killed += 1
            verdict = "killed" if not ok else "SURVIVED"
            print(f"{f}:{ln} {orig.strip()} -> {mut.strip()} {verdict}", flush=True)
            if ok is False:
                pass
    print(f"summary: {killed}/{total} killed"
          f" ({100 * killed / total:.0f}% kill rate)" if total else "summary: 0 sites")
    return 0


if __name__ == "__main__":
    sys.exit(main())
