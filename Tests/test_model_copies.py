"""Scripts/env.sh leaves one compiled copy of the ranking model per test program, and none of the app's is touched.
Run: python3 -B Tests/test_model_copies.py"""
import os
from pathlib import Path
import shutil
import subprocess as sp
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
A, B, C = ("ABC"[i] * 64 for i in range(3))


class Copies(unittest.TestCase):
    def left(self, before, run, code=0):
        """The copies that are there after a script that sources env.sh made `run`, given `before`."""
        with tempfile.TemporaryDirectory() as tmp:
            repo, home = Path(tmp, "repo"), Path(tmp, "home")
            (repo / "Scripts").mkdir(parents=True), (repo / "App").mkdir(), (repo / ".work/cargo/bin").mkdir(parents=True)
            shutil.copy(ROOT / "Scripts/env.sh", repo / "Scripts")
            (repo / ".work/cargo/bin/cargo").write_text("#!/bin/bash\n")
            (repo / ".work/cargo/bin/cargo").chmod(0o700)
            caches = home / "Library/Caches"
            caches.mkdir(parents=True)
            def folder(name, key):
                return caches / name / "com.apple.e5rt.e5bundlecache/25F71" / key
            for name, key in before:
                folder(name, key).mkdir(parents=True)
            (repo / "Scripts/run.sh").write_text('#!/bin/bash\nsource "$(dirname "$0")/env.sh"\n'
                                                 + "".join(f"mkdir -p '{folder(n, k)}'\n" for n, k in run) + f"exit {code}\n")
            done = sp.run(["bash", repo / "Scripts/run.sh"], env=dict(os.environ, HOME=str(home)), stdout=sp.PIPE, stderr=sp.STDOUT, text=True)
            self.assertEqual((done.returncode, done.stdout), (code, ""))
            return {(p.parts[-4], p.name) for p in caches.glob("*/com.apple.e5rt.e5bundlecache/*/*")}

    def test_a_new_copy_replaces_the_older_ones_of_the_same_program(self):
        others = [("test-ui", A), ("RecallRank", A), ("nl.athren.recall", A), ("test-app-old", A)]
        self.assertEqual(self.left([("test-app", A), ("test-app", B)] + others, [("test-app", C), ("RecallRank", C)]),
                         {("test-app", C), ("RecallRank", C), *others})

    def test_nothing_goes_when_nothing_was_compiled(self):
        self.assertEqual(self.left([("test-app", A), ("test-app", B), ("test-model-store", A)], []), {("test-app", A), ("test-app", B), ("test-model-store", A)})

    def test_the_model_store_check_leaves_none(self):
        self.assertEqual(self.left([("test-model-store", A)], [("test-model-store", B)]), set())

    def test_also_after_a_failed_check_which_stays_failed(self):
        self.assertEqual(self.left([("describe", A)], [("describe", B)], code=3), {("describe", B)})


if __name__ == "__main__":
    unittest.main()
