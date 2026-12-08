#!/usr/bin/env python3
import argparse
import bisect
import os
import re
import sys
import tempfile

USAGE = """trace-census.py: count and time every kind of trace event, the daemon's live lines apart from the bench's

A trace line is `[wm-trace] <time> <verb> <key>=<value> ...`, where time is
seconds on the daemon's clock. A kind is the verb, the word after it when that
word is a name rather than a `key=value` pair, and the key of the word after
that when the key qualifies the event instead of identifying it: `ring tick
target=64007 fast=1` is the kind `ring tick target` and `scan diff listed=252
...` is `scan diff listed`, while `focus apply id=59534 ...` stays `focus apply`
and `classify id=16485 ...` stays `classify`. QUALIFIERS holds the qualifying
keys.

The daemon and a bench run write into one trace file. A bench line names
owner=Bench fixture, and a bench run floods the file for as long as it runs, so
a bench line takes every line within BENCH_RADIUS seconds of trace time on
either side with it. Lines inside any such window are the bench set, every
other line is the live set, and the two sets cover every line. Each set is
summarized on its own: only the live set describes the daemon's own work, and
only numbers from it may be compared with a later generation.

For every kind the tool prints the count of lines, the count of durations, and
the p50, p90, p99, max and sum of the line's duration, read from its first
`=<number>ms` field. A duration carries its `=`, so a bare `<number>ms` is not
read and a kind that writes one reports 0 durations.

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
    python3 tools/trace-census.py --self-test

    --rates 'pan model,ring tick,ring query,ring redraw'
    --gaps 'scan diff,verify probe,catalog scan'
"""

LINE = re.compile(r"^\[wm-trace\] ([\d.]+) (.*)$")
DURATION = re.compile(r"=(\d+(?:\.\d+)?)ms")
BENCH = "owner=Bench fixture"
BENCH_RADIUS = 30.0
QUALIFIERS = ("target", "listed")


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
    m = DURATION.search(msg)
    return float(m.group(1)) if m else None


def percentile(values, p):
    if not values:
        return None
    return values[min(len(values) - 1, int(p * len(values)))]


def times_of(paths):
    events = []
    lines = 0
    for path in paths:
        with open(path, "rb") as handle:
            for raw in handle.read().decode(errors="replace").splitlines():
                m = LINE.match(raw)
                if not m:
                    continue
                lines += 1
                events.append((float(m.group(1)), m.group(2)))
    events.sort(key=lambda event: event[0])
    return lines, events


def within(bench_at, ts, radius):
    i = bisect.bisect_left(bench_at, ts - radius)
    return i < len(bench_at) and bench_at[i] <= ts + radius


def split_bench(events):
    bench_at = sorted(ts for ts, msg in events if BENCH in msg)
    live, bench = [], []
    for ts, msg in events:
        inside = BENCH in msg or within(bench_at, ts, BENCH_RADIUS)
        (bench if inside else live).append((ts, msg))
    return live, bench


def matches(kind, name):
    return kind == name or kind.startswith(name + " ")


def summarize(stream):
    table = {}
    for ts, msg in stream:
        entry = table.setdefault(kind_of(msg), {"count": 0, "ms": []})
        entry["count"] += 1
        ms = duration_of(msg)
        if ms is not None:
            entry["ms"].append(ms)
    out = {}
    for kind, entry in table.items():
        ms = sorted(entry["ms"])
        out[kind] = {
            "count": entry["count"],
            "n": len(ms),
            "p50": percentile(ms, 0.50),
            "p90": percentile(ms, 0.90),
            "p99": percentile(ms, 0.99),
            "max": percentile(ms, 1.0),
            "sum": round(sum(ms), 3),
        }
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


def analyze(paths, rates=(), gaps=()):
    lines, events = times_of(paths)
    live, bench = split_bench(events)
    result = {
        "files": list(paths),
        "lines": lines,
        "bench_lines": sum(1 for _ts, msg in events if BENCH in msg),
        "window_removed": len(bench),
        "live_lines": len(live),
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


def render(result):
    out = []
    add = out.append
    add("trace census")
    add("  %-16s %d" % ("files", len(result["files"])))
    for path in result["files"]:
        add("  %-16s %s" % ("", path))
    add("  %-16s %d" % ("trace lines", result["lines"]))
    add("  %-16s %d" % ("bench lines", result["bench_lines"]))
    add("  %-16s %d" % ("window removed", result["window_removed"]))
    add("  %-16s %d" % ("live lines", result["live_lines"]))
    for title, table in (("live kinds", result["live_kinds"]), ("bench kinds", result["bench_kinds"])):
        add("")
        add(title)
        add("  %-26s %7s %5s %8s %8s %8s %8s %10s"
            % ("kind", "count", "dur", "p50", "p90", "p99", "max", "sum_ms"))
        for kind in sorted(table, key=lambda name: (-table[name]["count"], name)):
            row = table[kind]
            add("  %-26s %7d %5d %8s %8s %8s %8s %10s"
                % (kind, row["count"], row["n"], cell(row["p50"]), cell(row["p90"]),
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
    "[wm-trace] 1020.000 window restored id=1 owner=Bench fixture",
    "[wm-trace] 1025.000 pan model dir=1 steps=1 isolated=true pending=false elapsed=9.9ms",
    "[wm-trace] 1055.000 pan model dir=-1 steps=1 isolated=true pending=false elapsed=0.6ms",
]


def self_test():
    with tempfile.TemporaryDirectory(prefix="trace-census-probe-") as scratch:
        path = os.path.join(scratch, "trace.log")
        with open(path, "w", encoding="utf-8") as handle:
            handle.write("\n".join(FIXTURE) + "\n")
        result = analyze([path], rates=["ring tick", "scan diff"], gaps=["scan diff", "ring tick"])
        live, bench = result["live_kinds"], result["bench_kinds"]
        text = "\n".join(render(result))
        checks = []

        def check(name, got, want):
            checks.append((name, got == want, "got %r, want %r" % (got, want)))

        check("a kind is the verb and the word after it", kind_of("catalog scan "), "catalog scan")
        check("a qualifying key joins the kind",
              [kind_of("ring tick target=64007 fast=1"), kind_of("scan diff listed=252 added=0")],
              ["ring tick target", "scan diff listed"])
        check("an identifying key stays out of the kind",
              [kind_of("focus apply id=59534 pid=78229"), kind_of("classify id=16485 owner=kitty"),
               kind_of("window restored id=1 owner=X")],
              ["focus apply", "classify", "window restored"])
        check("a word that follows the verb is part of the kind", kind_of("drag arm+preview id=7"),
              "drag arm+preview")
        check("the duration is the first =<number>ms field",
              [duration_of("scan diff listed=252 total=4.2ms"), duration_of("verify probe windows=10 0.5ms")],
              [4.2, None])
        check("every trace line is counted and a line that is not one is skipped", result["lines"], 9)
        check("a bench line takes the lines within the radius on both sides",
              (result["bench_lines"], result["window_removed"], result["live_lines"]), (1, 2, 7))
        check("a line outside the radius stays live", live["pan model"]["count"], 1)
        check("the live set holds no bench line", bench["pan model"]["sum"], 9.9)
        check("a kind without a duration prints 0 as its duration count",
              (live["ring tick target"]["count"], live["ring tick target"]["n"]), (1, 0))
        check("a bare <number>ms is not a duration", live["verify probe"]["n"], 0)
        check("the live kinds are the daemon's own lines", sorted(live),
              ["focus apply", "pan model", "ring tick target", "scan diff listed", "verify probe"])
        check("p50, p90, p99, max and sum cover the durations of a kind",
              [live["scan diff listed"][key] for key in ("n", "p50", "p90", "p99", "max", "sum")],
              [3, 4.0, 8.0, 8.0, 8.0, 14.0])
        check("the count is the lines of the kind, not its durations", live["scan diff listed"]["count"], 3)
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
        failed = [(name, detail) for name, ok, detail in checks if not ok]
        for name, detail in failed:
            print("SELF-TEST FAILED: %s: %s" % (name, detail))
        if failed:
            return 1
        print("SELF-TEST PASSED: %d checks; a kind carries a qualifying key and not an identifying one or a "
              "value, the "
              "duration is the first =<number>ms field and a bare <number>ms is not one, a bench line takes "
              "the lines within 30 seconds on both sides and leaves the rest live, a kind without a duration "
              "reports 0 durations, p50 p90 p99 max and sum cover a kind's durations, a rate counts the "
              "seconds that hold the kind and their busiest one and a name covers the kinds it prefixes, "
              "a gap is the time between consecutive events, and the report keeps the live set apart from "
              "the bench set" % len(checks))
        return 0


def names(text):
    return [name.strip() for name in text.split(",") if name.strip()]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("paths", nargs="*")
    ap.add_argument("--rates", default="")
    ap.add_argument("--gaps", default="")
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args()
    if args.self_test:
        return self_test()
    if not args.paths:
        print(USAGE, file=sys.stderr)
        return 2
    try:
        result = analyze(args.paths, names(args.rates), names(args.gaps))
    except OSError as error:
        print("trace-census: %s" % error, file=sys.stderr)
        return 2
    print("\n".join(render(result)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
