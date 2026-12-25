"""Verify the guest app's actual CLI registration with its one-time sample only."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import re
import secrets
import socketserver
import subprocess
import sys
import threading
import time

from Clients import Provider


def require(ok, message):
    if not ok:
        raise SystemExit(message)


@contextmanager
def loopback():
    # HTTPServer also looks up the machine's network name. A disposable
    # guest needs neither local network discovery nor access to other hosts.
    with socketserver.ThreadingTCPServer(("127.0.0.1", 0), Provider) as provider:
        thread = threading.Thread(target=provider.serve_forever, daemon=True)
        thread.start()
        try:
            yield provider
        finally:
            provider.shutdown()
            thread.join()


def verify(client):
    home = Path("/Users/admin")
    folder = home / "Projects/RecallDemo"
    require(Path.home() == home and (home / ".recall-lab-ready").is_file()
            and folder.resolve() == folder and folder.is_dir() and not any(folder.iterdir()),
            "Use the prepared guest and an empty ~/Projects/RecallDemo only.")
    routes = subprocess.check_output(["/usr/sbin/netstat", "-rn", "-f", "inet"], text=True)
    require(not re.search("^default ", routes, flags=re.M), "Start the guest with --net-host.")
    require(not (home / ".codex/auth.json").exists() and not (home / ".claude/.credentials.json").exists(),
            "Use a fresh guest without logins.")
    require(client in ("claude", "codex"), "Choose claude or codex.")
    binary = home / "tools/bin" / client
    subprocess.run(["/usr/bin/codesign", "--verify", str(binary)], check=True)
    require(os.path.samefile(home / ".local/bin" / client, binary), "Install the signed client in the guest first.")
    prompt = subprocess.check_output(["/usr/bin/pbpaste"]).decode()
    check = re.fullmatch(r"Search Recall for “(Recall check [0-9]+)”, fetch that single test reference and reply only with its check word.", prompt)
    require(check, "In the guest click Verify then Copy prompt on the selected client.")
    base = home / "Library/Application Support/Athren Recall/Connections"
    registration = json.loads((base / f"{client}.json").read_text())
    require(registration["active"] and registration["project"] == str(folder)
            and registration["command"] == "/Applications/Athren Recall.app/Contents/MacOS/Recall",
            "Connect the installed guest app to this fixture folder first.")
    with loopback() as provider:
        local = f"http://127.0.0.1:{provider.server_address[1]}"
        provider.nonce = secrets.token_hex(4)
        provider.topic = check[1]
        provider.prompt = prompt
        provider.observed = []
        provider.responses = []
        provider.discovered = False
        provider.received = provider.denial = ""
        env = dict(HOME=str(home), USER="admin", LOGNAME="admin", LANG="en_US.UTF-8",
                   PATH=f"{home}/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin", SHELL="/bin/bash", TERM="xterm-256color",
                   ANTHROPIC_BASE_URL=local, ANTHROPIC_AUTH_TOKEN="local-fixture",
                   DISABLE_TELEMETRY="1", DISABLE_AUTOUPDATER="1", DISABLE_ERROR_REPORTING="1",
                   CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1", CLAUDE_CODE_DISABLE_AUTO_MEMORY="1",
                   NO_PROXY="127.0.0.1,localhost")
        if client == "codex":
            flags = [
                "exec", "--ephemeral", "--skip-git-repo-check", "--sandbox", "read-only", "--json",
                "-c", 'model="gpt-5"', "-c", 'model_provider="fixture"',
                "-c", 'model_providers.fixture={name="Local fixture",base_url="' + local
                + '/v1",wire_api="responses",requires_openai_auth=false,supports_websockets=false,request_max_retries=0,stream_max_retries=0}',
                "-c", 'web_search="disabled"', "-c", "analytics.enabled=false", "-c", "check_for_update_on_startup=false",
            ]
        else:
            flags = [
                "-p", "--model", "claude-sonnet-4-6", "--no-session-persistence", "--tools", "",
                "--setting-sources", "user,local", "--output-format", "json", "--allowedTools",
                "mcp__recall__search_recall,mcp__recall__fetch_recall", "--",
            ]
        start = time.monotonic()
        result = subprocess.run([str(binary), *flags, prompt], env=env, cwd=folder, stdin=subprocess.DEVNULL,
                                timeout=45, capture_output=True, text=True)
        elapsed = round(1000 * (time.monotonic() - start))
        print(client, "exit", result.returncode, "requests", len(provider.observed), "discovered", provider.discovered,
              "replies", len(provider.responses), "ms", elapsed)
        require(not result.returncode and provider.discovered and len(provider.observed) == 3 and len(provider.responses) == 2,
                "The isolated client did not complete search and fetch. Check guest registration and any permission prompt.")
        require(provider.received and provider.received in result.stdout and provider.received in provider.responses[-1]
                and provider.received not in prompt + provider.responses[0]
                and "excerpt" not in provider.responses[0]
                and all(engine == client and not hook and not any(markers) for engine, _, hook, markers in provider.observed),
                "No exact one-time reply or unexpected context.")
        require(subprocess.check_output(["/usr/bin/pbpaste"]).decode() == prompt, "Guest clipboard changed. Check again.")
        subprocess.run(["/usr/bin/pbcopy"], input=provider.received.encode(), check=True)
        print("Exact one-time reply on the guest clipboard. Paste into Word from reply and confirm.")


if __name__ == "__main__":
    verify(sys.argv[1] if len(sys.argv) == 2 else "")
