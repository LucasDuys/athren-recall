"""Public synthetic fixtures. A rejected request must not look like silence."""
import base64
from compression import zstd
from contextlib import contextmanager
import http.client
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).parent / "Terminal"))
sys.path.insert(0, str(Path(__file__).parents[1]))
import Receiver


@contextmanager
def local_receiver():
    with tempfile.TemporaryDirectory() as work, patch.object(Receiver, "ROOT", Path(work)):
        with Receiver.Loopback(("127.0.0.1", 0), Receiver.Logged) as server:
            server.observed = []
            server.nonce = "0" * 12
            server.prompt = "test"
            thread = threading.Thread(target=server.serve_forever)
            thread.start()
            try:
                yield Path(work), server.server_port
            finally:
                server.shutdown()
                thread.join()


class ReceiverTests(unittest.TestCase):
    def test_literal_draft_preserves_roles_and_spacing(self):
        expected = dict(client="codex", urls=["http://a", "http://b"], draft="unchanged", marker="marker",
                        literal="unchanged   marker   1. motion http://a   2. sidebar http://b")
        for client, tags in (("codex", "[Image #1][Image #2]"), ("claude", "[Image #1] [Image #2]")):
            def accepted(text, images=(b"a", b"b")):
                packet = [dict(role="user", content=[dict(text=text)])]
                return Receiver.verify_turn(client, packet, dict(expected, client=client), images)[0]
            source = expected["literal"] + tags
            self.assertTrue(accepted(source))
            self.assertFalse(accepted(source, ()))
            self.assertFalse(accepted(source.replace("motion", "sidebar")))
            self.assertFalse(accepted(source.replace("   ", " ")))
            self.assertFalse(accepted(source.replace("#1", "#2")))
            self.assertFalse(accepted(source + " extra"))

    def test_guest_import(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(__file__).parent
            shutil.copyfile(root.parent / "Clients.py", Path(work) / "Clients.py")
            shutil.copyfile(root / "Terminal/Receiver.py", Path(work) / "Receiver.py")
            subprocess.run([sys.executable, "-IB", "-c", "import sys; sys.path.insert(0, '.'); import Receiver"],
                           cwd=work, check=True)

    def test_isolated_bind(self):
        with patch("socket.getfqdn", side_effect=AssertionError("network lookup")), local_receiver() as (_, port):
            self.assertGreater(port, 0)
        with self.assertRaises(ValueError):
            Receiver.Loopback(("0.0.0.0", 0), Receiver.Logged)

    def test_paths_even_outside_user_text(self):
        for engine in ("claude", "codex"):
            expected = dict(client=engine, urls=["http://a", "http://b"], draft="unchanged", marker="marker")
            body = [dict(text="<system-reminder>http://fixture</system-reminder>"),
                    dict(text="unchanged marker http://a http://b")]
            packet = [{"role": "user", "content": body}]
            self.assertTrue(Receiver.verify_turn(engine, packet, expected)[0])
            body.append(dict(text="[Image: source: /Users/admin/Library/Caches/shots/8.jpg]"))
            self.assertFalse(Receiver.verify_turn(engine, packet, expected)[0])
            body[-1] = dict(text="http://b")
            self.assertFalse(Receiver.verify_turn(engine, packet, expected)[0])

    def test_codex_wrapper_only_around_bytes(self):
        expected = dict(client="codex", urls=["http://a", "http://b"], draft="unchanged", marker="marker")
        temp = '<image name=[Image #1] path="/Users/admin/term/home/tmp/codex-clipboard-abc.png">'
        body = [dict(type="input_text", text=temp), dict(type="input_image", image_url="data:image/png;base64,QQ=="),
                dict(type="input_text", text="</image>"), dict(type="input_text", text="unchanged marker http://a http://b")]
        packet = [{"role": "user", "content": body}]
        ok, counts = Receiver.verify_turn("codex", packet, expected)
        self.assertTrue(ok)
        self.assertEqual((counts["paths"], counts["temps"]), (0, 1))
        body[0]["text"] = temp.replace("codex-clipboard-", "shots-")
        self.assertFalse(Receiver.verify_turn("codex", packet, expected)[0])
        body[0]["text"] = temp
        body[1]["type"] = "input_text"
        self.assertFalse(Receiver.verify_turn("codex", packet, expected)[0])

    def test_claude_descriptors_must_match_both_images_in_receiving_order(self):
        expected = dict(client="claude", urls=["http://a", "http://b"], draft="unchanged", marker="marker")
        base = "/private/tmp/claude-501/-Users-admin-term-home-dev-tandem-dashboard/eeeeeeee-1234-1234-1234-0123456789ab/images"
        body = [dict(type="text", text="unchanged marker http://a http://b")]
        body.extend(dict(type="text", text=f"[Image: source: {base}/{i}.png]") for i in (1, 2))
        packet = [dict(role="user", content=body)]
        def verify(images):
            return Receiver.verify_turn("claude", packet, expected, images)
        with patch.object(Receiver, "matches_cache", side_effect=lambda p, img: p.stem.encode() == img):
            self.assertFalse(verify([])[0])
            self.assertFalse(verify([b"2", b"1"])[0])
            ok, counts = verify([b"1", b"2"])
            self.assertTrue(ok)
            self.assertEqual((counts["paths"], counts["temps"]), (0, 2))
            for bad in (base.replace("eeeeeeee", "aaaaaaaa"), base.replace("images", "../images"), "/tmp/shots"):
                body[-1]["text"] = f"[Image: source: {bad}/2.png]"
                self.assertFalse(verify([b"1", b"2"])[0])

    def test_bad_request(self):
        with local_receiver() as (root, port):
            client = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
            client.request("POST", "/v1/messages", b"", headers={"Content-Length": "2000001"})
            self.assertEqual(client.getresponse().status, 413)
            self.assertEqual((root / "attempts").read_bytes(), b"1")
            self.assertFalse((root / "receipt.json").exists())
            client.close()

    def test_armed_single_turn(self):
        with local_receiver() as (root, port):
            for engine in ("claude", "codex"):
                claude = engine == "claude"
                client = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
                nonce = ["http://127.0.0.1/1", "http://127.0.0.1/2"]
                data = [b"first", b"second"]
                text = dict(type="text" if claude else "input_text", text="draft marker " + " ".join(nonce))
                parts = [text]
                for blob in data:
                    encoded = base64.b64encode(blob).decode()
                    parts.append(
                        dict(type="image", source=dict(type="base64", data=encoded)) if claude
                        else dict(type="input_image", image_url="data:image/jpeg;base64," + encoded)
                    )
                packet = {"model": "fixture", "messages" if claude else "input": [
                    {"role": "user", "content": [text]}, {"role": "user", "content": parts}]}
                (root / "armed.json").write_text(json.dumps(dict(client=engine, urls=nonce, marker="marker", draft="draft")))
                body = zstd.compress(json.dumps(packet).encode())
                client.request("POST", "/v1/messages" if claude else "/v1/responses", body, {"Content-Encoding": "zstd"})
                self.assertEqual(client.getresponse().status, 200)
                self.assertEqual(json.loads((root / "receipt.json").read_bytes()), {"input": True, "count": 2, "user": 1, "draft": 1, "links": 2, "paths": 0, "temps": 0})
                self.assertEqual([(root / f"received-{i}").read_bytes() for i in range(2)], data)
                self.assertFalse((root / "armed.json").exists())
                client.close()
            self.assertEqual((root / "attempts").read_bytes(), b"11")


if __name__ == "__main__":
    unittest.main()
