"""Verify the installed clients' actual terminal rendering with no personal profile or external model."""
import http.server
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import threading
import time

from Clients import Provider, Session


def test_client(engine):
    # Every invocation gets a new environment, workspace and private tmux socket.
    with tempfile.TemporaryDirectory(prefix="recall-clients-") as base, \
            http.server.ThreadingHTTPServer(("127.0.0.1", 0), Provider) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        session = Session(base, server)
        home, work = session.home, session.work
        assert work.parent == home and work.resolve() == work and home == Path(base).resolve()
        (home / ".codex/hooks.json").unlink()
        (home / ".claude/settings.json").unlink()
        client = shutil.which(engine)
        tmux = shutil.which("tmux")
        socket = str(home / "pane")
        if not tmux or not client or os.path.lexists(socket):
            raise RuntimeError("Need tmux, a new socket and both CLI clients")
        print(session.call([client, "--version"]).strip(), flush=True)

        def command(*args, data="", check=True):
            result = subprocess.run([tmux, "-S", socket, "-f", "/dev/null", *args],
                                    timeout=8, input=data, text=True, capture_output=True,
                                    cwd=work, env=session.env)
            if check and result.returncode:
                raise RuntimeError(f"Local terminal {args[0]} failed")
            return result.stdout

        def screen():
            return command("capture-pane", "-p")

        def wait_for(needle):
            until = time.monotonic() + 8
            while time.monotonic() < until:
                pane = screen()
                if needle in pane:
                    time.sleep(.2)
                    return screen()
                time.sleep(.1)
            raise RuntimeError(f"{engine} did not reach {needle!r}")

        def confirm_fixture(needle):
            if needle not in wait_for(needle) or list(work.iterdir()) or work.resolve() != home / "workspace":
                raise RuntimeError("Expected an empty, isolated test directory")
            command("send-keys", "Enter")

        def settled_prompt(text):
            # Claude draws its welcome art asynchronously. Settle the fixture
            # before asking the parser, keeping the final whole-screen check.
            pane = wait_for(text)
            deadline = time.monotonic() + 6
            while time.monotonic() < deadline:
                time.sleep(.45)
                latest = screen()
                if latest.count(text) != 1 or server.observed:
                    raise RuntimeError("The isolated prompt changed while waiting for the client")
                if latest == pane:
                    return latest
                pane = latest
            raise RuntimeError("The local client was still redrawing. Nothing pasted.")

        try:
            args = ["--no-daemon"] if engine == "codex" else [
                "--tools", "", "--strict-mcp-config", "--setting-sources", "user"]
            command("new-session", "-d", "-x", "108", "-y", "35", "--", *session.prefix, client, *args)
            if engine == "claude":
                confirm_fixture("text style that looks best")
                confirm_fixture("Security notes:")
                pane = wait_for("Accessing workspace:")
                if str(work) not in pane or list(work.iterdir()):
                    raise RuntimeError("Claude is not in the temporary empty workspace")
                if "❯ No, exit" in pane:
                    command("send-keys", "Down")
                confirm_fixture("❯ Yes, I trust this folder")
                before = wait_for("shift+tab to cycle")
                if not re.search(r"^❯[ \u00a0]*$", before, re.M):
                    raise RuntimeError("Expected the empty Claude prompt")
            else:
                wait_for("› Ask Codex to do anything")
                # Session-only built-in command, never save a personal title setting.
                title = "/title app-name project-name"
                command("send-keys", "-l", title)
                confirm_fixture("› " + title)
                before = wait_for("› Ask Codex to do anything")
            # No Return after this point. Only the fixed sample and reviewed,
            # single-line reference suffix enter the disposable prompt.
            prompt = "Make this move like that."
            command("send-keys", "-l", prompt)
            typed = settled_prompt(prompt)
            metadata = command("display-message", "-p", "#{pane_title}").strip()
            payload = dict(before=before[-720:], typed=typed[-720:], title=metadata, client=engine)
            result = subprocess.run([".work/test-app", "--terminal"], input=json.dumps(payload),
                                    timeout=10, text=True, capture_output=True)
            if result.returncode:
                raise RuntimeError("Parser rejected terminal fixture: " + result.stdout[:140])
            suffix = result.stdout
            # The reference block header (Draft.header), since build 52.
            marker = "The following are references:"
            if (not suffix.startswith("      " + marker) or not suffix.isprintable()
                    or suffix.count("https://") != 2):
                raise RuntimeError(f"{engine} rejected the reference block before paste")
            latest = screen()
            if latest != typed:
                # Only row numbers are diagnostic. Do not retain terminal contents.
                changed = [i + 1 for i, (a, b) in enumerate(zip(typed.splitlines(), latest.splitlines())) if a != b]
                raise RuntimeError(f"{engine} changed before paste on rows {changed}. Nothing pasted.")
            command("load-buffer", "-", data=suffix)
            command("paste-buffer", "-d", "-p")
            time.sleep(.7)
            output = screen()
            if server.observed or output.count(prompt) != 1 or re.sub(r"\s+", "", output).count(marker.replace(" ", "")) != 1:
                raise RuntimeError("Unexpected client submission or altered prompt")
            # Normal wrapping and NBSP are part of terminal presentation.
            flat = re.sub(r"\s+", "", output)
            for url in re.findall(r"https://\S+", suffix):
                if flat.count(url) != 1:
                    raise RuntimeError("Could not verify an exact URL in the terminal")
            print(f"{engine} · 108×35 · live PTY · empty or hint, typed line, 2 exact links, "
                  "0 model requests. No macOS AX or general clipboard involved.", flush=True)
        finally:
            command("kill-server", check=False)
            server.shutdown()
            # Allow the terminal child to flush its private configuration on exit.
            time.sleep(.7)


if __name__ == "__main__":
    for name in ("codex", "claude"):
        test_client(name)
