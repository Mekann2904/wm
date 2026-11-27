#!/usr/bin/env python3
import argparse
import importlib.util
import os
import subprocess
import sys
import tempfile

USAGE = """Verify one Phase 2 step of pkgs/mac-overflow-overview on the real artifact.

Runs, in this order, and stops at the first red result: SIL identity of the
OverflowKit module between --before (a git revision) and the working tree, a
debug build of the working tree, N self-test runs whose failures must all be in
the known flaky set (a known flaky check may fail in every one of the N runs),
an xref report of the working tree, and a comparison of that report's directory
matrix with the prediction made from the previous xref report. Without
--predict-from the prediction is made from an xref run on the --before tree,
archived with git archive when --no-sil leaves no tree from the SIL step.

    python3 tools/step-verify.py --out DIR [--before HEAD] [--runs 3] [--no-sil] \\
        [--sil-move OLD=NEW ...] [--predict-from PREV_XREF_DIR] [--move SPEC ...] [--move-symbol SPEC ...]

--expect-cell is passed to xref-whatif.py as --expect: an interface change makes
a cell differ from the move-only prediction, and every such cell must be stated.
--xref-skip is passed to xref.py as --skip for the measured tree and for the
--before tree alike, so the two matrices count the same files.
--sil-move and --sil-fileid take the same values as sil-proof.py (--move and
--fileid), --move/--move-symbol the values of xref-whatif.py. The exit status is 0 only when every check is green.
Exit status 2 means a check could not run; its error is in the log.

MOO_KNOWN_FLAKY lists selftest-checks.tsv files (path separator between them)
whose flaky rows are accepted; a failure anywhere else is red. A row is matched
by file and message, so a shift of the line numbers does not unlist a check.
"""

TOOLS = os.path.dirname(os.path.realpath(__file__))
_spec = importlib.util.spec_from_file_location("layout", os.path.join(TOOLS, "layout.py"))
layout = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(layout)
PACKAGE = os.path.dirname(TOOLS)
KNOWN_FLAKY = [p for p in os.environ.get("MOO_KNOWN_FLAKY", "").split(os.pathsep) if p]
BUILD = os.path.join(os.environ.get("TMPDIR", "/tmp"), "moo-step-verify")


def log(out, name, command, env=None):
    path = os.path.join(out, name + ".log")
    with open(path, "w", encoding="utf-8") as handle:
        code = subprocess.call(command, stdout=handle, stderr=subprocess.STDOUT, cwd=PACKAGE, env=env)
    return code, path


def archive(revision, directory):
    os.makedirs(directory, exist_ok=True)
    root = subprocess.check_output(["git", "rev-parse", "--show-toplevel"], cwd=PACKAGE, universal_newlines=True).strip()
    name = os.path.relpath(PACKAGE, root)
    tar = subprocess.Popen(["git", "archive", revision, name], stdout=subprocess.PIPE, cwd=root)
    untar = subprocess.Popen(["tar", "-x", "-C", directory], stdin=tar.stdout)
    tar.stdout.close()
    if untar.wait() != 0 or tar.wait() != 0:
        raise RuntimeError("git archive %s failed" % revision)
    return os.path.join(directory, "pkgs", "mac-overflow-overview")


def kit_excludes():
    return [layout.CLI, layout.TESTS] + [directory for _name, directory in sorted(layout.plugins(PACKAGE).items())]


def sil(out, before, moves, fileids):
    import importlib.util
    spec = importlib.util.spec_from_file_location("sil_proof", os.path.join(TOOLS, "sil-proof.py"))
    sil_proof = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(sil_proof)
    scratch = os.path.join(out, "sil")
    os.makedirs(scratch, exist_ok=True)
    tree = archive(before, os.path.join(scratch, "before"))
    identical, report = sil_proof.prove(tree, PACKAGE, scratch, "OverflowKit", [layout.SOURCES], kit_excludes(),
                                        "arm64-apple-macos14.0", moves, fileids)
    sil.tree = tree
    return identical, "SIL: " + "; ".join(report)


def build(out):
    code, path = log(out, "build", ["swift", "build", "-c", "debug", "--package-path", PACKAGE, "--scratch-path", BUILD])
    binary = os.path.join(BUILD, "debug", "mac-overflow-overview")
    if code != 0 or not os.path.exists(binary):
        return False, "build failed (exit %d), see %s" % (code, path)
    return True, "build: %s" % binary


def selftest(out, binary, runs, known_flaky):
    directory = os.path.join(out, "selftest")
    code, path = log(out, "selftest", [sys.executable, os.path.join(TOOLS, "selftest-stability.py"), "--binary", binary,
                                       "--runs", str(runs), "--out", directory])
    if code != 0:
        return False, "self-test tool failed, see %s" % path
    failed = set()
    with open(os.path.join(directory, "selftest-checks.tsv"), encoding="utf-8") as handle:
        for line in handle.read().splitlines()[1:]:
            cells = line.split("\t")
            failed.add((cells[2], cells[1]))
    known = set()
    for path in known_flaky:
        with open(path, encoding="utf-8") as handle:
            for line in handle.read().splitlines()[1:]:
                cells = line.split("\t")
                known.add((cells[2], cells[1]))
    outside = sorted(failed - known)
    return not outside, "self-test: %d runs, %d failing checks, %d outside the known flaky set" % (
        runs, len(failed), len(outside)) + ("" if not outside else " e.g. %s" % outside[:3])


def xref(out, package=None, name="xref", skip=()):
    directory = os.path.join(out, name)
    command = [sys.executable, os.path.join(TOOLS, "xref.py"), "--out", directory]
    if package:
        command += ["--package", package]
    if skip:
        command += ["--skip"] + list(skip)
    code, path = log(out, name, command)
    if code != 0:
        return False, None, "xref failed, see %s" % path
    with open(os.path.join(directory, "xref-summary.txt"), encoding="utf-8") as handle:
        summary = [line for line in handle.read().splitlines() if line.startswith(("file edges", "cross-directory"))]
    return True, directory, "xref: " + "; ".join(summary)


def predict(out, previous, moves, symbols, measured, expects=()):
    target = os.path.join(out, "xref-whatif-prediction.txt")
    command = [sys.executable, os.path.join(TOOLS, "xref-whatif.py"), "--xref", previous, "--out", target]
    for move in moves:
        command += ["--move", move]
    for symbol in symbols:
        command += ["--move-symbol", symbol]
    code, path = log(out, "xref-whatif", command)
    if code != 0:
        return False, "prediction failed, see %s" % path
    command = [sys.executable, os.path.join(TOOLS, "xref-whatif.py"), "--compare", target,
               os.path.join(measured, "xref-dir-matrix.txt")]
    for cell in expects:
        command += ["--expect", cell]
    code, path = log(out, "xref-whatif-compare", command)
    with open(path, encoding="utf-8") as handle:
        last = handle.read().strip().splitlines()[-1]
    return code == 0, "prediction vs measured: " + last


def main():
    parser = argparse.ArgumentParser(usage=USAGE)
    parser.add_argument("--out", required=True)
    parser.add_argument("--before", default="HEAD")
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--no-sil", action="store_true")
    parser.add_argument("--sil-move", action="append", default=[])
    parser.add_argument("--sil-fileid", action="append", default=[])
    parser.add_argument("--predict-from", help="xref directory of the previous step; default: an xref run on --before")
    parser.add_argument("--xref-skip", action="append", default=[], metavar="DIR",
                        help="directory whose files xref.py keeps closed (see its --skip)")
    parser.add_argument("--move", action="append", default=[])
    parser.add_argument("--move-symbol", action="append", default=[])
    parser.add_argument("--expect-cell", action="append", default=[], metavar="FROM TO=VALUE",
                        help="a differing matrix cell that the interface change explains (see xref-whatif.py --expect)")
    args = parser.parse_args()
    os.makedirs(args.out, exist_ok=True)
    env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")
    checks = []
    if not args.no_sil:
        try:
            ok, text = sil(args.out, args.before, dict(m.rsplit("=", 1) for m in args.sil_move),
                           [tuple(m.rsplit("=", 1)) for m in args.sil_fileid])
        except Exception as error:
            ok, text = False, "SIL: could not run: %s" % error
        checks.append((ok, text))
        if not ok:
            print(text)
            return 2 if "could not run" in text else 1
    ok, text = build(args.out)
    checks.append((ok, text))
    if ok:
        ok, text = selftest(args.out, os.path.join(BUILD, "debug", "mac-overflow-overview"), args.runs, KNOWN_FLAKY)
        checks.append((ok, text))
    if ok:
        ok, measured, text = xref(args.out, skip=args.xref_skip)
        checks.append((ok, text))
    if ok:
        previous = args.predict_from
        if not previous:
            tree = getattr(sil, "tree", None)
            try:
                tree = tree or archive(args.before, os.path.join(args.out, "before"))
            except Exception as error:
                ok, text = False, "xref of --before could not run: %s" % error
            if ok:
                ok, previous, text = xref(args.out, tree, "xref-before", args.xref_skip)
                checks.append((ok, text))
        if ok:
            ok, text = predict(args.out, previous, args.move, args.move_symbol, measured, args.expect_cell)
            checks.append((ok, text))
    for ok, text in checks:
        print(("PASS " if ok else "FAIL ") + text)
    return 0 if all(ok for ok, _ in checks) else 1


if __name__ == "__main__":
    sys.exit(main())
