#!/usr/bin/env python3
"""Score pickers on the frozen fresh held-out set, with 95% Wilson intervals.

  python3 Tests/Fresh/score.py NAME=results.jsonl [NAME=results.jsonl ...] [--only ids.txt] [--cases dev.jsonl] [--md]

results.jsonl rows: {"id": "H0001", "picked": [item ids], "inserted": [item ids]?}. A missing row counts as nothing picked.
- right picks: drafts with a reference where something was picked and every pick is acceptable
- wrong picks: drafts (any) where a picked item is not acceptable
- left alone: drafts with no reference where nothing was picked
- wrong inserts: drafts where an automatically inserted item is not acceptable (local picker only)
Rows with "live" (what live typing puts up: ghost text or the review pop-up) also get an offers table:
- offered right: drafts with a reference whose live offer holds an acceptable item
- offers on no-reference drafts: drafts with no reference that got any live offer
- wrong offers: drafts (any) whose live offer holds an item that is not acceptable
"""
import json, math, os, sys
from collections import defaultdict

HERE = os.path.dirname(os.path.abspath(__file__))


def wilson(k, n):
    if not n:
        return (0.0, 0.0)
    z, p = 1.96, k / n
    d = 1 + z * z / n
    c = (p + z * z / (2 * n)) / d
    h = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / d
    return (max(0.0, c - h), min(1.0, c + h))


def fmt(k, n):
    if not n:
        return "-"
    lo, hi = wilson(k, n)
    return f"{k}/{n} ({100 * k / n:.0f}%, {100 * lo:.0f}-{100 * hi:.0f})"


def tally(cases, rows):
    t = defaultdict(int)
    for c in cases:
        r = rows.get(c["id"], {})
        picked, inserted, want = set(r.get("picked", [])), set(r.get("inserted", [])), set(c["want"])
        picked.discard("other"); inserted.discard("other")
        wrong = bool(picked - want) or "other" in r.get("picked", [])
        if want:
            t["ref"] += 1
            t["right"] += bool(picked) and not wrong
            t["missed"] += not picked
        else:
            t["none"] += 1
            t["alone"] += not picked and not r.get("picked")
        t["all"] += 1
        t["wrong"] += wrong
        t["wrong_insert"] += bool(inserted - want) or "other" in r.get("inserted", [])
        t["inserted_right"] += bool(inserted) and not (inserted - want)
        live = set(r.get("live", []))
        t["offered_right"] += bool(want) and bool(live & want)
        t["offered_none"] += not want and bool(live)
        t["offered_wrong"] += bool(live - want)
    return t


def line(name, t):
    return f"| {name} | {fmt(t['right'], t['ref'])} | {fmt(t['wrong'], t['all'])} | {fmt(t['alone'], t['none'])} | {fmt(t['wrong_insert'], t['all'])} |"


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    only = None
    if "--only" in sys.argv:
        only = set(open(sys.argv[sys.argv.index("--only") + 1]).read().split())
        args = [a for a in args if a != sys.argv[sys.argv.index("--only") + 1]]
    path = os.path.join(HERE, "heldout.jsonl")
    if "--cases" in sys.argv:
        path = sys.argv[sys.argv.index("--cases") + 1]
        args = [a for a in args if a != path]
    cases = [json.loads(l) for l in open(path)]
    if only:
        cases = [c for c in cases if c["id"] in only]
    scorers = []
    for a in args:
        name, path = a.split("=", 1)
        scorers.append((name, {r["id"]: r for r in map(json.loads, open(path))}))
    head = "| scorer | right picks | wrong picks (all drafts) | no-reference drafts left alone | wrong inserts |\n|---|---|---|---|---|"
    print(f"## All {len(cases)} cases\n\n{head}")
    for name, rows in scorers:
        print(line(name, tally(cases, rows)))
    if any("live" in r for _, rows in scorers for r in rows.values()):
        print("\n## Live offers (ghost text or review pop-up while typing)\n")
        print("| scorer | offered right | offers on no-reference drafts | wrong offers (all drafts) |\n|---|---|---|---|")
        for name, rows in scorers:
            t = tally(cases, rows)
            print(f"| {name} | {fmt(t['offered_right'], t['ref'])} | {fmt(t['offered_none'], t['none'])} | {fmt(t['offered_wrong'], t['all'])} |")
    groups = [("stratum", lambda c: c["stratum"]), ("kind", lambda c: f"{c['stratum']}/{c['hard']}"), ("input", lambda c: c["input"]),
              ("client", lambda c: c["client"]), ("terminal", lambda c: c["terminal"] or "(app client)")]
    for gname, key in groups:
        print(f"\n## By {gname} (right picks · wrong picks · left alone)\n")
        values = sorted({key(c) for c in cases})
        print("| " + gname + " | n | " + " | ".join(n for n, _ in scorers) + " |\n|---|---|" + "---|" * len(scorers))
        for v in values:
            sub = [c for c in cases if key(c) == v]
            cells = []
            for _, rows in scorers:
                t = tally(sub, rows)
                cells.append(" · ".join([f"{t['right']}/{t['ref']}" if t["ref"] else "-", f"{t['wrong']}", f"{t['alone']}/{t['none']}" if t["none"] else "-"]))
            print(f"| {v} | {len(sub)} | " + " | ".join(cells) + " |")


if __name__ == "__main__":
    main()
