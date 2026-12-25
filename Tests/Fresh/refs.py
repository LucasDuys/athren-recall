#!/usr/bin/env python3
"""Loose references to something seen ("that twitter post i saw earlier about ai agents"), in short and long histories.

  python3 Tests/Fresh/refs.py <catalog.json> <out.jsonl> [--seed N]
  Tests/fresh.sh <out.jsonl> <results.jsonl> && python3 Tests/Fresh/score.py name=<results.jsonl> --cases <out.jsonl>

Every draft of the catalog runs twice: with its page in the history ("ref") and with only the rest of it ("missing": the
page was never opened, a page of the same site or kind often was). Plus the catalog's drafts that refer to nothing
("plain"). Kinds: kind = only the kind and a time, topic = loose topic words, para = no shared word, typo, nl.
Half the histories hold 8-30 pages, half 300 pages over ten days, as a working week does (suffix "-long").
refs-everyday.json holds only drafts that refer to nothing, with the nouns the rules read, among pages that look like them.
refs-dev.json is for tuning. The held-out catalog, refs-unseen.json, was written by someone who had not seen the rules, on
other sites, and is only ever scored.
A kind-only draft has one page of that kind in the time it names; others may lie outside that time.
"""
import json, os, random, sys

catalog, OUT = sys.argv[1], sys.argv[2]
seed = int(sys.argv[sys.argv.index("--seed") + 1]) if "--seed" in sys.argv else 1222
sys.argv = [sys.argv[0], "--seed", str(seed)]
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gen
rng = random.Random(seed)
data = json.load(open(catalog))

NL = {"gisteren": "yesterday", "vanochtend": "this morning", "gisteravond": "last night", "eergisteren": "two days ago"}
WHEN = ["yesterday", "this morning", "last night", "earlier today", "an hour ago", "two days ago", "the other day", "about a week ago"]
OUTSIDE = {"yesterday": [2, 3, 4, 5, 6], "last night": [2, 3, 4, 5, 6], "two days ago": [1, 4, 5, 6], "the other day": [9, 10], "about a week ago": [1, 2, 3]}
FAMILY = [{"post"}, {"video", "podcast"}, {"article", "news", "blog"}, {"docs", "release", "spec", "license", "course"}, {"issue", "pr", "repo"},
          {"product", "listing", "tool", "bank"}, {"map"}, {"recipe"}, {"dashboard"}, {"paper"}]
family = lambda k: next(f for f in FAMILY if k in f)

TOPICS = ["launch checklist", "tax rules 2027", "keyboard shortcuts", "coffee grinders", "train times", "invoice template", "colour contrast", "team offsite",
          "sqlite indexes", "standing desks", "swift concurrency", "press kit", "bike lights", "error budgets", "office chairs", "meeting notes"]
def filler(i):
    t = rng.choice(TOPICS)
    kind, title, url = rng.choice([
        ("search", f"{t} - Google Search", f"https://www.google.com/search?q={t.replace(' ', '+')}+{i}"),
        ("app", f"Acme · {t}", f"http://localhost:3000/{t.replace(' ', '-')}/{i}"),
        ("repo", f"acme/{t.split()[0]}-{i}: tools for {t}", f"https://github.com/acme/{t.split()[0]}-{i}"),
        ("app", f"{t.capitalize()} – Acme wiki", f"https://wiki.acme.example/{i}"),
        ("app", "Home / X", "https://x.com/home"), ("app", "Inbox | Acme", f"https://app.acme.example/inbox/{i}"),
        ("post", f"{rng.choice(['Lio', 'Suri', 'Bram', 'Fay'])} on X: \"thoughts on {t}, a thread\" / X", f"https://x.com/user{i}/status/21336{i:014d}"),
        ("video", f"{t.capitalize()} explained - YouTube", f"https://www.youtube.com/watch?v=fill{i:07d}"),
        ("article", f"A short guide to {t} | Example Weekly", f"https://weekly.example.com/articles/{t.replace(' ', '-')}-{i}"),
    ])
    return dict(key=f"fill.{i}", tag=kind, title=title, url=url)
site = lambda u: u.split("/")[2].removeprefix("www.")
pages = [dict(key=f"p{i}", tag=p["kind"], title=p["title"], url=p["url"], text=p.get("text", ""), drafts=p["drafts"]) for i, p in enumerate(data["pages"])]
others = [dict(key=e["key"], tag=e["tag"], title=e["title"], url=e["url"]) for e in gen.pages]
for p in pages + others: p["site"] = site(p["url"])


def world(target, hard, when, long, present):
    fam = family(target["tag"]) if target else set()
    items, used = [], set()
    def put(e, spec=None, days=None):
        if e["url"] in used: return
        used.add(e["url"])
        items.append(gen.page_item(dict(e), spec or ({"day": rng.choice(days), "clock": gen.clock(8, 23)} if days else None)))
    n = 300 if long else rng.choice([8, 12, 20, 30])
    if target:
        same = [p for p in pages if p is not target and (p["site"] == target["site"] and p["site"] != "x.com" or p["tag"] in fam)]
        rng.shuffle(same)
        for p in same[:6 if long else 2]:
            # A kind-only draft must have one answer; a topic draft may have others of its kind around, not its sibling.
            sibling = p["site"] == target["site"] and p["site"] != "x.com"
            if hard == "kind" and p["tag"] in fam or sibling and present:
                if when in OUTSIDE: put(p, days=OUTSIDE[when])
                elif when: put(p, days=[1, 2, 3, 4])
            else: put(p)
    if data.get("dense"):  # every page of the catalog was seen, two of them just now
        now = rng.sample(pages, 2)
        for p in pages: put(p)
        items[:] = [it for it in items if it["url"] not in {p["url"] for p in now}] + [gen.screen_item(p, 8, 140) for p in now]
    pool = [p for p in pages + others if p is not target and p["tag"] not in fam and not (target and p["site"] == target["site"])]
    for p in rng.sample(pool, min(n // 2, len(pool))): put(p)
    i = rng.randrange(1000) * 1000
    while len(items) < n:
        i += 1; e = filler(i)
        if e["tag"] in fam:
            if hard == "kind" and when not in OUTSIDE and when: put(e, days=[1, 2, 3, 4])
            elif hard == "kind" and when: put(e, days=OUTSIDE[when])
            elif hard != "kind": put(e, days=list(range(1, 9)))
        else: put(e, days=list(range(0, 9)) if long else None)
    for it in items:  # day-0 pages sit in the morning: the replay runs after 12:00
        if it.get("day") == 0 and it["clock"] >= 12 * 3600: it["clock"] = gen.clock(8, 12)
    return items


cases = []
def add(stratum, hard, prompt, items, want):
    c = {"id": f"R{len(cases) + 1:04d}", "stratum": stratum, "hard": hard, "client": "Claude Code", "terminal": "Ghostty",
         "input": "typing", "prompt": prompt, "stamps": []}
    cases.append(gen.finish(c, items, want))


for t in pages:
    for hard, drafts in t["drafts"].items():
        for d in drafts:
            nl = rng.choice(list(NL)); en = rng.choice(WHEN)
            when = NL[nl] if "{wanneer}" in d else en if "{when}" in d else ""
            text = d.replace("{wanneer}", nl).replace("{when}", en)
            just = not when and any(w in text.lower().split() for w in ("just", "net", "zonet"))
            for present in (True, False):
                long = rng.random() < 0.5
                items = world(t, hard, when, long, present)
                if present:
                    items.append(gen.screen_item(t, 8, 50) | {"text": t["text"]} if just else
                                 gen.page_item(t, gen.TIME[when]() if when else {"ago": rng.randrange(1800, 9000)}))
                add("ref" if present else "missing", hard + ("-long" if long else ""), text, items, {t["key"]} if present else set())
for d in data["none"]:
    for long in (True, False):
        add("plain", "long" if long else "short", d, world(None, "", "", long, False), set())
with open(OUT, "w") as f:
    for c in cases: f.write(json.dumps(c, ensure_ascii=False, sort_keys=True) + "\n")
print(len(cases), "cases ->", OUT)
