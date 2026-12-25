#!/usr/bin/env python3
"""Time the subscription path the app uses for reply drafts: one warm `claude -p` session (the app's flags), the
exact prompts from `Scripts/check.sh --reply-eval --dump-prompts`, streamed so the first finished option is timed too.
Variants: three (the app today), one (a single draft), cold (a fresh CLI per ask).
Synthetic prompts only. Run from the repository root: python3 -I Tests/reply-speed.py [three,one,cold] [limit]"""
import json, re, statistics, subprocess, sys, tempfile, time

SCHEMA = '{"type":"object","properties":{"replies":{"type":"array","items":{"type":"string"}}},"required":["replies"],"additionalProperties":false}'
FIRST = re.compile(r'"replies"\s*:\s*\[\s*"((?:[^"\\]|\\.)*)"')


def args(system, schema=True):
    return ["claude", "-p", "--safe-mode", "--model", "haiku", "--effort", "low", "--tools", "", "--no-session-persistence",
            "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
            "--system-prompt", system] + (["--json-schema", SCHEMA] if schema else [])


class Session:
    def __init__(self, system, schema=True):
        self.dir = tempfile.mkdtemp(prefix="RecallSpeed-")
        self.p = subprocess.Popen(args(system, schema), stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, cwd=self.dir)

    def send(self, text):
        self.p.stdin.write(json.dumps({"type": "user", "message": {"role": "user", "content": text}}) + "\n")
        self.p.stdin.flush()

    def ask(self, text):
        start = time.time()
        self.send(text)
        first_delta = first_option = None
        partial = ""
        while True:
            line = self.p.stdout.readline()
            if not line:
                return None
            try:
                e = json.loads(line)
            except ValueError:
                continue
            if e.get("type") == "stream_event":
                d = e.get("event", {}).get("delta", {})
                chunk = d.get("text") or d.get("partial_json") or ""
                if chunk:
                    first_delta = first_delta or time.time() - start
                    partial += chunk
                    if first_option is None and FIRST.search(partial):
                        first_option = time.time() - start
            if e.get("type") == "result":
                u = e.get("usage", {})
                return {"total": time.time() - start, "first_delta": first_delta, "first_option": first_option,
                        "api_ms": e.get("duration_api_ms"), "text": (e.get("result") or "")[:300], "in": (u.get("input_tokens") or 0) + (u.get("cache_read_input_tokens") or 0)
                        + (u.get("cache_creation_input_tokens") or 0), "out": u.get("output_tokens"),
                        "ok": bool(e.get("structured_output")) or '"replies"' in (e.get("result") or "")}

    def clear(self):
        self.send("/clear")
        while True:
            line = self.p.stdout.readline()
            if not line or json.loads(line).get("type") == "result":
                return

    def close(self):
        self.p.stdin.close()
        self.p.wait(timeout=10)


def one(prompt):
    return prompt["user"].replace('{"replies": ["first reply", "second reply", "third reply"]}', '{"replies": ["the reply"]}') \
        .replace('{"replies": [three replies]}', '{"replies": [one reply]}')


def one_rules(rules):
    return rules.replace("Write three replies they could send next.", "Write the one reply they would most likely send next.") \
        .replace("- The three replies differ in what they say (for example yes, not now, a question back). When the user left notes on \
what to say, all three say that, worded differently.\n", "")


def pct(xs, q):
    xs = sorted(x for x in xs if x is not None)
    return xs[min(len(xs) - 1, round((len(xs) - 1) * q))] if xs else float("nan")


def main():
    variants = (sys.argv[1] if len(sys.argv) > 1 else "three,one,cold").split(",")
    limit = int(sys.argv[2]) if len(sys.argv) > 2 else 1000
    prompts = [json.loads(l) for l in open(".work/reply-results/prompts.jsonl")][:limit]
    rows = {}
    for v in variants:
        rows[v] = []
        if v == "cold":
            for p in prompts[::15]:  # one per persona and platform group start
                t = time.time()
                s = Session(p["system"], schema=False)
                r = s.ask(p["user"])
                r["total"] = time.time() - t
                s.close()
                rows[v].append(dict(r, id=p["id"], platform=p["platform"]))
            continue
        # "-text": no --json-schema; the JSON is read from the reply text (ReplyPrompt.replies does both).
        base, schema = v.removesuffix("-text"), not v.endswith("-text")
        s = Session(prompts[0]["system"] if base == "three" else one_rules(prompts[0]["system"]), schema)
        s.ask("Answer with JSON only: {\"replies\": [\"ok\"]}")  # warm, as the app does once replies are on
        s.clear()
        for p in prompts:
            r = s.ask(p["user"] if base == "three" else one(p))
            s.clear()
            if r:
                rows[v].append(dict(r, id=p["id"], platform=p["platform"]))
        s.close()
    json.dump(rows, open(".work/reply-results/speed.json", "w"), indent=1)
    print("variant | platform | n | answered | total p50 / p95 s | first option p50 / p95 s | input / output tokens (median)")
    for v, rs in rows.items():
        for plat in ["all", "whatsapp", "email", "linkedin", "x", "agent"]:
            g = [r for r in rs if plat == "all" or r["platform"] == plat]
            if not g:
                continue
            tot = [r["total"] for r in g]; fo = [r["first_option"] for r in g]
            print(f"{v} | {plat} | {len(g)} | {sum(r['ok'] for r in g)} | {pct(tot, .5):.2f} / {pct(tot, .95):.2f} | {pct(fo, .5):.2f} / {pct(fo, .95):.2f} | "
                  f"{statistics.median([r['in'] for r in g]):.0f} / {statistics.median([r['out'] or 0 for r in g]):.0f}")


if __name__ == "__main__":
    main()
