"""Loopback CLI fixture for a disposable macOS VM. Never save a request body."""
import base64
import http.server
import json
import os
from pathlib import Path
import re
import socketserver
import sys
import threading
import time

from Clients import Provider

ROOT = Path(__file__).resolve().parent


class Loopback(http.server.ThreadingHTTPServer):
    def server_bind(self):
        # A network-isolated Mac can take 30 seconds to reverse-resolve
        # 127.0.0.1. The fixture has a known interface and no DNS dependency.
        if self.server_address[0] != "127.0.0.1":
            raise ValueError("the fixture must run on loopback")
        socketserver.TCPServer.server_bind(self)
        self.server_name = "localhost"
        self.server_port = self.server_address[1]


def take_payload(engine, payload):
    """Only the final user turn can prove the right draft and ordered images."""
    last = next((p for p in reversed(payload) if isinstance(p, dict) and p.get("role") == "user"), {})
    parts = last.get("content", [])
    text, images = [], []
    for part in parts if isinstance(parts, list) else []:
        kind = part.get("type")
        if kind in ("text", "input_text"):
            text.append(part["text"])
        elif kind == "image" and engine == "claude":
            source = part["source"]
            if source.get("type") != "base64":
                raise ValueError("not a received image")
            images.append(base64.b64decode(source["data"], validate=True))
        elif kind == "input_image" and engine == "codex":
            header, data = part["image_url"].split(",", 1)
            if not header.startswith("data:image/") or not header.endswith(";base64"):
                raise ValueError("not a received image")
            images.append(base64.b64decode(data, validate=True))
    return "".join(text), images


def matches_cache(path, image):
    # Only the disposable client's synthetic cache. Never resolve a free-form
    # user path supplied in a model request.
    try:
        return (path.resolve(strict=True) == path and path.is_file()
                and path.stat().st_size == len(image) and path.read_bytes() == image)
    except OSError:
        return False


def verify_turn(engine, payload, expected, images=()):
    # Check every block for file disclosures. The CLI may add a reminder or
    # image wrapper, but the original typed draft must be its own intact block.
    last = next((p for p in reversed(payload) if isinstance(p, dict) and p.get("role") == "user"), {})
    parts = last.get("content", [])
    words = [p.get("text", "") for p in parts if isinstance(p, dict)]
    user = [s for s in words if expected["draft"] in s]
    text = user[0] if len(user) == 1 else ""
    all_text = "".join(words)
    marker, urls = expected["marker"], expected["urls"]
    # Codex protocol wraps each delivered image with its own local clipboard
    # temp name. Account for these separately, strictly adjacent to the bytes.
    # They do not prove delivery, and no path is allowed in the draft itself.
    wrapper = re.compile(r'<image name=\[Image #(\d+)\] path="/Users/admin/term/home/tmp/codex-clipboard-[\w-]+\.png">')
    temps = []
    if engine == "codex":
        for i, block in enumerate(parts[:-2]):
            match = wrapper.fullmatch(block.get("text", ""))
            if (match and int(match.group(1)) == len(temps) + 1 and block.get("type") == "input_text"
                    and parts[i + 1].get("type") == "input_image" and parts[i + 2].get("text") == "</image>"):
                temps.append(i)
    if engine == "claude" and len(images) == 2:
        # Claude Code can append two source descriptors after its image
        # blocks. Only count these when the client's own files are byte-for-
        # byte the images we received, in one session, in that exact order.
        tag = re.compile(r'\[Image: source: (/private/tmp/claude-501/-Users-admin-term-home-dev-tandem-dashboard/'
                         r'[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}/images)/([12])\.png\]')
        session = None
        for i, block in enumerate(parts):
            match = tag.fullmatch(block.get("text", ""))
            if not match or block.get("type") != "text":
                continue
            directory, n = match.groups()
            if int(n) == len(temps) + 1 and session in (None, directory) and matches_cache(
                    Path(directory) / (n + ".png"), images[int(n) - 1]):
                temps.append(i)
                session = directory
    other = "".join(word for i, word in enumerate(words) if i not in temps)
    paths = sum(other.count(value) for value in ("/Users/", ".jpg", "/shots/", "file://", "/tmp/", "/var/folders/"))
    metadata = dict(user=len(user), draft=all_text.count(expected["draft"]), links=text.count("http"), paths=paths, temps=len(temps))
    # Each client includes its own visible image tags in the text sent to
    # the provider, in addition to the two binary attachments.
    tags = "[Image #1] [Image #2]" if engine == "claude" else "[Image #1][Image #2]"
    ok = (
        engine == expected["client"] and text.startswith(expected["draft"])
        and ("literal" not in expected or text == expected["literal"] + tags and len(images) == 2)
        and metadata["draft"] == 1 and text.count(marker) == 1 and all_text.count(marker) == 1
        and metadata["links"] == 2 and text.count(urls[0]) == text.count(urls[1]) == 1
        and all(all_text.count(url) == 1 for url in urls)
        and text.index(urls[0]) < text.index(urls[1]) and paths == 0
    )
    return ok, metadata


def claude_turn(packet):
    """What Claude does for claude-drafts: blocks to answer with, and how long it thinks first."""
    messages = packet["messages"]
    def words(message):
        parts = message.get("content", "")
        return [parts] if isinstance(parts, str) else [p.get("text", "") for p in parts if p.get("type") == "text"]
    if any("SUGGESTION MODE" in text for text in words(messages[-1])):
        return [dict(type="text", text="run the layout check")], 0
    # The request that started this turn, and how many tool results it already has.
    steps = 0
    for message in reversed(messages):
        if message["role"] != "user":
            continue
        asked = next((t.strip() for t in reversed(words(message)) if t.strip() and not t.startswith("<")), None)
        if asked:
            break
        steps += 1
    else:
        return [dict(type="text", text="OK")], 0
    tool = lambda n, name, **value: dict(type="tool_use", id=f"toolu_{steps}_{n}_{os.urandom(4).hex()}", name=name, input=value)
    if asked.startswith("think"):
        return [dict(type="text", text="The spacing is fixed.")], 25
    if asked.startswith("work") and steps < 12:
        return [dict(type="text", text=f"Step {steps + 1}: checking the menu spacing."),
                tool(0, "Bash", command=f"echo row {steps + 1} is 32 points; seq 1 6", description="Measure a row")], 0.7
    if asked.startswith("show the picture"):
        # Pictures in a transcript are cells of one private character with two or three marks each.
        marks = "\u0305\u030d\u030e\u0310\u0312\u033d\u033e\u033f"
        rows = ["│" + "".join("\U0010eeee" + marks[y] + marks[x % 8] + marks[0] for x in range(60)) + "│" for y in range(8)]
        return [dict(type="text", text="The menu now looks like this.\n\n```\n┌" + "─" * 60 + "┐\n" + "\n".join(rows) + "\n└" + "─" * 60 + "┘\n```")], 0
    if asked.startswith("ask me") and not steps:
        return [tool(0, "AskUserQuestion", questions=[dict(question="Which window size first?", header="Size", multiSelect=False,
                     options=[dict(label="Small", description="1024 points"), dict(label="Large", description="1800 points")])])], 0
    if asked.startswith("fix the auth"):
        return [dict(type="text", text="The auth flow now checks the session cookie, then the API key. A wrong password shows an error. The system prompt is unchanged.")], 0
    if asked.startswith("show the settings"):
        return [dict(type="text", text="DB_PASSWORD=tulip-gate-2")], 0
    if asked.startswith("start the helpers") and not steps:
        return [tool(n, "Agent", description=f"Check window size {n + 1}", prompt="think about window sizes",
                     subagent_type="general-purpose", run_in_background=True) for n in range(5)], 0
    if asked.startswith("explain"):
        return [dict(type="text", text="\n\n".join(f"Part {n}: the settings menu keeps its spacing in row {n}." for n in range(1, 31)))], 0
    return [dict(type="text", text="I changed the menu spacing to 32 points. The search field still uses 28.")], 0


class Logged(Provider):
    lock = threading.Lock()

    def reply_as_claude(self):
        packet = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        blocks, seconds = claude_turn(packet)
        time.sleep(seconds)
        usage = {"input_tokens": 60, "output_tokens": 20}
        stop = "tool_use" if blocks[-1]["type"] == "tool_use" else "end_turn"
        message = dict(id="msg_" + os.urandom(6).hex(), type="message", role="assistant", model=packet["model"], content=[],
                       stop_reason=None, stop_sequence=None, usage=usage)
        if not packet.get("stream"):
            return self.send(dict(message, content=blocks, stop_reason=stop))
        log = [("message_start", dict(message=message))]
        for index, block in enumerate(blocks):
            text = block["type"] == "text"
            log += [("content_block_start", dict(index=index, content_block=dict(block, **({"text": ""} if text else {"input": {}})))),
                    ("content_block_delta", dict(index=index, delta=dict(type="text_delta", text=block["text"]) if text
                                                 else dict(type="input_json_delta", partial_json=json.dumps(block["input"])))),
                    ("content_block_stop", dict(index=index))]
        log += [("message_delta", dict(delta=dict(stop_reason=stop, stop_sequence=None), usage=usage)), ("message_stop", {})]
        self.send("".join(f"event: {name}\ndata: {json.dumps(dict(type=name, **data))}\n\n" for name, data in log).encode(), "text/event-stream")

    def do_POST(self):
        if (ROOT / "home/scripted").is_file() and self.path.split("?")[0].rstrip("/").endswith("/messages"):
            return self.reply_as_claude()
        # Record each *attempt* before reading, even if a request is malformed.
        if self.path.split("?")[0].rstrip("/").endswith(("/messages", "/responses")):
            with self.lock:
                with (ROOT / "attempts").open("ab") as out:
                    out.write(b"1")
        super().do_POST()

    def observe_input(self, engine, payload):
        with self.lock:
            arm = ROOT / "armed.json"
            if not arm.is_file():
                return
            expected = json.loads(arm.read_bytes())
            arm.unlink()
            _, images = take_payload(engine, payload)
            ok, metadata = verify_turn(engine, payload, expected, images)
            print("receipt", engine, "images", len(images), "draft", metadata["draft"], "links", metadata["links"],
                  "paths", metadata["paths"], "client-temp", metadata["temps"], "user", metadata["user"], "ordered", ok, flush=True)
            if len(images) == 2:
                for i, image in enumerate(images):
                    (ROOT / f"received-{i}").write_bytes(image)
            tmp = ROOT / ".receipt"
            tmp.write_text(json.dumps({"input": ok, "count": len(images), **metadata}))
            tmp.replace(ROOT / "receipt.json")


def main():
    if ROOT != Path("/Users/admin/term") or not (ROOT.parent / ".recall-lab-ready").is_file():
        raise SystemExit("Use the disposable Recall VM")
    os.umask(0o077)
    with Loopback(("127.0.0.1", int(sys.argv[1])), Logged) as server:
        server.observed = []
        server.nonce = "000000000000"
        server.prompt = "use that animation on the sidebar"
        server.denial = ""
        server.responses = []
        server.serve_forever()


if __name__ == "__main__":
    main()
