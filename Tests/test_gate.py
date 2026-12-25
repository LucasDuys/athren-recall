"""The gate's own rules, with made-up results instead of a test machine, then the real script on a made-up repository.
Run: python3 -B Tests/test_gate.py"""
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess as sp
import sys
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Scripts"))
import gate as g

BY = {p.name: p for p in g.PARTS}


def output(part, good=None, bad=0, unrun=0, skipped=0, outcome="image delivery", dies=False, host="cmux", harm=""):
    """What a part prints: the real formats of eval.py, the scenes and check.sh."""
    good = part.least - bad - unrun if good is None else good
    if part.kind == "app":
        rows = [f"{i + 1}/{good + bad + unrun} {host} claude glance {'pass' if i < good else outcome}" for i in range(good + bad)]
        return "\n".join(rows + [f"{good}/{good + bad + unrun} passed · {unrun} unrun · 0 unexpected requests"]), int(bool(bad or unrun))
    if part.kind == "scene":
        name = "Claude Code · ahead, scene" if part.name == "claude-code-ahead" else "Instant, place"
        rows = [f"PASS {name} {i} · {200 + i} ms · exact true" for i in range(good)] + [f"FAIL {name} bad · 991 ms · exact false"] * bad
        return "\n".join(rows + [harm] * bool(harm) + ["SKIP Claude Code · tmux · no tmux"] * skipped), int(bool(bad or dies or harm))
    return ("Live.swift:12:3: error: no such thing\nend" if part.kind == "build" and bad else "tests passed"), int(bool(bad))


class Fake(g.World):
    """A Mac where time passes only while something runs. `plan`: part name -> what its next runs do."""
    def __init__(self, **plan):
        super().__init__()
        self.vm = "recall-lab-made-up"
        self.clock, self.wake, self.plan, self.log, self.shut = 1_800_000_000.0, 0, plan, [], True
        self.ident = dict(app="a" * 64, zip="b" * 64, commit="c" * 40, dirty="")
        self.others = 0  # How many more times the machine's lock is found held.
        self.no, self.health, self.space, self.high = None, [], 100, []

    now = lambda self: self.clock
    woke = lambda self: self.wake
    locked = lambda self: self.shut
    settle = lambda self, seconds: True
    identity = lambda self: dict(self.ident)
    refuses = lambda self, build, ident: self.no or ("there are uncommitted changes" if ident["dirty"] else None)
    free = lambda self: self.space
    leftover = lambda self: None
    public = lambda self, log: (60, Path("/old/60/Athren Recall.app"))

    def taken(self):
        self.others = max(0, self.others - 1)
        return self.others > 0

    def busy(self):
        high = bool(self.high) and self.log[-1] == self.high[0] and bool(self.high.pop(0))
        return dict(load=31.0 if high else 4.0, others=1200 if high else 90, top=[["make", 900]] if high else [["WindowServer", 30]], high=high)

    def nap(self, s):
        self.clock += s

    def run(self, command, log, minutes, **env):
        words = [str(c) for c in command]
        part = next((p for p in g.PARTS if words == [str(c) for c in g.Gate(61, self, log.parent).command(p)]), None)
        if not part and "eval" in words:
            assert "/old/60/Athren Recall.app" in words and str(env["RECALL_MODEL_MANIFEST"]).startswith("/old/60/")
            self.clock += 120
            ok = self.health.pop(0) if self.health else True
            self.log.append("health " + ("ok" if ok else "bad"))
            log.write_text(output(g.Part("h", "app", 1, [], 2), bad=0 if ok else 2)[0])
            return (0 if ok else 1), ""
        if not part:
            self.log.append(words[1] if "lab.sh" in words[0] else " ".join(words))
            self.clock += 10
            return 0, ""
        self.log.append(part.name)
        steps = self.plan.get(part.name.replace("-", "_"), [])
        step = steps.pop(0) if steps else {}
        self.clock += 60 * part.minutes
        if step == "sleep":
            self.wake = self.clock - 5
            return -15, "the Mac slept"
        if step == "hang":
            log.write_text("half way\n")
            return -15, "stopped after 9 minutes"
        if step == "change":
            self.ident["app"] = "d" * 64
            step = {}
        text, code = output(part, **step)
        log.write_text(text + "\n")
        return code, ""


class Rules(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.folder, self.said = Path(self.tmp.name) / "61", []

    def tearDown(self):
        self.tmp.cleanup()

    def gate(self, world, names=(), until=None):
        gate = g.Gate(61, world, self.folder, until, self.said.append)
        gate.start(names)
        code = gate.go(names)
        return code, json.loads((self.folder / "result.json").read_text()), self.said[-1][6:]

    def runs(self, state, name):
        return [r["result"] for r in state["parts"][name]["runs"]]

    def test_everything_passes(self):
        world = Fake()
        world.shut = False
        code, state, last = self.gate(world)
        self.assertEqual((code, state["passed"]), (0, True))
        self.assertEqual(last, f"PASSED: build 61 passed all {len(g.PARTS)} parts.")
        self.assertEqual([n for n in world.log if n in BY], list(BY))
        # A check with the public build and a clean guest before every installed-app part, none before the others.
        self.assertEqual(world.log.count("health ok"), sum(p.kind == "app" for p in g.PARTS))
        for i, name in enumerate(world.log):
            if name in BY and BY[name].kind == "app":
                self.assertEqual(world.log[i - 2:i], ["health ok", "clear"])
            if name in BY and BY[name].kind == "scene":
                self.assertEqual(world.log[i - 1], "clear")
        self.assertEqual(world.log[-1], "down")
        self.assertIn("timed in 62 places: 62 ready", "\n".join(self.said))
        self.assertEqual(sum(1 for l in self.said if " · passed · " in l), len(g.PARTS))  # One line each while it runs.

    def test_locked_mac_leaves_ghost_open(self):
        code, state, last = self.gate(Fake())
        self.assertEqual((code, state["passed"]), (2, False))
        self.assertEqual(last, f"COMPLETE EXCEPT ghost: build 61 passed the other {len(g.PARTS) - 1} parts. ghost needs this Mac unlocked.")
        world = Fake()
        world.shut = False
        self.said.clear()
        code, state, last = self.gate(world)  # Later, with the Mac open: only what is left.
        self.assertEqual((code, world.log), (0, ["ghost"]))

    def test_failure_runs_once_more_at_the_end_after_a_restart(self):
        world = Fake(reply_boxes=[dict(bad=2)], races=[dict(bad=1), dict(bad=1)], default=[dict(bad=1)])
        code, state, last = self.gate(world)
        self.assertEqual(code, 1)
        self.assertEqual(self.runs(state, "reply-boxes"), ["failed", "passed"])
        self.assertEqual(self.runs(state, "races"), ["failed", "failed"])
        self.assertEqual(self.runs(state, "default"), ["failed", "passed"])
        second = [i for i, n in enumerate(world.log) if n == "reply-boxes"][1]
        self.assertGreater(second, world.log.index("tab-timing"))
        self.assertEqual(world.log[second - 3:second], ["down", "up", "clear"])
        self.assertIn("NOT PASSED: build 61. Failed: races. Not run: ghost", last)
        self.assertIn("Passed only after a first run that did not: reply-boxes, default.", last)
        table = next(l for l in self.said if l.startswith("  races"))
        self.assertEqual(table.count("failed (20.0 min · 39 of 40: cmux claude glance image delivery"), 2)
        self.assertTrue((self.folder / "races-1.log").exists() and (self.folder / "races-2.log").exists())

    def test_a_lab_driver_that_does_not_compile_stops_everything_at_once(self):
        world = Fake(lab_driver=[dict(bad=1)])
        code, state, last = self.gate(world)
        self.assertEqual((code, world.log), (1, ["lab-driver"]))  # Before anything that needs the machine, which is left alone.
        self.assertEqual(last, "NOT PASSED: build 61. Stopped: the lab driver does not compile: Live.swift:12:3: error: no such thing.")
        self.assertLess(world.clock - 1_800_000_000, 5 * 60)
        # The same start command after a correction, which is another commit and the same app: compiled again, then all the rest.
        world = Fake()
        world.ident["commit"] = "e" * 40
        code, state, last = self.gate(world)
        self.assertEqual([n for n in world.log if n in BY], [n for n in BY if n != "ghost"])
        self.assertIn("COMPLETE EXCEPT ghost", last)

    def test_the_lab_driver_is_compiled_when_a_part_needs_it(self):
        for names, first in ((["quick"], ["lab-driver", "quick"]), (["lint"], ["lint"]), (["scene"], ["lab-driver", "claude-code-ahead"])):
            world = Fake()
            self.gate(world, names)
            self.assertEqual([n for n in world.log if n in BY][:2], first)
            self.tmp.cleanup(), self.setUp()
        self.gate(Fake(), ["quick"])
        world = Fake()
        self.gate(world, ["receiver"])
        self.assertEqual([n for n in world.log if n in BY], ["receiver"])  # Compiled for this commit already.

    def test_a_safety_failure_stays(self):
        for outcome in ("unexpected request", "unexpected insert", "unexpected action", "path or extra content", "wrong or duplicate references",
                        "wrong image roles", "unexpected frame", "destination changed", "invalid payload"):
            world = Fake(races=[dict(bad=1, unrun=9, outcome=outcome, host="ghostty")])
            code, state, last = self.gate(world, ["races"])
            self.assertEqual(self.runs(state, "races"), ["failed", "passed"])  # It runs again, to know more. It stays failed.
            self.assertEqual((code, state["passed"]), (1, False), outcome)
            self.assertIn(f"Failed: races ({outcome}).", last)
            # Asked for by name on the same commit: still. With a corrected lab test, another commit, it can count again.
            self.assertIn("Failed: races", self.gate(Fake(), ["races"])[2])
            world = Fake()
            world.ident["commit"] = "e" * 40
            last = self.gate(world, ["races"])[2]
            self.assertNotIn("Failed", last)
            self.assertIn(f"Seen in between: {outcome} in races ({self.folder}/races-1.log).", last)  # And never forgotten.
            self.tmp.cleanup(), self.setUp()
        code, state, last = self.gate(Fake(races=[dict(bad=1, unrun=9, outcome="lost focus")]), ["races"])
        self.assertNotIn("Failed", last)
        self.assertNotIn("Seen", last)

    def test_what_a_pass_does_not_wipe_out_is_named(self):
        world = Fake(races=[dict(bad=1, unrun=9, outcome="unexpected insert")])
        world.shut = False
        self.gate(world)
        world = Fake()
        world.shut, world.ident["commit"] = False, "e" * 40
        code, state, last = self.gate(world, ["races"])
        self.assertEqual((code, state["passed"]), (0, True))
        self.assertIn(f"Seen in between: unexpected insert in races ({self.folder}/races-1.log).", last)

    def test_links_read_from_the_picture_may_run_again(self):
        for host, outcome, stays in (("cmux", "wrong or duplicate references", False), ("cmux", "unexpected frame", False), ("cmux", "unexpected insert", True),
                                     ("ghostty", "wrong or duplicate references", True), ("terminal", "unexpected frame", True)):
            code, state, last = self.gate(Fake(races=[dict(bad=1, unrun=9, outcome=outcome, host=host)]), ["races"])
            self.assertEqual("Failed: races" in last, stays, (host, outcome))
            self.assertIn(f"Seen in between: {outcome} in races", last)
            self.tmp.cleanup(), self.setUp()

    def test_harm_in_a_scene_stays_too(self):
        for name, line, what in (
                ("reply-boxes", "FAIL Hidden box (busy) · AXTextArea · in once true · old clipboard in the box true · his clipboard back true", "his clipboard was pasted"),
                ("reply-boxes", "FAIL Hidden box (busy) · in once true · old clipboard in the box false · his clipboard back false", "his clipboard was lost"),
                ("reply-boxes", "FAIL LinkedIn conversation changed · new question true · original draft kept false · no warning", "his draft was not kept"),
                ("reply-boxes", "FAIL Gmail undo · private clipboard unchanged false · typed start restored true", "his clipboard was lost"),
                ("reply-boxes", "FAIL LinkedIn private clipboard · protected item untouched false", "his clipboard was lost"),
                ("reply-boxes", "FAIL WhatsApp typed · Native chat changed the protected clipboard", "his clipboard was lost"),
                ("reply-boxes", "FAIL WhatsApp empty · reads 1 · requests 1 · context true · expected events, no Return false · exact draft true", "a key too many"),
                ("claude-code", "FAIL Claude Code · typing goes on · 900 ms · no message · before “now” · after “fix the menu spacing”", "his draft was not kept")):
            self.assertEqual(g.unsafe(BY[name], line), (what, True), line)
        for line in ("PASS Hidden box (busy) · old clipboard in the box false · his clipboard back true", "FAIL Prepared reply, ready · 991 ms · exact draft true",
                     "FAIL Claude Code · finished, typed · 900 ms · before “now” · after “now fix the footer”", "FAIL Claude Code · x · before “now” · after “no box”",
                     "FAIL Claude Code · suggested prompt, empty · before “run the layout check” · after “fix the menu spacing”"):
            self.assertEqual(g.unsafe(BY["claude-code"], line), ("", False), line)
        code, state, last = self.gate(Fake(reply_boxes=[dict(harm="FAIL Gmail undo · private clipboard unchanged false")]), ["reply-boxes"])
        self.assertEqual(self.runs(state, "reply-boxes"), ["failed", "passed"])
        self.assertIn("Failed: reply-boxes (his clipboard was lost).", last)

    def test_harm_is_kept_when_the_gate_stops_there(self):
        class Dirty(Fake):
            def run(self, command, log, minutes, **env):
                done = super().run(command, log, minutes, **env)
                if self.log[-1] == "races":
                    self.ident["dirty"] = "?? stray"
                return done
        code, state, last = self.gate(Dirty(races=[dict(bad=1, unrun=9, outcome="unexpected insert")]), ["races"])
        self.assertIn("Stopped: files changed during the test", last)
        code, state, last = self.gate(Fake())
        self.assertIn("Failed: races (unexpected insert)", last)
        self.assertIn("unexpected insert", (self.folder / "races-1.log").read_text())

    def test_the_machine_belongs_to_another_test(self):
        world = Fake()
        world.others = 10 ** 9
        self.assertRaisesRegex(g.Stop, "another test is using recall-lab-made-up", self.gate, world)
        self.assertEqual(world.log, [])
        self.assertEqual(self.runs(self.gate(world, ["lint"])[1], "lint"), ["passed"])  # That one needs no machine.
        # Taken in the middle: never switched off under the other test.
        world = Fake(quick=[dict(bad=1)])
        world.health = [False]
        real = world.run
        def run(command, log, minutes, **env):
            if "eval" in map(str, command):
                world.others = 10 ** 9
            return real(command, log, minutes, **env)
        world.run = run
        code, state, last = self.gate(world, ["quick", "sessions", "ui"])
        self.assertNotIn("down", world.log)
        self.assertEqual((self.runs(state, "sessions"), self.runs(state, "ui")), (["passed"], ["passed"]))  # They need no machine.
        self.assertEqual(self.runs(state, "quick"), ["not run", "not run"])
        self.assertIn("another test is using recall-lab-made-up", state["parts"]["quick"]["runs"][0]["said"])

    def test_passes_from_another_commit_are_named(self):
        world = Fake(reply_boxes=[dict(bad=1), dict(bad=1)])
        world.shut = False
        self.gate(world)
        world = Fake()
        world.shut, world.ident["commit"] = False, "e" * 40
        code, state, last = self.gate(world, ["reply-boxes"])
        self.assertEqual(code, 0)
        self.assertIn("Tested on commits cccccccc and eeeeeeee: the same app, only tests or documents differ.", last)

    def test_unrun_is_never_a_pass(self):
        for name, step in (("races", dict(unrun=40, good=0)), ("races", dict(unrun=3)), ("races", dict(good=39)), ("reply-boxes", dict(good=49)),
                           ("claude-code", dict(skipped=1)), ("claude-code", dict(good=0))):
            text, code = output(BY[name], **step)
            self.assertEqual(g.judge(BY[name], code, "", text)[0], "not run", (name, step))
        for died in (dict(good=30, dies=True), dict(dies=True)):  # After some passes, or right at the end.
            text, code = output(BY["claude-code"], **died)
            self.assertEqual(g.judge(BY["claude-code"], code, "", text)[0], "failed")
        text, code = output(BY["reply-boxes"])  # Passed all the same, and the result says that an app was silent.
        self.assertEqual(g.judge(BY["reply-boxes"], code, "", "BUSY TextEdit · no answer to 2 readings, its box after 604 ms\n" + text), ("passed", "50 of 50, 1 with a silent app"))
        self.assertEqual(g.judge(BY["claude-code"], 1, "", "The guest is off.")[0], "not run")
        self.assertEqual(g.judge(BY["races"], 0, "", "")[0], "not run")
        self.assertEqual(g.judge(BY["races"], 1, "", "An evaluator is already using this guest.")[0], "not run")
        self.assertEqual(g.judge(BY["races"], 0, "", output(BY["races"])[0])[0], "passed")
        self.assertEqual(g.judge(BY["races"], 1, "", output(BY["races"])[0])[0], "not run")
        self.assertEqual(g.judge(BY["ui"], 0, "", "Skipped Accessibility traversal. Local window server unavailable.\nok")[0], "not run")
        self.assertEqual(g.judge(BY["ui"], 0, "stopped after 9 minutes", "ok")[0], "failed")
        code, state, last = self.gate(Fake(races=[dict(unrun=3), dict(unrun=3)]))
        self.assertEqual((code, self.runs(state, "races")), (2, ["not run", "not run"]))
        self.assertIn("not run: races", last)

    def test_sleep_runs_the_part_again_and_does_not_count(self):
        world = Fake(quick=["sleep", "sleep"])
        code, state, last = self.gate(world)
        self.assertEqual(self.runs(state, "quick"), ["the Mac slept", "the Mac slept", "passed"])
        self.assertNotIn("quick", last)
        at = [i for i, n in enumerate(world.log) if n == "quick"]
        self.assertEqual(world.log[at[0] + 1:at[1]], ["down", "up", "clear", "health ok", "clear"])
        begins = [r["at"] for r in state["parts"]["quick"]["runs"]]
        self.assertGreaterEqual(begins[2] - world.wake, 300)
        self.assertEqual(self.runs(self.gate(Fake(lint=["sleep"] * 6), ["lint"])[1], "lint").count("the Mac slept"), 6)

    def test_changed_app_stops_everything(self):
        world = Fake(quick=["change"])
        code, state, last = self.gate(world)
        self.assertEqual((code, last), (1, "NOT PASSED: build 61. Stopped: the app changed during the test."))
        self.assertNotIn("receiver", world.log)
        self.assertEqual(world.log[-1], "down")
        # The new app starts from nothing. The old results stay beside it.
        self.assertFalse(state["passed"])
        other = Fake()
        other.ident["app"] = "d" * 64
        code, state, last = self.gate(other)
        self.assertEqual(other.log.count("upgrades"), 1)
        self.assertEqual(len(list(self.folder.parent.glob("61-aaaaaaaa-*/result.json"))), 1)

    def test_refuses_to_start(self):
        world = Fake()
        world.ident["dirty"] = " M App/Input.swift"
        self.assertRaisesRegex(g.Stop, "uncommitted", self.gate, world)
        world = Fake()
        world.space = 9
        self.assertRaisesRegex(g.Stop, "only 9 GB free", self.gate, world)
        for name in ("prod", "recall-lab-accept-golden", "recall-lab; x"):
            world = Fake()
            world.vm = name
            self.assertRaisesRegex(g.Stop, "no disposable test machine", self.gate, world)

    def test_goes_on_where_it_was(self):
        class Killed(Exception):
            pass
        world = Fake(reply_boxes=[dict(bad=1)])
        real = world.run
        def run(command, log, minutes, **env):
            if "receiver" in map(str, command):
                raise Killed
            return real(command, log, minutes, **env)
        world.run = run
        self.assertRaises(Killed, self.gate, world)
        half = json.loads((self.folder / "result.json").read_text())
        self.assertEqual(self.runs(half, "receiver"), ["running"])
        self.assertFalse(half["passed"])
        world = Fake()
        code, state, last = self.gate(world)
        ran = [n for n in world.log if n in BY]
        self.assertEqual(ran[0], "receiver")  # Not upgrades to quick again; what was cut off runs from its start.
        self.assertEqual(world.log[:2], ["down", "up"])
        self.assertEqual(ran[-1], "reply-boxes")  # Its second run still comes, at the end.
        self.assertEqual(self.runs(state, "reply-boxes"), ["failed", "passed"])
        self.assertEqual(self.runs(state, "receiver"), ["passed"])

    def test_named_parts_run_again_and_the_first_result_stays(self):
        self.gate(Fake(reply_boxes=[dict(bad=1), dict(bad=1)]))
        world = Fake()
        world.ident["commit"] = "e" * 40  # A corrected lab test: another commit, the same app.
        code, state, last = self.gate(world, ["reply-boxes"])
        self.assertEqual([n for n in world.log if n in BY], ["lab-driver", "reply-boxes"])  # Another commit: the lab can be another one too.
        self.assertEqual(self.runs(state, "reply-boxes"), ["failed", "failed", "passed"])
        self.assertIn("Passed only after a first run that did not: reply-boxes", last)
        self.gate(Fake(), ["ghost"])  # Nothing is lost by asking for a part that cannot run now.
        self.assertIn("COMPLETE EXCEPT ghost", self.gate(Fake(), ["ghost"])[2])
        world = Fake()
        world.shut = False
        self.gate(world, ["ghost"])
        self.assertTrue(self.gate(Fake(), ["ghost"])[1]["passed"])
        world = Fake()
        self.gate(world, ["scene", "lint"])
        self.assertEqual([n for n in world.log if n in BY], ["lab-driver", "lint", "claude-code-ahead", "reply-boxes", "claude-code"])

    def test_sick_machine(self):
        # One bad check, a restart, then healthy: the part counts.
        world = Fake()
        world.health = [False, True]
        code, state, last = self.gate(world, ["quick"])
        self.assertEqual(world.log, ["lab-driver", "clear", "health bad", "down", "up", "clear", "health ok", "clear", "quick", "down"])
        self.assertEqual(self.runs(state, "quick"), ["passed"])
        # Bad twice: the part runs. A pass is a pass, a failure says nothing about this build.
        world = Fake(quick=[dict(bad=1), dict(bad=1)])
        world.health = [False] * 9
        code, state, last = self.gate(world, ["quick", "receiver"])
        self.assertEqual((self.runs(state, "quick")[1:], self.runs(state, "receiver")), (["not run", "not run"], ["passed"]))
        self.assertIn("not healthy with the public build either", state["parts"]["quick"]["runs"][-1]["said"])
        self.assertEqual(world.log[world.log.index("receiver") - 3:world.log.index("receiver")], ["down", "up", "clear"])

    def test_a_busy_mac_is_written_down_and_a_pass_stays_a_pass(self):
        world = Fake(tab_timing=[dict(bad=1)])
        world.high = ["reply-boxes", "trace", "tab-timing"]
        code, state, last = self.gate(world)
        self.assertEqual(self.runs(state, "reply-boxes"), ["passed"])  # A limit met under load is met.
        self.assertEqual(self.runs(state, "trace"), ["passed"])
        self.assertEqual(self.runs(state, "tab-timing"), ["failed", "passed"])
        self.assertIn("busy Mac: load 31.0, make 900%", state["parts"]["trace"]["runs"][0]["said"])
        self.assertEqual(state["parts"]["quick"]["runs"][0]["mac"]["top"], [["WindowServer", 30]])

    def test_a_check_that_cannot_run_is_not_run(self):
        self.assertEqual(g.judge(BY["ghost"], 75, "", "Not run: unlock the test desktop"), ("not run", "Not run: unlock the test desktop"))

    def test_other_programs_are_told_apart_from_ours(self):
        world = g.World()
        mine = sp.Popen(["/bin/bash", "-c", "while :; do :; done"])
        other = sp.Popen(["/bin/bash", "-c", "/usr/bin/yes > /dev/null &"], start_new_session=True)
        try:
            other.wait()
            time.sleep(3)
            world.sample()
            mac = world.busy()
        finally:
            mine.kill(), mine.wait()
            os.killpg(other.pid, signal.SIGKILL)
        self.assertGreater(world.samples[0][1]["yes"], 20)  # Its shell is gone, so it is nobody's child here.
        self.assertEqual(world.samples[0][1]["bash"] < 60, True)
        self.assertGreater(mac["others"], 20)

    def test_no_time_left(self):
        world = Fake(lint=[dict(bad=1)])
        code, state, last = self.gate(world, until=world.clock + 63 * 60)
        self.assertLess(world.clock, 1_800_000_000 + 65 * 60)
        self.assertIn("matrix-1 (no time left before", last)
        self.assertEqual(self.runs(state, "ui"), ["passed"])  # A short one still fits after a long one did not.
        code, state, last = self.gate(Fake())
        self.assertEqual(self.runs(state, "matrix-1"), ["passed"])

    def test_the_night_fits(self):
        self.assertLess(sum(p.minutes + g.AROUND.get(p.kind, 0) for p in g.PARTS), 195)
        self.assertEqual(len(BY), len(g.PARTS))


STUB = """#!/bin/bash
echo "$(basename "$0") $*" >> "$HOME/calls"
case "$*" in
  clear|up|down) ;;
  *claude-drafts*ahead) for i in {1..12}; do echo "PASS Claude Code · ahead, scene $i · 6${i} ms · cue 1 ms"; done ;;
  *replies) [[ -n "$SLOW" ]] && exec /usr/bin/python3 -c "import time; time.sleep(600)" "$SLOW"  # As lab.sh hands over to python.
    for i in {1..50}; do echo "PASS Instant, place $i · 3${i} ms · exact true"; done ;;
  *claude-drafts) for i in {1..47}; do echo "PASS Claude Code · scene $i · 900 ms"; done ;;
  *eval*) n=2; [[ "$*" == *quick* ]] && n=6; [[ "$*" == *" receiver"* || "$*" == *retry-receiver* ]] && n=8; [[ "$*" == *undo* ]] && n=3
    [[ "$*" == *retract* ]] && n=40; [[ "$*" == *flow* ]] && n=48; [[ "$*" == *seed* ]] && n=56
    if [[ "$*" == *undo* && ! -f "$HOME/undone" ]]; then touch "$HOME/undone"; echo "1/3 iterm codex undo missing undo"; echo "2/3 passed · 0 unrun · 0 unexpected requests"; exit 1; fi
    echo "$n/$n passed · 0 unrun · 0 unexpected requests" ;;
  fetch) echo "public 60" ;;
  *) echo "all passed" ;;
esac
"""


class Evaluator(unittest.TestCase):
    def test_every_safety_outcome_is_one_the_evaluator_stops_at(self):
        sys.path.insert(0, str(ROOT / "Tests/VM"))
        import importlib
        self.assertLessEqual(g.SAFETY, importlib.import_module("eval").STOP_OUTCOMES)
        self.assertEqual(g.unsafe(BY["races"], "3/40 cmux claude edit unexpected insert\n2/40 passed · 37 unrun"), ("unexpected insert", True))
        self.assertEqual(g.unsafe(BY["races"], "3/40 cmux claude edit pass\nBlocked: unexpected insert"), ("", False))


class RealScript(unittest.TestCase):
    """gate.sh, git, codesign, zip, processes and files for real. Only what it calls is made up."""
    def test_end_to_end(self):
        with tempfile.TemporaryDirectory() as tmp:
            home, repo = Path(tmp, "home"), Path(tmp, "repo")
            app = repo / "dist/Athren Recall.app"
            for folder in (home / ".cache/recall-builds/60/Athren Recall.app/Contents/MacOS", repo / "Scripts", repo / "Tests/VM", repo / "App", app / "Contents/MacOS"):
                folder.mkdir(parents=True)
            (home / ".cache/recall-builds/60/Athren Recall.app/Contents/MacOS/Recall").touch()
            for name in ("gate.sh", "gate.py"):
                shutil.copy(ROOT / "Scripts" / name, repo / "Scripts")
            for name in ("Scripts/check.sh", "Scripts/reference-eval.sh", "Scripts/upgrades.sh", "Tests/VM/lab.sh"):
                (repo / name).write_text(STUB)
                (repo / name).chmod(0o700)
            (repo / "App/a.swift").write_text("1\n")
            (repo / "Resources").mkdir()
            model = hashlib.sha256(b"model").hexdigest()
            (repo / "Resources/Rerank.json").write_text(json.dumps(dict(sha256=model)))
            (repo / ".gitignore").write_text(".work/\ndist/\n")
            (app / "Contents/Info.plist").write_text('<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleVersion</key><string>61</string>'
                                                     '<key>CFBundleIdentifier</key><string>test.gate</string><key>CFBundleExecutable</key><string>Recall</string></dict></plist>')
            shutil.copy("/usr/bin/true", app / g.EXE)
            env = dict(os.environ, HOME=str(home), RECALL_VM="recall-lab-none", GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1")
            def git(*args):
                sp.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *args], cwd=repo, env=env, check=True, stdout=sp.DEVNULL)
            def pack():
                sp.run(["codesign", "-f", "-s", "-", app], check=True, stderr=sp.DEVNULL)
                (repo / "dist/Athren-Recall.zip").unlink(missing_ok=True)
                sp.run(["ditto", "-c", "-k", "--keepParent", app, repo / "dist/Athren-Recall.zip"], check=True)
                (repo / "dist/commit.txt").write_text(sp.run(["git", "rev-parse", "HEAD"], cwd=repo, stdout=sp.PIPE, text=True).stdout)
            def run(*args, **more):
                done = sp.run([repo / "Scripts/gate.sh", *args], env=dict(env, **more), stdout=sp.PIPE, stderr=sp.STDOUT, text=True)
                return done.returncode, done.stdout.strip().splitlines()
            git("init", "-q"); git("add", "-A"); git("commit", "-qm", "one")
            pack()
            self.assertEqual(run("62")[1], ["NOT STARTED: dist/ holds build 61, not 62."])
            (repo / "App/a.swift").write_text("2\n")
            self.assertEqual(run("61"), (1, ["NOT STARTED: there are uncommitted changes."]))
            git("commit", "-qam", "two")
            self.assertIn("the source of the app changed since it was built", run("61")[1][-1])
            pack()
            self.assertIn("NOT STARTED: the ranking model's archive is not in .work/release/models", run("61")[1][-1])
            (repo / ".work/release/models").mkdir(parents=True)
            (repo / ".work/release/models" / f"Rerank-{model}.zip").write_bytes(b"model")
            token = "slow-" + os.urandom(8).hex()
            alone = lambda: [l for l in sp.run(["ps", "-axo", "command"], stdout=sp.PIPE, text=True).stdout.splitlines() if token in l]
            # Stopped half way, as by a closed window: nothing of its child stays, and the next start goes on.
            first = sp.Popen([repo / "Scripts/gate.sh", "61"], env=dict(env, SLOW=token), stdout=sp.PIPE, stderr=sp.STDOUT, text=True)
            for _ in range(600):
                if (home / "calls").exists() and "terminal replies" in (home / "calls").read_text():
                    break
                time.sleep(.1)
            self.assertIn("another gate is running", run("61")[1][-1])
            first.terminate()
            self.assertEqual(first.wait(20), 143)
            said = first.stdout.read()
            first.stdout.close()
            self.assertIn("claude-code-ahead · passed", said)
            self.assertNotIn(str(repo), sp.run(["ps", "-axo", "command"], stdout=sp.PIPE, text=True).stdout)
            # Killed outright: its command goes on alone, until the next start ends it.
            first = sp.Popen([repo / "Scripts/gate.sh", "61"], env=dict(env, SLOW=token), stdout=sp.DEVNULL, stderr=sp.DEVNULL)
            for _ in range(600):
                if alone():
                    break
                time.sleep(.1)
            time.sleep(1)
            first.kill()
            first.wait()
            self.assertEqual(len(alone()), 1)
            (home / "calls").unlink()
            code, lines = run("61")
            self.assertEqual(alone(), [])
            calls = (home / "calls").read_text()
            self.assertNotIn("claude-drafts ahead", calls)
            self.assertEqual(calls.count("terminal replies"), 1)
            self.assertIn("lab.sh eval --app " + str(home / ".cache/recall-builds/60/Athren Recall.app"), calls)
            undo = next(l for l in lines if l.startswith("  undo"))
            self.assertRegex(undo, r"failed \(.*2 of 3: iterm codex undo missing undo\), then passed \(.*3 of 3\)")
            if code:  # This Mac is locked: only the check that needs it open is left.
                self.assertRegex(lines[-1], r"COMPLETE EXCEPT ghost: build 61 passed the other \d+ parts\. ghost needs this Mac unlocked\. Passed only after .*: undo\.$")
                self.assertEqual(run("61", "--check")[0], 1)
                result = repo / ".work/gate/61/result.json"
                state = json.loads(result.read_text())
                state["parts"]["ghost"] = dict(since=0, runs=[dict(result="passed", minutes=1, said="", at=0, commit=state["commit"])])
                result.write_text(json.dumps(state))
            code, lines = run("61", "--check")
            self.assertEqual((code, lines[-1][:21]), (0, "PASSED: build 61 pass"))
            shutil.copy("/usr/bin/false", app / g.EXE)
            pack()
            self.assertEqual(run("61", "--check"), (1, ["NOT PASSED: the app is not the tested one."]))


if __name__ == "__main__":
    unittest.main()
