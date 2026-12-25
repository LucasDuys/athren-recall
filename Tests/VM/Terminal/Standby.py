#!/opt/homebrew/bin/python3
"""One offline app-server turn for the signed guest's Right Option shortcut."""
import json
import os
from pathlib import Path
import sys
import time


def send(payload):
    print(json.dumps(payload), flush=True)


def read(method):
    request = json.loads(input())
    assert request["method"] == method
    return request["params"]


cli = Path(__file__)
assert Path("/Users/admin/.recall-lab-ready").is_file()
assert cli.parent.parent.parent.name.startswith("drafts-")
assert sys.argv[1:] == ["app-server", "--listen", "stdio://"]
read("initialize")
send({"id": 1, "result": {}})
read("initialized")
start = read("thread/start")
assert start["ephemeral"] and start["isolatedDynamicTools"]
assert start["dynamicTools"] == start["environments"] == []
assert start["approvalPolicy"] == "never" and start["sandbox"] == "read-only"
assert "Check this menu" not in json.dumps(start)
send({"id": 2, "result": {"isolatedDynamicTools": True, "instructionSources": [],
                          "thread": {"id": "test", "ephemeral": True}}})
cli.with_suffix(".parent").write_text(f"{os.getppid()}\n")
turn = read("turn/start")
assert turn["threadId"] == "test" and len(turn["input"]) == 1
with cli.with_suffix(".calls").open("a") as out:
    print(json.dumps({"message": {"content": turn["input"][0]["text"]}}), file=out)
send({"id": 3, "result": {"turn": {"id": "a"}}})
gate = cli.with_suffix(".gate")
if gate.exists():
    gate.write_text("waiting")
    for _ in range(200):
        if gate.read_text() == "release":
            break
        time.sleep(0.05)
    assert gate.read_text() == "release"
    gate.write_text("cleared")
else:
    time.sleep(0.4)
item = {"type": "agentMessage", "text": json.dumps({"reply": "fix the menu spacing"})}
send({"method": "item/completed", "params": {"threadId": "test", "turnId": "a", "item": item}})
send({"method": "turn/completed", "params": {"threadId": "test", "turn": {"id": "a", "status": "completed"}}})
