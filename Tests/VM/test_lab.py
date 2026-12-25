"""What lab.sh does to the guest before another build goes in, with a stand-in for tart. Run: python3 -B Tests/VM/test_lab.py"""
import fcntl
import json
import os
from pathlib import Path
import shutil
import subprocess as sp
import tempfile
import unittest

LAB = Path(__file__).resolve().parent / "lab.sh"
TART = """#!/bin/bash
[[ "$1" == list ]] && { echo '[{"Name":"recall-lab-stub","State":"running"}]'; exit; }
printf '%s\\n' "${*//$'\\n'/ }" >> "$HOME/calls"
case "$*" in
  *'echo cached'*) echo cached ;;
  *'2>/dev/null | cut -c1-64)" = "$1"'*) [[ -f "$HOME/same" ]] ;;
esac
"""


class Install(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = Path(self.tmp.name)
        (self.home / "bin").mkdir()
        (self.home / "bin/tart").write_text(TART)
        (self.home / "bin/tart").chmod(0o700)
        self.app = self.home / "Athren Recall.app"
        (self.app / "Contents/MacOS").mkdir(parents=True)
        (self.app / "Contents/Info.plist").write_text('<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>test.lab</string>'
                                                      '<key>CFBundleExecutable</key><string>Recall</string></dict></plist>')
        shutil.copy("/usr/bin/true", self.app / "Contents/MacOS/Recall")
        sp.run(["codesign", "-f", "-s", "-", self.app], check=True, stderr=sp.DEVNULL)

    def tearDown(self):
        self.tmp.cleanup()

    def install(self):
        env = {k: v for k, v in os.environ.items() if not k.startswith("RECALL_")}
        env.update(HOME=str(self.home), RECALL_VM="recall-lab-stub", PATH=f"{self.home}/bin:{env['PATH']}")
        done = sp.run([LAB, "install", self.app], env=env, stdout=sp.PIPE, stderr=sp.STDOUT, text=True)
        calls = (self.home / "calls").read_text().splitlines() if (self.home / "calls").exists() else []
        return done, calls

    def test_another_build_and_its_data_go_first(self):
        done, calls = self.install()
        self.assertEqual(done.returncode, 0, done.stdout)
        gone = next(i for i, c in enumerate(calls) if "pkill -x Recall" in c)
        self.assertIn("Application Support/Athren Recall", calls[gone])
        self.assertIn("security delete-generic-password", calls[gone])
        self.assertLess(gone, next(i for i, c in enumerate(calls) if 'sudo mv "$new" "$app"' in c))

    def test_the_same_build_keeps_its_data(self):
        (self.home / "same").touch()
        done, calls = self.install()
        self.assertEqual(done.returncode, 0, done.stdout)
        self.assertFalse([c for c in calls if "pkill" in c])

    def test_not_while_a_test_uses_the_guest(self):
        state = self.home / ".cache/recall-lab-stub"
        state.mkdir(parents=True)
        with open(state / "eval.lock", "a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            done, calls = self.install()
        self.assertNotEqual(done.returncode, 0)
        self.assertEqual(calls, [])


class Driver(unittest.TestCase):
    """`compile` on a made-up repository with stand-ins for the compilers. No machine: tart is not even there."""
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.repo, self.home = Path(self.tmp.name, "repo"), Path(self.tmp.name, "home")
        for folder in ("App", "Scripts", "Tests/Desktop", "Tests/VM/Terminal", "target/release", ".work/cargo/bin", ".work/rustup"):
            (self.repo / folder).mkdir(parents=True)
        (self.home / "bin").mkdir(parents=True)
        root = LAB.parents[2]
        for name in ("Tests/VM/lab.sh", "Scripts/env.sh", "Scripts/desktop.sh"):
            shutil.copy(root / name, self.repo / name)
        for name in ("App/A.swift", "Tests/Shared.swift", "Tests/VM/ReplyBox.swift", "Tests/VM/Terminal/Live.swift", "target/release/librecall.a"):
            (self.repo / name).write_text("one")
        for path, text in ((self.repo / ".work/cargo/bin/cargo", "#!/bin/bash\n"), (self.home / "bin/xcrun", """#!/bin/bash
[[ "$*" == *--version ]] && exit
echo "$*" >> "$HOME/compiled"
[[ ! -f "$HOME/broken" ]] || { echo "Live.swift:12:3: error: no such thing" >&2; exit 1; }
printf '#!/bin/bash\\n' > "${*: -1}"; chmod 700 "${*: -1}"
""")):
            path.write_text(text)
            path.chmod(0o700)

    def tearDown(self):
        self.tmp.cleanup()

    def compile(self):
        env = {k: v for k, v in os.environ.items() if not k.startswith("RECALL_")}
        env.update(HOME=str(self.home), RECALL_VM="recall-lab-stub", PATH=f"{self.home}/bin:/usr/bin:/bin:/usr/sbin:/sbin")
        (self.home / "compiled").unlink(missing_ok=True)
        done = sp.run([self.repo / "Tests/VM/lab.sh", "compile"], env=env, stdout=sp.PIPE, stderr=sp.STDOUT, text=True)
        made = (self.home / "compiled").read_text() if (self.home / "compiled").exists() else ""
        return done, "Terminal/Live.swift" in made, "ReplyBox.swift" in made

    def test_compiled_once_for_the_same_sources(self):
        done, driver, box = self.compile()
        self.assertEqual((done.returncode, driver, box), (0, True, True), done.stdout)
        self.assertIn("The lab driver compiles", done.stdout)
        self.assertEqual(self.compile()[1], False)
        (self.repo / "Tests/VM/Terminal/Live.swift").write_text("two")
        self.assertEqual(self.compile()[1], True)
        self.assertEqual(len(list((self.home / ".cache/recall-lab-stub/driver").iterdir())), 1)
        self.assertEqual(list((self.home / ".cache/recall-lab-stub").glob("terminal.*")), [])

    def test_an_error_is_an_error_every_time(self):
        (self.home / "broken").touch()
        for _ in range(2):
            done, driver, _ = self.compile()
            self.assertEqual((done.returncode != 0, driver), (True, True))
            self.assertIn("error: no such thing", done.stdout)


if __name__ == "__main__":
    unittest.main()
