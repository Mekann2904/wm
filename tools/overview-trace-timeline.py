#!/usr/bin/env python3
"""First-frame ramp of overview opens, read from the daemon's trace log.

With `trace.enabled` in place, `DarwinPictures` logs one `capture stream` line per
stream it creates, one `capture image` line per window whose image it asked for
before the streams started, and one `capture frame` line per window and surface
size, so once per open unless a window is resized. This groups the stream and frame
lines into opens and shows how long the last window's first frame took to arrive,
which is what the reveal gate waits for.

    python3 tools/overview-trace-timeline.py [TRACE_DIR] [--from CFATIME]

TRACE_DIR defaults to the daemon's live directory. Without --from every open in
trace.log, trace.log.1 and trace.log.2 is listed, oldest first."""
from __future__ import annotations

import argparse
import os
import re
import statistics

LINE = re.compile(r"\[wm-trace\] (\d+\.\d+) (capture (?:stream|frame)) id=(\d+)")
MARKS = (100, 200, 300, 500, 750)
SESSION_GAP = 3.0


def sessions(directory, start):
    events = []
    for name in ("trace.log.2", "trace.log.1", "trace.log"):
        path = os.path.join(directory, name)
        if not os.path.exists(path):
            continue
        with open(path, errors="replace") as handle:
            for line in handle:
                match = LINE.match(line)
                if match and float(match.group(1)) >= start:
                    events.append((float(match.group(1)), match.group(2).split()[1], int(match.group(3))))
    events.sort()
    groups = []
    for stamp, kind, window in events:
        if groups and stamp - groups[-1]["last"] < SESSION_GAP:
            group = groups[-1]
        else:
            group = {"streams": [], "frames": {}, "last": stamp}
            groups.append(group)
        group["last"] = stamp
        if kind == "stream":
            group["streams"].append((stamp, window))
        else:
            group["frames"].setdefault(window, stamp)
    return groups


def main():
    home = os.path.expanduser("~")
    parser = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    parser.add_argument("directory", nargs="?", default=home + "/Library/Application Support/mac-overflow-overview")
    parser.add_argument("--from", dest="start", type=float, default=0.0, help="first CFAbsoluteTime to consider")
    args = parser.parse_args()

    gaps, concordance, rows = [], [], []
    for group in sessions(args.directory, args.start):
        if not group["streams"]:
            continue
        origin = group["streams"][0][0]
        wanted = [window for stamp, window in group["streams"] if stamp - origin < 0.5]
        order = {window: index for index, (_, window) in enumerate(group["streams"])}
        arrived = sorted((stamp, window) for window, stamp in group["frames"].items()
                         if window in order and stamp >= origin - 0.01)
        times = [(stamp - origin) * 1000 for stamp, _ in arrived]
        gaps += [later - earlier for earlier, later in zip(times, times[1:])]
        ranks = [order[window] for _, window in arrived]
        pairs = len(ranks) * (len(ranks) - 1) // 2
        inversions = sum(1 for i in range(len(ranks)) for j in range(i + 1, len(ranks)) if ranks[i] > ranks[j])
        if pairs:
            concordance.append(1.0 - inversions / pairs)
        by = [sum(1 for t in times if t <= mark) for mark in MARKS]
        rows.append((len(wanted), (group["streams"][len(wanted) - 1][0] - origin) * 1000, times, by))
        print("wanted=%2d streams=%5.0fms first_frame=%6s last_first_frame=%7s in_by=%s missing=%d" % (
            len(wanted), rows[-1][1],
            "%.0fms" % times[0] if times else "never", "%.0fms" % times[-1] if times else "never",
            " ".join("%d:%d" % (mark, count) for mark, count in zip(MARKS, by)), len(wanted) - len(arrived)))
    if not rows:
        print("no opens in %s from %s" % (args.directory, args.start or "the beginning"))
        return 1
    last = [times[-1] for _, _, times, _ in rows if times]
    print("opens=%d wanted median=%d" % (len(rows), statistics.median([row[0] for row in rows])))
    print("last first frame after the first stream: median %.0fms max %.0fms" % (statistics.median(last), max(last)))
    print("gap between first frames: median %.0fms p90 %.0fms (n=%d)" % (
        statistics.median(gaps), sorted(gaps)[int(len(gaps) * 0.9)], len(gaps)))
    print("first frames arrive in stream order: %.2f (1.0 is exact)" % statistics.median(concordance))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
