#!/usr/bin/env python3
"""Everyday lines that refer to nothing he saw, beside 40 pages that loosely fit them. Nothing may be offered (23 Dec).

  python3 Tests/Fresh/silent.py <cases.jsonl>                              # one case per line, all 40 pages seen
  Tests/fresh.sh <cases.jsonl> <new.jsonl>                                 # the same with the last release for <old.jsonl>
  python3 Tests/Fresh/silent.py --compare <old.jsonl> <new.jsonl>          # fails when one line offers more than it did

Half the lines hold words a rule reads: tweet, issue, dashboard, article, that, this, from, monday. The guard against random
offers: a rule that makes more come up has to leave these lines alone. `silent.json` holds the lines and the pages, all made
up. AppTests reads the same file with a model that likes nothing, so a rule on its own cannot offer a page either.
"""
import json, os, random, sys

here = os.path.dirname(os.path.abspath(__file__))
data = json.load(open(os.path.join(here, "silent.json")))
if sys.argv[1] == "--compare":
    old, new = [{r["id"]: r for r in map(json.loads, open(p))} for p in sys.argv[2:4]]
    shown = lambda r: set(r["live"]) | set(r["picked"]) | set(r.get("choice", []))
    worse = 0
    for i, line in enumerate(data["lines"]):
        a, b = shown(old[f"S{i:03d}"]), shown(new[f"S{i:03d}"])
        if len(b) > len(a) or b and not a: worse += 1; print("MORE", line, sorted(b))
        elif a: print("still" if b else "gone ", line)
    print(f"{len(data['lines'])} lines: offers on {sum(bool(shown(r)) for r in old.values())} before, {sum(bool(shown(r)) for r in new.values())} now, more on {worse}")
    sys.exit(1 if worse else 0)
sys.argv, OUT = [sys.argv[0], "--seed", "7"], sys.argv[1]
sys.path.insert(0, here)
import gen
rng = random.Random(7)
with open(OUT, "w") as f:
    for n, line in enumerate(data["lines"]):
        items = []
        for i, p in enumerate(data["pages"]):
            e = dict(key=f"p{i}", tag="page", title=p[0], url=p[1])
            # The last four were on screen just now, the rest in the past week.
            items.append(gen.screen_item(e, 8 + 12 * (len(data["pages"]) - i), 9 + 12 * (len(data["pages"]) - i) + 3) if i >= len(data["pages"]) - 4
                         else gen.page_item(e, {"day": rng.randrange(0, 7), "clock": gen.clock(8, 12)}))
        c = {"id": f"S{n:03d}", "stratum": "none", "hard": "line", "client": "Claude Code", "terminal": "Ghostty", "input": "typing", "prompt": line, "stamps": []}
        f.write(json.dumps(gen.finish(c, items, set()), ensure_ascii=False, sort_keys=True) + "\n")
print(len(data["lines"]), "lines,", len(data["pages"]), "pages ->", OUT)
