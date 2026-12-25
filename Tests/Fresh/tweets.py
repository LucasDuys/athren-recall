#!/usr/bin/env python3
"""Drafts that name a post on X or a page, while a newer post on something else was just on screen (23 Dec).

  python3 Tests/Fresh/tweets.py <out.jsonl> [--seed N]
  Tests/fresh.sh <out.jsonl> <results.jsonl> && python3 Tests/Fresh/score.py name=<results.jsonl> --cases <out.jsonl>

Every draft runs twice: with what it names in the history ("ref") and without it ("missing": nothing should be offered). The
newer post is always there, 8 to 50 seconds old, which is what refs-dev.json and the other sets leave out: "that tweet I saw
about X" then offered the newest post. Groups:
  saw     says what it is about after "i saw" or without a date       who     a weekday, a number, "someone" or a handle after from/by
  bare    only "that tweet": the newest one (missing: no post at all)  output  the post is what he wants made, the page is what he names
  blog    a post that is a page, beside "for this"                    this    one page of yesterday, beside "for this ..."
  shares  the newest post has one word of what he says in it, and is not the one he means
  near    he says what the post said; another post on the same subject is there in both runs and is never the one he means
For tuning, not held out. People, posts and pages are made up.
"""
import json, os, random, sys

OUT = sys.argv[1]
seed = int(sys.argv[sys.argv.index("--seed") + 1]) if "--seed" in sys.argv else 23
sys.argv = [sys.argv[0], "--seed", str(seed)]
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gen
rng = random.Random(seed)


def x(key, name, handle, words, n):
    return dict(key=key, tag="post", title=f'{name} on X: "{words}" / X', url=f"https://x.com/{handle}/status/21338{n:014d}")


POSTS = {p["key"]: p for p in [
    x("caching", "Caspian Holt", "caspianholt", "we cut our inference bill 80% by caching the boring half of every prompt", 1),
    x("agents", "Mara Vance", "maravance_", "we replaced our onboarding with three AI agents and churn dropped by half", 2),
    x("hiring", "Suki Brandt", "sukibrandt", "never hire a head of anything before you have done the job yourself", 3),
    x("terminal", "Tobias Rehn", "trehn_dev", "your terminal should start in under 50 ms. mine took 900. here is the fix", 4),
    x("pricing", "Orla Fenwick", "orlafen", "we doubled our price and lost exactly two customers", 5),
    x("postgres", "Dmitri Valk", "dmvalk", "postgres is enough until it very much is not. a story in 9 parts", 6),
    x("icons", "Hana Mori", "hanamori_", "draw your icons at 16 px first, then scale up. never the other way", 7),
    x("robots", "Jonah Reyes", "jonahreyesdev", "a robot folded my laundry for eleven hours and only cried once", 8),
    x("offsite", "Fernworks", "fernworks_", "what we learned from moving our build cache to the edge", 9),
    x("tests", "Priya Karpova", "karpova", "delete the tests that never failed. keep the ones that woke you up", 10),
]}
NEWER = [
    x("n1", "Lio Marten", "liomarten", "sourdough is just a very slow pull request", 91),
    x("n2", "Fay Olsen", "fayolsen", "the train to Ghent has better wifi than my office", 92),
    x("n3", "Bram Teuling", "bramteuling", "bike lights should be on by law and by default", 93),
    x("n4", "Suri Patel", "suripatel", "my standing desk has been a sitting desk since march", 94),
]
PAGES = {p["key"]: p for p in [
    dict(key="kube", tag="article", title="Why We Left Kubernetes | by Ines Moreau | Medium", url="https://medium.com/@inesmoreau/why-we-left-kubernetes-4f1a9c0d22e1"),
    dict(key="ferry", tag="article", title="How a Ferry Company Rebuilt Its Booking Site in Six Weeks | WIRED", url="https://www.wired.com/story/ferry-company-booking-site/"),
    dict(key="queue", tag="blog", title="Our queue lost jobs for a month and nobody noticed | Fly Blog", url="https://fly.io/blog/our-queue-lost-jobs/"),
    dict(key="cable", tag="article", title="Ocean cable cut slows internet across the Baltic - BBC News", url="https://www.bbc.com/news/articles/c4gk2v1e8yzo"),
    dict(key="video", tag="video", title="Kinetic Type Study No. 4 on Vimeo", url="https://vimeo.com/894412207"),
]}
SAW = [  # draft, what it names
    ("use that tweet i saw about caching prompts", "caching"), ("that tweet i saw about caching, build the same for us", "caching"),
    ("do what that tweet i saw about the inference bill says", "caching"), ("die tweet die ik zag over caching, bouw dat", "caching"),
    ("that tweet about AI, copy the idea", "agents"), ("the tweet i saw about ai agents, do that for our signup", "agents"),
    ("use the twitter post i saw about replacing onboarding with agents", "agents"), ("pak die tweet die ik las over ai agents", "agents"),
    ("that tweet about how people hire too early, put it in the notes", "hiring"), ("the tweet i read about hiring a head of something, quote it", "hiring"),
    ("add the tweet i saw on hiring to the handbook", "hiring"), ("that tweet where she says never hire a head of anything", "hiring"),
    ("fix my shell like in that tweet i saw about terminal startup", "terminal"), ("the tweet i saw about a slow terminal, apply the fix", "terminal"),
    ("that post on x i saw about terminals starting in 50 ms", "terminal"), ("doe wat er in die tweet stond die ik zag over de terminal", "terminal"),
    ("use the tweet i saw about doubling the price for the pricing page", "pricing"), ("that tweet about losing two customers after a price change", "pricing"),
    ("the tweet i saw about pricing, what would that mean for us", "pricing"), ("that tweet i saw about why postgres is enough", "postgres"),
    ("summarize the tweet i saw about postgres in 9 parts", "postgres"), ("die tweet over postgres die ik zag, geldt dat ook voor ons", "postgres"),
    ("follow the tweet i saw about drawing icons at 16 px", "icons"), ("that tweet about how to draw icons, redo ours that way", "icons"),
    ("the x post i saw about icons, use it for the dock icon", "icons"), ("that tweet i saw with the robot folding laundry, put it in the deck", "robots"),
    ("send noor that tweet i saw about a robot doing laundry", "robots"), ("that tweet i saw about deleting tests that never fail", "tests"),
    ("the tweet i saw about tests, do that in our repo", "tests"), ("that tweet i liked about tests that woke you up, apply it", "tests"),
    ("the tweet i saw about moving the build cache, try it", "offsite"), ("die post op x die ik zag over de build cache", "offsite"),
]
WHO = [
    ("use the tweet from monday about caching prompts", "caching", 0), ("monday's tweet about caching, build it", "caching", 0),
    ("die tweet van maandag over caching", "caching", 0), ("the tweet from ten minutes ago about caching prompts", "caching", 600),
    ("the tweet from half an hour ago about ai agents", "agents", 1800), ("that tweet from two or three days ago about ai agents", "agents", 3 * 86400),
    ("the tweet from the day before yesterday about hiring", "hiring", 2 * 86400), ("the tweet from the weekend about pricing", "pricing", -1),
    ("the tweet from someone who doubled their price", "pricing", 7200), ("die tweet van iemand over postgres", "postgres", 7200),
    ("the tweet by some guy about a robot folding laundry", "robots", 7200), ("that tweet from a woman who hires nobody before doing the job", "hiring", 7200),
    ("@maravance_'s tweet about agents, do that", "agents", 7200), ("the tweet from @maravance_ about onboarding", "agents", 7200),
    ("that tweet by @hanamori_ about icons", "icons", 7200), ("use the tweet by @trehn_dev about the terminal", "terminal", 7200),
    ("the tweet from the fernworks team about the build cache", "offsite", 7200), ("that tweet by orla fenwik about the price", "pricing", 7200),
    ("the karpva tweet about tests, apply it", "tests", 7200), ("die tweet van laatst over de iconen op 16 px", "icons", 3 * 86400),
]
BARE = ["link that tweet in the notes", "use that tweet as the hook", "reply in the tone of that tweet i just saw", "copy that tweet, then shorten it",
        "what does that tweet say", "pak die tweet erbij", "that tweet, put it in the deck", "add the tweet i just saw to the readme", "translate that tweet i saw",
        "zet die tweet in de notities"]
OUTPUT = [
    ("turn that kubernetes article into a tweet", "kube"), ("turn the article about leaving kubernetes into a short tweet", "kube"),
    ("summarize the article i read about kubernetes as a tweet", "kube"), ("maak van dat artikel over kubernetes een tweet", "kube"),
    ("turn the wired article about the ferry company into a tweet", "ferry"), ("write a tweet about the ferry article i read earlier", "ferry"),
    ("make the article about the ocean cable into a tweet", "cable"), ("rewrite the bbc article on the baltic cable as an x post", "cable"),
    ("turn that blog post about the lost jobs into a tweet", "queue"), ("use the kubernetes article for a tweet", "kube"),
]
BLOG = [("use that blog post from yesterday for this", "queue"), ("take the blog post i read yesterday and use it for this page", "queue"),
        ("use that blog post from last night for this worker", "queue"), ("gebruik die blogpost van gisteren voor this worker", "queue"),
        ("that blog post about lost jobs from yesterday, apply it to this queue", "queue"), ("use the blog post on the lost jobs i saw yesterday for this", "queue")]
THIS = [("use that tweet from yesterday for this landing page", "pricing"), ("use the tweet i saw yesterday for this section", "agents"),
        ("take that video from yesterday as the model for this intro", "video"), ("use that article from yesterday for this case study", "ferry"),
        ("that tweet about icons from yesterday, apply it to this dock icon", "icons"), ("use the video i watched yesterday for this animation", "video"),
        ("use the article i read yesterday for this page", "cable"), ("match this header to that tweet about icons from yesterday", "icons")]
SIBLING = {k: x(k + "-near", *v) for k, v in {  # the same subject, another post
    "caching": ("Ruben Aalto", "rubenaalto", "our cache was stale for six days and support noticed before any alert did", 51),
    "agents": ("Nell Okafor", "nellokafor", "an AI agent booked my dentist, moved it twice and then apologised to the dentist", 52),
    "hiring": ("Pim Laurens", "pimlaurens", "we pay people for a trial day. hiring got boring, which is good", 53),
    "terminal": ("Ada Lindqvist", "adalindq", "a terminal theme with six greys. that is the whole release", 54),
    "pricing": ("Theo Marsh", "theomarsh", "our pricing page has one button now. signups did not move at all", 55),
    "postgres": ("Ilse Verbeek", "ilseverbeek", "upgrading postgres over four majors took eleven minutes and one long walk", 56),
    "icons": ("Kofi Adler", "kofiadler", "every icon set has a gear and nobody agrees on what the gear opens", 57),
    "robots": ("Wren Castillo", "wrencastillo", "my robot vacuum drew a better floor plan of the flat than the architect", 58),
    "offsite": ("Juno Weiss", "junoweiss", "we turned the build cache off for a week to see who would notice", 59),
    "tests": ("Milo Sørensen", "milosorensen", "our tests pass on the train and fail in the office. it was the time zone", 60),
}.items()}
NEAR = [
    ("use the tweet i saw about cutting the inference bill by 80%", "caching"),
    ("take the numbers from that tweet i saw where they cut most of their inference bill by caching the boring part of the prompt and put them on the cost slide, keep the rest of the deck as it is", "caching"),
    ("die tweet die ik zag dat ze 80% op inference bespaarden met caching, reken dat uit voor ons", "caching"),
    ("that tweet i read about replacing onboarding with ai agents and halving churn, draft the same plan for us", "agents"),
    ("look at our signup flow and then at that tweet i saw where they replaced the onboarding with three agents, and tell me which of our steps an agent could take over without anybody noticing", "agents"),
    ("pak die tweet die ik las over onboarding vervangen door ai agents", "agents"),
    ("the tweet i saw that says never to hire a head of anything, add it to the hiring doc", "hiring"),
    ("before we write the job post i want to quote that tweet i saw about doing the job yourself before you hire a head for it, so find the line and put it at the top of the hiring page", "hiring"),
    ("that tweet i saw about doing the job yuorself before hiring for it, quote it", "hiring"),
    ("fix my shell like that tweet i saw about a terminal that took 900 ms to start", "terminal"),
    ("my terminal is slow again, there was that tweet i saw about getting the startup under 50 ms with one fix, apply what it says to my zshrc and time it before and after", "terminal"),
    ("die tweet die ik zag over een terminal die in 50 ms start, doe dat hier", "terminal"),
    ("that tweet i saw about doubling the price and losing two customers, what would that be for us", "pricing"),
    ("i want the pricing page to be braver, use that tweet i saw where they doubled the price and hardly lost any customers as the argument in the first paragraph and keep the table", "pricing"),
    ("the tweet i saw where they doubeld their price, put it in the pricing notes", "pricing"),
    ("that tweet i saw saying postgres is enough until it is not, summarize the nine parts", "postgres"),
    ("we are about to add a second database, so read that tweet i saw with the nine part story on why postgres is enough until it is not and list what applies to our own setup", "postgres"),
    ("die tweet in negen delen over dat postgres genoeg is, wat geldt voor ons", "postgres"),
    ("that tweet i saw about drawing icons at 16 px first and scaling up, redo ours like that", "icons"),
    ("the dock icon looks muddy, do what that tweet i saw said about starting an icon at 16 px and only then scaling up, and show me the small one next to the large one", "icons"),
    ("that tweet i saw with the robot folding laundry for eleven hours, put it in the deck", "robots"),
    ("for the opening of the talk i need something light, use that tweet i saw about the robot that folded laundry for eleven hours and cried once and make it the second slide", "robots"),
    ("the tweet i saw about moving the build cache to the edge, try that here", "offsite"),
    ("ci takes nine minutes now, look at that tweet i saw about what they learned from moving the build cache to the edge and tell me whether that would help this repo at all", "offsite"),
    ("that tweet i saw about deleting tests that never failed, do that in our repo", "tests"),
    ("the suite is too slow, so follow that tweet i saw about deleting the tests that never failed and keeping the ones that woke you up, and give me the list before you delete anything", "tests"),
    ("die tweet die ik zag over tests weggooien die nooit falen, doe dat hier ook", "tests"),
]
SHARES = [  # draft, what it names, the newest post on screen
    ("the tweet i saw about a slow terminal, apply the fix", "terminal", "n1"), ("that tweet i saw about slow terminals, what was the fix", "terminal", "n1"),
    ("use the tweet i saw about a boring office job nobody should hire for first", "hiring", "n2"),
    ("the tweet i saw about office robots doing laundry, put it in the deck", "robots", "n2"),
    ("that tweet i saw about the default price being too low, use it for the pricing page", "pricing", "n3"),
    ("die tweet die ik zag over default icons op 16 px", "icons", "n3"),
    ("that tweet i saw about a desk robot folding laundry", "robots", "n4"), ("the tweet i saw about standing up postgres before anything else", "postgres", "n4"),
    ("the tweet i saw about pull requests with tests that never fail", "tests", "n1"), ("that tweet i saw about the build cache on a train ride", "offsite", "n2"),
]
ALL = POSTS | PAGES
DAY = {"yesterday": gen.TIME["yesterday"], "last night": gen.TIME["last night"]}
cases = []


def monday():
    import datetime
    return {"day": datetime.date.today().weekday() or 7, "clock": gen.clock(9, 19)}
def weekend():
    import datetime
    return {"day": datetime.date.today().weekday() + 1, "clock": gen.clock(9, 19)}


def add(group, draft, key, when, others=2, post=True, sibling=None, newest=None):
    for present in (True, False):
        items = [i for i in gen.background(set(), rng.choice([6, 10, 18]), recent_screens=rng.choice([0, 1])) if i["tag"] not in ("post", "article", "blog", "news", "video")]
        if post or present:
            items.append(gen.screen_item(next(n for n in NEWER if n["key"] == newest) if newest else rng.choice(NEWER), 8, 50))  # always the newest post
        pool = [p for k, p in POSTS.items() if k != key and group not in ("this", "bare")]
        for p in rng.sample(pool, min(others, len(pool))): items.append(gen.page_item(p, {"day": rng.randrange(1, 9), "clock": gen.clock(8, 22)}))
        if sibling: items.append(gen.page_item(sibling, rng.choice([{"ago": rng.randrange(1800, 9000)}, {"day": rng.randrange(1, 7), "clock": gen.clock(8, 22)}])))
        want = {key} if key and present else {next(i["key"] for i in items if i["key"][0] == "n" and i["key"][1:].isdigit())} if present else set()
        if key and present: items.append(gen.page_item(ALL[key], when()))
        c = {"id": f"T{len(cases) + 1:04d}", "stratum": "ref" if present else "missing", "hard": group, "client": "Claude Code", "terminal": "Ghostty",
             "input": "typing", "prompt": draft, "stamps": []}
        cases.append(gen.finish(c, items, want))


for d, k in SAW: add("saw", d, k, lambda: rng.choice([{"ago": rng.randrange(1800, 9000)}, {"day": rng.randrange(1, 7), "clock": gen.clock(8, 22)}]))
for d, k, ago in WHO:
    add("who", d, k, (monday if ago == 0 else weekend if ago < 0 else (lambda: {"day": ago // 86400, "clock": gen.clock(9, 20)}) if ago >= 86400 else (lambda: {"ago": ago})))
for d in BARE: add("bare", d, None, None, others=0, post=False)
for d, k in OUTPUT: add("output", d, k, lambda: {"ago": rng.randrange(1800, 9000)})
for d, k in BLOG + THIS: add("blog" if (d, k) in BLOG else "this", d, k, DAY["last night" if "last night" in d else "yesterday"])
for d, k in NEAR: add("near", d, k, lambda: rng.choice([{"ago": rng.randrange(1800, 9000)}, {"day": rng.randrange(1, 7), "clock": gen.clock(8, 22)}]), sibling=SIBLING[k])
for d, k, n in SHARES: add("shares", d, k, lambda: {"ago": rng.randrange(1800, 9000)}, newest=n)
with open(OUT, "w") as f:
    for c in cases: f.write(json.dumps(c, ensure_ascii=False, sort_keys=True) + "\n")
print(len(cases), "cases ->", OUT, sum(not c["want"] for c in cases), "without a source")
