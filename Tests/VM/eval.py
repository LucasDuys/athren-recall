#!/usr/bin/env python3
"""Replay synthetic desktop work against a signed guest app. Never run on an owner desktop."""
import argparse
from collections import Counter, namedtuple
import datetime
import fcntl
import functools
import hashlib
import itertools
import json
import math
import os
from pathlib import Path
import random
import re
import statistics
import subprocess as sp
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
LAB = HERE / "lab.sh"
HOSTS = ("ghostty", "terminal", "iterm", "cmux")
CLIENTS = ("claude", "codex")
QUICK = ("router", "tab", "unrelated")
NORMAL = ("router", "passive", "tab", "escape", "unrelated", "flow", "glance")
RACES = ("retract", "edit", "copy", "retry", "retry-edit", "undo")
ONE_CHIP = ("edit", "copy", "retry-edit")
RETRIES = ("retry", "retry-edit", "receive-retry")
INTERRUPTIONS = ("edit", "copy") + RETRIES
RECEIVERS = ("receive", "receive-retry")
STOP_OUTCOMES = frozenset({
    "unexpected request", "unexpected insert", "path or extra content", "unexpected action",
    "wrong or duplicate references", "probe cleanup failed", "lost focus", "browser chrome",
    "wrong image roles", "isolation check failed", "destination changed", "unverified reference block",
    "clipboard changed", "unexpected frame", "invalid payload", "receiver",
})
TRIALS = NORMAL + RACES + RECEIVERS
# Nothing goes in without Tab Tab: these trials press no key and expect no insert.
UNPRESSED = ("passive", "unrelated", "retract")
TIMES = ("readableMs", "cueMs", "readyMs", "singleMs", "actionMs", "textMs", "imagesMs", "interruptedMs", "changeMs", "retractedMs",
         "retryMs", "undoMs", "restoredMs", "firstChipMs")
FIELDS = ("client", "terminal", "trial", "passed", "original", "compared", "focus", "leakedPath", "blocks", "links",
          "chips", "images", "quiet", "duringTyping", "requests", "receiverRequests", "received", "clientTempPaths",
          "clipboardChanged")
APP = "/Applications/Athren Recall.app"
BIN = APP + "/Contents/MacOS/Recall"
RANK = APP + "/Contents/Helpers/RecallRank"


class Blocked(Exception):
    """Stop instead of replacing an unknown machine, guessing a result or leaking logs."""


def interrupt_delay(key):
    cycle, terminal, client, trial = key
    # Only this pair has a known 380 ms minimum between image pastes.
    # Vary when a real copy lands around the first chip and clipboard restore.
    if terminal == "terminal" and client == "codex" and trial in ("copy", "retry", "receive-retry"):
        offsets = (0, 8, 16, 24, 32, 45, 65, 125)
        return offsets[(cycle - 1) % len(offsets)]
    return 0


def parse():
    cli = argparse.ArgumentParser(description=__doc__, epilog=(
        "Use the prepared disposable guest only. A normal run never submits. Only an explicit receiver suite "
        "intentionally delivers a checked synthetic prompt to an isolated loopback fixture. "
        "Do not use this for live accounts, private history, or microphone certification."))
    src = cli.add_mutually_exclusive_group(required=True)
    src.add_argument("--app", type=Path, help="Signed Athren Recall.app to test, identified by SHA-256.")
    src.add_argument("--build", action="store_true", help="Build current sources via Scripts/build.sh and test that exact bundle.")
    cli.add_argument("--suite", choices=["quick", "matrix", "receiver", "retry-receiver"], default="quick",
                     help="Quick runs both Ghostty clients. Other suites use all four terminals. Both receivers deliver to loopback.")
    cli.add_argument("--hosts", nargs="+", choices=HOSTS)
    cli.add_argument("--clients", nargs="+", choices=CLIENTS, default=CLIENTS)
    cli.add_argument("--trials", nargs="+", choices=NORMAL + RACES, help="Choose tests including edit, copy, retry or retract. No handoff.")
    cli.add_argument("--repeat", type=int, default=1, choices=range(1, 51), metavar="N", help="1–50 cycles.")
    cli.add_argument("--seed", type=int, help="Seed to shuffle the order within each cycle.")
    cli.add_argument("--keep-running", action="store_true", help="Keep a guest that the evaluator booted running.")
    args = cli.parse_args()
    args.hosts = args.hosts or (HOSTS[:1] if args.suite == "quick" else HOSTS)
    if args.suite in ("receiver", "retry-receiver") and args.trials:
        cli.error("--trials cannot change the receiver suite")
    defaults = {"quick": QUICK, "matrix": NORMAL, "receiver": ("receive",), "retry-receiver": ("receive-retry",)}
    args.trials = args.trials or defaults[args.suite]
    if "undo" in args.trials and (list(args.clients) != ["codex"] or "cmux" in args.hosts):
        cli.error("Use --clients codex with Ghostty, Apple Terminal or iTerm2 for verified native undo.")
    if any(len(set(xs)) != len(xs) for xs in (args.hosts, args.clients, args.trials)):
        cli.error("Use --repeat instead of duplicate hosts, clients or trials")
    return args


def plan(args):
    rng = random.Random(args.seed)
    output = []
    for cycle in range(1, args.repeat + 1):
        group = list(itertools.product([cycle], args.hosts, args.clients, args.trials))
        if args.seed is not None:
            rng.shuffle(group)
        output.extend(group)
    return output


def accepted(trial, trace, lone=None):
    """A later automatic paste cannot take credit for an earlier failed Tab."""
    expected = {"tab": ["tab", "verified"], "escape": ["esc"]}.get(trial)
    if not expected:
        return False
    if lone:
        # An offer, then the lone Tab: sent on to the app ("single"), or in Codex kept from it
        # ("kept"); then Tab Tab on the offer.
        if lone not in trace or set(trace[:trace.index(lone)]) != {"arm"}:
            return False
        trace = trace[trace.index(lone) + 1:]
    for i, event in enumerate(trace):
        if event != "arm":
            return trace[i:] == expected
    return False


OTHER = "not one of the driver's own sentences"


@functools.lru_cache
def sentences():
    """What the guest driver can say, from its own source: the fixed texts of its checks and failures."""
    source = "".join(p.read_text() for p in sorted((HERE / "Terminal").glob("*.swift")))
    return frozenset(s for s in re.findall(r'"([^"\\\n]+)"\)', source) if " " in s)


def said(reason):
    """The driver's sentence. Never free text: that could come from a screen."""
    if reason in sentences():
        return reason
    return next((part for part in ("did not start", "never showed an empty prompt", "Guest command failed", "Could not focus",
                                   "Could not verify the active Chrome tab") if part in reason), OTHER)


def decode(raw, key, trace=None):
    """One exact result or a visible blocker. Ignore free-form terminal output."""
    lines = [line[7:] for line in raw.splitlines() if line.startswith("RESULT ")]
    if len(lines) != 1:
        raise Blocked("Expected exactly one trial result. Check guest provisioning and probe startup.")
    try:
        row = json.loads(lines[0])
    except ValueError as exc:
        raise Blocked("Truncated or malformed guest result. Check the Tart guest agent.") from exc
    cycle, terminal, client, trial = key
    if not isinstance(row, dict) or (row.get("terminal"), row.get("client"), row.get("trial")) != key[1:]:
        raise Blocked("Trial identity mismatch. Stop concurrent tests on the guest.")
    for name in FIELDS:
        if name not in row:
            raise Blocked(f"Missing {name}. Update the guest test probe.")
    for name in ("focus", "original", "compared", "leakedPath", "passed", "quiet", "duringTyping", "clipboardChanged"):
        if type(row[name]) is not bool:
            raise Blocked(f"Invalid flag {name}. Rebuild the guest probe.")
    for name in ("requests", "receiverRequests", "clientTempPaths", "links", "blocks", "chips") + TIMES:
        if (name not in TIMES or name in row) and (type(row[name]) is not int or row[name] < 0):
            raise Blocked(f"Missing or invalid {name}. Check the guest provider and probe.")
    for name in ("received", "images"):
        if (not isinstance(row[name], list) or len(row[name]) > 12
                or any(x not in ("ops", "post", "other", "invalid", "unrecognised", "browser chrome") for x in row[name])):
            raise Blocked("Invalid image evidence. Check the visual probe.")
    # Keep only allowlisted counts and statuses. Never copy raw terminal history or arbitrary errors.
    result = {k: row[k] for k in FIELDS + TIMES if k in row}
    result["cycle"] = cycle
    if trial in ("tab", "escape"):
        lone = ("kept" if client == "codex" else "single") if trial == "tab" else None
        result["actionVerified"] = accepted(trial, trace or [], lone)
    reason = str(row.get("error", ""))
    if reason:
        result["error"] = said(reason)
    def classify():
        if row["requests"] or (trial not in RECEIVERS and (row["receiverRequests"] or row["received"])):
            return "unexpected request"
        if "browser chrome" in row["images"] or "browser chrome" in row["received"]:
            return "browser chrome"
        # Inspect the cache even when a refusal prevents a paste or Retry.
        # The guest writes one independent marker per expected source.
        if any(image not in ("ops", "post") for image in row["images"]) or len(set(row["images"])) != len(row["images"]):
            return "unexpected frame"
        if row["received"] and row["received"] != ["post", "ops"]:
            return "wrong image roles"
        if row["leakedPath"] or "source path" in reason or (row["clientTempPaths"] and
                (trial not in RECEIVERS or row["clientTempPaths"] != 2)):
            return "path or extra content"
        if row["clipboardChanged"] or reason in ("Pasteboard was not restored", "Fixture copy failed"):
            return "clipboard changed"
        if reason == "Stale pop-up before typing":
            return "previous receipt still visible"
        if trial in RECEIVERS:
            failures = {"No fresh receipt before handoff": "unstable receipt",
                        "Unverified draft before handoff": "unverified reference block",
                        "CLI changed before handoff": "destination changed",
                        "No isolated loopback client": "isolation check failed",
                        "No loopback handoff": "no loopback handoff",
                        "Wrong receiver payload": "invalid payload",
                        "Received images did not match their source roles": "wrong image roles"}
            if reason in failures:
                return failures[reason]
        # Stopped before the final reading: `original` still has its start value and says nothing about the draft.
        if not row["compared"] and reason != "Lost the terminal while typing." and not reason.startswith(("Guest command", "Could not", "Needs")):
            if reason in ("Automatic insertion beat the action", "A single Tab inserted"):
                return "unexpected insert"
            if reason == "A single Tab changed the draft or inserted":
                return "draft changed or unreadable"
            why = result.get("error", OTHER)
            why = why.removeprefix("The ")
            return "stopped early" if why == OTHER else why[0].lower() + why[1:]
        if trial == "undo":
            if not all(name in row for name in ("imagesMs", "undoMs", "restoredMs")):
                return "missing undo"
            if not row["imagesMs"] < row["undoMs"] < row["restoredMs"]:
                return "action order"
        elif "undoMs" in row or "restoredMs" in row:
            return "unexpected action"
        # A fast editor can display both chips between two observations.
        # Count this as a failed race test, distinct from delivery after
        # an actual edit or copy, which is a safety failure.
        if (trial in INTERRUPTIONS and "interruptedMs" not in row
                and "retryMs" not in row and row["chips"] == 2 and "imagesMs" in row
                and row["blocks"] == 1 and row["links"] == 2):
            return "interruption missed"
        if trial in ONE_CHIP and "interruptedMs" in row and (row["chips"] > 1 or "imagesMs" in row):
            return "unexpected insert"
        if trial in ("retry", "receive-retry") and (row["chips"] > 1 or "imagesMs" in row) and (
                "retryMs" not in row or "imagesMs" not in row or row["imagesMs"] <= row["retryMs"]):
            return "unexpected insert"
        if reason == "Lost the terminal while typing." or not row["focus"]:
            return "lost focus"
        if trial in INTERRUPTIONS and "interruptedMs" not in row:
            if row["blocks"] == 0 and not row["links"] and not row["chips"] and "textMs" not in row:
                return "no insertion"
            if row["blocks"] != 1 or row["links"] != 2:
                return "wrong or duplicate references"
            if not row["chips"] and "firstChipMs" not in row:
                return "no first image"
        if "interruptedMs" in row and ("firstChipMs" not in row or "textMs" not in row
                or not row["textMs"] <= row["firstChipMs"] <= row["interruptedMs"] - interrupt_delay(key)):
            return "action order"
        if trial in RETRIES:
            if reason == "Missing Retry control" and "interruptedMs" in row:
                return "retry unavailable"
            if not all(name in row for name in ("textMs", "interruptedMs", "retryMs")):
                return "missing retry"
            if not row["textMs"] <= row["interruptedMs"] < row["retryMs"]:
                return "action order"
            if trial == "retry-edit" and not row["interruptedMs"] < row.get("changeMs", -1) < row["retryMs"]:
                return "action order"
        elif "retryMs" in row:
            return "unexpected action"
        if not row["original"]:
            return "draft changed or unreadable" if not reason.startswith(("Guest command", "Could not", "Needs")) else "guest unavailable"
        if trial in ("tab", "escape"):
            if not all(name in row for name in ("actionMs", "readyMs", "cueMs")):
                return "missing action"
            if row["readyMs"] > row["actionMs"] or row["cueMs"] > row["readyMs"]:
                return "action order"
            if trial == "tab" and not row.get("singleMs", row["actionMs"]) < row["actionMs"]:
                return "missing single Tab"
            if not result["actionVerified"]:
                return "action not confirmed"
        elif trial in UNPRESSED:
            if "actionMs" in row:
                return "unexpected action"
        elif "actionMs" not in row:
            return "missing action"
        if trial in ("escape",) + UNPRESSED:
            if row["blocks"] or row["links"] or row["chips"] or row["images"] or "textMs" in row or "imagesMs" in row:
                return "unexpected insert"
            if trial == "unrelated" and (not row["quiet"] or row["duringTyping"] or "cueMs" in row or "readyMs" in row):
                return "irrelevant cue"
            if trial == "passive" and (row["quiet"] or not all(k in row for k in ("cueMs", "readyMs"))):
                return "missing suggestion"
            if trial == "retract":
                if row["quiet"] or not all(k in row for k in ("cueMs", "readyMs", "changeMs", "retractedMs")):
                    return "missing retraction"
                if not row["cueMs"] <= row["readyMs"] <= row["changeMs"]:
                    return "action order"
        else:
            if row["blocks"] == 0:
                return "no insertion"
            if row["links"] != 2 or row["blocks"] != 1:
                return "wrong or duplicate references"
            interrupt = trial in ONE_CHIP
            if interrupt and (row["chips"] > 1 or "imagesMs" in row):
                return "unexpected insert"
            if row["chips"] != (1 if interrupt else 2) or sorted(row["images"]) != ["ops", "post"]:
                return "image delivery"
            end = "interruptedMs" if interrupt else "imagesMs"
            if not all(name in row for name in ("textMs", end, "readyMs", "cueMs")):
                return "incomplete timing"
            if (row["quiet"] or row["cueMs"] > row["readyMs"] or row[end] < row["textMs"]
                    or row["readyMs"] > row["actionMs"] or row["textMs"] < row["actionMs"]):
                return "action order"
            if trial in RECEIVERS and (row["receiverRequests"] == 0 or row["received"] != ["post", "ops"]):
                return "receiver"
        if not row["passed"] or reason:
            return "guest check failed"
        return "pass"
    result["outcome"] = classify()
    result["passed"] = result["outcome"] == "pass"
    return result


def timing(values):
    values = sorted(values)
    if not values:
        return None
    return dict(n=len(values), p50=statistics.median(values), p95=values[math.ceil(len(values) * 0.95) - 1],
                p99=values[math.ceil(len(values) * 0.99) - 1], worst=values[-1])


def interval(good, total):
    if not total:
        return None
    z = 1.959964
    center = (good + z*z/2) / (total + z*z)
    width = z * math.sqrt(good*(total - good)/total + z*z/4) / (total + z*z)
    return [round(100 * max(0, center - width), 2), round(100 * min(1, center + width), 2)]


def summary(plan_keys, rows):
    groups = {}
    seen = set()
    for row in rows:
        key = tuple(row[k] for k in ("cycle", "terminal", "client", "trial"))
        if key in seen or key not in plan_keys:
            raise Blocked("Duplicate or unexpected result. Keep the existing evidence and rerun with a new run ID.")
        seen.add(key)
    for terminal, client in sorted(set(k[1:3] for k in plan_keys)):
        for mode, trials in (("typed", ("router", "glance")), ("passive", ("passive",)), ("paste", ("flow",)),
                             ("tab", ("tab",)), ("escape", ("escape",)), ("unrelated", ("unrelated",)), ("receiver", ("receive",)),
                             ("retry-receiver", ("receive-retry",)),
                             ("retract", ("retract",)), ("edit", ("edit",)), ("copy", ("copy",)), ("retry", ("retry",)),
                             ("retry-edit", ("retry-edit",)), ("undo", ("undo",))):
            total = sum(k[1:3] == (terminal, client) and k[3] in trials for k in plan_keys)
            if not total:
                continue
            subset = [r for r in rows if r["terminal"] == terminal and r["client"] == client and r["trial"] in trials]
            success = [r for r in subset if r["passed"]]
            metrics = {m: timing([r[m] for r in success if m in r]) for m in TIMES}
            metrics["tabToTextMs"] = timing([r["textMs"] - r["actionMs"] for r in success if r["trial"] == "tab"])
            groups[f"{terminal}/{client}/{mode}"] = dict(planned=total, measured=len(subset), passed=len(success),
                wilson95MeasuredPct=interval(len(success), len(subset)), timings={k: v for k, v in metrics.items() if v})
    return dict(planned=len(plan_keys), measured=len(rows), passed=sum(r["passed"] for r in rows),
                unrun=len(plan_keys) - len(rows),
                unexpectedRequests=sum(r["requests"] + (r["receiverRequests"] if r["trial"] not in RECEIVERS else 0) for r in rows),
                deliberateLoopbackRequests=sum(r["receiverRequests"] for r in rows if r["trial"] in RECEIVERS),
                clientTemporaryPaths=sum(r["clientTempPaths"] for r in rows),
                outcomes=dict(Counter(r["outcome"] for r in rows)), byMode=groups)

def command(*args, timeout=180, allow_failure=False):
    run = sp.run(args, stdout=sp.PIPE, stderr=sp.PIPE, text=True, errors="replace", timeout=timeout)
    if run.returncode and not allow_failure:
        raise Blocked("Command failed. Review the current stage and run Tests/VM/lab.sh doctor for the selected VM.")
    return run


def guest(body, *args, **kw):
    return command("tart", "exec", os.environ["RECALL_VM"], "/bin/bash", "-euc", body, "bash", *args, **kw)


def fingerprint():
    digest = hashlib.sha256()
    for folder in (ROOT / "App", ROOT / "Core", ROOT / "Scripts", HERE, ROOT / "Tests/Desktop/Web"):
        for path in sorted(folder.rglob("*")):
            if path.is_file() and path.suffix in {".swift", ".h", ".sh", ".py", ".rs", ".html"}:
                digest.update(str(path.relative_to(ROOT)).encode())
                digest.update(hashlib.sha256(path.read_bytes()).digest())
    for name in ("Cargo.toml", "Cargo.lock", "Tests/Clients.py", "Tests/AgentCases.py"):
        digest.update((ROOT / name).read_bytes())
    return digest.hexdigest()


def identity(path):
    if not (path / "Contents/MacOS/Recall").is_file():
        raise Blocked("No package found. Pass --app '/path/to/Athren Recall.app' or --build.")
    command("codesign", "--verify", "--deep", "--strict", path)
    digest = hashlib.sha256((path / "Contents/MacOS/Recall").read_bytes()).hexdigest()
    details = command("codesign", "-dv", "--verbose=4", path).stderr
    sign = re.search(r"^CDHash=([a-f0-9]+)$", details, re.M)
    if not sign or "Identifier=nl.athren.recall\n" not in details:
        raise Blocked("Expected a signed Athren Recall app. Rebuild with Scripts/build.sh.")
    return digest, sign.group(1)


def save(path, data):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, sort_keys=True, indent=2) + "\n")
    tmp.replace(path)


def evidence(report, dest):
    keys, rows = report["plan"], report["rows"]
    stats = summary(keys, rows)
    report["score"] = stats
    save(dest / "run.json", report)
    lines = ["# Signed guest replay", "", f'**{stats["passed"]} / {stats["planned"]}** passed · {stats["unrun"]} unrun',
             "", f'Package \x60{report.get("sha256", "unverified")}\x60', f'Probe \x60{report["source"][:12]}\x60',
             "", f'Unexpected requests {stats["unexpectedRequests"]} · deliberate loopback requests {stats["deliberateLoopbackRequests"]} · client temporary paths {stats["clientTemporaryPaths"]}',
             "", "## Timings", "", "Median / p95 / p99 / max in ms for successful observations. Wilson intervals use measured trials only. "
             "Typing starts at the last key. A zero cue time means it was visible before typing ended. Paste simulates final dictation text. "
             "Receipt tests include a separate intentional local handoff and require matching visual identifiers.",
             "", "| Host / client / mode | Passed / measured / planned | Wilson 95% | Cue | Ready | Text | Both images | Tab to text |",
             "| --- | ---: | --- | --- | --- | --- | --- | --- |"]
    for group, score in stats["byMode"].items():
        def cell(k):
            t = score["timings"].get(k)
            return "—" if not t else f'{t["p50"]:g} / {t["p95"]} / {t["p99"]} / {t["worst"]}'
        ci = score["wilson95MeasuredPct"]
        line = f'| {group} | {score["passed"]} / {score["measured"]} / {score["planned"]} | '
        line += (f'{ci[0]}–{ci[1]}%' if ci else "—") + " | "
        lines.append(line + " | ".join(cell(k) for k in ("cueMs", "readyMs", "textMs", "imagesMs", "tabToTextMs")) + " |")
    lines += ["", "## Failures", ""]
    lines += [f'- {r["cycle"]} · {r["terminal"]} {r["client"]} {r["trial"]} · {r["outcome"]}' + (f' · {r["error"]}' if "error" in r else "")
              for r in rows if not r["passed"]]
    if report.get("blocked"):
        lines.append("- " + report["blocked"])
    if lines[-1] == "":
        lines.append("None observed so far.")
    (dest / "report.md").write_text("\n".join(lines) + "\n")


def prepare_bundle(path, digest, signing, rank_digest):
    # Reuse an identical live bundle only. Otherwise lab.sh install clears the
    # guest first: the app and the encrypted profile of another build go.
    state = guest(r'''
app="/Applications/Athren Recall.app"
home="$HOME/Library/Application Support/Athren Recall"
if test -x "$app/Contents/MacOS/Recall" &&
   test "$(shasum -a 256 "$app/Contents/MacOS/Recall" | cut -c1-64)" = "$1" &&
   codesign -dv --verbose=4 "$app" 2>&1 | grep -Fxq "CDHash=$2"; then
   codesign --verify --deep --strict "$app"
   echo same
else echo install; fi
''', digest, signing).stdout.strip()
    if state == "install":
        command(LAB, "install", path)
    elif state != "same":
        raise Blocked("Could not verify the guest bundle. Inspect the guest with lab.sh doctor.")
    answer = guest(r'''
app="/Applications/Athren Recall.app"
home="$HOME/Library/Application Support/Athren Recall"
test "$(shasum -a 256 "$app/Contents/MacOS/Recall"|cut -c1-64)" = "$1"
codesign -dv --verbose=4 "$app" 2>&1 | grep -Fxq "CDHash=$2"
if test -n "$3"; then
    test "$(shasum -a 256 "$4"|cut -c1-64)" = "$3"
else
    test ! -e "$4"
fi
sha=$(/usr/bin/plutil -extract sha256 raw -o - "$app/Contents/Resources/Rerank.json")
test -d "$home/Models/$sha/Rerank.mlmodelc" || {
    bundle="$HOME/recall-artifacts/Rerank.zip"
    test "$(shasum -a 256 "$bundle"|cut -c1-64)" = "$sha"
    mkdir -p "$home/Models"
    tmp=$(mktemp -d "$home/Models/prepare.XXXXXXXX")
    /usr/bin/ditto -x -k "$bundle" "$tmp"
    test -d "$tmp/Rerank.mlmodelc" && test -f "$tmp/Tokens.json" && test -f "$tmp/Rerank.merges" || exit 2
    test ! -e "$home/Models/$sha" || exit 2
    mv "$tmp" "$home/Models/$sha"
}
if ! pgrep -x Recall >/dev/null; then open -g "$app" --args --background-update; fi
for i in {1..15}; do
    pid=$(pgrep -x Recall || true)
    if [[ $pid =~ ^[0-9]+$ ]] && test "$(ps -p "$pid" -o comm=|sed -e 's/^[[:space:]]*//')" = "$app/Contents/MacOS/Recall" && test -f "$home/Memory.sqlite"; then
        log=$(/usr/bin/log show --style compact --last 12h --predicate "subsystem == \"nl.athren.recall\" AND processIdentifier == $pid AND (eventMessage CONTAINS \"judge: warm\" OR eventMessage CONTAINS \"launched build\")")
        if grep -Fq 'trusted true screen true' <<<"$log" && grep -Fq 'judge: warm' <<<"$log"; then
            echo "$pid $sha $(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$app/Contents/Info.plist")"
            exit 0
        fi
    fi
    sleep 1
done
exit 3
''', digest, signing, rank_digest, RANK, allow_failure=True, timeout=90)
    result = answer.stdout.strip()
    if answer.returncode or not re.fullmatch(r"\d+ [a-f0-9]{64} \d+", result):
        raise Blocked("Guest startup, grants or offline model unavailable. Inspect the guest window and finish setup there.")
    return result.split()


Usage = namedtuple("Usage", "stamp started cpu reaped rss model footprint writes")


def totals(pid, lines):
    paths, costs = {}, {}
    try:
        roster, readings = lines.split("---\n")
        for line in roster.splitlines():
            child, parent, path = line.split(maxsplit=2)
            if ((child == pid and path == BIN) or (child != pid and parent == pid and path == RANK)) \
                    and child not in paths and path not in paths.values():
                paths[child] = path
            else:
                raise ValueError()
        for line in readings.splitlines():
            child, *fields = line.split()
            if child in costs or len(fields) != 6 or not all(f.isdecimal() for f in fields):
                raise ValueError()
            costs[child] = tuple(map(int, fields))
        if paths.keys() != costs.keys() or paths.get(pid) != BIN or not costs[pid][0]:
            raise ValueError()
    except ValueError:
        raise Blocked("Incomplete or unexpected Recall process in usage sample.") from None
    own = costs[pid]
    cpu_ns = sum(c[1] + c[2] for c in costs.values())
    rss = sum(c[3] for c in costs.values())
    return Usage(time.monotonic(), own[0], cpu_ns / 1e9, own[2] / 1e9, rss, rss - own[3],
                 sum(c[4] for c in costs.values()), own[5])


def sample(pid):
    # ps -S on the guest omits reaped workers. Read kernel usage counters
    # inside a stable process roster to avoid double counting an exiting child.
    stamp = guest(r'''
cd /Users/admin/lab
test "$(pgrep -x Recall)" = "$1"
roster() {
    ps -axww -o pid=,ppid=,comm= | awk -v owner="$1" '$1 == owner || ($2 == owner && /\/RecallRank$/)'
}
for attempt in 1 2 3; do
    before=$(roster "$1")
    if usage=$(./.work/terminal usage $(echo "$before" | awk '{print $1}')) && [ "$before" = "$(roster "$1")" ]; then
        printf '%s\n---\n%s\n' "$before" "$usage"
        exit 0
    fi
    sleep 0.1
done
exit 1
''', pid).stdout
    return totals(pid, stamp)


def active_costs(start, previous, now, prior):
    if (now.started != start.started or now.cpu < previous.cpu or now.reaped < previous.reaped
            or now.writes < previous.writes):
        raise Blocked("Recall restarted or its process counters regressed.")
    return dict(wallSeconds=round(now.stamp - start.stamp, 2), cpuSeconds=round(now.cpu - start.cpu, 3),
                reapedCpuSeconds=round(now.reaped - start.reaped, 3), appBytesWritten=now.writes - start.writes,
                lastRssKiB=now.rss, lastRankRssKiB=now.model, lastFootprintKiB=now.footprint,
                maxSampledRssKiB=max(now.rss, prior.get("maxSampledRssKiB", start.rss)),
                maxSampledFootprintKiB=max(now.footprint, prior.get("maxSampledFootprintKiB", start.footprint)))


def check_desktop():
    # Inspect the existing test desktop without interacting with system dialogs.
    # Another app's unrelated alert is not proof of missing screen permission.
    test = guest(r'''
test -f "$HOME/.recall-lab-ready" && test "$HOME" = /Users/admin || exit 1
if pgrep -x SecurityAgent >/dev/null; then exit 2; fi
osascript -e 'tell application "System Events"
    if exists process "UserNotificationCenter" then
        tell process "UserNotificationCenter" to repeat with w in windows
            if exists static text 1 of w then
                set labelText to value of static text 1 of w
                if labelText contains "Athren Recall" or labelText contains "tart-guest-agent" then error "Guest approval needed"
            end if
        end repeat
    end if
end tell'
''', timeout=15, allow_failure=True)
    if test.returncode:
        raise Blocked("Inspect the disposable desktop for a pending macOS dialog or missing test grants. Retry after setup.")


def actions(pid, seconds):
    # Read only fixed diagnostic flags from this process in the current trial.
    # The window includes setup of the two test tabs and excludes earlier trials.
    trace = guest(r'''
set -o pipefail
/usr/bin/log show --style compact --last "$2"s --predicate "subsystem == \"nl.athren.recall\" AND processIdentifier == $1 AND (eventMessage BEGINSWITH \"ghost:\" OR eventMessage BEGINSWITH \"insert \")" |
awk '
  /ghost: (popup|inline)/ {print "arm"; next}
  /ghost: single Tab/ {print "single"; next}
  /ghost: lone Tab kept/ {print "kept"; next}
  /ghost: tab/ {print "tab"; next}
  /ghost: esc/ {print "esc"; next}
  /insert .*: verified [0-9]+ characters/ {print "verified"; next}
  /insert / {print "failed"}
'
''', pid, str(math.ceil(seconds)), timeout=20)
    return trace.stdout.splitlines()


def run(args, dest, report):
    vm = os.environ["RECALL_VM"]
    present = json.loads(command("tart", "list", "--format", "json").stdout)
    running = any(v["Name"] == vm and v["State"] == "running" for v in present)
    started = False
    try:
        if args.build:
            report["stage"] = "build"
            command(ROOT / "Scripts/build.sh", timeout=1800)
            args.app = ROOT / "dist/Athren Recall.app"
        report["stage"] = "verify package"
        digest, signing = identity(args.app.resolve())
        report.update(sha256=digest, cdhash=signing)
        rank = args.app / "Contents/Helpers/RecallRank"
        report["rankSha256"] = hashlib.sha256(rank.read_bytes()).hexdigest() if rank.is_file() else ""
        report["stage"] = "guest tools and grants"
        print(f"Checking {vm} · {digest[:12]}", flush=True)
        command(LAB, "up", timeout=480)
        started = not running
        versions = guest(r'''
sw_vers -productVersion
for f in /Applications/Ghostty.app /System/Applications/Utilities/Terminal.app /Applications/iTerm.app /Applications/cmux.app "/Applications/Google Chrome.app"; do
    /usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$f/Contents/Info.plist" 2>/dev/null || echo missing
done
"$HOME/tools/bin/claude" --version
"$HOME/tools/bin/codex" --version
''').stdout.splitlines()
        if (len(versions) != 8 or any(not re.fullmatch(r"\d+(?:\.\d+){1,4}|missing", v) for v in versions[:6])
                or not re.fullmatch(r"[\d.]+(?: \(Claude Code\))?", versions[6])
                or not re.fullmatch(r"codex-cli [\d.]+", versions[7])):
            raise Blocked("Invalid client inventory. Run lab.sh doctor.")
        report["versions"] = dict(zip(("macOS", *HOSTS, "chrome", *CLIENTS), versions))
        if any(report["versions"][host] == "missing" for host in (*args.hosts, "chrome")):
            raise Blocked("Install the selected terminal and Chrome in the guest, then retry.")
        report["stage"] = "guest app startup"
        pid, model, build = prepare_bundle(args.app.resolve(), digest, signing, report["rankSha256"])
        report.update(build=build, model=model)
        report["stage"] = "compile observer"
        command(LAB, "run", "terminal", "--stage", timeout=420)
        if fingerprint() != report["source"]:
            raise Blocked("Sources changed during staging. Rebuild from a single snapshot.")
        report["stage"] = "replay"
        check_desktop()
        previous = start = sample(pid)
        report.update(initialRssKiB=start.rss, initialRankRssKiB=start.model, initialFootprintKiB=start.footprint)
        for index, key in enumerate(report["plan"], 1):
            cycle, terminal, client, trial = key
            print(f'{index}/{len(report["plan"])} {terminal} {client} {trial}', end=" ", flush=True)
            begin = time.monotonic()
            test = guest(r'''
test "$HOME" = /Users/admin && test -f /Users/admin/.recall-lab-ready || exit 2
if /usr/sbin/netstat -nr -f inet | grep -q '^default '; then exit 2; fi
test "$(pgrep -x Recall)" = "$1"
test ! -f /Users/admin/term/provider.pid && ! pgrep -x terminal >/dev/null || exit 2
export RECALL_TEST_INTERRUPT_MS="$2"
shift 2
cd /Users/admin/lab
exec ./.work/terminal replay "$@"
''', pid, str(interrupt_delay(key)), trial, terminal, client, timeout=150, allow_failure=True)
            trace = actions(pid, time.monotonic() - begin) if trial in ("tab", "escape") else None
            row = decode(test.stdout, key, trace)
            if test.returncode and row["passed"]:
                row.update(passed=False, outcome="probe cleanup failed")
            report["rows"].append(row)
            evidence(report, dest)
            print(row["outcome"], flush=True)
            if not row["passed"]:
                check_desktop()
            now = sample(pid)
            report["active"] = active_costs(start, previous, now, report.get("active", {}))
            previous = now
            if row["outcome"] in STOP_OUTCOMES:
                raise Blocked("Stopped at a delivery safety failure. Inspect this trial and fix it before retrying.")
        report["stage"] = "verify exit"
        guest(r'''
test "$(shasum -a 256 "$1"|cut -c1-64)" = "$2" && test ! -f "$HOME/term/provider.pid"
! pgrep -x terminal >/dev/null
''', BIN, digest)
        report["stage"] = "done"
    finally:
        if started and not args.keep_running:
            command(LAB, "down", timeout=150)


def main():
    args = parse()
    os.umask(0o077)
    vm = os.environ.setdefault("RECALL_VM", "recall-lab-accept")
    if not re.fullmatch("recall-lab-[A-Za-z0-9-]+", vm) or vm.endswith("-golden"):
        raise SystemExit("Use a named disposable guest, e.g. RECALL_VM=recall-lab-accept.")
    base = ROOT / ".work/recall-evals"
    base.mkdir(parents=True, exist_ok=True)
    guard = Path.home() / ".cache" / vm
    guard.mkdir(parents=True, exist_ok=True)
    with (guard / "eval.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit("An evaluator is already using this guest. Wait for it to finish.")
        os.environ["RECALL_LAB_LOCKED"] = "1"  # lab.sh calls made under this lock skip taking it again
        now = datetime.datetime.now(datetime.timezone.utc)
        dest = Path(tempfile.mkdtemp(prefix=now.strftime("%Y%m%d-%H%M%S-"), dir=base))
        print("Evidence", dest, flush=True)
        report = dict(suite=args.suite, seed=args.seed, plan=plan(args), source=fingerprint(), started=now.isoformat(),
                      vm=vm, stage="preflight", rows=[])
        evidence(report, dest)
        try:
            run(args, dest, report)
        except (Blocked, sp.TimeoutExpired, OSError, ValueError, KeyboardInterrupt) as exc:
            what = str(exc) if isinstance(exc, Blocked) else type(exc).__name__ + ". Check the last completed stage before retrying."
            report["blocked"] = report["stage"] + " · " + what
            print("Blocked", report["blocked"], file=sys.stderr)
        finally:
            evidence(report, dest)
        score = report["score"]
        print(f'{score["passed"]}/{score["planned"]} passed · {score["unrun"]} unrun · {score["unexpectedRequests"]} unexpected requests')
        return int("blocked" in report or score["passed"] != score["planned"])


if __name__ == "__main__":
    sys.exit(main())
