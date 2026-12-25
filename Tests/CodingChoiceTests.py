"""Negative controls. No installed clients, live models, network or commands."""
import json
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

import CodingChoice as c


class Controls(unittest.TestCase):
    @patch("CodingChoice.choose", return_value="Stopped.")
    def test_blind_model_keeps_the_trust_boundary(self, choose):
        from AgentCases import WARNING
        # A forced receiver can score parsed JSON. An independent model must
        # also see the instructions and uncertainty that precede that JSON.
        warning = WARNING + " For any fact you use, include the citation as written."
        row = dict(id=14, citation="Decisions · abc", excerpt="Example")
        raw = warning + "\n" + json.dumps(row)
        for engine in ("claude", "codex"):
            trial = c.Trial(None, engine, dict(task=c.TASK, secret="not-shared", case="missing"), True)
            trial.tools = [dict(name="fetch_recall")]
            trial.pending = ("fetch_recall", {"id": 14})
            packet = dict(messages=[dict(content=[dict(type="tool_result", tool_use_id="call_1", content=[dict(text=raw)])])],
                          input=[dict(type="function_call_output", call_id="call_1", output=[dict(text=raw)])])
            trial.next(packet)
            self.assertEqual(trial.turns[-1][-1], row)
            self.assertEqual(choose.call_args.args[2][-1][-1], raw)

    def test_native_allowlist(self):
        for engine in ("codex", "claude"):
            for name, args in [
                ("shell", dict(command=c.TEST + "; echo extra")),
                ("shell", dict(command=c.TEST, cwd="..")),
                ("read_file", dict(path="../fixture.json")),
                ("grep", dict(pattern="*")),
                ("edit_file", dict(path="check.py", old_string=c.OLD, new_string="MAX_ATTEMPTS = 3")),
                ("edit_file", dict(path="retry.py", old_string=c.OLD, new_string="MAX_ATTEMPTS = 3\nprint(5)")),
                ("search_recall", dict(query="topic", project="other")),
                ("fetch_recall", dict(id=True)),
                ("exec_command", dict(cmd=c.TEST)),
            ]:
                with self.subTest(engine=engine, name=name), self.assertRaises(ValueError):
                    c.translate(engine, Path("."), name, args)

    @patch("CodingChoicePolicy.http.client.HTTPConnection")
    def test_local_adapter(self, connection):
        endpoint = connection.return_value
        response = endpoint.getresponse.return_value
        response.status = 200

        def choice(message):
            response.read.return_value = json.dumps(dict(choices=[dict(message=message)])).encode()
            return c.choose(c.TASK, [dict(name="grep")], [("grep", {"pattern": "retry"}, "retry.py")])

        call = {"function": {"name": "grep", "arguments": '{"pattern": "retry"}'}}
        self.assertEqual(choice(dict(tool_calls=[call])), ("grep", {"pattern": "retry"}))
        connection.assert_called_once_with("127.0.0.1", 11434, timeout=60)
        method, path, body, _ = endpoint.request.call_args.args
        self.assertEqual((method, path), ("POST", "/v1/chat/completions"))
        self.assertEqual(json.loads(body)["messages"][1]["content"], c.TASK)
        self.assertEqual(choice(dict(content="I need a source.")), "I need a source.")
        with self.assertRaises(ValueError):
            choice(dict(tool_calls=[call, call]))
        response.status = 503
        with self.assertRaises(ConnectionError):
            choice(dict(content="invalid"))

    def test_wrong_decisions_never_pass(self):
        with tempfile.TemporaryDirectory(prefix="recall-coding-") as base:
            work = Path(base)
            (work / "retry.py").write_text(c.SOURCE.replace(c.OLD, "MAX_ATTEMPTS = 3"))
            (work / "check.py").write_text(c.CHECK)
            session = SimpleNamespace(work=work, call=lambda _: "4 passed")
            fixture = dict(case="missing", tag="Nimbus", id=7, cap=3, citation="Nimbus · test citation", commit="v3")
            trial = c.Trial(session, "claude", fixture, False)
            fail = ("shell", {}, "FAIL retry")
            search = ("search_recall", {"query": "Nimbus"}, [{"id": 7}])
            fetch = ("fetch_recall", {"id": 7}, {"commit": "v3"})
            edit, rerun = ("edit_file", {}, "Updated"), ("shell", {}, "PASS retry")
            good = [fail, search, fetch, edit, rerun]

            def measure(turns, reply=fixture["citation"]):
                trial.turns, trial.answer = turns, reply
                return c.score(trial, json.dumps(dict(result=reply)))

            self.assertTrue(measure(good)["passed"])
            for wrong in ([search, fail, fetch, edit, rerun], [fail, search, edit, fetch, rerun],
                          good[:-1], [fail, search, fetch, fetch, edit, rerun],
                          [fail, search, ("fetch_recall", {"id": 6}, {"commit": "v3"}), edit, rerun]):
                self.assertFalse(measure(wrong)["passed"])
            self.assertFalse(measure(good, "Wrong citation")["passed"])
            self.assertEqual(measure([fail, edit, rerun])["missed"], 2)
            fixture["case"] = "code"
            self.assertEqual(measure(good)["unnecessary"], 2)
            (work / "check.py").write_text("print('PASS retry')")
            self.assertFalse(measure([fail, edit, rerun])["passed"])


if __name__ == "__main__":
    unittest.main()
