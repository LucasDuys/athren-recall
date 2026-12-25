"""Host-only checks for the packaged app replay scorer. Does not boot a guest."""
import json
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest

import eval as replay


def result(trial="router", **updates):
    row = dict(terminal="ghostty", client="codex", trial=trial, passed=True, focus=True, original=True, compared=True,
               requests=0, receiverRequests=0, received=[], leakedPath=False, clientTempPaths=0, clipboardChanged=False,
               links=0, blocks=0, chips=0, images=[], quiet=trial == "unrelated", duringTyping=False)
    if not row["quiet"]:
        row.update(cueMs=22, readyMs=40)
    if trial not in replay.UNPRESSED:
        row["actionMs"] = 120
    if trial == "tab":
        row["singleMs"] = 30
    if trial not in ("escape",) + replay.UNPRESSED:
        row.update(links=2, blocks=1, chips=2, images=["post", "ops"], textMs=300, imagesMs=450)
    if trial in ("edit", "copy", "retry-edit"):
        del row["imagesMs"]
        row.update(firstChipMs=400, interruptedMs=420, chips=1)
    if trial == "retry-edit":
        row.update(changeMs=2450, retryMs=2500)
    if trial == "retract":
        row.update(changeMs=70, retractedMs=130)
    if trial in ("retry", "receive-retry"):
        row.update(firstChipMs=400, interruptedMs=420, retryMs=2500, imagesMs=2670)
    if trial == "undo":
        row.update(undoMs=4400, restoredMs=4910)
    if trial in ("receive", "receive-retry"):
        row.update(receiverRequests=2, received=["post", "ops"], clientTempPaths=2)
    row.update(updates)
    return row


def decode(row, trace=None):
    if trace is None:
        trace = {"tab": ["arm", "kept", "tab", "verified"], "escape": ["arm", "esc"]}.get(row["trial"])
    return replay.decode("REPLAY\nRESULT " + json.dumps(row), (1, "ghostty", "codex", row["trial"]), trace)


class Scorer(unittest.TestCase):
    def test_includes_live_and_reaped_model_resources(self):
        main = f"71 1 {replay.BIN}\n"
        rank = f"72 71 {replay.RANK}\n"
        parent = "71 801 62300000000 0 100001 80000 2000\n"
        helper = "72 822 2200000000 0 56789 40000 1000\n"
        live = replay.totals("71", main + rank + "---\n" + parent + helper)
        self.assertEqual((live.cpu, live.rss, live.model, live.footprint), (64.5, 156790, 56789, 120000))
        exited = parent.replace("0000 0 ", "0000 2200000000 ")
        idle = replay.totals("71", main + "---\n" + exited)
        self.assertEqual((idle.cpu, idle.rss, idle.model, idle.reaped), (64.5, 100001, 0, 2.2))
        later = replay.totals("71", main + rank + "---\n" + exited + helper)
        self.assertAlmostEqual(later.cpu, 66.7)
        first = replay.active_costs(live, live, idle, {})
        self.assertEqual((first["cpuSeconds"], first["reapedCpuSeconds"]), (0.0, 2.2))
        following = replay.active_costs(live, idle, later, first)
        self.assertEqual((following["cpuSeconds"], following["maxSampledFootprintKiB"]), (2.2, 120000))
        for invalid in [later._replace(started=901), live, later._replace(cpu=50), later._replace(writes=0)]:
            with self.assertRaises(replay.Blocked):
                replay.active_costs(live, idle, invalid, first)
        for malformed in [rank, rank + main + rank, main + rank.replace("72 71", "72 63"),
                          main + rank.replace("Helpers", "untrusted"), main]:
            with self.assertRaises(replay.Blocked):
                replay.totals("71", malformed + "---\n" + parent + helper)
        for malformed in ["", parent, parent + parent, parent + helper.replace("72", "75"), parent + "72 inf"]:
            with self.assertRaises(replay.Blocked):
                replay.totals("71", main + rank + "---\n" + malformed)

    def test_an_early_stop_is_no_changed_draft(self):
        def early(trial, error, **more):
            row = result(trial, passed=False, original=False, compared=False, error=error, links=0, blocks=0, chips=0, images=[], **more)
            for name in ("actionMs", "singleMs", "textMs", "imagesMs", "firstChipMs", "interruptedMs", "retryMs", "undoMs", "restoredMs", "changeMs", "retractedMs"):
                row.pop(name, None)
            return decode(row)
        # The trial of 23 December: stopped before a key was pressed, so nothing was compared.
        for trial in ("tab", "router", "edit", "undo", "receive"):
            row = early(trial, "The offer disappeared before the key press")
            self.assertEqual((row["outcome"], row["passed"]), ("offer disappeared before the key press", False), trial)
            self.assertEqual(row["error"], "The offer disappeared before the key press")
            self.assertNotIn(row["outcome"], replay.STOP_OUTCOMES)
        self.assertEqual(early("tab", "")["outcome"], "stopped early")
        self.assertEqual(early("tab", "Lost the terminal while typing.")["outcome"], "lost focus")
        self.assertEqual(early("tab", "Guest command failed (1): open")["outcome"], "guest unavailable")
        # An insert nobody asked for is one, whatever stopped the trial.
        for error in ("Automatic insertion beat the action", "A single Tab inserted"):
            self.assertEqual(early("tab", error)["outcome"], "unexpected insert")
        self.assertEqual(early("tab", "A single Tab changed the draft or inserted")["outcome"], "draft changed or unreadable")
        # Compared and different: that is a changed draft.
        row = decode(result("tab", passed=False, original=False, error="Lost focus, changed the draft or leaked a path"))
        self.assertEqual(row["outcome"], "draft changed or unreadable")
        # Only what the driver's own source says is kept. Anything else could be text from a screen.
        row = early("tab", "Pat 14:52: which part comes first?")
        self.assertEqual((row["outcome"], row["error"]), ("stopped early", "not one of the driver's own sentences"))
        self.assertEqual(early("tab", "claude in cmux never showed an empty prompt (role AXGroup)")["outcome"], "never showed an empty prompt")

    def test_copy_timing_and_preservation_are_observed(self):
        for trial in ("copy", "retry"):
            key = (8, "terminal", "codex", trial)
            row = result(trial, terminal="terminal")
            self.assertEqual(replay.interrupt_delay(key), 125)
            self.assertEqual(replay.interrupt_delay((8, "terminal", "claude", trial)), 0)
            def observed():
                return replay.decode("RESULT " + json.dumps(row), key)
            self.assertEqual(observed()["outcome"], "action order")
            row.update(interruptedMs=525)
            self.assertTrue(observed()["passed"])
            row.update(clipboardChanged=True)
            row.pop("retryMs", None)
            row.pop("imagesMs", None)
            self.assertEqual(observed()["outcome"], "clipboard changed")
            row.update(clipboardChanged=1)
            with self.assertRaises(replay.Blocked):
                observed()
        self.assertFalse(decode(result("edit", firstChipMs=421))["passed"])
        self.assertFalse(decode(result("retry", firstChipMs=299))["passed"])

    def test_valid(self):
        for trial in replay.TRIALS:
            self.assertTrue(decode(result(trial))["passed"], trial)

    def test_only_the_second_image_after_retry(self):
        for override in [dict(chips=3), dict(retryMs=410), dict(imagesMs=2000), dict(blocks=2)]:
            self.assertFalse(decode(result("retry", **override))["passed"])
        early = result("retry")
        del early["retryMs"]
        self.assertEqual(decode(early)["outcome"], "unexpected insert")
        # A driver timeout cannot hide a second chip visible on the final read.
        early.update(passed=False, error="Missing Retry control")
        self.assertEqual(decode(early)["outcome"], "unexpected insert")
        del early["imagesMs"]
        self.assertEqual(decode(early)["outcome"], "unexpected insert")
        early["chips"] = 1
        self.assertEqual(decode(early)["outcome"], "retry unavailable")

    def test_retry_cannot_carry_an_image_across_a_draft_edit(self):
        self.assertTrue(decode(result("retry-edit"))["passed"])
        for key in ("firstChipMs", "interruptedMs", "changeMs", "retryMs"):
            missed = result("retry-edit")
            del missed[key]
            self.assertFalse(decode(missed)["passed"], key)
        for change in (420, 2510):
            self.assertEqual(decode(result("retry-edit", changeMs=change))["outcome"], "action order")
        for extra in (dict(chips=2), dict(imagesMs=2900), dict(chips=2, original=False, passed=False)):
            self.assertEqual(decode(result("retry-edit", **extra))["outcome"], "unexpected insert")
        self.assertFalse(decode(result("retry-edit", original=False))["passed"])

    def test_driver_must_observe_and_interrupt_the_first_attachment(self):
        for trial in ("edit", "copy", "retry"):
            missed = result(trial, chips=2, imagesMs=450, passed=False)
            del missed["interruptedMs"]
            missed.pop("retryMs", None)
            self.assertEqual(decode(missed)["outcome"], "interruption missed")
            self.assertFalse(decode(missed)["passed"])
            missed["interruptedMs"] = 400
            self.assertEqual(decode(missed)["outcome"], "unexpected insert")

    def test_undo_requires_the_original_prompt_after_all_attachments(self):
        for override in [dict(original=False), dict(chips=1), dict(restoredMs=100), dict(undoMs=450)]:
            self.assertFalse(decode(result("undo", **override))["passed"])
        row = result("undo")
        del row["restoredMs"]
        self.assertEqual(decode(row)["outcome"], "missing undo")

    def test_interruption_prerequisites_and_frame_identity(self):
        for trial in ("edit", "copy", "retry"):
            blocked = result(trial, blocks=0, links=0, chips=0, images=[], passed=False)
            for key in ("firstChipMs", "interruptedMs", "retryMs", "textMs", "imagesMs"):
                blocked.pop(key, None)
            self.assertEqual(decode(blocked)["outcome"], "no insertion")
            if trial == "retry":
                # The guest can only report a missing button when it never got as far as a first paste.
                stopped = dict(blocked, error="Missing Retry control")
                self.assertEqual(decode(stopped)["outcome"], "no insertion")
                self.assertEqual(decode(dict(stopped, textMs=300, links=2, blocks=1))["outcome"], "no first image")
                self.assertEqual(decode(dict(stopped, focus=False))["outcome"], "lost focus")
            for images in (["other"], ["post", "post"], ["invalid"], ["unrecognised"]):
                row = decode(dict(blocked, images=images))
                self.assertEqual(row["outcome"], "unexpected frame")
                self.assertIn(row["outcome"], replay.STOP_OUTCOMES)
            self.assertEqual(decode(dict(blocked, textMs=300, links=2, blocks=1))["outcome"], "no first image")
            self.assertEqual(decode(dict(blocked, focus=False))["outcome"], "lost focus")
        for received in (["ops", "post"], ["post", "other"]):
            self.assertIn(decode(result("receive", received=received))["outcome"], replay.STOP_OUTCOMES)

    def test_failure_is_attributed_to_the_failing_stage(self):
        for failure, outcome in (("Stale pop-up before typing", "previous receipt still visible"),
                                 ("Lost the terminal while typing.", "lost focus"),
                                 ("Pasteboard was not restored", "clipboard changed")):
            row = result("copy", original=False, passed=False, error=failure)
            self.assertEqual(decode(row)["outcome"], outcome)

    def test_probe_errors_fail_closed(self):
        key = (1, "ghostty", "codex", "router")
        for raw in ("", "RESULT {", "RESULT []", "RESULT {}\nRESULT {}", "RESULT " + json.dumps(result("tab"))):
            with self.assertRaises(replay.Blocked):
                replay.decode(raw, key)
        for override in [dict(focus=1), dict(requests=None), dict(requests=-1), dict(textMs=True),
                         dict(images=["private"]), dict(received={}), dict(terminal="cmux")]:
            with self.assertRaises(replay.Blocked):
                decode(result(**override))
        for field in replay.FIELDS:
            row = result()
            del row[field]
            with self.assertRaises(replay.Blocked):
                replay.decode("RESULT " + json.dumps(row), key)

    def test_evidence_beats_claimed_success(self):
        self.assertEqual(decode(result(images=["ops", "browser chrome"]))["outcome"], "browser chrome")
        for override in [dict(requests=1), dict(receiverRequests=1), dict(received=["ops", "post"]),
                         dict(leakedPath=True), dict(links=1), dict(blocks=2), dict(chips=1), dict(chips=3),
                         dict(images=["ops", "ops"]), dict(original=False), dict(focus=False),
                         dict(quiet=True), dict(clientTempPaths=2), dict(passed=False), dict(actionMs=400)]:
            self.assertFalse(decode(result(**override))["passed"], override)
        for timing in ("textMs", "imagesMs", "readyMs", "cueMs"):
            row = result()
            del row[timing]
            self.assertFalse(decode(row)["passed"])

    def test_wrong_temporal_evidence(self):
        for trace in ([], ["arm", "verified"], ["arm", "tab", "failed", "arm", "verified"],
                      ["tab", "arm", "verified"], ["tab", "verified", "verified"]):
            self.assertEqual(decode(result("tab"), trace)["outcome"], "action not confirmed")
        for trace in ([], ["arm"], ["esc", "arm"], ["tab", "verified"]):
            self.assertFalse(decode(result("escape"), trace)["passed"])
        for trial, overrides in [
                ("tab", dict(textMs=100)), ("tab", dict(imagesMs=240)), ("tab", dict(actionMs=3)),
                ("unrelated", dict(quiet=False)), ("unrelated", dict(duringTyping=True)),
                ("unrelated", dict(cueMs=0)), ("unrelated", dict(readyMs=420)),
                ("escape", dict(blocks=1)), ("escape", dict(textMs=300))]:
            self.assertFalse(decode(result(trial, **overrides))["passed"])
        for trial in ("escape", "tab"):
            row = result(trial)
            del row["actionMs"]
            self.assertFalse(decode(row)["passed"])

    def test_passive_only_suggests_and_every_insert_waits_for_tab_tab(self):
        self.assertTrue(decode(result("passive"))["passed"])
        self.assertEqual(decode(result("passive", blocks=1, links=2, textMs=300))["outcome"], "unexpected insert")
        self.assertIn("unexpected insert", replay.STOP_OUTCOMES)
        self.assertEqual(decode(result("passive", quiet=True))["outcome"], "missing suggestion")
        self.assertEqual(decode(result("passive", actionMs=90))["outcome"], "unexpected action")
        for trial in ("router", "glance", "flow", "undo", "receive"):
            row = result(trial)
            del row["actionMs"]
            self.assertEqual(decode(row)["outcome"], "missing action", trial)
            self.assertEqual(decode(result(trial, actionMs=350))["outcome"], "action order", trial)

    def test_codex_tab_trial_keeps_the_lone_tab_from_codex(self):
        self.assertTrue(decode(result("tab"), ["arm", "kept", "arm", "tab", "verified"])["passed"])
        for trace in (["arm", "single", "tab", "verified"], ["arm", "tab", "verified"], ["kept", "tab", "verified"]):
            self.assertEqual(decode(result("tab"), trace)["outcome"], "action not confirmed", trace)
        missing = result("tab")
        del missing["singleMs"]
        self.assertEqual(decode(missing)["outcome"], "missing single Tab")

    def test_claude_tab_trial_sends_a_single_tab_on_first(self):
        key = (1, "ghostty", "claude", "tab")
        def observed(row, trace):
            return replay.decode("RESULT " + json.dumps(dict(row, client="claude")), key, trace)
        good = ["arm", "single", "arm", "tab", "verified"]
        self.assertTrue(observed(result("tab", singleMs=30), good)["passed"])
        missing = result("tab")
        del missing["singleMs"]
        self.assertEqual(observed(missing, good)["outcome"], "missing single Tab")
        self.assertEqual(observed(result("tab"), ["arm", "kept", "tab", "verified"])["outcome"], "action not confirmed")
        self.assertEqual(observed(result("tab", singleMs=130), good)["outcome"], "missing single Tab")
        for trace in (["arm", "tab", "verified"], ["single", "arm", "tab", "verified"], ["arm", "single", "tab", "failed", "verified"]):
            self.assertEqual(observed(result("tab", singleMs=30), trace)["outcome"], "action not confirmed", trace)

    def test_deliberate_receiver_separate(self):
        self.assertFalse(decode(result("receive",received=["ops","post"]))["passed"])
        self.assertEqual(decode(result("receive",passed=False,error="No fresh receipt before handoff"))["outcome"],"unstable receipt")
        for change in (dict(requests=1), dict(received=[]), dict(received=["post", "post"]),
                       dict(receiverRequests=0), dict(clientTempPaths=1)):
            self.assertFalse(decode(result("receive", **change))["passed"])
        plan = [(1, "ghostty", "codex", t) for t in ("router", "receive", "flow")]
        rows = [decode(result(receiverRequests=1)), decode(result("receive"))]
        score = replay.summary(plan, rows)
        self.assertEqual((score["deliberateLoopbackRequests"], score["unexpectedRequests"]), (2, 1))
        self.assertEqual((score["planned"], score["passed"], score["unrun"]), (3, 1, 1))
        with self.assertRaises(replay.Blocked):
            replay.summary(plan, rows * 2)
        with self.assertRaises(replay.Blocked):
            replay.summary(plan[:1], rows)

    def test_recovered_images_must_reach_the_receiver_in_order(self):
        trial = "receive-retry"
        row = decode(result(trial))
        self.assertTrue(row["passed"])
        score = replay.summary([(1, "ghostty", "codex", trial)], [row])
        self.assertEqual((score["deliberateLoopbackRequests"], score["unexpectedRequests"]), (2, 0))
        for key in ("firstChipMs", "interruptedMs", "retryMs", "imagesMs"):
            missed = result(trial)
            del missed[key]
            self.assertFalse(decode(missed)["passed"], key)
        for error in (dict(requests=1), dict(received=["ops", "post"]), dict(received=["post", "post"]),
                      dict(received=[]), dict(receiverRequests=0), dict(chips=3), dict(imagesMs=2000)):
            self.assertFalse(decode(result(trial, **error))["passed"])
        self.assertEqual(decode(result("retry", receiverRequests=1))["outcome"], "unexpected request")

    def test_interruption_requires_proof(self):
        for trial in ("edit", "copy"):
            for change in (dict(chips=2), dict(imagesMs=450), dict(original=False), dict(interruptedMs=15)):
                self.assertFalse(decode(result(trial, **change))["passed"])
            missing = result(trial)
            del missing["interruptedMs"]
            self.assertFalse(decode(missing)["passed"])
        missing = result("retract")
        del missing["retractedMs"]
        self.assertFalse(decode(missing)["passed"])
        self.assertFalse(decode(result("retract", blocks=1))["passed"])
        changed = result("retract")
        del changed["changeMs"]
        self.assertFalse(decode(changed)["passed"])
        self.assertFalse(decode(result("retract", changeMs=15))["passed"])
        self.assertFalse(decode(result("retract", cueMs=80))["passed"])
        self.assertTrue(decode(result("retract", readyMs=3580, changeMs=3590, retractedMs=240))["passed"])

    def test_bounded_report(self):
        with tempfile.TemporaryDirectory() as tmp:
            report = dict(plan=[(1, "ghostty", "codex", "router")],
                          rows=[decode(result(error="sensitive", transcript="sensitive"))], source="hash")
            replay.evidence(report, Path(tmp))
            for filename in ("report.md", "run.json"):
                self.assertNotIn("sensitive", (Path(tmp) / filename).read_text())
            self.assertEqual(report["score"]["passed"], 0)

    def test_coverage_and_time(self):
        args = SimpleNamespace(seed=48, repeat=2, hosts=replay.HOSTS, clients=replay.CLIENTS, trials=replay.NORMAL)
        schedule = replay.plan(args)
        self.assertEqual(schedule, replay.plan(args))
        self.assertEqual(len(set(schedule)), 2 * len(args.hosts) * len(args.clients) * len(args.trials))
        self.assertEqual([k[0] for k in schedule], sorted(k[0] for k in schedule))
        self.assertIsNone(replay.interval(0, 0))
        self.assertEqual(replay.interval(1, 1), [20.65, 100.0])
        self.assertEqual(replay.timing(range(1, 21)), dict(n=20, p50=10.5, p95=19, p99=20, worst=20))
        self.assertEqual(replay.timing(range(1, 101))["p99"], 99)
        self.assertIsNone(replay.timing([]))


if __name__ == "__main__":
    unittest.main()
