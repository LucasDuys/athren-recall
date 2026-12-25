"""Scripts/upgrades.sh with a made-up store on this Mac and a made-up updater. Run: python3 -B Tests/test_upgrades.py"""
import functools
import hashlib
import http.server
import json
import os
from pathlib import Path
import shutil
import subprocess as sp
import tempfile
import threading
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP, EXE = "Athren Recall.app", "Contents/MacOS/Recall"
# Stands in for the updater program: writes down which app it was given, and fails for the one in $BROKEN.
VERIFY = """#!/bin/bash
n=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$1/Contents/Info.plist")
echo "$n $(shasum -a 256 "$1/Contents/MacOS/Recall" | cut -c1-8)" >> "$HOME/tried"
[[ "$n" != "${BROKEN:-}" ]] || { echo "failed: signer"; exit 1; }
"""
# And for the compiler that would build it.
XCRUN = '#!/bin/bash\ncp "$HOME/bin/verify" "${*: -1}"\n'


class Quiet(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


class Upgrades(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.repo, self.home, self.store = (Path(self.tmp.name, n) for n in ("repo", "home", "store"))
        for folder in (self.repo / "Scripts", self.repo / "App", self.repo / ".work/cargo/bin", self.home / "bin", self.store):
            folder.mkdir(parents=True)
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Quiet, directory=str(self.store)))
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        for name in ("env.sh", "upgrades.sh"):
            shutil.copy(ROOT / "Scripts" / name, self.repo / "Scripts")
        for path, text in ((self.repo / ".work/cargo/bin/cargo", "#!/bin/bash\n"), (self.home / "bin/xcrun", XCRUN), (self.home / "bin/verify", VERIFY)):
            path.write_text(text)
            path.chmod(0o700)
        self.plist(self.repo / "App/Info.plist", RecallReleases=f"http://127.0.0.1:{self.server.server_port}")
        self.cache = self.home / ".cache/recall-builds"
        self.zip(61, self.repo / "dist")
        shutil.move(self.repo / "dist/Athren-Recall-61.zip", self.repo / "dist/Athren-Recall.zip")
        for n in (*range(51, 57), 60):  # Never public, and not yet: put there by hand.
            self.app(n, self.cache / str(n))
        for n in (57, 58, 59):
            self.zip(n, self.store)
        self.publish(59)

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.tmp.cleanup()

    def plist(self, path, **keys):
        path.write_text('<?xml version="1.0"?><plist version="1.0"><dict>'
                        + "".join(f"<key>{k}</key><string>{v}</string>" for k, v in keys.items()) + "</dict></plist>")

    def app(self, n, folder, extra=""):
        (folder / APP / "Contents/MacOS").mkdir(parents=True)
        self.plist(folder / APP / "Contents/Info.plist", CFBundleVersion=n, CFBundleIdentifier="test.upgrades", CFBundleExecutable="Recall", Extra=extra)
        shutil.copy("/usr/bin/true", folder / APP / EXE)
        sp.run(["codesign", "-f", "-s", "-", folder / APP], check=True, stderr=sp.DEVNULL)

    def zip(self, n, folder, extra=""):
        shutil.rmtree(folder / APP, ignore_errors=True)
        self.app(n, folder, extra)
        (folder / f"Athren-Recall-{n}.zip").unlink(missing_ok=True)
        sp.run(["ditto", "-c", "-k", "--keepParent", folder / APP, folder / f"Athren-Recall-{n}.zip"], check=True)

    def publish(self, n):
        digest = hashlib.sha256((self.store / f"Athren-Recall-{n}.zip").read_bytes()).hexdigest()
        (self.store / "latest.json").write_text(json.dumps(dict(build=n, url="", sha256=digest)))

    def run_it(self, **env):
        (self.home / "tried").unlink(missing_ok=True)
        env = dict(os.environ, HOME=str(self.home), PATH=f"{self.home}/bin:{os.environ['PATH']}", **env)
        done = sp.run([self.repo / "Scripts/upgrades.sh", "61"], env=env, stdout=sp.PIPE, stderr=sp.STDOUT, text=True)
        tried = (self.home / "tried").read_text().split("\n")[:-1] if (self.home / "tried").exists() else []
        return done.returncode, done.stdout.strip().splitlines()[-1], tried

    def test_every_public_build_is_updated(self):
        code, last, tried = self.run_it()
        self.assertEqual((code, last), (0, "updates to 61 from 51 52 53 54 55 56 57 58 59 60 · not public yet: 60"))
        self.assertEqual([t.split()[0] for t in tried], [str(n) for n in range(51, 61)])

    def test_a_missing_build_is_not_run_and_no_pass(self):
        for n in ("54", "60"):  # 60 is not public here, and has to be there all the same: it is older than 61.
            (self.cache / n).rename(self.home / n)
            code, last, tried = self.run_it()
            self.assertEqual((code, tried), (75, []))
            self.assertIn(f"build {n} is not in", last)
            (self.home / n).rename(self.cache / n)

    def test_no_network_is_not_run(self):
        self.server.shutdown()
        self.server.server_close()
        self.assertEqual(self.run_it()[0], 75)

    def test_one_failed_update_fails(self):
        code, last, tried = self.run_it(BROKEN="58")
        self.assertEqual((code, last, len(tried)), (1, "updates to 61 failed from 58", 10))

    def test_the_newest_is_the_public_one_also_when_another_was_put_there(self):
        by_hand = hashlib.sha256((self.cache / "60" / APP / EXE).read_bytes()).hexdigest()[:8]
        self.assertIn(f"60 {by_hand}", self.run_it()[2])  # Not public yet: the one that is there.
        self.zip(60, self.store, extra="public")
        self.publish(60)
        code, last, tried = self.run_it()
        self.assertEqual((code, last), (0, "updates to 61 from 51 52 53 54 55 56 57 58 59 60"))
        self.assertNotIn(f"60 {by_hand}", tried)
        self.assertEqual((self.cache / "60/zip.sha256").read_text().strip(), json.loads((self.store / "latest.json").read_text())["sha256"])


if __name__ == "__main__":
    unittest.main()
