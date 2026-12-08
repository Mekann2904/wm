#!/usr/bin/env python3
import argparse
import bisect
import contextlib
import io
import os
import re
import sys
import tempfile

USAGE = """trace-census.py: count and time every kind of trace event, the daemon's live lines apart from the bench's

A trace line is `[wm-trace] <time> <verb> <key>=<value> ...`, where time is
seconds on the daemon's clock. A kind is the verb, the word after it when that
word is a name rather than a `key=value` pair, and then the key of the third
word when that key is in QUALIFIERS. The rule is positional: only the third
word can qualify a kind, so `ring tick target=64007 fast=1` is `ring tick
target` while `ring tick fast=1 target=64007` is `ring tick`.

The daemon and a bench run write into one trace file. A bench line names
owner=Bench fixture, and a bench run floods the file for as long as it runs, so
a bench line takes every line within BENCH_RADIUS seconds of trace time on
either side with it. Lines inside any such window are the bench set, every
other line is the live set, and the two sets cover every line. The window is
computed per trace file, never across files, so the bench lines of one
generation cannot delete another generation's live lines. Each set is
summarized on its own: only the live set describes the daemon's own work, and
only numbers from it may be compared with a later generation.

For every kind the tool prints the count of lines, the count of lines that
carry a duration, and the p50, p90, p99, max and sum of the line's duration:
its first duration token, either `=<number>ms` or a bare `<number>ms`, so
`write ok ... 4.0ms` and `verify probe windows=10 0.5ms` are read as well as
`scan diff ... total=4.2ms`. The default column is named `first duration`,
because a line can carry several: `focus apply` writes `activate=`, `raise=`
and `write=`, and its first token is `raise=` on a line whose `activate=skip`
is not a duration, so the default column blends the three. --fields names a
field per column and splits a kind: `--fields 'write=,raise=,activate='`
prints, for every kind that carries one of them, the count of lines that
mention the field and the percentiles of its numeric value, beside the same
numbers for the first duration.

A line whose timestamp does not parse, or that is not a trace line, is counted
and skipped, and the count and the first such line are printed. An input that
holds no trace line ends the run with status 2, and so does a bench marker
without a timestamp, because a marker the tool cannot place would leave its
bench lines live.

--rates names kinds whose count per active second is printed: active seconds
are the seconds of trace time that hold at least one event of the kind, the
average is the count over those seconds and the maximum is the count of the
busiest one. --gaps names kinds whose p10, p50 and p90 of the gap between
consecutive events, in milliseconds, are printed. A name matches a kind exactly
or as the prefix of a longer kind, so `ring tick` covers every `ring tick
target=<id>`.

Percentiles use the trace-stats.py order statistic, the sorted value at
floor(p * n) capped at the last, because the awk of macOS has no asort.

    python3 tools/trace-census.py TRACE [TRACE ...] [--rates 'a,b'] [--gaps 'a,b']
        [--fields 'write=,raise=,activate=']
    python3 tools/trace-census.py --self-test

    --rates 'pan model,ring tick,ring query,ring redraw'
    --gaps 'scan diff,verify probe,catalog scan'
"""

LINE = re.compile(r"^\[wm-trace\] ([\d.]+) (.*)$")
DURATION = re.compile(r"=(\d+(?:\.\d+)?)ms")
BARE_DURATION = re.compile(r"(?:^|\s)(\d+(?:\.\d+)?)ms(?=\s|$)")
BENCH = "owner=Bench fixture"
ROTATION = "[wm-trace] trace rotated"
BENCH_RADIUS = 30.0
QUALIFIERS = ("target", "listed")
FIRST = "first duration"


class CensusError(Exception):
    pass


def kind_of(msg):
    words = msg.split()
    name = words[0] if words else ""
    if len(words) > 1 and "=" not in words[1]:
        name = name + " " + words[1]
        if len(words) > 2:
            key = words[2].split("=", 1)[0]
            if key in QUALIFIERS:
                name = name + " " + key
    return name


def duration_of(msg):
    matches = [m for m in (DURATION.search(msg), BARE_DURATION.search(msg)) if m]
    if not matches:
        return None
    return float(min(matches, key=lambda m: m.start(1)).group(1))


def field_match(msg, field):
    return re.search(r"(?:^|\s)%s\S*" % re.escape(field), msg)


def field_duration(msg, field):
    m = re.search(r"(?:^|\s)%s(\d+(?:\.\d+)?)ms(?=\s|$)" % re.escape(field), msg)
    return float(m.group(1)) if m else None


def percentile(values, p):
    if not values:
        return None
    return values[min(len(values) - 1, int(p * len(values)))]


def times_of(paths):
    lines = 0
    skipped = 0
    first_skipped = None
    rotations = 0
    per_file = []
    for path in paths:
        with open(path, "rb") as handle:
            text = handle.read().decode(errors="replace")
        events = []
        for number, raw in enumerate(text.splitlines(), 1):
            if not raw.strip():
                continue
            if raw.startswith(ROTATION):
                rotations += 1
                continue
            match = LINE.match(raw)
            if match:
                try:
                    ts = float(match.group(1))
                except ValueError:
                    match = None
            if not match:
                if BENCH in raw:
                    raise CensusError("bench marker without a timestamp at %s:%d" % (path, number))
                skipped += 1
                if first_skipped is None:
                    first_skipped = "%s:%d" % (path, number)
                continue
            lines += 1
            events.append((ts, match.group(2)))
        per_file.append((path, events))
    return lines, skipped, first_skipped, rotations, per_file


def within(bench_at, ts, radius):
    i = bisect.bisect_left(bench_at, ts - radius)
    return i < len(bench_at) and bench_at[i] <= ts + radius


def split_bench(per_file):
    live, bench = [], []
    for _path, events in per_file:
        bench_at = sorted(ts for ts, msg in events if BENCH in msg)
        for ts, msg in events:
            inside = BENCH in msg or within(bench_at, ts, BENCH_RADIUS)
            (bench if inside else live).append((ts, msg))
    live.sort(key=lambda event: event[0])
    bench.sort(key=lambda event: event[0])
    return live, bench


def matches(kind, name):
    return kind == name or kind.startswith(name + " ")


def stats(values, count):
    ordered = sorted(values)
    return {
        "count": count,
        "n": len(ordered),
        "p50": percentile(ordered, 0.50),
        "p90": percentile(ordered, 0.90),
        "p99": percentile(ordered, 0.99),
        "max": percentile(ordered, 1.0),
        "sum": round(sum(ordered), 3),
    }


def summarize(stream):
    table = {}
    for _ts, msg in stream:
        entry = table.setdefault(kind_of(msg), {"count": 0, "ms": []})
        entry["count"] += 1
        ms = duration_of(msg)
        if ms is not None:
            entry["ms"].append(ms)
    return {kind: stats(entry["ms"], entry["count"]) for kind, entry in table.items()}


def field_table(stream, fields):
    columns = (FIRST,) + tuple(fields)
    table = {}
    for _ts, msg in stream:
        entry = table.setdefault(kind_of(msg), {column: {"lines": 0, "ms": []} for column in columns})
        for column, slot in entry.items():
            if column == FIRST:
                ms = duration_of(msg)
                if ms is None:
                    continue
            elif not field_match(msg, column):
                continue
            else:
                ms = field_duration(msg, column)
            slot["lines"] += 1
            if ms is not None:
                slot["ms"].append(ms)
    out = {}
    for kind, entry in table.items():
        if not any(entry[field]["lines"] for field in fields):
            continue
        out[kind] = {column: stats(entry[column]["ms"], entry[column]["lines"])
                     for column in columns if entry[column]["lines"]}
    return out


def rate_of(times):
    buckets = {}
    for ts in times:
        second = int(ts)
        buckets[second] = buckets.get(second, 0) + 1
    active = len(buckets)
    return {
        "n": len(times),
        "active": active,
        "avg": round(len(times) / active, 3) if active else None,
        "max": max(buckets.values()) if buckets else None,
    }


def gaps_of(times):
    gaps = sorted(round((later - earlier) * 1000.0, 3) for earlier, later in zip(times, times[1:]))
    return {
        "n": len(gaps),
        "p10": percentile(gaps, 0.10),
        "p50": percentile(gaps, 0.50),
        "p90": percentile(gaps, 0.90),
    }


def analyze(paths, rates=(), gaps=(), fields=()):
    lines, skipped, first_skipped, rotations, per_file = times_of(paths)
    if lines == 0:
        raise CensusError("no trace lines in %s" % ", ".join(paths))
    live, bench = split_bench(per_file)
    result = {
        "files": list(paths),
        "lines": lines,
        "skipped": skipped,
        "first_skipped": first_skipped,
        "rotations": rotations,
        "bench_lines": sum(1 for _path, events in per_file for _ts, msg in events if BENCH in msg),
        "window_removed": len(bench),
        "live_lines": len(live),
        "fields": field_table(live, fields) if fields else {},
        "live_kinds": summarize(live),
        "bench_kinds": summarize(bench),
        "rates": {},
        "gaps": {},
    }
    for name in rates:
        result["rates"][name] = rate_of([ts for ts, msg in live if matches(kind_of(msg), name)])
    for name in gaps:
        result["gaps"][name] = gaps_of([ts for ts, msg in live if matches(kind_of(msg), name)])
    return result


def cell(value, spec="%.1f"):
    return "-" if value is None else spec % value


def duration_row(label, row):
    return "  %-26s %7d %14d %8s %8s %8s %8s %10s" % (
        label, row["count"], row["n"], cell(row["p50"]), cell(row["p90"]),
        cell(row["p99"]), cell(row["max"]), cell(row["sum"], "%.1f"))


def render(result):
    out = []
    add = out.append
    add("trace census")
    add("  %-16s %d" % ("files", len(result["files"])))
    for path in result["files"]:
        add("  %-16s %s" % ("", path))
    add("  %-16s %d" % ("trace lines", result["lines"]))
    add("  %-16s %d" % ("skipped lines", result["skipped"]))
    add("  %-16s %s" % ("first skipped", result["first_skipped"] or "-"))
    add("  %-16s %d" % ("rotation markers", result["rotations"]))
    add("  %-16s %d" % ("bench lines", result["bench_lines"]))
    add("  %-16s %d" % ("window removed", result["window_removed"]))
    add("  %-16s %d" % ("live lines", result["live_lines"]))
    for title, table in (("live kinds", result["live_kinds"]), ("bench kinds", result["bench_kinds"])):
        add("")
        add(title)
        add("  %-26s %7s %14s %8s %8s %8s %8s %10s"
            % ("kind", "count", FIRST, "p50", "p90", "p99", "max", "sum_ms"))
        for kind in sorted(table, key=lambda name: (-table[name]["count"], name)):
            add(duration_row(kind, table[kind]))
    if result["fields"]:
        add("")
        add("live durations by field")
        add("  %-26s %-16s %7s %5s %8s %8s %8s %8s %10s"
            % ("kind", "field", "lines", "n", "p50", "p90", "p99", "max", "sum_ms"))
        for kind in sorted(result["fields"], key=lambda name: (-result["live_kinds"][name]["count"], name)):
            for column, row in result["fields"][kind].items():
                add("  %-26s %-16s %7d %5d %8s %8s %8s %8s %10s"
                    % (kind, column, row["count"], row["n"], cell(row["p50"]), cell(row["p90"]),
                       cell(row["p99"]), cell(row["max"]), cell(row["sum"], "%.1f")))
    if result["rates"]:
        add("")
        add("live rates (count per active second)")
        add("  %-26s %7s %7s %8s %8s" % ("kind", "count", "active", "avg", "max"))
        for name, row in result["rates"].items():
            add("  %-26s %7d %7d %8s %8s"
                % (name, row["n"], row["active"], cell(row["avg"], "%.2f"), cell(row["max"], "%d")))
    if result["gaps"]:
        add("")
        add("live gaps between consecutive events (ms)")
        add("  %-26s %7s %8s %8s %8s" % ("kind", "n", "p10", "p50", "p90"))
        for name, row in result["gaps"].items():
            add("  %-26s %7d %8s %8s %8s"
                % (name, row["n"], cell(row["p10"], "%.1f"), cell(row["p50"], "%.1f"), cell(row["p90"], "%.1f")))
    return out


FIXTURE = [
    "not a trace line",
    "[wm-trace] trace rotated; previous lines are in trace.log.1",
    "[wm-trace] 900.000 ring tick target=9 fast=1",
    "[wm-trace] 901.000 scan diff listed=252 added=0 walked=0 discovered=0 total=4.0ms",
    "[wm-trace] 901.500 scan diff listed=252 added=0 walked=0 discovered=0 total=2.0ms",
    "[wm-trace] 902.000 scan diff listed=252 added=0 walked=0 discovered=0 total=8.0ms",
    "[wm-trace] 903.000 verify probe windows=10 0.5ms",
    "[wm-trace] 905.000 focus apply id=7 pid=1 owner=kitty activate=6.4ms raise=1.9ms write=28.9ms",
    "[wm-trace] 989.999 pan model dir=1 steps=1 isolated=true pending=false elapsed=9.9ms",
    "[wm-trace] 990.000 write ok id=1 owner=kitty 4.0ms",
    "[wm-trace] 1020.000 window restored id=1 owner=Bench fixture",
    "[wm-trace] 1025.000 pan model dir=1 steps=1 isolated=true pending=false elapsed=9.9ms",
    "[wm-trace] 1050.000 write busy-retry id=2 owner=kitty lane=0.02s 12.3ms",
    "[wm-trace] 1050.001 write FAILED id=3 owner=kitty 0.1ms",
    "[wm-trace] 1055.000 pan model dir=-1 steps=1 isolated=true pending=false elapsed=0.6ms",
]


def self_test():
    with tempfile.TemporaryDirectory(prefix="trace-census-probe-") as scratch:
        path = os.path.join(scratch, "trace.log")
        with open(path, "w", encoding="utf-8") as handle:
            handle.write("\n".join(FIXTURE) + "\n")
        fields = ["write=", "raise=", "activate="]
        result = analyze([path], rates=["ring tick", "scan diff"], gaps=["scan diff", "ring tick"],
                         fields=fields)
        live, bench = result["live_kinds"], result["bench_kinds"]
        text = "\n".join(render(result))
        checks = []

        def check(name, got, want):
            checks.append((name, got == want, "got %r, want %r" % (got, want)))

        def invoke(argv):
            out, err = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                code = main(argv)
            return code, out.getvalue(), err.getvalue()

        check("a kind is the verb and the word after it", kind_of("catalog scan "), "catalog scan")
        check("a qualifying key joins the kind",
              [kind_of("ring tick target=64007 fast=1"), kind_of("scan diff listed=252 added=0")],
              ["ring tick target", "scan diff listed"])
        check("the kind rule is positional, and only the third word qualifies",
              [kind_of("ring tick fast=1 target=64007"), "positional" in USAGE],
              ["ring tick", True])
        check("an identifying key stays out of the kind",
              [kind_of("focus apply id=59534 pid=78229"), kind_of("classify id=16485 owner=kitty"),
               kind_of("window restored id=1 owner=X")],
              ["focus apply", "classify", "window restored"])
        check("a word that follows the verb is part of the kind", kind_of("drag arm+preview id=7"),
              "drag arm+preview")
        check("a duration is read with its key or as a bare token",
              [duration_of("scan diff listed=252 total=4.2ms"),
               duration_of("verify probe windows=10 0.5ms"),
               duration_of("write ok id=1 owner=kitty 4.0ms")], [4.2, 0.5, 4.0])
        check("the first duration is the earliest token of the line",
              duration_of("window list slow caller=x windows=19 25.8ms total=2.0ms"), 25.8)
        check("every trace line is counted, a line that is not one is skipped, the rotation marker is not",
              [result["lines"], result["skipped"], result["rotations"], result["first_skipped"]],
              [13, 1, 1, "%s:1" % path])
        check("a bench line takes the lines within the radius on both sides",
              (result["bench_lines"], result["window_removed"], result["live_lines"]), (1, 4, 9))
        live_at = [ts for ts, _msg in split_bench(times_of([path])[4])[0]]
        bench_at = [ts for ts, _msg in split_bench(times_of([path])[4])[1]]
        check("the window includes both of its boundaries",
              [[ts in live_at for ts in (989.999, 990.0, 1050.0, 1050.001)],
               [ts in bench_at for ts in (989.999, 990.0, 1050.0, 1050.001)]],
              [[True, False, False, True], [False, True, True, False]])
        def count(table, kind):
            return table.get(kind, {}).get("count", 0)
        check("a line on each side of the window stays live",
              [count(live, "pan model"), count(bench, "pan model"),
               count(live, "write FAILED"), count(bench, "write ok")], [2, 1, 1, 1])
        check("the live set holds no bench line", bench.get("pan model", {}).get("sum", 0), 9.9)
        check("a kind without a duration prints 0 as its duration count",
              (live["ring tick target"]["count"], live["ring tick target"]["n"]), (1, 0))
        check("a bare duration reaches the kind's percentiles",
              [live["verify probe"]["n"], live["verify probe"]["p50"]], [1, 0.5])
        check("the live kinds are the daemon's own lines", sorted(live),
              ["focus apply", "pan model", "ring tick target", "scan diff listed",
               "verify probe", "write FAILED"])
        check("p50, p90, p99, max and sum cover the durations of a kind",
              [live["scan diff listed"][key] for key in ("n", "p50", "p90", "p99", "max", "sum")],
              [3, 4.0, 8.0, 8.0, 8.0, 14.0])
        check("the count is the lines of the kind, not its durations", live["scan diff listed"]["count"], 3)
        field_rows = result["fields"].get("focus apply", {})
        check("a field column reports only its own field",
              [live["focus apply"]["p50"], field_rows.get("activate=", {}).get("p50"),
               field_rows.get("raise=", {}).get("p50"),
               field_rows.get("write=", {}).get("p50")], [6.4, 6.4, 1.9, 28.9])
        check("a field column counts the lines that mention it and the values that are durations",
              [field_rows.get("activate=", {}).get("count"),
               field_rows.get("raise=", {}).get("n")], [1, 1])
        check("the default column is named first duration",
              [FIRST in text, "first duration" in text], [True, True])
        check("a rate counts the seconds that hold the kind, their average and their busiest",
              [result["rates"]["scan diff"][key] for key in ("n", "active", "avg", "max")],
              [3, 2, 1.5, 2])
        check("a rate name covers the longer kinds it prefixes", result["rates"]["ring tick"]["n"], 1)
        check("a gap is the time between consecutive events",
              [result["gaps"]["scan diff"][key] for key in ("n", "p10", "p50", "p90")],
              [2, 500.0, 500.0, 500.0])
        check("a kind with one event has no gap", result["gaps"]["ring tick"]["n"], 0)
        check("the report names the live kind and its count",
              [line.split()[:3] for line in text.splitlines() if line.strip().startswith("ring tick target")],
              [["ring", "tick", "target"]])
        check("the report keeps the two sets apart", [title for title in ("live kinds", "bench kinds") if title in text],
              ["live kinds", "bench kinds"])

        damaged = os.path.join(scratch, "damaged.log")
        with open(damaged, "w", encoding="utf-8") as handle:
            handle.write("[wm-trace] 1.2.3 ring tick target=9 fast=1\n"
                         "[wm-trace] 2.0 ring tick target=9 fast=1\n")
        hurt = analyze([damaged])
        check("a malformed timestamp is counted and skipped, never a crash",
              [hurt["lines"], hurt["skipped"], hurt["first_skipped"]], [1, 1, "%s:1" % damaged])

        empty = os.path.join(scratch, "empty.log")
        with open(empty, "w", encoding="utf-8") as handle:
            handle.write("not a trace line\n")
        code, out, err = invoke([empty])
        check("an input that matches no line exits 2 with a message",
              [code, "no trace lines in %s" % empty in err, out], [2, True, ""])

        marker = os.path.join(scratch, "marker.log")
        with open(marker, "w", encoding="utf-8") as handle:
            handle.write("[wm-trace] 1.0 ring tick target=9 fast=1\n"
                         "[wm-trace] owner=Bench fixture\n")
        try:
            analyze([marker])
            station = None
        except CensusError as error:
            station = str(error)
        code, _out, err = invoke([marker])
        check("a bench marker without a timestamp ends the run with its line",
              [station, code, "marker.log:2" in err],
              ["bench marker without a timestamp at %s:2" % marker, 2, True])

        older = os.path.join(scratch, "gen-old.log")
        newer = os.path.join(scratch, "gen-new.log")
        with open(older, "w", encoding="utf-8") as handle:
            handle.write("[wm-trace] 1000.000 window restored id=1 owner=Bench fixture\n"
                         "[wm-trace] 1010.000 focus apply id=7 pid=1 owner=kitty raise=1.0ms\n")
        with open(newer, "w", encoding="utf-8") as handle:
            handle.write("[wm-trace] 1005.000 scan diff listed=252 total=1.0ms\n")
        orders = [analyze([older, newer]), analyze([newer, older])]
        check("a bench window in one file cannot delete another file's live lines",
              [[order["live_lines"], sorted(order["live_kinds"])] for order in orders],
              [[1, ["scan diff listed"]], [1, ["scan diff listed"]]])

        failed = [(name, detail) for name, ok, detail in checks if not ok]
        for name, detail in failed:
            print("SELF-TEST FAILED: %s: %s" % (name, detail))
        if failed:
            return 1
        print("SELF-TEST PASSED: %d checks; a kind carries a qualifying key and not an identifying one or a "
              "value, the kind rule is positional, the duration is the line's first duration token with its key "
              "or bare and a field column reads only its own field, every line is counted and a damaged one is "
              "skipped with its count, an unplaceable bench marker and an input with no trace line end the run "
              "with status 2, a bench line takes the lines within 30 seconds of its own file on both sides and "
              "leaves the rest live, p50 p90 p99 max and sum cover a kind's durations, a rate counts the seconds "
              "that hold the kind and their busiest one and a name covers the kinds it prefixes, a gap is the "
              "time between consecutive events, and the report keeps the live set apart from the bench set"
              % len(checks))
        return 0


def names(text):
    return [name.strip() for name in text.split(",") if name.strip()]


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("paths", nargs="*")
    ap.add_argument("--rates", default="")
    ap.add_argument("--gaps", default="")
    ap.add_argument("--fields", default="")
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args(argv)
    if args.self_test:
        return self_test()
    if not args.paths:
        print(USAGE, file=sys.stderr)
        return 2
    try:
        result = analyze(args.paths, names(args.rates), names(args.gaps), names(args.fields))
    except (OSError, CensusError) as error:
        print("trace-census: %s" % error, file=sys.stderr)
        return 2
    print("\n".join(render(result)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
