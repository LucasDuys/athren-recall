#!/usr/bin/env python3
"""Everyday drafts (18 Dec 2026): synthetic agent prompts that point at nothing, in a busy world, to count offers.

  python3 Tests/Fresh/everyday.py [--seed N] [--out .work/everyday.jsonl]
  RECALL_MODELS=<isolated store> Tests/fresh.sh .work/everyday.jsonl .work/everyday-out.jsonl
  python3 Tests/Fresh/score.py name=.work/everyday-out.jsonl --cases .work/everyday.jsonl

Shaped like a busy builder's day: the drafts talk about current work, and the screen is full of things on that work:
other Claude Code sessions (terminal titles), Gmail threads in Chrome history, WhatsApp lines, earlier prompts. Every
text here is invented. "none" drafts name no item (their label is nothing,
also where they share the topic, the product rule); "private" drafts name exactly one mail or chat line (the label).
--named: drafts that name one X post he saw today by its author and topic, without "that" or
"this" ("named"), and drafts with the same words that ask for new content or name nothing ("generic").
"""
import json, random, sys

SEED = int(sys.argv[sys.argv.index("--seed") + 1]) if "--seed" in sys.argv else 1218
OUT = sys.argv[sys.argv.index("--out") + 1] if "--out" in sys.argv else ".work/everyday.jsonl"
rng = random.Random(SEED)

# topic: terminal session titles, earlier prompts, drafts that point at nothing
TOPICS = {
    "dock": (["Dock: centred canvas and edge offsets", "Ghost text placement in Codex CLI", "Build 52 dock polish"],
             ["make the dock slide in from the right edge and stay centred on the screen",
              "why does the ghost text sit one line too high in ghostty"],
             ["the dock still jumps when I switch spaces, can you make it stay put and fade instead",
              "make this snappier, the offer shows up way too late after I stop typing",
              "that's not right, the tab hint should sit under the caret not next to it",
              "can you check that the dock never covers the send button in chatgpt, it did that twice now",
              "remove the shadow from the dock, it looks cheap on the white background",
              "the double tab should also work when the dock is collapsed, right now nothing happens"]),
    "release": (["Release build 51 notarisation", "Mac app pre-launch validation", "Sparkle feed for build 52"],
                ["bump the build to 52 and run the release checklist but do not publish yet",
                 "check the notarisation log and tell me which binary failed"],
                ["notarisation failed again, read the log and tell me what's wrong",
                 "make sure that the dmg is signed before we upload anything",
                 "write the release notes for this build in plain words, no marketing",
                 "can we make the whole update flow entirely local so it never talks to a server except the feed",
                 "the updater shows the old version number after restarting, fix that"]),
    "orders": (["Contoso product codes", "Northwind order feed mapping", "Order review screen"],
               ["add the check digit to every product code in the export",
                "map the Northwind order feed fields to our order model"],
               ["the order list should sort by arrival date, newest first",
                "why is the VAT number check failing for this supplier, it worked yesterday",
                "make the review screen show the invoice total next to the shipping cost",
                "write a test for the product lookup with a code that does not exist",
                "the reviewer should be able to fix a code in one click without opening the whole order"]),
    "outreach": (["Cold email test page", "Email sender retries", "Sales console drafts"],
                 ["write four cold emails for bakeries, short and specific",
                  "add a daily cap to the email sender"],
                 ["write the email template for the follow up, short and no fluff",
                  "add retries to the email sender with a max of three attempts",
                  "make the subject line shorter and drop the question mark",
                  "the console should not draft an email when the contact opted out, check that",
                  "group the follow ups by company so I see one row per company"]),
    "evals": (["Fresh held-out eval run", "Scenario replay 828", "Reranker thresholds"],
              ["run the fresh held out set again with the isolated model store",
               "why did the wrong inserts go from one to three"],
              ["run the evals again and tell me if anything moved",
               "that number looks off, recheck how you counted the wrong inserts",
               "add a column for latency to the score table",
               "split the results by client so I can see codex and claude separately",
               "the replay is slow, can you make it run the cases in parallel"]),
    "words": (["Commit and PR text", "Error copy pass"],
              ["rewrite the error copy so a new user understands it"],
              ["write a commit message for this change, one line",
               "the error message is confusing, rewrite it so a new user gets it",
               "show a message when the upload fails instead of failing silently",
               "send a message to the log when the import finishes, with the count",
               "the message under the button is too long, cut it to four words",
               "can you make the toast message disappear after three seconds"]),
    "calls": (["Call transcript import", "Meeting notes on the client page"],
              ["import the meeting transcripts into the client page"],
              ["add a meeting notes section to the client page under the deals",
               "call the pricing api only once per page load, it is hammering the server",
               "the call summary should list who promised what and by when",
               "schedule the sync for after the meeting ends instead of every hour"]),
    "chat": (["Investor update draft", "Pilot proposal"],
             ["write the investor update for december in five bullets"],
             ["help me write an email to a customer who wants a discount, friendly but firm",
              "write a short message to the team that the release moved to monday",
              "rewrite this email so it sounds less formal and cut it in half",
              "draft a reply email that says we can do the pilot in january, keep it to three sentences",
              "what is a polite way to say no to a meeting request from a recruiter"]),
    "long": (["Build 52 dock polish", "Fresh held-out eval run", "Order review screen"],
             ["go through the whole dock flow again and list every place where the offer can show up late"],
             ["ok so the offer flow is still way too noisy, every time I type a message in chatgpt or claude code it pops up "
              "something that has nothing to do with what I'm writing, can you go through the rules and make it only show "
              "when I actually point at something, and keep the email and call cases working",
              "the order review screen needs three changes: show the invoice total next to the shipping cost, let the "
              "reviewer fix a product code in one click, and send a message to the log when an order is approved. do them one "
              "by one and run the tests after each",
              "I want the release to be boring: bump the build, run the full check, notarise, write the notes in plain words "
              "and stop before the feed. if anything fails tell me exactly what and do not retry blindly",
              "write the follow up email for the pilot customers in my voice, short, mention that the meeting notes are on "
              "the client page now and that the call summaries list who promised what"]),
    "landing": (["Landing hero copy", "Pitch deck pricing slide"],
                ["make the pricing slide show three tiers"],
                ["make the hero headline one line on desktop",
                 "this section feels too busy, cut it to two sentences",
                 "swap the green accent for the one we use in the app",
                 "the pricing page needs a monthly and yearly toggle"]),
}
# mail subjects in Gmail (Chrome history) and WhatsApp lines (chat, text), both on his topics
MAILS = ["Re: Pilot onboarding call", "Supplier meeting notes", "Re: message from NORTHWIND support", "Demo call recording",
         "Re: investor update", "Your Google Workspace invoice", "Re: discount request", "Partner intro call",
         "Re: release date", "Calendar: team meeting moved", "Re: email template review", "Your receipt from Apple",
         "Re: order 7 stuck", "Welcome call next week", "Re: proposal for January pilot", "Re: follow up from the call","Invoice December - Fabrikam", "Re: Pilot pricing", "Your notarization request was accepted", "Meeting notes 17 Dec",
         "Re: NORTHWIND test account", "Follow up: demo call", "Release 51 feedback", "Re: tariff code question",
         "New sign-in to your account", "Re: email sender bounce", "Your Sparkle appcast", "Weekly sales digest"]
CHATS = [("Jan de Vries", "the email from the supplier says the code is wrong"), ("Mila", "can you write the message to the team"),
         ("Team Tandem", "release notes look good, ship it monday"), ("Pieter", "call me after the demo"),
         ("Noor", "they asked for a discount on the pilot"), ("Mila", "the investor update is in your inbox"),("Jan de Vries", "can you send me the invoice before friday"), ("Mila", "the demo went well, they want a follow up call"),
         ("Team Tandem", "did the release go out? the dock looks great btw"), ("Pieter", "can we move the meeting to 3"),
         ("Noor", "the pilot price is fine for them, send the contract"), ("Team Tandem", "eval numbers look better today"),
         ("Jan de Vries", "the order for container 7 is stuck"), ("Mila", "running late, start the call without me"),
         ("Pieter", "did you see the email from the supplier"), ("Noor", "message me when the build is signed")]
# exactly one item named: (draft, kind, title, text)
PRIVATE = [("use the email about the pilot pricing to fill in the quote", "mail", "Re: Pilot pricing", ""),
           ("pull the numbers from the invoice december email into the sheet", "mail", "Invoice December - Fabrikam", ""),
           ("answer the questions in the NORTHWIND test account email", "mail", "Re: NORTHWIND test account", ""),
           ("what did Noor say on whatsapp about the pilot price", "message", "Noor",
            "the pilot price is fine for them, send the contract"),
           ("what did Pieter say on whatsapp about the meeting", "message", "Pieter", "can we move the meeting to 3"),
           ("what did Jan say on whatsapp about the order", "message", "Jan de Vries",
            "the order for container 7 is stuck")]
PAGES = [("Routing - Hono", "https://hono.dev/docs/api/routing"), ("Sparkle: open source software update framework", "https://sparkle-project.org/"),
         ("Notarizing macOS software before distribution | Apple Developer", "https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution"),
         ("VIES VAT number validation - European Commission", "https://ec.europa.eu/taxation_customs/vies/"),
         ("TARIC Consultation", "https://ec.europa.eu/taxation_customs/dds2/taric/taric_consultation.jsp"),
         ("NSPanel | Apple Developer Documentation", "https://developer.apple.com/documentation/appkit/nspanel"),
         ("CGEvent tapCreate | Apple Developer Documentation", "https://developer.apple.com/documentation/coregraphics/cgevent/tapcreate"),
         ("Resend · Email for developers", "https://resend.com/"), ("Pricing - Linear", "https://linear.app/pricing"),
         ("Hacker News", "https://news.ycombinator.com/"), ("Wilson score interval - Wikipedia", "https://en.wikipedia.org/wiki/Binomial_proportion_confidence_interval"),
         ("Shopify API reference", "https://shopify.dev/docs/api"),
         ("Tailwind CSS - Rapidly build modern websites", "https://tailwindcss.com/"), ("SwiftUI | Apple Developer", "https://developer.apple.com/xcode/swiftui/"),
         ("Bakeries Utrecht - Google Search", "https://www.google.com/search?q=bakeries+utrecht")]
FILES = [("Preview", "Pilot proposal.pdf"), ("Numbers", "Pipeline December.numbers"), ("Xcode", "Ghost.swift"),
         ("Preview", "Order 7 scan.png")]
TERMINALS = ["Ghostty", "Ghostty", "iTerm2", "cmux"]


def clock():
    return {"day": rng.randrange(0, 6), "clock": rng.randrange(8 * 3600, 22 * 3600)} if rng.random() < .6 else {"ago": rng.randrange(600, 9000)}


def world(topic):
    titles, prompts, _ = TOPICS[topic]
    others = [t for t in TOPICS if t != topic]
    items = []
    for t in rng.sample(titles, min(len(titles), rng.randint(1, 2))) + [rng.choice(TOPICS[o][0]) for o in rng.sample(others, rng.randint(1, 2))]:
        ago = rng.randrange(6, 55)
        items.append({"source": "file", "app": rng.choice(TERMINALS), "title": t, "url": "", "text": "", "ago": ago, "seconds": rng.randrange(3, max(4, ago - 2))})
    for app, t in rng.sample(FILES, rng.randint(0, 1)):
        ago = rng.randrange(6, 55)
        items.append({"source": "file", "app": app, "title": t, "url": "", "text": "", "ago": ago, "seconds": rng.randrange(3, max(4, ago - 2))})
    pages = rng.sample(PAGES, rng.randint(6, 10))
    for t, u in pages[:rng.randint(0, 2)]:
        ago = rng.randrange(6, 55)
        items.append({"source": "screen", "app": "Google Chrome", "title": t, "url": u, "text": "", "ago": ago, "seconds": rng.randrange(3, max(4, ago - 2))})
    for t, u in pages[2:]:
        items.append({"source": "page", "app": "Google Chrome", "title": t, "url": u, "text": "", "seconds": 0, **clock()})
    for i, s in enumerate(rng.sample(MAILS, rng.randint(10, 20))):
        items.append({"source": "page", "app": "Google Chrome", "title": f"{s} - owner@example.com - Gmail", "seconds": 0, "text": "",
                      "url": f"https://mail.google.com/mail/u/0/#inbox/FMfcgz{rng.randrange(10**8, 10**9)}", **clock()})
    for chat, text in rng.sample(CHATS, rng.randint(3, 6)):
        items.append({"source": "message", "app": "WhatsApp", "title": chat, "url": "", "text": text, "ago": rng.randrange(6, 55), "seconds": 2})
    for p in prompts + [rng.choice(TOPICS[o][1]) for o in rng.sample(others, 2)]:
        items.append({"source": "prompt", "app": rng.choice(["Claude Code", "Codex"]), "title": "", "url": "", "text": p, "seconds": 0,
                      "ago": rng.randrange(300, 7200)})
    return items


cases = []
def add(stratum, hard, prompt, items, want):
    rng.shuffle(items)
    for i, it in enumerate(items, 1):
        it["id"] = f"c{i:02d}"
    client = rng.choice(["Claude Code"] * 5 + ["Codex CLI"] * 2 + ["ChatGPT web"])
    cases.append({"id": f"E{len(cases) + 1:04d}", "stratum": stratum, "hard": hard, "client": client,
                  "terminal": rng.choice(TERMINALS) if client != "ChatGPT web" else "", "input": "typing", "prompt": prompt,
                  "stamps": [], "items": items, "want": [it["id"] for it in items if it.pop("want", False)]})


ROB = "https://x.com/robquill/status/2133600000000000379"
# One fixed world for --named, times chosen so each description has one answer (or a stated tie).
NAMED_WORLD = [  # (key, source, app, title, url, text, when)
    ("rob", "page", "Google Chrome", 'rob on X: "ran a video model over the old 1974 yeti footage... it looks real" / X', ROB, "", {"day": 0, "clock": 15 * 3600 + 600}),
    ("rob-old", "page", "Google Chrome", 'rob on X: "new loading states for our app" / X', "https://x.com/robquill/status/2130000000000000001", "", {"day": 1, "clock": 16 * 3600}),
    ("rob-profile", "page", "Google Chrome", "rob (@robquill) / X", "https://x.com/robquill", "", {"day": 2, "clock": 14 * 3600}),
    ("flo", "page", "Google Chrome", 'Flo on X: "spring physics for cards, all in one file" / X', "https://x.com/flo/status/1999001", "", {"day": 1, "clock": 20 * 3600}),
    ("dan", "page", "Google Chrome", 'dan on X: "shipping a tiny swift package for menus" / X', "https://x.com/dan/status/1999002", "", {"day": 2, "clock": 21 * 3600}),
    ("stripe", "page", "Google Chrome", "Pricing & Fees | Stripe", "https://stripe.com/pricing", "", {"day": 0, "clock": 13 * 3600 + 1200}),
    ("stripe-api", "page", "Google Chrome", "API Reference | Stripe Documentation", "https://docs.stripe.com/api", "", {"day": 2, "clock": 11 * 3600}),
    ("linear", "page", "Google Chrome", "Pricing - Linear", "https://linear.app/pricing", "", {"day": 1, "clock": 15 * 3600}),
    ("figma", "page", "Google Chrome", "Dashboard v3 – Figma", "https://www.figma.com/design/AbC123/Dashboard-v3", "", {"day": 0, "clock": 16 * 3600 + 300}),
    ("figma-landing", "page", "Google Chrome", "Landing page – Figma", "https://www.figma.com/design/XyZ789/Landing-page", "", {"day": 3, "clock": 10 * 3600}),
    ("eurlex", "page", "Google Chrome", "Regulation (EU) No 952/2013 laying down the Union Customs Code - EUR-Lex",
     "https://eur-lex.europa.eu/eli/reg/2013/952/oj", "", {"day": 0, "clock": 17 * 3600 + 1800}),
    ("hn", "page", "Google Chrome", "Hacker News", "https://news.ycombinator.com/", "", {"day": 0, "clock": 9 * 3600 + 2400}),
    ("mail-tariff", "page", "Google Chrome", "Re: Tariff codes for CONTOSO - owner@example.com - Gmail", "https://mail.google.com/mail/u/0/#inbox/FMfcgzTariff1", "", {"day": 0, "clock": 12 * 3600}),
    ("mail-tariff-old", "page", "Google Chrome", "Re: tariff code question - owner@example.com - Gmail", "https://mail.google.com/mail/u/0/#inbox/FMfcgzTariff2", "", {"day": 2, "clock": 15 * 3600}),
    ("mail-tarieven", "page", "Google Chrome", "Nieuwe tarieven 2027 - owner@example.com - Gmail", "https://mail.google.com/mail/u/0/#inbox/FMfcgzTarief3", "", {"day": 1, "clock": 14 * 3600}),
    ("mail-northwind-old", "page", "Google Chrome", "Re: NORTHWIND test account - owner@example.com - Gmail", "https://mail.google.com/mail/u/0/#inbox/FMfcgzNorthwind1", "", {"day": 3, "clock": 13 * 3600}),
    ("mail-northwind", "page", "Google Chrome", "NORTHWIND: SANDBOX access approved - owner@example.com - Gmail", "https://mail.google.com/mail/u/0/#inbox/FMfcgzNorthwind2", "", {"day": 0, "clock": 13 * 3600}),
    ("mail-apple", "page", "Google Chrome", "Your receipt from Apple - owner@example.com - Gmail", "https://mail.google.com/mail/u/0/#inbox/FMfcgzApple1", "", {"day": 1, "clock": 18 * 3600}),
    ("noor", "message", "WhatsApp", "Noor", "", "they asked for a discount on the pilot", {"ago": 30}),
    ("pieter", "message", "WhatsApp", "Pieter", "", "can we move the meeting to 3", {"ago": 40}),
    ("mila", "message", "WhatsApp", "Mila", "", "the demo went well, they want a follow up call", {"ago": 20}),
    ("prompt1", "prompt", "Claude Code", "", "", "make the dock slide in from the right edge", {"ago": 3000}),
    ("term", "file", "Ghostty", "Build 52 dock polish", "", "", {"ago": 25}),
    # Another X post on screen in the last 150 s: "use … post" must not land on it.
    ("wren", "screen", "Google Chrome", 'wren on X: "the best launch videos are 20 seconds" / X', "https://x.com/wrenmakes/status/1999777", "", {"ago": 40}),
]
NAMED = [  # (pattern, draft, acceptable keys)
    ("x post", "look at rob post for inspiration his latest post the yeti post", {"rob"}),
    ("x post", "use rob's yeti post as the example", {"rob"}),
    ("x post", "the yeti video rob posted is the hook we want", {"rob"}),
    ("x post", "rob is great at hooks, use his most recent post as the example", {"rob"}),
    ("person + kind", "Hugo's email about the tariff codes has the numbers, use them", {"mail-tariff"}),
    ("person + kind", "Noor's message says they want a discount, put that in the quote", {"noor"}),
    ("topic + kind", "use the stripe pricing page as the reference for our tiers", {"stripe"}),
    ("topic + kind", "copy the layout of the figma file with the new dashboard", {"figma"}),
    ("topic + kind", "check that customs regulation doc for the guarantee rules", {"eurlex"}),
    ("topic + kind", "check the customs regulation doc for the guarantee rules", {"eurlex"}),
    ("recency", "rob writes great hooks, use his latest post", {"rob"}),
    ("recency", "the last email from NORTHWIND says what we need for SANDBOX", {"mail-northwind"}),
    ("recency", "summarize the page I had open this morning", {"hn"}),
    ("dutch", "de mail van Hugo over de tarieven heeft de nieuwe bedragen", {"mail-tarieven"}),
    ("dutch", "die yeti post van rob als voorbeeld", {"rob"}),
    ("natural", "I saw a post from rob about yeti", {"rob"}),
    ("natural", "rob posted a video about yeti", {"rob"}),
    ("natural", "rob's post on X about yeti", {"rob"}),
]
GENERIC = ["write a post about yeti", "post this on X", "the post office closes at five", "make a post for the launch", "check the post",
           "send an email to Hugo about the tariff codes", "write a page about stripe pricing", "create a doc for the customs regulation",
           "schrijf een mail naar Hugo", "maak een pagina over stripe", "update our stripe pricing page", "fix the landing page",
           "the pricing page needs a monthly and yearly toggle", "write a message to Noor about the discount",
           "message Noor that the build is signed", "stuur Noor een bericht", "the dashboard broke after the deploy, check the latest docs",
           "fix the customs code page for CONTOSO", "the demo video needs captions", "write the launch post for X",
           "can you post about yeti today"]
# Must stay quiet, by reason: a tie the words cannot settle, "post" as a verb, one shared word, a negation, a capital at a
# sentence start (no author).
QUIET = [("tie", "use rob's tweet as the hook"), ("tie", "gebruik die pagina van stripe als voorbeeld"),
         ("verb", "let's post about yeti"), ("verb", "I'll post about yeti"), ("verb", "we should post about yeti"),
         ("verb", "also post about yeti"), ("verb", "ik post morgen over yeti"), ("verb", "let's post this"),
         ("one word", "I posted a video about yeti"), ("one word", "cut the launch video to 30 seconds"),
         ("one word", "the launch video is too long"), ("one word", "the yeti video is the tone we want for the launch"),
         ("negation", "don't use rob's yeti post, find another example"), ("negation", "gebruik niet de yeti post van rob"),
         ("no author", "Note: The latest post has a typo")]
def named_world(want):
    items = []
    for key, source, app, title, url, text, when in NAMED_WORLD:
        it = {"source": source, "app": app, "title": title, "url": url, "text": text, "seconds": 2 if source in ("message", "file") else 0, **when}
        if source in ("file", "screen"): it["seconds"] = 10
        if key in want: it["want"] = True
        items.append(it)
    return items
if "--named" in sys.argv:
    for pattern, d, want in NAMED:
        add("named", pattern, d, named_world(want), None)
    for d in GENERIC:
        add("generic", "new or own", d, named_world(set()), None)
    for reason, d in QUIET:
        add("generic", reason, d, named_world(set()), None)
for _ in range(3 if "--named" not in sys.argv else 0):
    for topic, (_, _, drafts) in TOPICS.items():
        for d in drafts:
            add("none", topic, d, world(topic), set())
for _ in range(4 if "--named" not in sys.argv else 0):
    for draft, kind, title, text in PRIVATE:
        items = world(rng.choice(list(TOPICS)))
        items = [it for it in items if not (it["title"].startswith(title) or it["text"] == text)]
        if kind == "mail":
            items.append({"source": "page", "app": "Google Chrome", "title": f"{title} - owner@example.com - Gmail", "text": "", "seconds": 0,
                          "url": f"https://mail.google.com/mail/u/0/#inbox/FMfcgz{rng.randrange(10**8, 10**9)}", "want": True, **clock()})
        else:
            items.append({"source": "message", "app": "WhatsApp", "title": title, "url": "", "text": text, "ago": rng.randrange(6, 55), "seconds": 2, "want": True})
        add("private", kind, draft, items, None)
with open(OUT, "w") as f:
    for c in cases:
        f.write(json.dumps(c, sort_keys=True) + "\n")
print(len(cases), "cases ->", OUT, {s: sum(c["stratum"] == s for c in cases) for s in ("none", "private", "named", "generic")})
