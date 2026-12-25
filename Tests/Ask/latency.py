#!/usr/bin/env python3
"""One claude -p process per ask vs the app's one kept-open session, on the same dev payloads (17 Dec).

  python3 Tests/Ask/latency.py <replay binary> [--n 15]    # reads .work/ask/calls.jsonl, appends its own calls there

The one-process times come from the dev run (ClaudeSession, exactly as the app asks). This script sends the same
messages with the same flags, except one process per call (--output-format json, prompt as an argument), one at a time.
Synthetic dev drafts only. Stops on any login, payment or limit message; counts every call in the shared ledger.
"""
import json, os, subprocess, sys, tempfile, time

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
LEDGER = os.path.join(ROOT, ".work/ask/calls.jsonl")
CAP = 300
STOP = ("log in", "login", "authenticat", "unauthorized", "api key", "usage limit", "limit reached", "rate limit", "quota",
        "credit", "billing", "payment", "subscription")


def pct(v, p):
    v = sorted(v)
    return v[min(len(v) - 1, max(0, -(-int(p * len(v) * 1000) // 1000) - 1))]


def main():
    stream = json.loads(subprocess.run([sys.argv[1], "--claude-arguments"], capture_output=True, text=True, check=True).stdout)
    n = int(sys.argv[sys.argv.index("--n") + 1]) if "--n" in sys.argv else 15
    flags, skip = [], False
    for i, a in enumerate(stream):  # same flags, one process per call
        if skip:
            skip = False
            continue
        if a in ("--input-format", "--output-format"):
            skip = True
            continue
        if a != "--verbose":
            flags.append(a)
    flags += ["--output-format", "json"]
    rows = [json.loads(l) for l in open(LEDGER)]
    done = {r["id"] for r in rows if r.get("mode") == "per-call"}
    one = [r for r in rows if r["id"].startswith("D") and r.get("mode") != "per-call" and r["outcome"] == "answered"]
    chosen = one[:: max(1, len(one) // n)][:n]
    env = {k: v for k, v in os.environ.items() if k in ("HOME", "USER", "LOGNAME", "LANG", "TMPDIR")}
    env.update(PATH=os.path.expanduser("~/.local/bin") + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
               CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1", DISABLE_AUTOUPDATER="1", DISABLE_TELEMETRY="1", DISABLE_ERROR_REPORTING="1")
    pairs = []
    for r in chosen:
        if r["id"] in done:
            continue
        if sum(1 for _ in open(LEDGER)) >= CAP:
            print("call budget reached")
            break
        with tempfile.TemporaryDirectory(prefix="recall-ask-") as work:
            began = time.monotonic()
            p = subprocess.run(["claude"] + flags + [r["message"]], cwd=work, env=env, capture_output=True, text=True, timeout=120,
                               stdin=subprocess.DEVNULL)
            ms = round((time.monotonic() - began) * 1000)
        row = {"at": int(time.time() * 1000), "id": r["id"], "mode": "per-call", "ms": ms, "pages": r["pages"]}
        try:
            out = json.loads(p.stdout)
            picks = [int(x) - 1 for x in (out.get("structured_output") or {}).get("picks", [])]
            row.update(outcome="answered" if not out.get("is_error") else "refused", picks=picks, api_ms=out.get("duration_api_ms"))
        except ValueError:
            row.update(outcome="refused", picks=[], error=(p.stderr or p.stdout)[-300:])
        with open(LEDGER, "a") as f:
            f.write(json.dumps(row) + "\n")
        print(r["id"], "per-call", ms, "one-process", r["ms"], "same answer", sorted(row["picks"]) == sorted(r["picks"]), flush=True)
        if row["outcome"] != "answered" and any(w in (p.stdout + p.stderr).lower() for w in STOP):
            print("STOP:", (p.stderr or p.stdout)[-300:])
            break
    rows = [json.loads(l) for l in open(LEDGER)]
    per = {r["id"]: r for r in rows if r.get("mode") == "per-call" and r["outcome"] == "answered"}
    kept = {r["id"]: r for r in rows if r["id"] in per and r.get("mode") != "per-call"}
    a, b = [per[i]["ms"] for i in per], [kept[i]["ms"] for i in per]
    api = [per[i]["api_ms"] for i in per if per[i].get("api_ms")]
    same = sum(sorted(per[i]["picks"]) == sorted(kept[i]["picks"]) for i in per)
    print(f"\n{len(per)} paired asks · per-call p50/p95 {pct(a, .5)} / {pct(a, .95)} ms (model alone {pct(api, .5)} / {pct(api, .95)}) · "
          f"one kept-open session p50/p95 {pct(b, .5)} / {pct(b, .95)} ms · same answer {same}/{len(per)} · "
          f"faster in {sum(x < y for x, y in zip(b, a))}/{len(per)} pairs")


if __name__ == "__main__":
    main()
