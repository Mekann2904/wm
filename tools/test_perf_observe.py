import runpy
import unittest
from pathlib import Path

summarize = runpy.run_path(str(Path(__file__).with_name("perf-observe.py")))["summarize"]


def report(frames, command=None):
    samples = [dict(ns=i * 100_000_000, frames=f, footprint=2**20) for i, f in enumerate(frames)]
    data = dict(samples=samples, wallNS=1_000_000_000, observerCPU=0, cpuTicks=0, commandNS=command)
    return summarize(data, (0, 0, 100, 100), len(frames[0]))


class ObservationTests(unittest.TestCase):
    left = [0, 0, 50, 100]
    normal = {"1": left, "2": [50, 0, 50, 100]}
    overlap = {"1": left, "2": [45, 0, 55, 100]}

    def test_intersection_and_latency(self):
        changed = {"1": [0, 0, 40, 100], "2": [40, 0, 60, 100]}
        row = report([self.normal, self.overlap, changed, changed, changed], 50_000_000)
        self.assertEqual(row["overlap_samples"], 1)
        self.assertEqual(row["max_overlap_pt2"], 500)
        self.assertEqual(row["estimated_overlap_ms"], 100)
        self.assertEqual(row["first_change_ms"], 50)
        self.assertEqual(row["last_change_ms"], 150)

    def test_noop_unstable_and_missing_are_not_fast(self):
        for frames in ([self.normal] * 5, [self.normal] * 4 + [self.overlap],
                       [self.normal, {}] + [self.overlap] * 3):
            row = report(frames, 50_000_000)
            self.assertIsNone(row["last_change_ms"])
            self.assertIsNone(row["avg_mw"])

    def test_no_pairs_is_not_zero_overlaps(self):
        for frames in ({"1": self.left}, {"1": self.left, "2": [-99, 99, 100, 100]}):
            row = report([frames] * 3)
            self.assertIsNone(row["overlap_samples"])
            self.assertEqual(row["comparable_samples"], 0)

    def test_clips_outside_display(self):
        frames = {"1": [-50, 0, 60, 110], "2": [-50, 0, 70, 110]}
        self.assertEqual(report([frames] * 3)["max_overlap_pt2"], 1000)


if __name__ == "__main__":
    unittest.main()
