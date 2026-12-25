"""Reach the disposable Recall MCP server from a shell, one tool call per command.
Each call is logged so the eval scores what the agent actually did. A fetch
replays the session's latest search first, as the live server only accepts IDs
from the latest search in the same session.
"""
import json
import subprocess
import sys
import time

server, cwd, log, *args = sys.argv[1:]
if len(args) != 2 or args[0] not in ("search_recall", "fetch_recall", "save_recall_memory"):
    sys.exit("Use: recall <search_recall|fetch_recall|save_recall_memory> '<JSON arguments>'")
try:
    params = json.loads(args[1])
except ValueError:
    sys.exit("The second argument must be a JSON object.")
p = subprocess.Popen([server, "--mcp"], cwd=cwd, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     stderr=subprocess.DEVNULL)
serial = 0


def call(method, body):
    global serial
    serial += 1
    p.stdin.write(json.dumps(dict(jsonrpc="2.0", id=serial, method=method, params=body)) + "\n")
    p.stdin.flush()
    return json.loads(p.stdout.readline())


call("initialize", dict(protocolVersion="2025-06-18", capabilities={}, clientInfo=dict(name="shell")))
if args[0] == "fetch_recall":
    last = None
    try:
        for line in open(log):
            entry = json.loads(line)
            if entry["tool"] == "search_recall":
                last = entry["args"]
    except FileNotFoundError:
        pass
    if last:
        call("tools/call", dict(name="search_recall", arguments=last))
start = time.time()
reply = call("tools/call", dict(name=args[0], arguments=params))
result = reply.get("result") or {}
text = (result.get("content") or [{}])[0].get("text") or json.dumps(reply.get("error"))
error = result.get("isError", True)
with open(log, "a") as f:
    f.write(json.dumps(dict(t=start, tool=args[0], args=params, text=text, error=error)) + "\n")
print(("Error: " if error else "") + text)
p.stdin.close()
p.wait()
