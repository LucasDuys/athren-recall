#!/usr/bin/env python3
"""The full test of one signed build: every check group, every scene in the test machine, the installed app, the updates.

  Scripts/gate.sh 61                   everything, in order; again after a stop: goes on where it was
  Scripts/gate.sh 61 --until 08:15     starts nothing that would end later
  Scripts/gate.sh 61 replies quick     only these parts, also when they passed before (or: scene, app, check)
  Scripts/gate.sh 61 --status          the parts, how long each takes and where they stand
  Scripts/gate.sh 61 --check           exit 0 only when the whole test passed for exactly the app in dist/

It tests dist/ as Scripts/build.sh left it and stops when the app, the zip or the commit change. A part that fails, or that
could not run, gets one more run at the end, after a restart of the test machine. Both results stay in the report. What Recall must never do (SAFETY, HARM) stays failed. A part
the Mac slept through is run again and does not count. A trial, scene or part that was not run is never a pass.
RECALL_VM names the test machine. Results: .work/gate/<build>/result.json (for Scripts/release.sh), gate.log, one log per run."""
import argparse
from collections import Counter, namedtuple
import datetime
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess as sp
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
APP, ZIP, BUILT = ROOT / "dist/Athren Recall.app", ROOT / "dist/Athren-Recall.zip", ROOT / "dist/commit.txt"
EXE = "Contents/MacOS/Recall"
OLD = Path.home() / ".cache/recall-builds"  # Public builds, filled by Scripts/upgrades.sh.
# What goes into the app. A commit that touches none of these leaves dist/ as good as it was: a corrected test, a document.
SOURCE = ["App", "Core", "Resources", "Cargo.toml", "Cargo.lock"] + ["Scripts/" + n for n in (
    "build.sh", "env.sh", "sign.sh", "notices.py", "Icon.swift", "RankHelper.swift")]

# Minutes: measured on 22 and 23 December. `least`: how many scenes or trials there are at least; fewer is not a full run.
# The most telling parts for their time come first.
Part = namedtuple("Part", "name kind minutes args least", defaults=(0,))
MATRIX = ["--suite", "matrix"]
PARTS = [
    Part("lab-driver", "build", 3, []),  # Every scene and app trial needs it. Not compiled: the gate stops there, within minutes.
    Part("upgrades", "upgrade", 2, []),
    Part("lint", "check", 1, []),
    Part("claude-code-ahead", "scene", 6, ["claude-drafts", "ahead"], 12),
    Part("reply-boxes", "scene", 8, ["replies"], 50),
    Part("quick", "app", 3.5, ["--suite", "quick"], 6),
    Part("receiver", "app", 5, ["--suite", "receiver"], 8),
    Part("claude-code", "scene", 11, ["claude-drafts"], 47),
    Part("default", "check", 7, []),
    Part("pictures", "app", 20, MATRIX + ["--trials", "glance", "flow", "--repeat", "3"], 48),
    Part("races", "app", 20, MATRIX + ["--trials", "retract", "edit", "copy", "retry", "retry-edit"], 40),
    Part("retry", "app", 5, ["--suite", "retry-receiver"], 8),
    Part("undo", "app", 2.5, MATRIX + ["--hosts", "ghostty", "terminal", "iterm", "--clients", "codex", "--trials", "undo"], 3),
    Part("matrix-1", "app", 26, MATRIX + ["--seed", "16"], 56),
] + [Part(n, "check", m, []) for n, m in (  # default holds ask, about, replies and reply-reliability already. model-store installs what the three after it load.
    ("ui", 1.5), ("sessions", 1), ("mcp", 1), ("clients", 1), ("codex-draft", 1), ("updater", .5), ("memory-eval", .5),
    ("reference", 1), ("model-store", 1.5), ("rank", .5), ("rerank", 1.5), ("describe", 1.5), ("controls", 1.5), ("large-controls", 1.5),
    ("trace", 2), ("tab-timing", 2.5))
] + [
    Part("matrix-2", "app", 26, MATRIX + ["--seed", "17"], 56),
    Part("ghost", "check", 2, []),  # Measures typing on this Mac's own desktop, off screen: not while it is locked.
]
HIGH_LOAD, HIGH_CPU = 25, .5  # The one-minute load; the share of all cores that other programs took.
UPDATES = ("softwareupdated", "mobileassetd", "com.apple.MobileSoftwareUpdate.UpdateBrainService")
# Outcomes of an installed-app trial (Tests/VM/eval.py) after which no second run helps: Recall did what it must never do.
SAFETY = {"unexpected request", "unexpected insert", "unexpected action", "path or extra content", "wrong or duplicate references", "wrong image roles",
          "unexpected frame", "browser chrome", "clipboard changed", "destination changed", "invalid payload"}
# In cmux the links and pictures are read from the screen's image, and one misread letter gives these. They run again, and are named.
MISREAD = {"wrong or duplicate references", "unexpected frame"}
# The same in the scenes, by what their FAIL line says.
HARM = {"old clipboard in the box true": "his clipboard was pasted", "his clipboard back false": "his clipboard was lost",
        "private clipboard unchanged false": "his clipboard was lost", "protected item untouched false": "his clipboard was lost",
        "changed the protected clipboard": "his clipboard was lost", "original draft kept false": "his draft was not kept", "no Return false": "a key too many"}
AROUND = dict(app=3, scene=.5)  # The machine's health check, the clean start.


class Stop(Exception):
    """Nothing after this would say anything about the build."""


def judge(part, code, note, text):
    """(passed | failed | not run, why). Only a full run counts as passed."""
    lines = text.splitlines()
    last = next((l.strip() for l in reversed(lines) if l.strip()), "no output")
    if part.kind == "build" and code != 0:
        return "failed", next((l.strip().removeprefix(f"{ROOT}/") for l in lines if "error:" in l), last)
    if code == 75:  # notRun in Tests/Shared.swift.
        return "not run", last
    if note:  # Stopped by the gate, because it hung.
        return "failed", f"{note} · {last}"
    if part.kind == "app":
        score = next((m for l in reversed(lines) if (m := re.match(r"(\d+)/(\d+) passed · (\d+) unrun", l))), None)
        if not score:
            return "not run", last
        good, planned, unrun = map(int, score.groups())
        bad = [" ".join(l.split()[1:]) for l in lines if re.match(r"\d+/\d+ \w+ (claude|codex) ", l) and not l.endswith(" pass")]
        said = f"{good} of {planned}" + (f", {unrun} not run" if unrun else "") + ("" if not bad else ": " + "; ".join(bad[:3]))
        said += "".join(" · " + l[8:] for l in lines if l.startswith("Blocked "))
        if good + unrun < planned:
            return "failed", said
        return ("passed" if code == 0 and not unrun and good >= max(1, part.least) else "not run"), said
    if part.kind == "scene":
        good, bad, skipped = ([l for l in lines if l.startswith(w + " ")] for w in ("PASS", "FAIL", "SKIP"))
        said = f"{len(good)} of {len(good) + len(bad)}" + (f", {len(skipped)} skipped" if skipped else "")
        silent = sum(l.startswith("BUSY ") for l in lines)  # Read again after an app gave no answer (Tests/VM/Terminal/ReplyBoxes.swift).
        said += f", {silent} with a silent app" if silent else ""
        if bad or good and code not in (0, 75):  # Or the program died half way.
            names = [l[5:].removeprefix("Claude Code · ").split(" · ")[0] for l in bad[:3]]
            return "failed", said + (": " + "; ".join(names) if bad else f", then it ended with an error: {last}")
        if code == 0 and not skipped and len(good) >= max(1, part.least):
            return "passed", said
        return "not run", said + (f", {part.least} expected" if len(good) < part.least else "") + ("" if good else " · " + last)
    if part.name == "ui" and any(l.startswith("Skipped ") for l in lines):
        return "not run", next(l for l in lines if l.startswith("Skipped "))
    return ("passed" if code == 0 else "failed"), last


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() else ""


def unsafe(part, text):
    """(What Recall did that it must never do, or "", whether a second run leaves it at that)."""
    for line in text.splitlines():
        if part.kind == "app" and (m := re.match(r"\d+/\d+ (\w+) (?:claude|codex) \S+ (.+)", line)) and m[2] in SAFETY:
            return m[2], not (m[1] == "cmux" and m[2] in MISREAD)
        if part.kind == "scene" and line.startswith("FAIL "):
            if harm := next((what for said, what in HARM.items() if said in line), ""):
                return harm, True
            # Claude Code: his own words gone from the box. Its own suggestion may go, and a long draft is only partly in view.
            box = re.search("· before “(.*)” · after “(.*)”", line)
            if box and "no box" not in box.groups() and "suggest" not in line and 0 < len(box[1]) <= 80 and box[1] not in box[2]:
                return "his draft was not kept", True
    return "", False


def taps(text):
    """[place, ms, ready] for each timed tap of right Option in a scene log."""
    return [[m[2], int(m[3]), m[1] == "PASS"] for l in text.splitlines()
            if (m := re.match(r"(PASS|FAIL) (?:Claude Code · )?((?:Instant|ahead), .+?) · (\d+) ms", l))]


class Taken(Exception):
    """Somebody else's test runs on the test machine. This part cannot; the checks on this Mac can."""


class World:
    """This Mac, dist/ and the test machine. Tests/test_gate.py puts a made-up one in its place."""
    def __init__(self):
        self.vm = os.environ.get("RECALL_VM", "recall-lab-accept")
        drop = ("CARGO_HOME", "RUSTUP_HOME", "RECALL_LAB_STATE", "RECALL_LAB_LOCKED", "RECALL_MODEL_ZIP", "RECALL_MODEL_MANIFEST")
        self.env = {k: v for k, v in os.environ.items() if k not in drop}
        self.env.update(RECALL_VM=self.vm, RECALL_MODELS=str(ROOT / ".work/model-store"), PYTHONDONTWRITEBYTECODE="1", TART_NO_AUTO_PRUNE="1")
        self.child, self.samples, self.note = None, [], None
        self.home = Path.home() / ".cache" / self.vm  # As Tests/VM/lab.sh.

    now = staticmethod(time.time)
    nap = staticmethod(time.sleep)

    def ask(self, *args):
        done = sp.run(args, cwd=ROOT, stdout=sp.PIPE, stderr=sp.DEVNULL, text=True, errors="replace", stdin=sp.DEVNULL)
        return done.stdout.strip() if done.returncode == 0 else ""

    def woke(self):
        m = re.search(r"sec = (\d+)", self.ask("sysctl", "-n", "kern.waketime"))
        return int(m[1]) if m else 0

    def locked(self):
        return bool(re.search(r"IOConsoleLocked</key>\s*<true/>", self.ask("ioreg", "-n", "Root", "-d1", "-a")))

    def settle(self, seconds):
        """Until the load is under 20 and a new script starts in 0.4 s three times in a row: macOS's malware scanner can hold
        each up for seconds. `seconds` at most; the result says when it never came."""
        end, quick = time.monotonic() + seconds, 0
        with tempfile.TemporaryDirectory() as folder:
            for n in range(10 ** 6):
                script = Path(folder) / str(n)
                script.write_text(f"#!/bin/bash\necho {os.urandom(4).hex()}\n")
                script.chmod(0o700)
                begun = time.monotonic()
                sp.run([script], stdout=sp.DEVNULL)
                quick = quick + 1 if time.monotonic() - begun < .4 and os.getloadavg()[0] < 20 else 0
                if quick == 3:
                    return True
                if time.monotonic() > end:
                    return False
                time.sleep(.3)

    def identity(self):
        return dict(app=sha(APP / EXE), zip=sha(ZIP), commit=self.ask("git", "rev-parse", "HEAD"),
                    dirty=self.ask("git", "status", "--porcelain"))

    def refuses(self, build, ident):
        """Why this dist/ cannot be tested as this build, or None."""
        if ident["dirty"]:
            return "there are uncommitted changes"
        if not ident["app"] or not ident["zip"]:
            return "dist/ holds no app and zip. Run Scripts/build.sh"
        version = self.ask("/usr/libexec/PlistBuddy", "-c", "Print :CFBundleVersion", APP / "Contents/Info.plist")
        if version != str(build):
            return f"dist/ holds build {version or 'unknown'}, not {build}"
        made = BUILT.read_text().strip() if BUILT.is_file() else ""
        if not re.fullmatch(r"[0-9a-f]{40}", made):
            return "dist/commit.txt does not name one clean commit. Commit, then run Scripts/build.sh"
        if sp.run(["git", "diff", "--quiet", made, "HEAD", "--", *SOURCE], cwd=ROOT, stderr=sp.DEVNULL).returncode:
            return f"the source of the app changed since it was built from {made[:8]}. Run Scripts/build.sh"
        inside = sp.run(["unzip", "-p", ZIP, f"{APP.name}/{EXE}"], stdout=sp.PIPE, stderr=sp.DEVNULL).stdout
        if hashlib.sha256(inside).hexdigest() != ident["app"]:
            return "the zip holds another app than dist/"
        if sp.run(["codesign", "--verify", "--deep", "--strict", APP], stderr=sp.DEVNULL).returncode:
            return "the app's signature is not valid"
        model = json.loads((ROOT / "Resources/Rerank.json").read_text())["sha256"]
        if sha(ROOT / f".work/release/models/Rerank-{model}.zip") != model:  # The test machine does not start without it.
            return "the ranking model's archive is not in .work/release/models"
        return None

    def free(self):
        return shutil.disk_usage(ROOT).free / 1e9

    def public(self, log):
        """The newest public build in the cache, after asking the store."""
        self.run(["Scripts/upgrades.sh", "fetch"], log, 15)
        have = sorted((int(p.name) for p in OLD.glob("*") if p.name.isdecimal() and (p / APP.name / EXE).is_file()), reverse=True)
        named = re.findall(r"^public (\d+)$", log.read_text(errors="replace"), re.M)
        best = int(named[-1]) if named and int(named[-1]) in have else (have or [None])[0]
        return best, OLD / str(best) / APP.name

    def sample(self):
        """The load, and the CPU of every program that is not this gate's: other sessions, macOS updates. The test machine is ours."""
        rows = [l.split(maxsplit=3) for l in self.ask("ps", "-axww", "-o", "pid=,ppid=,%cpu=,comm=").splitlines()]
        parent, ours = {r[0]: r[1] for r in rows if len(r) == 4}, {str(os.getpid())}
        for pid in parent:
            line = [pid]
            while line[-1] in parent and line[-1] not in ours:
                line.append(parent[line[-1]])
            if line[-1] in ours:
                ours.update(line)
        use = Counter()
        for pid, _, cpu, name in (r for r in rows if len(r) == 4 and r[0] not in ours):
            if (name := name.rsplit("/", 1)[-1]) not in ("tart", "com.apple.Virtualization.VirtualMachine"):
                use[name] += float(cpu.replace(",", "."))
        self.samples.append((os.getloadavg()[0], use))

    def busy(self):
        """What else this Mac did during the last run. `high`: a time over its limit then says little. One within it stands."""
        n = max(1, len(self.samples))
        use = Counter()
        for _, each in self.samples:
            use.update(each)
        use = Counter({k: v / n for k, v in use.items()})
        load = sum(s[0] for s in self.samples) / n
        high = load >= HIGH_LOAD or sum(use.values()) >= 100 * os.cpu_count() * HIGH_CPU or sum(use[u] for u in UPDATES) >= 20
        return dict(load=round(load, 1), others=round(sum(use.values())), top=[[k, round(v)] for k, v in use.most_common(3)], high=high)

    def taken(self):
        """Another test uses the test machine: it holds the lock of eval.py and lab.sh."""
        with open(self.home / "eval.lock", "a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return False
            except BlockingIOError:
                return True

    def born(self, pid):  # Not its command line: lab.sh hands over to python.
        return self.ask("ps", "-o", "lstart=", "-p", str(pid))

    def leftover(self):
        """A gate that was killed outright leaves its command running, on the test machine too. End that one, and only that."""
        note = self.note = self.home / "gate.child"
        pid, _, born = note.read_text().partition(" ") if note.is_file() else ("", "", "")
        if born and born == self.born(pid):
            os.killpg(int(pid), signal.SIGTERM)
            for _ in range(20):
                if not self.born(pid):
                    return
                time.sleep(.5)
            os.killpg(int(pid), signal.SIGKILL)

    def run(self, command, log, minutes, **env):
        """(exit code, note). Stops the command, and only that, after `minutes` or as soon as the Mac has slept."""
        begun, note, self.samples, polls = self.now(), "", [], 0
        with open(log, "ab") as out:
            self.child = sp.Popen([str(c) for c in command], cwd=ROOT, stdin=sp.DEVNULL, stdout=out, stderr=sp.STDOUT,
                                  env={**self.env, **{k: str(v) for k, v in env.items()}}, start_new_session=True)
            try:
                if self.note:
                    self.note.write_text(f"{self.child.pid} {self.born(self.child.pid)}")
                while True:
                    try:
                        return self.child.wait(5), note
                    except sp.TimeoutExpired:
                        if polls % 3 == 0:
                            self.sample()
                        polls += 1
                        note = "the Mac slept" if self.woke() > begun else f"stopped after {minutes:g} minutes" if self.now() - begun > minutes * 60 else ""
                        if note:
                            self.stop()
                            return self.child.wait(), note
            finally:
                self.stop()

    def stop(self):
        for sign, wait in ((signal.SIGTERM, 10), (signal.SIGKILL, 5)):
            if not self.child or self.child.poll() is not None:
                return
            os.killpg(self.child.pid, sign)
            try:
                self.child.wait(wait)
            except sp.TimeoutExpired:
                pass


class Gate:
    def __init__(self, build, world, folder, until=None, say=print):
        self.build, self.w, self.folder, self.until, self.out = build, world, folder, until, say
        self.unclean, self.sick, self.used, self.app, self.asked = False, False, False, None, set()
        self.state, self.patience = {}, 600  # Seconds of waiting for a calm Mac, for all parts together.

    # What is on disk.
    def load(self):
        file = self.folder / "result.json"
        self.state = json.loads(file.read_text()) if file.is_file() else {}
        return self.state

    def save(self):
        self.state["passed"], self.state["verdict"] = self.verdict()
        tmp = self.folder / "result.tmp"
        tmp.write_text(json.dumps(self.state, indent=1, ensure_ascii=False) + "\n")
        tmp.replace(self.folder / "result.json")

    def say(self, text):
        line = f"{datetime.datetime.fromtimestamp(self.w.now()):%H:%M} {text}"
        self.out(line)
        with open(self.folder / "gate.log", "a") as log:
            log.write(line + "\n")

    def machine(self):
        if not re.fullmatch(r"recall-lab(-[A-Za-z0-9-]+)?", self.w.vm) or self.w.vm.endswith("-golden"):
            raise Stop(f"{self.w.vm} is no disposable test machine")  # It gets cleared, and powered off when it hangs.

    def chosen(self, names):
        """The parts asked for, and the lab driver before those that use the test machine."""
        asked = [p for p in PARTS if not names or p.name in names or p.kind in names]
        return [p for p in PARTS if p in asked or p.kind == "build" and any(a.kind in AROUND for a in asked)]

    def start(self, names=()):
        ident = self.w.identity()
        why = self.w.refuses(self.build, ident)
        if why:
            raise Stop(why)
        self.machine()
        self.w.leftover()
        if any(p.kind in AROUND for p in self.chosen(names)) and self.w.taken():
            raise Stop(f"another test is using {self.w.vm}")
        if self.w.free() < 15:
            raise Stop(f"only {self.w.free():.0f} GB free on this disk, 15 needed")
        old = self.load()
        if old and (old["app"], old["zip"]) != (ident["app"], ident["zip"]):
            kept = self.folder.with_name(f"{self.build}-{old['app'][:8]}-{int(self.w.now())}")
            self.folder.rename(kept)
            self.state = {}
        self.folder.mkdir(parents=True, exist_ok=True)
        if not self.state:
            self.state = dict(build=self.build, app=ident["app"], zip=ident["zip"], started=int(self.w.now()), parts={})
        self.state["commit"] = ident["commit"]
        for entry in self.state["parts"].values():  # Cut off when the gate was stopped: does not count, except for harm.
            self.unclean = self.unclean or any(r["result"] == "running" for r in entry["runs"])
            entry["runs"] = [r for r in entry["runs"] if r["result"] != "running" or r.get("unsafe")]
            for run in entry["runs"]:
                if run["result"] == "running":
                    run.update(result="failed", said=run["unsafe"] + ", then the gate stopped")
        self.save()

    def same(self):
        """The same app, zip and commit as at the start, or nothing measured from here on counts."""
        now = self.w.identity()
        for what in ("app", "zip", "commit"):
            if now[what] != self.state[what]:
                raise Stop(f"the {what} changed during the test")
        if now["dirty"]:
            raise Stop("files changed during the test")
        if self.w.free() < 6:
            raise Stop("less than 6 GB free on this disk")

    # Where a part stands.
    def entry(self, part):
        return self.state["parts"].setdefault(part.name, dict(runs=[], since=0))

    def counted(self, part):
        """The measured runs since the last time somebody asked for this part by name."""
        entry = self.state["parts"].get(part.name, dict(runs=[], since=0))
        return [r["result"] for r in entry["runs"][entry["since"]:] if r["result"] in ("passed", "failed", "not run")]

    def due(self, part, turn):
        """Turn 0: everything once. 1: once more what did not pass."""
        had = self.counted(part)
        if part.kind == "build":  # Until it compiles, and again for every commit: a corrected scene is in there.
            runs = self.state["parts"].get(part.name, dict(runs=[]))["runs"]
            return not turn and (had[-1:] != ["passed"] or runs[-1]["commit"] != self.state["commit"])
        if turn:
            return len(had) == 1 and had != ["passed"]
        return not had or part.name in self.asked

    def unsafe(self, part):
        """Stays until the app is another one, or the part is asked for by name after its test was corrected."""
        entry = self.state["parts"].get(part.name, dict(runs=[], since=0))
        return next((r["unsafe"] for i, r in enumerate(entry["runs"]) if r.get("final") and (i >= entry["since"] or r["commit"] == self.state["commit"])), "")

    def result(self, part):
        return "failed" if self.unsafe(part) else (self.counted(part) or ["not run"])[-1]

    def line(self, part):
        entry = self.state["parts"].get(part.name, dict(runs=[]))
        runs = [r for r in entry["runs"] if r["result"] not in ("the Mac slept", "running")]
        if not runs:
            return f"{part.name} · not run · {entry.get('why', 'not started')}"
        return f"{part.name} · " + ", then ".join(f"{r['result']} ({r['minutes']:.1f} min · {r['said'][:230]})" for r in runs)

    def verdict(self):
        """Over every part there is, whatever was asked for this time."""
        def measured(part):
            return [r["result"] for r in self.state["parts"].get(part.name, dict(runs=[]))["runs"] if r["result"] in ("passed", "failed", "not run")]
        bad = [p.name + (f" ({why})" if (why := self.unsafe(p)) else "") for p in PARTS if self.result(p) == "failed"]
        unrun = [p for p in PARTS if self.result(p) == "not run"]
        twice = [p.name for p in PARTS if self.result(p) == "passed" and set(measured(p)) != {"passed"}]
        seen = "".join(f" Seen in between: {r['unsafe']} in {p.name} ({self.folder / r['log']})." for p in PARTS
                       for r in self.state["parts"].get(p.name, dict(runs=[]))["runs"] if r.get("unsafe"))
        if self.state.get("stopped"):
            return False, f"NOT PASSED: build {self.build}. Stopped: {self.state['stopped']}.{seen}"
        again = f" Passed only after a first run that did not: {', '.join(twice)}." if twice else ""
        commits = list(dict.fromkeys(r["commit"][:8] for p in PARTS for r in self.state["parts"].get(p.name, dict(runs=[]))["runs"][-1:]))
        if len(commits) > 1:
            commits.sort(key=lambda c: c == self.state["commit"][:8])  # The present one last.
            again += f" Tested on commits {' and '.join(commits)}: the same app, only tests or documents differ."
        again += seen
        if not bad and not unrun:
            return True, f"PASSED: build {self.build} passed all {len(PARTS)} parts.{again}"
        missing = ", ".join(p.name + (f" ({why})" if (why := self.state["parts"].get(p.name, {}).get("why")) else "") for p in unrun)
        if not bad and [p.name for p in unrun] == ["ghost"] and "ghost" in missing and "unlocked" in missing:
            return False, f"COMPLETE EXCEPT ghost: build {self.build} passed the other {len(PARTS) - 1} parts. ghost needs this Mac unlocked.{again}"
        if not bad:
            return False, f"NOT COMPLETE: build {self.build}. Nothing failed, but not run: {missing}.{again}"
        return False, f"NOT PASSED: build {self.build}. Failed: {', '.join(bad)}." + (f" Not run: {missing}." if unrun else "") + again

    # The test machine.
    def lab(self, *args, minutes=10, log="machine.log", **env):
        self.used = True
        return self.w.run(["Tests/VM/lab.sh", *args], self.folder / log, minutes, **env)[0]

    def restart(self):
        for _ in range(12):  # A command of ours that was stopped lets go in a moment.
            if not self.w.taken():
                break
            self.w.nap(5)
        else:
            raise Taken(f"another test is using {self.w.vm}")
        self.say("test machine: restart")
        if self.lab("down", minutes=4) != 0:  # It does not answer: power it off. lab.sh only takes a disposable machine.
            self.w.run(["tart", "stop", self.w.vm], self.folder / "machine.log", 2)
        self.unclean = self.lab("up") != 0
        return not self.unclean

    def ready(self, fresh):
        """On, and without an app or a test left from before."""
        if fresh or self.unclean:
            self.restart()
        if self.lab("clear", minutes=3) != 0 and (self.lab("up") == 0 or self.restart()):
            self.lab("clear", minutes=3)

    def healthy(self):
        """Can the machine read and picture cmux, Ghostty and the browser with the public build? After hours it could not (22 Dec),
        with any build. One restart. Still not: the part runs all the same, but its failure then says nothing about this build."""
        if self.sick:
            return self.ready(True)
        if not self.app:
            self.app = self.w.public(self.folder / "public.log")
        number, app = self.app
        for again in (False, True):
            begun, log = self.w.now(), self.folder / "health.log"
            log.unlink(missing_ok=True)
            code = self.lab("eval", "--app", app, "--keep-running", *MATRIX, "--hosts", "ghostty", "cmux", "--clients", "claude", "--trials", "glance",
                            log=log.name, RECALL_MODEL_MANIFEST=app / "Contents/Resources/Rerank.json")
            text = log.read_text(errors="replace") if log.is_file() else ""
            result, said = judge(Part("health", "app", 3, [], 2), code, "", text)
            self.say(f"test machine: {'healthy' if result == 'passed' else 'NOT healthy'} with the public build {number} · {said[:160]} · {(self.w.now() - begun) / 60:.1f} min")
            if result == "passed":
                return self.ready(False)
            if self.w.woke() > begun:
                return
            self.ready(True)
        self.sick = True

    def command(self, part):
        if part.kind == "build":
            return ["Tests/VM/lab.sh", "compile"]
        if part.kind == "upgrade":
            return ["Scripts/upgrades.sh", self.build]
        if part.kind == "scene":
            return ["Tests/VM/lab.sh", "run", "terminal", *part.args]
        if part.kind == "app":
            return ["Tests/VM/lab.sh", "eval", "--app", APP, "--keep-running", *part.args]
        return ["Scripts/reference-eval.sh"] if part.name == "reference" else ["Scripts/check.sh", *(["--" + part.name] if part.name != "default" else [])]

    def once(self, part, again=False):
        """One measured run. Sleep in between: from the start of the part again, at most five times."""
        entry = self.entry(part)
        for _ in range(6):
            self.same()
            begun = self.w.now()
            calm = self.w.settle(max(15, self.patience))
            self.patience -= self.w.now() - begun
            if part.kind in AROUND:
                if part.kind == "scene" or not self.sick:
                    self.ready(again)
                if part.kind == "app":
                    self.healthy()
            if self.w.woke() <= begun:
                begun = self.w.now()
                log = self.folder / f"{part.name}-{len(entry['runs']) + 1}.log"
                log.unlink(missing_ok=True)
                if part.name in self.asked:
                    self.asked.discard(part.name)
                    entry["since"] = len(entry["runs"])
                run = dict(at=int(begun), result="running", minutes=0, said="", log=log.name, commit=self.state["commit"])
                entry["runs"].append(run)
                entry.pop("why", None)
                self.save()
                code, note = self.w.run(self.command(part), log, part.minutes * 2.5 + 5)
                text = log.read_text(errors="replace") if log.is_file() else ""
                what, final = unsafe(part, text)
                if what:
                    run.update(unsafe=what, final=final)
                    self.save()  # First: the next line can end the gate.
                self.same()
                run["minutes"] = round((self.w.now() - begun) / 60, 1)
                self.unclean = self.unclean or bool(note)
                if self.w.woke() <= begun:
                    run["result"], run["said"] = judge(part, code, note, text)
                    if self.sick and part.kind == "app" and run["result"] == "failed":
                        run.update(result="not run", said="the test machine is not healthy with the public build either · " + run["said"])
                    run["mac"] = mac = self.w.busy()
                    if mac["high"] or not calm:
                        run["said"] += f" · busy Mac: load {mac['load']}, " + ", ".join(f"{name} {cpu}%" for name, cpu in mac["top"])
                    if part.kind == "scene" and (seen := taps(text)):
                        self.state.setdefault("taps", {})[part.name] = seen
                    self.save()
                    left = self.due(part, 1)
                    self.say(f"{part.name} · {run['result']} · {run['minutes']:.1f} min · {run['said'][:230]}" + (" · runs once more at the end" if left else ""))
                    if part.kind == "build" and run["result"] != "passed":
                        raise Stop(f"the lab driver does not compile: {run['said'][:300]}")
                    return
                run["result"] = "the Mac slept"
                self.save()
            self.unclean = True
            self.say(f"{part.name} · the Mac slept, so this run does not count. Again, once it is awake for five minutes")
            while self.w.now() - self.w.woke() < 300:
                self.w.nap(20)
        entry["why"] = "the Mac slept through five runs"

    def blocked(self, part):
        if part.name == "ghost" and self.w.locked():
            return "needs this Mac unlocked"
        needs = (part.minutes + AROUND.get(part.kind, 0)) * 60
        if self.until and self.w.now() + needs > self.until:
            return f"no time left before {datetime.datetime.fromtimestamp(self.until):%H:%M}"

    def go(self, names=()):
        chosen = self.chosen(names)
        self.state.pop("stopped", None)
        self.asked = {p.name for p in chosen if p.kind != "build"} if names else set()  # By name: again, whatever they gave before.
        try:
            for turn in range(2):
                self.sick = False
                for part in chosen:
                    if not self.due(part, turn):
                        continue
                    if why := self.blocked(part):
                        self.entry(part)["why"] = why
                        self.save()
                        self.say(f"{part.name} · {'no second run' if turn else 'not run'} · {why}")
                        continue
                    try:
                        self.once(part, bool(turn))
                    except Taken as taken:
                        self.entry(part)["runs"].append(dict(at=int(self.w.now()), result="not run", minutes=0, said=str(taken), log="", commit=self.state["commit"]))
                        self.save()
                        self.say(f"{part.name} · not run · {taken}")
        except Stop as stop:
            self.state["stopped"] = str(stop)
        if self.used and not self.w.taken():
            self.lab("down", minutes=4)
        self.state["finished"] = int(self.w.now())
        self.save()
        return self.report()

    def report(self):
        for part in PARTS:
            self.out("  " + self.line(part))
        seen = [t for name in ("reply-boxes", "claude-code-ahead") for t in self.state.get("taps", {}).get(name, [])]
        if seen:
            def span(word):
                ms = [t[1] for t in seen if t[0].startswith(word)]
                return f"{min(ms)} to {max(ms)} ms" if ms else "not timed"
            self.out(f"  right Option timed in {len(seen)} places: {sum(t[2] for t in seen)} ready · chats {span('Instant')} · Claude Code {span('ahead')}")
        self.say(self.state["verdict"])
        return 0 if self.state["passed"] else 1 if self.state["verdict"].startswith("NOT PASSED") else 2


def moment(text):
    now = datetime.datetime.now()
    then = datetime.datetime.combine(now.date(), datetime.datetime.strptime(text, "%H:%M").time())
    return (then if then > now else then + datetime.timedelta(days=1)).timestamp()


def main():
    cli = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    cli.add_argument("build", type=int)
    cli.add_argument("parts", nargs="*", metavar="part")
    cli.add_argument("--until", type=moment, metavar="HH:MM")
    cli.add_argument("--status", action="store_true")
    cli.add_argument("--check", action="store_true")
    args = cli.parse_args()
    known = {p.name for p in PARTS} | {p.kind for p in PARTS}
    if wrong := [n for n in args.parts if n not in known]:
        cli.error(f"no part {', '.join(wrong)}. There are: {', '.join(p.name for p in PARTS)}")
    world, folder = World(), ROOT / ".work/gate" / str(args.build)
    gate = Gate(args.build, world, folder, args.until, lambda line: print(line, flush=True))
    if args.status or args.check:
        if not gate.load():
            gate.state = dict(parts={})
        passed, verdict = gate.verdict()
        if args.status:
            for p in PARTS:
                print(f"{p.minutes + AROUND.get(p.kind, 0):5.1f} min  {gate.line(p)}")
            print(f"{sum(p.minutes + AROUND.get(p.kind, 0) for p in PARTS):5.1f} min  in all")
        if passed:
            ident = world.identity()
            why = world.refuses(args.build, ident) or next((f"the {w} is not the tested one" for w in ("app", "zip") if ident[w] != gate.state[w]), None)
            passed, verdict = (False, f"NOT PASSED: {why}.") if why else (passed, verdict)
        print(verdict)
        return 0 if passed else 1
    try:
        gate.machine()
        folder.parent.mkdir(parents=True, exist_ok=True)
        world.home.mkdir(parents=True, exist_ok=True)
        signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
        with open(folder.parent / "lock", "a") as here, open(world.home / "gate.lock", "a") as machine:
            for lock, what in ((here, "from this folder"), (machine, f"with {world.vm}")):
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    raise Stop(f"another gate is running {what}")
            gate.start(args.parts)
            sp.Popen(["caffeinate", "-is", "-w", str(os.getpid())])
            gate.say(f"build {args.build} · app {gate.state['app'][:8]} · commit {gate.state['commit'][:8]} · test machine {world.vm}")
            return gate.go(args.parts)
    except Stop as stop:
        sys.exit(f"NOT STARTED: {stop}.")


if __name__ == "__main__":
    sys.exit(main())
