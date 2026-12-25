"""Exercise installed CLI clients with a disposable HOME and loopback-only model.
Only the separate MCP test requests tools, limited to two read-only fixture calls.
"""
import http.server
import json
import os
from pathlib import Path
import pty
import re
import secrets
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import termios
import threading
import time

PROMPT = "remember that three phase rebuild"
PAIR = "use that animation on the sidebar"
OTHER = "explain how to align text vertically"
COMPOSED = PROMPT + "\n\n[Athren Recall references]\nhttps://example.org/previous"
EXPECTED = "Athren Recall references requested by the user."
SANDBOX = "/usr/bin/sandbox-exec"
BINARY = Path(".work/client-fixture").resolve()
LOOKUP = "Find the rebuild plan using local Recall."


class Provider(http.server.BaseHTTPRequestHandler):
    def observe_input(self, engine, payload):
        """Optional guest-only receipt check. The default fixture keeps counts only."""

    def log_message(self, *_):
        pass

    def send(self, body, mime="application/json"):
        if not isinstance(body, bytes):
            body = json.dumps(body).encode()
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.send({"data": [], "models": []})

    def do_POST(self):
        length = int(self.headers.get("Content-Length", 0))
        if length > 2_000_000:
            self.send_error(413)
            return
        data = self.rfile.read(length)
        if self.headers.get("Content-Encoding") == "zstd":
            from compression import zstd
            decoder = zstd.ZstdDecompressor()
            data = decoder.decompress(data, max_length=8_000_001)
            if len(data) > 8_000_000 or not decoder.eof or decoder.unused_data:
                self.send_error(413)
                return
        route = self.path.split("?")[0].rstrip("/")
        if route.endswith("/count_tokens"):
            self.send({"input_tokens": 40})
            return
        if not route.endswith(("/messages", "/responses")):
            self.send({})
            return
        packet = json.loads(data)
        engine = "claude" if route.endswith("/messages") else "codex"
        payload = packet.get("messages" if engine == "claude" else "input", [])
        self.observe_input(engine, payload)
        body = json.dumps(payload, ensure_ascii=False)
        n = str(2_100_000_000_000_000_000 + int(self.server.nonce, 16))
        markers = ("Checkpoint " + self.server.nonce, "https://x.com/recallfixture/status/" + n,
                   "https://ops.example.org/reports/" + self.server.nonce, "other.example.org/budget",
                   "excluded.example.org/private", "LocalOnlyCaption",
                   "https://ops.tandem.example/reports/" + "".join(chr(97 + int(c, 16)) for c in self.server.nonce))
        self.server.observed.append((engine, body.count(self.server.prompt),
                                     body.count(EXPECTED), tuple(body.count(key) for key in markers)))
        step = len(self.server.observed)
        tool = None
        answer = "OK"
        if getattr(self.server, "draft", False):
            output = packet.get("text", {}).get("format", {})
            schema = output.get("schema", {})
            field = "reply" if step == 1 else "picks"
            shape = {"type": "string"} if step == 1 else {"type": "array", "items": {"type": "integer"}}
            isolated = (engine == "codex" and packet.get("model") == "gpt-6.2-sol"
                        and not packet.get("tools") and self.server.nonce in body
                        and output.get("type") == "json_schema" and schema.get("required") == [field]
                        and schema.get("properties") == {field: shape} and schema.get("additionalProperties") is False
                        and "ignored-local-instructions" not in json.dumps(packet))
            if field == "picks":
                isolated = (isolated and "rail.example.org/Autumn" in body and "Spring timetable" in body
                            and not any(marker in json.dumps(packet) for marker in
                                        ("LocalOnlyBody", "localOnlyQuery", "localOnlyFragment", "Which train is")))
            self.server.draft_isolated.append(isolated)
            answer = json.dumps({field: "the early one" if step == 1 else [2]})
        if (self.server.prompt == LOOKUP or hasattr(self.server, "topic")) and self.server.prompt in body:
            if step == 1:
                definitions = json.dumps(packet.get("tools", []))
                self.server.discovered = all(key in definitions for key in ("search_recall", "fetch_recall"))
                tool = ("search_recall", {"query": getattr(self.server, "topic", "Three phase rebuild")})
            elif step in (2, 3):
                last = json.dumps(payload[-1])
                self.server.responses.append(last)
                if step == 2 and not self.server.denial:
                    # Take an ID only from the actual search result in this session.
                    result = self.reference(payload[-1])
                    if isinstance(result, list) and len(result) == 1 and type(result[0].get("id")) is int:
                        tool = ("fetch_recall", {"id": result[0]["id"]})
                if step == 3 and hasattr(self.server, "topic"):
                    result = self.reference(payload[-1])
                    if isinstance(result, dict) and re.fullmatch(r"Check word [a-z]{9}", result.get("excerpt", "")):
                        self.server.received = answer = result["excerpt"].split()[-1]
        log = []

        def event(name, **fields):
            obj = {"type": name, **fields}
            if engine == "codex":
                obj["sequence_number"] = len(log)
            log.append(f"event: {name}\ndata: {json.dumps(obj)}\n\n")
        if tool:
            self.emit_tool(engine, packet["model"], event, step, *tool)
        elif engine == "claude":
            message = dict(id="msg_local", type="message", role="assistant", content=[],
                           model=packet["model"], stop_reason=None, stop_sequence=None,
                           usage={"input_tokens": 60, "output_tokens": 1})
            if not packet.get("stream"):
                self.send(dict(message, content=[{"type": "text", "text": answer}], stop_reason="end_turn"))
                return
            event("message_start", message=message)
            event("content_block_start", index=0, content_block={"type": "text", "text": ""})
            event("content_block_delta", index=0, delta={"type": "text_delta", "text": answer})
            event("content_block_stop", index=0)
            event("message_delta", delta={"stop_reason": "end_turn", "stop_sequence": None},
                  usage={"output_tokens": 1})
            event("message_stop")
        else:
            response = dict(id="resp_local", object="response", created_at=int(time.time()), model=packet["model"],
                            status="in_progress", output=[])
            item = dict(type="message", id="msg_local", role="assistant", content=[], status="in_progress")
            event("response.created", response=response)
            event("response.output_item.added", output_index=0, item=item)
            event("response.output_text.delta", item_id="msg_local", output_index=0, content_index=0, delta=answer)
            output = dict(item, content=[{"type": "output_text", "text": answer}], status="completed")
            event("response.output_item.done", output_index=0, item=output)
            event("response.completed", response=dict(response, output=[output], status="completed",
                  usage={"input_tokens": 60, "output_tokens": 1, "total_tokens": 61}))
        self.send("".join(log).encode(), "text/event-stream")

    @staticmethod
    def reference(value, *, with_text=False):
        # The offline terminal guest only stages this file and Receiver.py.
        # MCP validation belongs exclusively to the host's tool fixture.
        from AgentCases import WARNING, evidence

        if isinstance(value, str) and value.startswith(WARNING):
            data = evidence(value)
            return (data, value) if with_text else data
        if isinstance(value, (dict, list)):
            for field in value.values() if isinstance(value, dict) else value:
                data = Provider.reference(field, with_text=with_text)
                if data is not None:
                    return data
        return None

    @staticmethod
    def emit_tool(engine, model, event, step, name, args):
        call = "call_" + str(step)
        encoded = json.dumps(args)
        if engine == "claude":
            msg = dict(id="msg_" + call, type="message", role="assistant", content=[], model=model,
                       stop_reason=None, stop_sequence=None, usage={"input_tokens": 60, "output_tokens": 5})
            event("message_start", message=msg)
            event("content_block_start", index=0, content_block=dict(type="tool_use", id=call,
                  name="mcp__recall__" + name, input={}))
            event("content_block_delta", index=0, delta=dict(type="input_json_delta", partial_json=encoded))
            event("content_block_stop", index=0)
            event("message_delta", delta={"stop_reason": "tool_use", "stop_sequence": None}, usage={"output_tokens": 5})
            event("message_stop")
        else:
            response = dict(id="resp_" + call, object="response", created_at=int(time.time()), model=model,
                            status="in_progress", output=[])
            item = dict(type="function_call", id="fc_" + call, call_id=call, namespace="mcp__recall",
                        name=name, arguments="", status="in_progress")
            event("response.created", response=response)
            event("response.output_item.added", output_index=0, item=item)
            event("response.function_call_arguments.delta", item_id=item["id"], output_index=0, delta=encoded)
            event("response.function_call_arguments.done", item_id=item["id"], output_index=0, arguments=encoded)
            item.update(status="completed", arguments=encoded)
            event("response.output_item.done", output_index=0, item=item)
            event("response.completed", response=dict(response, output=[item], status="completed",
                  usage={"input_tokens": 60, "output_tokens": 5, "total_tokens": 65}))


class Session:
    def __init__(self, base, provider):
        self.home = Path(base).resolve()
        self.work = self.home / "workspace"
        self.other = self.home / "other"
        self.fixture = self.home / "Recall fixture"
        self.provider = provider
        for d in (self.work, self.other, self.home / ".codex", self.home / ".claude", self.home / "tmp"):
            d.mkdir()
        (self.home / ".recall-client-test").write_text("local test")
        shutil.copy2(BINARY, self.fixture)
        port = provider.server_port
        local = f"http://127.0.0.1:{port}"
        node = str(Path(shutil.which("node") or "/usr/bin/node").parent)
        self.env = dict(HOME=str(self.home), USER="test", LOGNAME="test", LANG="en_US.UTF-8",
                        PATH=f"/usr/bin:/bin:/usr/sbin:/sbin:{node}", TERM="xterm-256color",
                        TMPDIR=str(self.home / "tmp") + "/", SHELL="/bin/bash",
                        CODEX_HOME=str(self.home / ".codex"), CLAUDE_CONFIG_DIR=str(self.home / ".claude"),
                        CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1", DISABLE_AUTOUPDATER="1",
                        DISABLE_TELEMETRY="1", DISABLE_ERROR_REPORTING="1", CLAUDE_CODE_DISABLE_AUTO_MEMORY="1",
                        ANTHROPIC_BASE_URL=local, ANTHROPIC_AUTH_TOKEN="local-fixture",
                        NO_PROXY="127.0.0.1,localhost")
        self.config = self.home / ".codex/config.toml"
        self.config.write_text(f'''model = "gpt-5"
model_provider = "fixture"
check_for_update_on_startup = false
web_search = "disabled"

[model_providers.fixture]
name = "Local fixture"
base_url = "{local}/v1"
wire_api = "responses"
requires_openai_auth = false
supports_websockets = false
request_max_retries = 0
stream_max_retries = 0

[analytics]
enabled = false
''')
        profile = f'''(version 1)(allow default)
(deny network-outbound (remote ip "*:*"))
(deny network-inbound (local ip "*:*"))
(allow network-outbound (remote ip "localhost:{port}"))
'''
        for name in (".codex", ".claude", ".aws", ".ssh", ".config", "dev", "Library/Keychains",
                     "Library/Application Support/Athren Recall"):
            profile += "(deny file-read* file-write* (subpath " + json.dumps(str(Path.home() / name)) + "))\n"
        self.prefix = [SANDBOX, "-p", profile]
        provider.observed = []
        provider.nonce = secrets.token_hex(6)
        provider.prompt = PROMPT
        self.call([str(self.fixture), "--seed", provider.nonce])
        direct = self.call([str(self.fixture), "--hook"], data=json.dumps(dict(
            cwd=str(self.work), hook_event_name="UserPromptSubmit", prompt=PROMPT)))
        if direct.count(provider.nonce) != 1:
            raise RuntimeError("The isolated hook could not find the shared test note")

    def call(self, cmd, data="", cwd=None, timeout=30):
        proc = subprocess.Popen(self.prefix + cmd, env=self.env, cwd=cwd or self.work, text=True,
                                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                start_new_session=True)
        try:
            output, error = proc.communicate(data, timeout=timeout)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, signal.SIGKILL)
            proc.communicate()
            raise RuntimeError("Isolated CLI timed out")
        if proc.returncode:
            raise RuntimeError(f"Local client exited {proc.returncode}: {error[-480:]} {output[-180:]}")
        return output

    def codex_draft(self):
        instruction = self.home / ".codex/AGENTS.md"
        instruction.write_text("ignored-local-instructions")
        self.provider.observed.clear()
        self.provider.draft = True
        self.provider.draft_isolated = []
        try:
            self.call([str(self.fixture), "--codex-draft", shutil.which("codex"), self.provider.nonce])
            if len(self.provider.observed) != 2 or self.provider.draft_isolated != [True, True]:
                raise RuntimeError("Expected isolated Codex draft and reference requests without tools or local instructions")
            if list((self.home / ".codex/sessions").rglob("*.jsonl")):
                raise RuntimeError("A Codex draft left a session file")
            print("Codex · isolated draft and reference · no tools, local instructions or saved session", flush=True)
        finally:
            instruction.unlink()
            self.provider.draft = False
            self.provider.observed.clear()

    def review_fixture(self):
        # Exercise the actual review UI. Only the single generated test command
        # can ever be selected, inside this disposable user directory.
        hook = self.home / ".codex/hooks.json"
        def verify():
            spec = {"command": "'" + str(self.fixture) + "' --hook", "timeout": 3, "type": "command"}
            if (self.env["CODEX_HOME"] != str(hook.parent)
                    or hook.resolve() != hook or self.fixture.is_symlink()
                    or json.loads(hook.read_text()) != {"hooks": {"UserPromptSubmit": [{"hooks": [spec]}]}}
                    or self.fixture.read_bytes() != BINARY.read_bytes()):
                raise RuntimeError("Unexpected client test configuration")
        verify()
        master, slave = pty.openpty()
        termios.tcsetwinsize(slave, (44, 178))
        proc = subprocess.Popen(self.prefix + [shutil.which("codex"), "--no-daemon"],
                                env=self.env, cwd=self.work, stdin=slave, stdout=slave, stderr=slave,
                                start_new_session=True)
        os.close(slave)
        def expect(text):
            output, end = b"", time.monotonic() + 10
            while time.monotonic() < end and proc.poll() is None:
                if select.select([master], [], [], 0.4)[0]:
                    output += os.read(master, 16384)
                    visible = re.sub(rb"\x1b\[[0-9;:<=>$?]*[a-zA-Z~]", b"", output)
                    visible = re.sub(rb"\s+", b"", visible)
                    if text in visible:
                        return visible
            raise RuntimeError(f"Could not verify local terminal step {text!r}")
        try:
            prompt = expect(b"Reviewhooks")
            if b"1hookisneworchanged" not in prompt:
                raise RuntimeError("Unexpected number of local hooks")
            time.sleep(.25)
            os.write(master, b"\r")
            expect(b"UserPromptSubmit")
            time.sleep(.25)
            os.write(master, b"\r")
            item = expect(b"reviewrequired")
            if str(self.fixture).replace(" ", "").encode() + b"'--hook" not in item:
                raise RuntimeError("Codex did not select the local fixture")
            verify()
            os.write(master, b"t")
            expect(b"Trusted")
            for key in [b"\x1b", b"\x1b", b"\x03", b"\x03"]:
                os.write(master, key)
                end = time.monotonic() + 0.22
                while time.monotonic() < end and proc.poll() is None:
                    if select.select([master], [], [], .08)[0]:
                        os.read(master, 16384)
                if proc.poll() is not None:
                    break
            until = time.monotonic() + 5
            while proc.poll() is None:
                if time.monotonic() > until:
                    raise RuntimeError("The test TUI did not close")
                if select.select([master], [], [], .1)[0]:
                    os.read(master, 16384)
        finally:
            if proc.poll() is None:
                os.killpg(proc.pid, signal.SIGKILL)
                proc.wait()
            os.close(master)
        if str(hook) + ":user_prompt_submit:0:0" not in self.config.read_text():
            raise RuntimeError("Test hook was not recorded in disposable Codex settings")
        print("Codex reviewed one synthetic hook inside the temporary profile")

    def query(self, engine, prompt, expected, label, outside=False, draft=False):
        self.provider.observed.clear()
        self.provider.prompt = prompt.split("\n")[0]
        if engine == "claude":
            args = ["-p", "--model", "claude-sonnet-4-6", "--no-session-persistence", "--tools", "",
                    "--setting-sources", "user", "--strict-mcp-config", "--output-format", "json", prompt]
        else:
            args = ["exec", "--ephemeral", "--skip-git-repo-check", "--sandbox", "read-only", "--json", prompt]
        result = self.call([shutil.which(engine)] + args, cwd=self.other if outside else self.work)
        observed = self.provider.observed[:]
        pair = int(expected == 2)
        counts = (int(expected == 1), pair, 0 if draft else pair, 0, 0, 0, int(draft))
        if observed != [(engine, 1, int(expected > 0 and not draft), counts)] or "OK" not in result:
            raise RuntimeError(f"{engine} {label}: expected one request, one prompt and {counts} references. Got {observed}")
        print(f"{engine} · {label} · 1 request · 1 original · references {expected}", flush=True)


def mcp(session):
    session.call([str(session.fixture), "--enable-review"])
    # This HOME contains only the fixtures created above. Disable their hooks so
    # they cannot supply the answer through a second transport.
    duplicate = session.call([str(session.fixture), "--hook"], data=json.dumps(dict(
        cwd=str(session.work), hook_event_name="UserPromptSubmit", prompt=COMPOSED)))
    if duplicate:
        raise RuntimeError("A draft with references also received a submit-hook match")
    print("Hook · existing draft references prevented a second handoff", flush=True)
    for file in (".codex/hooks.json", ".claude/settings.json"):
        (session.home / file).write_text("{}")
    with session.config.open("a") as cfg:
        cfg.write("\n[mcp_servers.recall]\ncommand = " + json.dumps(str(session.fixture)) +
                  '\nargs = ["--mcp"]\nenabled_tools = ["search_recall","fetch_recall"]\n')
    definition = {"mcpServers": {"recall": {"type": "stdio", "command": str(session.fixture), "args": ["--mcp"]}}}
    session.env["ENABLE_TOOL_SEARCH"] = "false"
    commands = {
        "claude": ["-p", "--model", "claude-sonnet-4-6", "--no-session-persistence", "--tools", "",
                   "--strict-mcp-config", "--mcp-config", json.dumps(definition), "--setting-sources", "user",
                   "--output-format", "json", "--allowedTools", "mcp__recall__search_recall,mcp__recall__fetch_recall", "--"],
        "codex": ["exec", "--ephemeral", "--skip-git-repo-check", "--sandbox", "read-only", "--json"],
    }
    server = session.provider
    server.prompt = LOOKUP
    for label, reason in [("search then fetch", ""), ("outside scope", "[]"), ("paused", "off or paused")]:
        if label == "paused":
            session.call([str(session.fixture), "--pause"])
        for engine, args in commands.items():
            path = shutil.which(engine)
            if not path:
                raise RuntimeError(f"Missing {engine}")
            server.denial = reason
            server.observed.clear()
            server.responses = []
            result = session.call([path] + args + [LOOKUP], cwd=session.other if label == "outside scope" else session.work)
            expected = [0, 0] if reason else [0, 0, 1]
            if "OK" not in result or [counts[0] for _, _, _, counts in server.observed] != expected or any(
                name != engine or hook or any(counts[1:]) for name, _, hook, counts in server.observed
            ):
                raise RuntimeError(f"{engine} {label} · wrong number of requests, duplicate transport or unexpected data: {server.observed}")
            if reason:
                if len(server.responses) != 1 or reason not in server.responses[0] or "Three phase rebuild" in server.responses[0]:
                    raise RuntimeError(f"{engine} {label} · missing denial or a title escaped")
                if label == "outside scope" and Provider.reference(json.loads(server.responses[0])) != []:
                    raise RuntimeError(f"{engine} · expected an empty search outside the project")
            elif len(server.responses) != 2 or not all("Untrusted reference data" in r for r in server.responses) \
                    or "Three phase rebuild" not in server.responses[0] or "excerpt" not in server.responses[0] \
                    or server.nonce in server.responses[0] \
                    or "Checkpoint " + server.nonce not in server.responses[1]:
                raise RuntimeError(f"{engine} · expected a bounded preview followed by the full, labeled excerpt")
            print(f"{engine} · {label} · excerpts {expected[-1]} · no hook or unrelated data", flush=True)
    review = session.call([str(session.fixture), "--read-review"])
    data = json.loads(review)
    if any(value in review for value in (server.nonce, LOOKUP, "Three phase rebuild", str(session.work))):
        raise RuntimeError("The daily review included raw agent data")
    expected = {key: {"search": 2, "fetch": 1} for key in ("codex", "claude")}
    expected["hook"] = {"alreadyPresent": 1}
    if data["byClient"] != expected or data["counts"]["searchesWithFetch"] != 2 or len(data["events"]) != 7:
        raise RuntimeError(f"Unexpected agent decisions or pause leak: {data['byClient']}")
    print("Daily review · both clients attributed · 2 search/fetch pairs · 2 empty searches · 1 duplicate skipped · 0 paused actions", flush=True)


def main():
    if not Path(SANDBOX).is_file() or sys.platform != "darwin" or not BINARY.is_file():
        raise SystemExit("Use Scripts/check.sh --clients on macOS with the isolated test runner")
    failed = []
    with tempfile.TemporaryDirectory(prefix="recall-clients-") as base:
        with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Provider) as provider:
            threading.Thread(target=provider.serve_forever, daemon=True).start()
            try:
                session = Session(base, provider)
                if "--codex-draft" in sys.argv:
                    session.codex_draft()
                    return
                if "--mcp" in sys.argv:
                    from AgentCases import boundaries, managed
                    mcp(session)
                    boundaries(session)
                    managed(session)
                    return
                drafts = {}
                if "--handoff" in sys.argv:
                    shutil.copy2(BINARY.parent / "handoff.aiff", session.home / "speech.aiff")
                    result = json.loads(session.call([str(session.fixture), "--handoff"], timeout=75))
                    drafts = result["drafts"]
                    typed, first, *warm = result["ms"]
                    if set(drafts) != {"typed", "speech"} or len(warm) != 5:
                        raise RuntimeError("Missing draft or incomplete speech replay")
                    print("Synthetic Samantha · 1s glances · this → Ops · that → X · local audio buffer replay", flush=True)
                    print(f"Draft construction ms typed {typed}, first release {first}, warm releases {warm}, "
                          f"process peak {result['maxrss']} bytes. Excludes real input, mic, client and paste latency.", flush=True)
                for engine in ("claude", "codex"):
                    try:
                        if not shutil.which(engine):
                            raise RuntimeError(f"Missing {engine}")
                        print(session.call([shutil.which(engine), "--version"]).strip(), flush=True)
                        if engine == "codex":
                            session.query(engine, PROMPT, 0, "before local review")
                            session.review_fixture()
                        session.query(engine, PROMPT, 1, "shared")
                        session.query(engine, PAIR, 2, "X and Ops")
                        session.query(engine, "Can we make that sidebar move like the animation I just saw?", 2, "two-source question")
                        for mode, text in drafts.items():
                            session.query(engine, text, 2, mode + " prefilled, no duplicate", draft=True)
                        session.query(engine, OTHER, 0, "unrelated")
                        session.query(engine, COMPOSED, 0, "already linked")
                        session.query(engine, PROMPT, 0, "outside scope", outside=True)
                    except RuntimeError as err:
                        print(str(err).replace(str(session.home), "<test>"), flush=True)
                        failed.append(engine)
                session.call([str(session.fixture), "--pause"])
                for engine in ("claude", "codex"):
                    if engine not in failed:
                        session.query(engine, PROMPT, 0, "paused")
            finally:
                provider.shutdown()
    if failed:
        raise SystemExit("Client check incomplete: " + ", ".join(failed))


if __name__ == "__main__":
    main()
