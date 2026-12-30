import importlib.util
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch


script = Path(__file__).resolve().parents[1] / "tools" / "mutation-score.py"
spec = importlib.util.spec_from_file_location("mutation_score", script)
score = importlib.util.module_from_spec(spec)
spec.loader.exec_module(score)


class MutationScoreTests(unittest.TestCase):
    def test_existing_work_is_not_removed(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp) / "work"
            work.mkdir()
            marker = work / "in-use"
            marker.write_text("another run")
            with self.assertRaisesRegex(SystemExit, "not empty"):
                score.copy_package(work, Path(tmp))
            self.assertEqual(marker.read_text(), "another run")

    def test_source_edits_during_baseline_do_not_change_mutants(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "package"
            work = Path(tmp) / "work"
            name = "Sources/Test.swift"
            source = root / name
            source.parent.mkdir(parents=True)
            original = "a == b\nc != d\n"
            source.write_text(original)
            builds = []

            def build(directory, timeout):
                builds.append((directory / name).read_text())
                source.write_text("changed during the run\n")
                return True, 0, ""

            with patch.object(score, "build", build), patch.object(score, "bin_path", return_value=work), \
                    patch.object(score, "executable", return_value="probe"), \
                    patch.object(score, "run", return_value=(0, 0, set(), True)):
                score.measure(root, work, [name], 1, 0, True, 1, 1, set(), 30, Path(tmp) / "out")

            self.assertEqual(builds, [original, original, "a != b\nc != d\n", "a == b\nc == d\n"])
            self.assertEqual((work / name).read_text(), original)
            self.assertEqual(source.read_text(), "changed during the run\n")


if __name__ == "__main__":
    unittest.main()
