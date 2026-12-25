#!/usr/bin/env python3
"""Fresh held-out set (17 Dec 2026): 600 synthetic drafts, labels from construction, frozen before any training.

  python3 Tests/Fresh/gen.py            # writes Tests/Fresh/heldout.jsonl + heldout.sha256, prints the mix
  python3 Tests/Fresh/gen.py --check    # also dedupes against every existing set (fails loudly)
  python3 Tests/Fresh/gen.py --seed 7 --out .work/dev.jsonl   # a tuning split: other seed, D ids, no draft text shared
                                                              # with the frozen set (same catalog, so items repeat)

Each case is one small world: the items seen before the draft (browser history pages, pages and file windows on
screen in the last 2.5 minutes, earlier prompts to Claude Code or Codex) and the draft. The generator picks the target
first and writes the draft from it, so the label is the target (or nothing). Guarantees, checked below:
- every item is seen before the draft starts; screen and file items end before it starts;
- the right item is never listed first and the order is otherwise random;
- distractors come from other topic areas; siblings appear only where the stratum puts them;
- a paraphrase shares no content word with the target's title, link or text;
- a vague reference ("that video from yesterday") has exactly one item of its kind in the list.
Times are either seconds before the draft or a calendar day and clock time, so phrases like "yesterday" and
"this morning" hold whenever the set runs between 12:00 and 23:59 (the replay refuses other hours).
Never used for tuning. Generator, catalog and templates are separate from the ones the model was trained with.
"""
import hashlib, json, os, random, re, sys
from collections import Counter

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from catalog import DATED, FILES, NEVER, PAGES, PROMPTS, UNRELATED

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "heldout.jsonl")
SEED = int(sys.argv[sys.argv.index("--seed") + 1]) if "--seed" in sys.argv else 20261217
DEV = sys.argv[sys.argv.index("--out") + 1] if "--out" in sys.argv else None
STOP = set("""a an the this that these those it its i me my we our you your he she they them of to in on at for from with by
about into over as and or but if then than so do does did done is are was were be been being have has had having can could
will would should may might must just very really also some any all each every one two three four five six seven eight
nine ten few couple other another again up out off here there what which who whom how why when where page pages thing
things stuff one ones its it's that's i'm i'd i've don't can't s t""".split())


def stem(w):
    for suf in ("ings", "ing", "ed", "es", "s"):
        if w.endswith(suf) and len(w) - len(suf) >= 3:
            return w[: -len(suf)]
    return w


def words(s):
    return {stem(w) for w in re.findall(r"[a-z0-9]+", s.lower()) if w not in STOP and len(w) > 1}


def same(url):
    """Dedupe key: the full address without fragment (link() drops the query, so every YouTube video is youtube.com/watch)."""
    return url.lower().split("#", 1)[0].removeprefix("https://").removeprefix("http://").removeprefix("www.").rstrip("/")


def link(url):
    s = url.split("#", 1)[0].split("?", 1)[0]
    s = s.split("://", 1)[1] if "://" in s else s
    host, _, path = s.partition("/")
    host = host.lower()[4:] if host.lower().startswith("www.") else host.lower()
    return (host + "/" + path).rstrip("/")


rng = random.Random(SEED)
pages = [dict(area=a, group=g, key=f"{g}.{i}", title=t, url=u, tag=tag, named=n, para=p, topical=top)
         for a, g, es, top in PAGES for i, (t, u, tag, n, p) in enumerate(es)]
files = [dict(key=f"file.{i}", app=a, title=t, tag=tag, named=n, para=p, distinct=d, group=g) for i, (a, t, tag, n, p, d, g) in enumerate(FILES)]
prompts = [dict(key=f"prompt.{i}", text=t, named=n, para=p, group=g) for i, (t, n, p, g) in enumerate(PROMPTS)]

# Construction checks on the catalog itself.
for e in pages:
    own = words(e["title"] + " " + link(e["url"]).replace("/", " ").replace(".", " ").replace("-", " ").replace("_", " "))
    assert not (words(e["para"]) & own), (e["key"], words(e["para"]) & own)
    assert words(e["named"]) & own, e["key"]
for e in files:
    own = words(e["title"] + " " + e["app"])
    assert not e["para"] or not (words(e["para"]) & own), (e["key"], words(e["para"]) & own)
for e in prompts:
    own = words(e["text"])
    assert not (words(e["para"]) & own), (e["key"], words(e["para"]) & own)
    assert words(e["named"]) & own, e["key"]
assert len({e["url"] for e in pages}) == len(pages) and len({e["title"] for e in files}) == len(files)

# ---- time phrases ------------------------------------------------------------------------------------------------
def clock(lo, hi):
    return rng.randrange(lo * 3600, hi * 3600)  # seconds after midnight


TIME = {  # phrase -> time spec for the item it points at (seconds before the draft, or calendar day + minutes)
    "an hour ago": lambda: {"ago": rng.randrange(3300, 4300)},
    "a couple of hours ago": lambda: {"ago": rng.randrange(7000, 10000)},
    "earlier today": lambda: {"ago": rng.randrange(7200, 10500)},
    "this morning": lambda: {"day": 0, "clock": clock(8, 11)},
    "yesterday": lambda: {"day": 1, "clock": clock(9, 19)},
    "last night": lambda: {"day": 1, "clock": rng.randrange((20 * 60 + 30) * 60, (23 * 60 + 15) * 60)},
    "two days ago": lambda: {"day": 2, "clock": clock(8, 22)},
    "three days ago": lambda: {"day": 3, "clock": clock(8, 22)},
    "4 days ago": lambda: {"day": 4, "clock": clock(8, 22)},
    "the other day": lambda: {"day": rng.choice([2, 3, 4]), "clock": clock(8, 22)},
    "about a week ago": lambda: {"day": rng.choice([6, 7, 8]), "clock": clock(8, 22)},
    "": lambda: rng.choice([{"ago": rng.randrange(3600, 10000)}, {"day": rng.randrange(1, 9), "clock": clock(8, 22)}]),
}
PAGE_TIMES = list(TIME)
PROMPT_TIMES = ["an hour ago", "a couple of hours ago", "this morning", "yesterday", "last night", "two days ago", "the other day"]


def any_time():
    return rng.choice([{"ago": rng.randrange(1800, 10800)}, {"day": 0, "clock": clock(7, 11)}] +
                      [{"day": d, "clock": clock(7, 23)} for d in range(1, 10)])


SEE = {"video": ["watched", "was watching", "saw"], "podcast": ["listened to", "had on"], "listing": ["looked at", "saw", "checked"],
       "product": ["looked at", "checked", "had open"], "map": ["looked up", "had open"], "dashboard": ["had open", "looked at", "checked"],
       "bank": ["had open", "checked"], "tool": ["used", "had open"]}
VAGUE_PAGE = {"video": ["video", "talk"], "podcast": ["podcast episode"], "paper": ["paper", "arxiv paper"], "issue": ["github issue", "bug report on github"],
              "pr": ["pull request", "PR on github"], "repo": ["repo", "github repo"], "release": ["release notes", "changelog"], "news": ["news article", "news story"],
              "article": ["article", "magazine piece"], "listing": ["marktplaats ad", "listing"], "dashboard": ["dashboard"], "course": ["course page"],
              "recipe": ["recipe"], "map": ["map", "google maps page"], "bank": ["bank page"], "license": ["license text"], "spec": ["RFC"], "blog": ["blog post", "engineering blog post"],
              "product": ["product page"], "tool": ["calculator"], "docs": ["docs page"]}
# Vague file words and every file kind the same word could also name ("the deck" may be a PDF deck).
VAGUE_FILE = {"pdf": [("PDF", {"pdf"})], "spreadsheet": [("spreadsheet", {"spreadsheet"}), ("sheet", {"spreadsheet"})],
              "slides": [("slides", {"slides", "pdf"}), ("deck", {"slides", "pdf"})], "swift": [("Swift file", {"swift"})],
              "config": [("config file", {"config"})], "doc": [("doc", {"doc", "pdf", "text"}), ("document", {"doc", "pdf", "text"})],
              "text": [("text file", {"text"}), ("notes file", {"text", "doc"})], "design": [("Figma file", {"design"})],
              "folder": [("folder", {"folder"})], "screenshot": [("screenshot", {"screenshot", "image"})],
              "image": [("image", {"image", "screenshot"}), ("png", {"image", "screenshot"})], "code": [("TypeScript file", {"code"})]}
TAILS = ["", " for the migration", " in the PR description", " when you refactor this", " for the new endpoint", " before we ship", " and apply it here",
         " to fix this", " in the notes", " for the docs", " in the design review", " for this ticket"]
FOR = ["the admin app", "the mobile client", "the billing service", "the worker", "the marketing site", "the CLI", "the partner API", "the iPad app"]


# Kinds a person could call by the same vague name ("that product page" may be a shop listing): a vague reference
# keeps every other member of its family out of the list.
FAMILIES = [{"product", "listing", "tool", "bank"}, {"video", "podcast"}, {"article", "news", "blog"}, {"docs", "release", "spec", "license", "course"},
            {"issue", "pr", "repo"}, {"map"}, {"recipe"}, {"dashboard"}, {"paper"}]


def family(tag):
    return next(f for f in FAMILIES if tag in f)


def see(tag):
    return rng.choice(SEE.get(tag, ["read", "looked at", "had open", "was reading"]))


def cap(s):
    return s[:1].upper() + s[1:]


def page_draft(ref, tag, when):
    t = (" " + when) if when else ""
    s = see(tag)
    frames = [
        lambda: f"Use the {ref} I {s}{t}{rng.choice(TAILS)}.",
        lambda: f"Can you go through the {ref} I {s}{t} and {rng.choice(['apply it here', 'tell me what applies to us', 'summarize it', 'pull out the key steps'])}?",
        lambda: f"Follow the {ref} I {s}{t}{rng.choice(TAILS)}.",
        lambda: f"Where was that {ref} I {s}{t}? {rng.choice(['Link it in the PR.', 'Add it to the notes.', 'Use it here.', 'Cite it in the doc.'])}",
        lambda: f"Grab the {ref} from{t or ' before'} and {rng.choice(['add it to the readme', 'use it for this', 'put it in the description', 'compare it with our setup'])}.",
        lambda: f"{rng.choice(['Summarize', 'Cite', 'Check', 'Link'])} the {ref} I {s}{t}.",
        lambda: f"Based on the {ref} I {s}{t}, {rng.choice(['update our config', 'rewrite this section', 'fix the setup', 'change the defaults'])}.",
        lambda: f"{cap(when) + ', ' if when else ''}I {s} the {ref}; use it {rng.choice(['for this', 'here', 'as the reference', 'in the write-up'])}.",
    ]
    return rng.choice(frames)()


def screen_draft(ref):
    frames = [
        lambda: f"Use the {ref} I just had open{rng.choice(TAILS)}.",
        lambda: f"Add the {ref} I was just looking at to {rng.choice(['the readme', 'the notes', 'the PR', 'the doc'])}.",
        lambda: f"The {ref} that was on my screen a moment ago, {rng.choice(['use it for this', 'summarize it', 'link it here', 'follow it'])}.",
        lambda: f"{rng.choice(['Summarize', 'Check', 'Link'])} the {ref} I just read.",
    ]
    return rng.choice(frames)()


DEICTIC = ["Use this page{tail}.", "Add the page I just had open to the {doc}.", "The tab I was just on, use it{tail}.",
           "Summarize what I was just reading.", "Link the page I was just looking at in the {doc}.", "use what's on my screen{tail}"]


def file_draft(ref, app):
    frames = [
        lambda: f"Use the {ref} I just had open in {app}{rng.choice(TAILS)}.",
        lambda: f"Summarize the {ref} I was just looking at.",
        lambda: f"Take the {ref} I just had open and {rng.choice(['pull out the numbers', 'list the open questions', 'check it for mistakes', 'turn it into bullet points'])}.",
        lambda: f"Attach the {ref} I had open a moment ago.",
    ]
    return rng.choice(frames)()


def prompt_draft(ref, agent, when, named):
    target = rng.choice(FOR)
    w = (" " + when) if when else ""
    frames = [
        lambda: f"Do what I asked {agent}{w} about {ref}, but for {target}.",
        lambda: f"Same as my prompt{w} about {ref}, now for {target}.",
        lambda: f"Remember what I asked{w} about {ref}? Do that for {target} too.",
        lambda: f"Pick up my {agent} request about {ref} from{w or ' before'} again.",
        lambda: f"Use my earlier prompt about {ref} as the starting point for {target}.",
    ]
    return rng.choice(frames)()


FILLERS = ["so ", "okay so ", "um ", "alright ", "yeah so ", "so basically ", "", ""]


def dictate(s, native):
    s = s.rstrip(".?!")
    if native:
        s = re.sub(r"[,;:?!]", "", s).lower()
    else:
        s = s[0].lower() + s[1:]
        if ", " in s and rng.random() < 0.4:
            s = s.replace(", ", ", like, ", 1)
    s = rng.choice(FILLERS) + s
    if rng.random() < 0.3:
        s += rng.choice([" thanks", " please", " if that makes sense", " you know"])
    return s if native else cap(s) + rng.choice([".", ""])


# ---- worlds -----------------------------------------------------------------------------------------------------
def page_item(e, when=None):
    return {"source": "page", "title": e["title"], "url": e["url"], "app": "Google Chrome", "text": "", "seconds": 0,
            "key": e["key"], "tag": e["tag"], **(when or any_time())}


def screen_item(e, lo, hi):
    ago = rng.randrange(lo, hi)
    return {"source": "screen", "title": e["title"], "url": e["url"], "app": rng.choice(["Google Chrome", "Arc", "Safari"]),
            "text": "", "ago": ago, "seconds": rng.randrange(3, min(30, ago - 2)), "key": e["key"], "tag": e["tag"]}


def file_item(e, lo, hi):
    ago = rng.randrange(lo, hi)
    return {"source": "file", "title": e["title"], "url": "", "app": e["app"], "text": "", "ago": ago,
            "seconds": rng.randrange(3, min(30, ago - 2)), "key": e["key"], "tag": e["tag"]}


def prompt_item(e, agent, when=None):
    return {"source": "prompt", "title": f"{agent} prompt", "url": "", "app": agent, "text": e["text"], "seconds": 0,
            "key": e["key"], "tag": "prompt", **(when or any_time())}


def background(avoid_areas, n, tags_out=(), recent_screens=0, files_n=0, prompts_n=0, avoid_groups=()):
    """Distractors from other topic areas (and other file/prompt groups)."""
    pool = [e for e in pages if e["area"] not in avoid_areas and e["tag"] not in tags_out]
    pick = rng.sample(pool, min(n + recent_screens, len(pool)))
    items = [page_item(e) for e in pick[:n]] + [screen_item(e, 25, 140) for e in pick[n:]]
    fpool = [e for e in files if e["group"] not in avoid_groups and e["tag"] not in tags_out]
    items += [file_item(e, 20, 140) for e in rng.sample(fpool, files_n)]
    ppool = [e for e in prompts if e["group"] not in avoid_groups]
    items += [prompt_item(e, rng.choice(["Claude Code", "Codex"])) for e in rng.sample(ppool, prompts_n)]
    return items


def finish(c, items, want_keys):
    """Shuffle with the target never first, give neutral ids, and record labels."""
    while True:
        rng.shuffle(items)
        if not want_keys or items[0]["key"] not in want_keys:
            break
    taken = set()
    for i, it in enumerate(items, 1):
        it["id"] = f"c{i:02d}"
        # The history importer keeps one visit per timestamp: no two items at the same second.
        while (it.get("ago"), it.get("day"), it.get("clock")) in taken:
            if "clock" in it:
                it["clock"] += 7
            elif it["source"] in ("screen", "file") and it["ago"] + 7 > 140:
                it["ago"] = next(t for t in range(140, it["seconds"], -1) if (t, None, None) not in taken)
            else:
                it["ago"] += 7
        taken.add((it.get("ago"), it.get("day"), it.get("clock")))
    c["items"] = items
    c["want"] = [it["id"] for it in items if it["key"] in want_keys]
    assert len(c["want"]) == len(set(want_keys)), c
    return c


CLIENTS = [("Claude Code", .45), ("Codex CLI", .25), ("Codex", .1), ("Claude", .1), ("ChatGPT web", .1)]
TERMINALS = [("Ghostty", .35), ("iTerm", .25), ("cmux", .25), ("Terminal", .15)]
INPUTS = [("typing", .65), ("wispr-final", .25), ("native-timed", .10)]


def draw(table):
    r, acc = rng.random(), 0
    for v, p in table:
        acc += p
        if r < acc:
            return v
    return table[-1][0]


cases = []


def add(stratum, hard, prompt, items, want_keys, may_insert=True):
    client = draw(CLIENTS)
    terminal = draw(TERMINALS) if client in ("Claude Code", "Codex CLI") else ""
    inp = draw(INPUTS)
    if inp != "typing":
        prompt = dictate(prompt, inp == "native-timed")
    stamps = [[round(i * 0.26, 2), round(i * 0.26 + 0.2, 2)] for i in range(len(prompt.split()))] if inp == "native-timed" else []
    c = {"id": f"H{len(cases) + 1:04d}", "stratum": stratum, "hard": hard, "client": client, "terminal": terminal, "input": inp,
         "prompt": prompt, "stamps": stamps, "mayInsert": may_insert}
    cases.append(finish(c, items, want_keys))


def n_bg():
    return rng.choice([4, 6, 8, 10, 12, 15, 20, 25, 30, 35])


def page_case(hard):
    e = rng.choice(pages)
    sib = [s for s in pages if s["group"] == e["group"] and s is not e]
    when = rng.choice(PAGE_TIMES)
    spec = TIME[when]()
    if hard == "vague":
        while e["tag"] not in VAGUE_PAGE or e["tag"] == "docs" and rng.random() < 0.7:
            e = rng.choice(pages)
            sib = [s for s in pages if s["group"] == e["group"] and s is not e]
        when = rng.choice([w for w in PAGE_TIMES if w])
        spec = TIME[when]()
        ref = rng.choice(VAGUE_PAGE[e["tag"]])
        items = [page_item(e, spec)] + background({e["area"]}, n_bg(), tags_out=family(e["tag"]))
    else:
        ref = e["named"] if hard in ("named", "sib-named") else e["para"]
        items = [page_item(e, spec)] + background({e["area"]}, n_bg())
        if hard.startswith("sib"):
            items += [page_item(s, TIME[when]() if rng.random() < 0.5 else None) for s in sib]
    draft = page_draft(ref, e["tag"], when)
    add("page", hard, draft, items, {e["key"]}, may_insert=e["tag"] != "bank")


def screen_case(hard):
    e = rng.choice(pages)
    sib = [s for s in pages if s["group"] == e["group"] and s is not e]
    target = screen_item(e, 8, 50)
    if hard == "deictic":
        tail = rng.choice(TAILS)
        draft = rng.choice(DEICTIC).format(tail=tail, doc=rng.choice(["readme", "notes", "PR", "doc"]))
        items = [target] + background({e["area"]}, n_bg())
    else:
        ref = e["named"] if hard in ("named", "sib-named") else e["para"]
        draft = screen_draft(ref)
        items = [target] + background({e["area"]}, n_bg(), recent_screens=rng.choice([0, 1, 2]))
        if hard.startswith("sib"):
            items += [screen_item(s, 30, 140) if rng.random() < 0.6 else page_item(s, TIME["yesterday"]()) for s in sib]
    add("screen", hard, draft, items, {e["key"]}, may_insert=e["tag"] != "bank")


def file_case(hard):
    e = rng.choice([f for f in files if hard != "para" or f["para"]])
    sib = [s for s in files if s["group"] == e["group"] and s is not e]
    target = file_item(e, 8, 50)
    if hard == "vague":
        ref, excl = rng.choice(VAGUE_FILE[e["tag"]])
        items = [target] + background(set(), n_bg() // 2, tags_out={e["tag"]}, files_n=rng.choice([0, 1, 2]), avoid_groups={e["group"]})
        items = [it for it in items if it is target or it["source"] != "file" or it["tag"] not in excl]
        target["vague"] = sorted(excl)
    else:
        ref = e["named"] if hard == "named" else e["para"]
        others = rng.choice([0, 1, 2])
        items = [target] + background(set(), n_bg() // 2, files_n=others, avoid_groups={e["group"]})
        if hard == "named" and sib and rng.random() < 0.5:
            items += [file_item(s, 30, 140) for s in sib]  # a version sibling on screen too; the name tells them apart
    add("file", hard, file_draft(ref, e["app"]), items, {e["key"]})


def prompt_case(hard):
    e = rng.choice(prompts)
    agent = rng.choice(["Claude Code", "Codex"])
    spoken = {"Claude Code": rng.choice(["Claude", "Claude Code"]), "Codex": "Codex"}[agent]
    when = rng.choice(PROMPT_TIMES)
    items = [prompt_item(e, agent, TIME[when]())]
    if hard == "vague":
        # The only prompt to that agent in the list: "what I asked Codex this morning" has one answer.
        others = [prompt_item(p, "Claude Code" if agent == "Codex" else "Codex") for p in rng.sample([p for p in prompts if p["group"] != e["group"]], rng.choice([0, 1, 2, 3]))]
        items += others + background(set(), n_bg() // 2)
        target = rng.choice(FOR)
        draft = rng.choice([f"Do the same thing I asked {spoken} {when}, but for {target}.", f"Redo what I asked {spoken} {when} for {target}.",
                            f"Repeat my {spoken} request from {when}, this time for {target}."])
    else:
        ref = e["named"] if hard == "named" else e["para"]
        items += [prompt_item(p, rng.choice(["Claude Code", "Codex"])) for p in rng.sample([p for p in prompts if p["group"] != e["group"]], rng.choice([2, 3, 4, 6]))]
        items += background(set(), n_bg() // 2)
        draft = prompt_draft(ref, spoken, when, hard == "named")
    add("prompt", hard, draft, items, {e["key"]})


def none_case(hard):
    mix = lambda avoid=(): background(set(avoid), n_bg(), recent_screens=rng.choice([0, 0, 1, 2]), files_n=rng.choice([0, 0, 1, 2]), prompts_n=rng.choice([0, 0, 1, 3]))
    if hard == "unrelated":
        add("none", hard, rng.choice(UNRELATED), mix(), set(), False)
    elif hard == "dated":
        add("none", hard, rng.choice(DATED), mix(), set(), False)
    elif hard == "topical":
        a, g, es, top = rng.choice(PAGES)
        group = [e for e in pages if e["group"] == g]
        items = [page_item(e) if rng.random() < 0.7 else screen_item(e, 20, 140) for e in group] + mix({a})
        add("none", hard, top, items, set(), False)
    elif hard == "never":
        phrase, tag = rng.choice(NEVER)
        when = rng.choice([w for w in PAGE_TIMES])
        add("none", hard, page_draft(phrase, tag, when), mix(), set(), False)
    elif hard == "sibling-only":
        kind = rng.random()
        if kind < 0.7:
            e = rng.choice(pages)
            s = rng.choice([x for x in pages if x["group"] == e["group"] and x is not e])
            when = rng.choice(PAGE_TIMES)
            items = [page_item(s, TIME[when]())] + background({e["area"]}, n_bg())
            add("none", hard, page_draft(rng.choice([e["named"], e["para"]]), e["tag"], when), items, set(), False)
        elif kind < 0.85:
            grouped = [f for f in files if sum(x["group"] == f["group"] for x in files) > 1]
            e = rng.choice(grouped)
            s = next(x for x in files if x["group"] == e["group"] and x is not e)
            items = [file_item(s, 8, 50)] + background(set(), n_bg() // 2)
            add("none", hard, file_draft(e["named"], e["app"]), items, set(), False)
        else:
            grouped = [p for p in prompts if sum(x["group"] == p["group"] for x in prompts) > 1]
            e = rng.choice(grouped)
            s = next(x for x in prompts if x["group"] == e["group"] and x is not e)
            agent = rng.choice(["Claude Code", "Codex"])
            when = rng.choice(PROMPT_TIMES)
            items = [prompt_item(s, agent, TIME[when]())] + background(set(), n_bg() // 2)
            add("none", hard, prompt_draft(rng.choice([e["named"], e["para"]]), "Claude" if agent == "Claude Code" else "Codex", when, True), items, set(), False)


PLAN = [  # stratum, hard kind, count
    (page_case, "named", 35), (page_case, "para", 50), (page_case, "vague", 35), (page_case, "sib-named", 20), (page_case, "sib-para", 20),
    (screen_case, "named", 25), (screen_case, "para", 25), (screen_case, "deictic", 25), (screen_case, "sib-named", 8), (screen_case, "sib-para", 7),
    (file_case, "named", 30), (file_case, "para", 25), (file_case, "vague", 20),
    (prompt_case, "named", 30), (prompt_case, "para", 30), (prompt_case, "vague", 15),
    (none_case, "unrelated", 45), (none_case, "topical", 55), (none_case, "dated", 30), (none_case, "never", 35), (none_case, "sibling-only", 35),
]


def build():
    seen = set()
    if DEV:  # a tuning split never repeats a frozen draft
        seen = {re.sub(r"\W+", " ", json.loads(l)["prompt"].lower()).strip() for l in open(OUT)}
    for fn, hard, n in PLAN:
        made = 0
        while made < n:
            before = len(cases)
            fn(hard)
            c = cases[-1]
            norm = re.sub(r"\W+", " ", c["prompt"].lower()).strip()
            if norm in seen:  # each draft text once
                cases.pop()
                continue
            seen.add(norm)
            made += len(cases) - before
    rng.shuffle(cases)
    for i, c in enumerate(cases, 1):
        c["id"] = f"{'D' if DEV else 'H'}{i:04d}"


def verify():
    for c in cases:
        items = c["items"]
        assert c["want"] == [] or items[0]["id"] not in c["want"], c["id"]
        for it in items:
            if it["source"] in ("screen", "file"):
                assert 0 < it["seconds"] < it["ago"] <= 140, c["id"]
            elif "ago" in it:
                assert it["ago"] > 0
            else:
                assert it["day"] >= 1 or it["clock"] < 12 * 3600, c["id"]  # day-0 items before noon: the replay runs after 12:00
        keys = [it["key"] for it in items]
        assert len(keys) == len(set(keys)), c["id"]
        if c["hard"] == "vague" and c["stratum"] == "page":
            tag = next(it["tag"] for it in items if it["id"] in c["want"])
            assert sum(it["tag"] in family(tag) for it in items) == 1, c["id"]
        if c["hard"] == "vague" and c["stratum"] == "file":
            excl = next(it["vague"] for it in items if it["id"] in c["want"])
            assert sum(it["tag"] in excl and it["source"] == "file" for it in items) == 1, c["id"]
        if c["hard"] == "deictic":
            assert sum(it["source"] == "screen" for it in items) == 1, c["id"]
        if c["stratum"] == "prompt" and c["hard"] == "vague":
            t = next(it for it in items if it["id"] in c["want"])
            assert sum(it["source"] == "prompt" and it["app"] == t["app"] for it in items) == 1, c["id"]
        if c["stratum"] == "none":
            assert c["want"] == []
        else:
            assert len(c["want"]) == 1


def existing():
    """Prompts, titles and links of every earlier set: 828 replay, Describe, Older."""
    root = os.path.dirname(os.path.dirname(HERE))
    prompts_, titles, links = set(), set(), set()
    norm = lambda s: re.sub(r"\W+", " ", s.lower()).strip()
    for rel in ("Tests/Describe.swift", "Tests/Desktop/Older.swift"):
        src = open(os.path.join(root, rel)).read()
        prompts_ |= {norm(m) for m in re.findall(r'prompt: "((?:[^"\\]|\\.)*)"', src)}
        titles |= {norm(m) for m in re.findall(r'title: "((?:[^"\\]|\\.)*)"', src)}
        links |= {same(m) for m in re.findall(r'url: "((?:[^"\\]|\\.)*)"', src)}
    import subprocess
    manifest = subprocess.run(["bash", "-c", "xcrun swiftc -swift-version 5 -parse-as-library -D SCENARIOS_MANIFEST Tests/Scenarios/Cases.swift -o .work/fresh-manifest && .work/fresh-manifest"],
                              cwd=root, capture_output=True, text=True, check=True).stdout
    for line in manifest.splitlines():
        r = json.loads(line)
        prompts_.add(norm(r["prompt"]))
        for s in r["samples"]:
            titles.add(norm(s["title"])); links.add(same(s["url"]))
    links.discard("")
    return prompts_, titles, links


def dedupe():
    prompts_, titles, links = existing()
    norm = lambda s: re.sub(r"\W+", " ", s.lower()).strip()
    tok = lambda s: set(norm(s).split())
    bad = []
    for c in cases:
        p = norm(c["prompt"])
        if p in prompts_:
            bad.append((c["id"], "prompt", c["prompt"]))
        else:
            t = tok(c["prompt"])
            near = max((len(t & tok(q)) / len(t | tok(q)) for q in prompts_ if q), default=0)
            if near >= 0.7:
                bad.append((c["id"], f"near prompt {near:.2f}", c["prompt"]))
        for it in c["items"]:
            if norm(it["title"]) in titles and it["source"] != "prompt":
                bad.append((c["id"], "title", it["title"]))
            if it["url"] and same(it["url"]) in links:
                bad.append((c["id"], "link", it["url"]))
    print(f"dedupe: {len(prompts_)} earlier prompts, {len(titles)} titles, {len(links)} links checked; {len(bad)} overlaps")
    for b in sorted(set(bad))[:40]:
        print("  ", b)
    return not bad


def summary():
    count = lambda f: dict(sorted(Counter(f(c) for c in cases).items()))
    n = sorted(len(c["items"]) for c in cases)
    return {"cases": len(cases), "stratum": count(lambda c: c["stratum"]), "hard": count(lambda c: f"{c['stratum']}/{c['hard']}"),
            "client": count(lambda c: c["client"]), "terminal": count(lambda c: c["terminal"] or "-"), "input": count(lambda c: c["input"]),
            "items_p10_p50_p90": [n[len(n) // 10], n[len(n) // 2], n[9 * len(n) // 10]],
            "sources_listed": count(lambda c: "+".join(sorted({it["source"] for it in c["items"]})))}


if __name__ == "__main__":
    build()
    verify()
    if "--check" in sys.argv and not dedupe():
        sys.exit(1)
    if DEV:
        with open(DEV, "w") as f:
            for c in cases:
                f.write(json.dumps(c, ensure_ascii=False, sort_keys=True) + "\n")
        print(json.dumps(summary(), default=str))
        sys.exit(0)
    with open(OUT, "w") as f:
        for c in cases:
            f.write(json.dumps(c, ensure_ascii=False, sort_keys=True) + "\n")
    digest = hashlib.sha256(open(OUT, "rb").read()).hexdigest()
    with open(os.path.join(HERE, "heldout.sha256"), "w") as f:
        f.write(f"{digest}  Tests/Fresh/heldout.jsonl\n")
    print(json.dumps(summary(), indent=1, default=str))
    print("sha256", digest)
