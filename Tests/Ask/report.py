#!/usr/bin/env python3
"""Score Ask Claude runs (Tests/Fresh/Replay.swift output) with 95% Wilson intervals.

  python3 Tests/Ask/report.py CASES.jsonl NAME=rows.jsonl [NAME=rows.jsonl ...] [--only ids.txt]
  python3 Tests/Ask/report.py --floors CASES.jsonl LOCAL=rows.jsonl HYBRID=rows.jsonl   # dev only: the floor sweep

Right picks, wrong picks and left alone as in Tests/Fresh/score.py. Asked: drafts where Claude was asked (any outcome).
Latency: the whole resolve, ask included, to the final suggestion (p50 / p95 ms), over all drafts and over asked drafts.
"""
import importlib.util, json, os, sys
from collections import defaultdict

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
spec = importlib.util.spec_from_file_location("score", os.path.join(ROOT, "Tests/Fresh/score.py"))
score = importlib.util.module_from_spec(spec)
spec.loader.exec_module(score)


def pct(v, p):
    v = sorted(v)
    return v[min(len(v) - 1, max(0, -(-int(p * len(v) * 1000) // 1000) - 1))] if v else 0


def load(path):
    return {r["id"]: r for r in map(json.loads, open(path))}


def row(name, cases, rows):
    t = score.tally(cases, rows)
    asked = [r for c in cases if (r := rows.get(c["id"], {})).get("asked") not in (None, "", "resting", "budget")]
    outcomes = defaultdict(int)
    for r in asked:
        outcomes[r["asked"]] += 1
    ms = [rows[c["id"]]["ms"] for c in cases if "ms" in rows.get(c["id"], {})]
    ams = [r["ms"] for r in asked]
    lat = (f"{pct(ms, .5):.0f} / {pct(ms, .95):.0f}" if ms else "-") + (f" (asked {pct(ams, .5):.0f} / {pct(ams, .95):.0f})" if ams else "")
    out = ", ".join(f"{k} {v}" for k, v in sorted(outcomes.items()))
    return (f"| {name} | {score.fmt(t['right'], t['ref'])} | {score.fmt(t['wrong'], t['all'])} | {score.fmt(t['alone'], t['none'])} "
            f"| {score.fmt(t['wrong_insert'], t['all'])} | {score.fmt(len(asked), len(cases))}{' (' + out + ')' if out else ''} | {lat} |")


HEAD = ("| run | right picks | wrong picks (all drafts) | no-reference drafts left alone | wrong inserts | asked Claude | p50 / p95 ms to the final suggestion |\n"
        "|---|---|---|---|---|---|---|")


def top(r):
    return max((j["score"] for j in r.get("judged", [])), default=None)


def floors(cases, local, hybrid):
    """Hybrid at floor f: Claude's answer where it was asked and the judge's best score reached f, else the local result."""
    print(HEAD)
    for f in (0, 0.0001, 0.0003, 0.001, 0.003, 0.01, 0.03, 0.05, 0.1, 0.3):
        rows = {}
        for c in cases:
            h, l = hybrid[c["id"]], local[c["id"]]
            use = h.get("asked") and top(l) is not None and top(l) >= f
            rows[c["id"]] = h if use else dict(l, asked="", ms=l["ms"])
        print(row(f"floor {f}", cases, rows))


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    only = None
    if "--only" in sys.argv:
        only = set(open(sys.argv[sys.argv.index("--only") + 1]).read().split())
        args = [a for a in args if a != sys.argv[sys.argv.index("--only") + 1]]
    cases = [json.loads(l) for l in open(args[0])]
    if only:
        cases = [c for c in cases if c["id"] in only]
    runs = [(a.split("=", 1)[0], load(a.split("=", 1)[1])) for a in args[1:]]
    if "--floors" in sys.argv:
        return floors(cases, runs[0][1], runs[1][1])
    print(f"{len(cases)} cases\n\n{HEAD}")
    for name, rows in runs:
        print(row(name, cases, rows))
    for gname, key in (("stratum", lambda c: c["stratum"]), ("kind", lambda c: f"{c['stratum']}/{c['hard']}")):
        print(f"\n### By {gname} (right picks · wrong picks · left alone · asked)\n")
        print("| " + gname + " | n | " + " | ".join(n for n, _ in runs) + " |\n|---|---|" + "---|" * len(runs))
        for v in sorted({key(c) for c in cases}):
            sub = [c for c in cases if key(c) == v]
            cells = []
            for _, rows in runs:
                t = score.tally(sub, rows)
                asked = sum(1 for c in sub if rows.get(c["id"], {}).get("asked") not in (None, "", "resting", "budget"))
                cells.append(" · ".join([f"{t['right']}/{t['ref']}" if t["ref"] else "-", str(t["wrong"]),
                                         f"{t['alone']}/{t['none']}" if t["none"] else "-", str(asked)]))
            print(f"| {v} | {len(sub)} | " + " | ".join(cells) + " |")


if __name__ == "__main__":
    main()
