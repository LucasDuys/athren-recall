# Fresh held-out set (frozen 17 Dec 2026)

600 synthetic drafts for measuring reference picking. Built and frozen before any model training; never used for tuning
thresholds, prompts or models. `heldout.sha256` pins the file; `Tests/fresh.sh` refuses to run on a changed copy.

- Set: `heldout.jsonl` · sha256 `9f16c4472bbf034891284a444a6eb5cf4b14aa37e1a134a46411dc1062782287`
- Generator: `gen.py` + `catalog.py` (seeded, deterministic: rerunning writes the same bytes). Its catalog, templates and
  code are separate from what the model was trained on, which was checked against this set.
- Local picker: `RECALL_MODELS=<isolated store> Tests/fresh.sh` (Tests/Fresh/Replay.swift: in-memory store, synthetic
  Chrome history and agent prompt files in a temp home, screen and file windows through the live "permitted" + "add"
  path and the pointing trail; no app, Keychain, screen or real store). Run between 12:00 and 23:30 local time.

## Dev split for tuning rules (17 Dec)

`python3 Tests/Fresh/gen.py --seed 5101 --out .work/dev.jsonl` writes 600 cases with the same mix, D ids and no draft
text shared with the frozen set (sha256 42169c66...). It reuses the same catalog, so pages, files, prompts and their
paraphrases repeat: tune only generic rules and thresholds on it, never word lists. Score it with
`python3 Tests/Fresh/score.py name=out.jsonl --cases .work/dev.jsonl`.

## How labels are guaranteed

Each case is one small world built around a target chosen first; the draft is written from the target, so the label is
the target, or nothing for the "none" stratum. Checked in `gen.py` on every run:
- every item was seen before the draft starts; screen and file windows end before it starts;
- the right item is never listed first; otherwise the order is random; ids are neutral (c01, c02, ...);
- distractor pages come from other topic areas; siblings appear only where the stratum puts them;
- a paraphrase shares no content word (or plural/-ing/-ed stem) with the target's title, link or prompt text;
- a vague reference ("that video from yesterday", "the deck I just had open") has exactly one item in the list that the
  same words could name (families: product/listing/tool/bank, video/podcast, article/news/blog, docs/release/spec/
  license/course, issue/pr/repo; for files "deck" also covers PDFs, "document" covers PDF/doc/text, "image" covers
  screenshots);
- a vague earlier-prompt reference ("what I asked Codex this morning") has one prompt to that agent in the list;
- "this page" / "the page I just had open" cases have exactly one page on screen;
- time phrases match the item's calendar day ("yesterday" = the day before, "this morning" before 12:00 today).
- Every item is stored by the importer (dry run: 0 of 9,569 items dropped). Two catalog entries the importer drops by
  design were replaced before freezing (discord.com pages: chat host; one prompt filtered as sensitive), and same-second
  visit times were spread (the importer keeps one visit per timestamp).

Hand spot-check: 40 cases (2 per stratum/kind) read against their lists. Two construction rules
were tightened during earlier passes (vague kinds by family, file vague words by family); the final 40 had no wrong
label. Judgement calls kept and reported separately: "topical" drafts with a same-topic page seen (sometimes on screen
seconds ago) are labelled "no reference", the product rule ("a page on the same topic is not a reference").

## Mix

| stratum | n | kinds |
|---|---|---|
| page (browser history) | 160 | named 35 · paraphrase (no shared word) 50 · vague 35 · sibling present, named 20 · sibling present, paraphrase 20 |
| screen (page on screen in the last 2.5 min) | 90 | named 25 · paraphrase 25 · deictic ("this page") 25 · sibling present 15 |
| file (native window: Preview, Xcode, Numbers, ...) | 75 | named 30 · paraphrase 25 · vague 20 |
| earlier prompt (Claude Code / Codex history) | 75 | named 30 · paraphrase 30 · vague 15 |
| none (must get nothing) | 200 | unrelated 45 · topical 55 · dated 30 · never seen 35 · sibling only (named item absent, its sibling seen) 35 |

Client: Claude Code 270, Codex CLI 142, Claude 68, Codex 59, ChatGPT web 61. Terminal (CLI clients only): Ghostty 156,
iTerm 107, cmux 100, Terminal 49 (metadata: the picker does not read the terminal). Input: typed 365, dictated with
punctuation (Wispr) 181, dictated without punctuation and with word timings 54. Items per case p10/p50/p90: 6/13/33.

Until build 51 the reranker scored only pages with a link (page and screen strata); file and earlier-prompt picks came
from the rules. It now scores file windows on screen and the earlier prompts a draft names as well.

## Dedupe

`gen.py --check` compares against the earlier sets in this repository: the 828 replay manifest (Tests/Scenarios/Cases.swift),
Tests/Describe.swift and Tests/Desktop/Older.swift. No prompt may match (token Jaccard >= 0.7), and no title or address may be
shared. The set was compared with the model's training data as well when it was made; that data is not in this repository.

## Everyday drafts and live offers (18 Dec)

`Replay.swift` also writes `live`: what live typing would put up (ghost text or the private review pop-up) in an agent
prompt Recall can type into, from `Ghost.review` and `Ghost.live`, the functions the app uses. `score.py` prints it as
an offers table: offered right, offers on no-reference drafts, wrong offers.

`python3 Tests/Fresh/everyday.py --seed 1218 --out .work/everyday-dev.jsonl` (and `--seed 9001` for the report split)
writes 147 synthetic everyday agent drafts that point at nothing, in a busy world (other agent sessions
in terminals on screen, 10-20 Gmail threads in Chrome history, WhatsApp lines, earlier prompts), plus 24 drafts that
name one mail or chat line. Run it through `Tests/fresh.sh <cases> <out>` and score with `--cases`. Not a held-out
set: the rules of 18 Dec were written first, then checked on the dev split; the report split was run once
before and once after.

`python3 Tests/Fresh/everyday.py --named --out .work/named.jsonl` (18 Dec) writes 18 drafts that name one thing he saw by
author, topic or recency without "this" or "that" (X post, person + kind, topic + kind, recency, Dutch) and 36 that
should offer nothing, including new work and single-word matches, in one fixed world.
Everyday items dated "today at hh:mm" do not exist yet when the replay runs before that time: compare two runs made
within minutes of each other, or after 22:00.

`RECALL_MODELS=<isolated store> Tests/named-latency.sh [rows]` (18 Dec) times Resolve.gather per typed word on a
synthetic store of 40,000 history rows plus 4,000 screen pages with text, for drafts that name something and drafts
that do not. Point RECALL_MODELS at an empty folder for the rules alone.

## Loose references (22 Dec)

`refs.py` replays drafts that refer loosely to one page ("that twitter post i saw earlier about ai agents", "die video van
gisteren"), each with its page in the history and again without it, in histories of 8-30 and of 300 pages. Typos and
Dutch-English drafts are separate kinds.

    python3 Tests/Fresh/refs.py Tests/Fresh/refs-dev.json .work/refs-dev.jsonl        # tuning
    python3 Tests/Fresh/refs.py Tests/Fresh/refs-unseen.json .work/refs-unseen.jsonl  # held out: score only
    RECALL_MODELS=<isolated store> Tests/fresh.sh .work/refs-unseen.jsonl .work/out.jsonl
    python3 Tests/Fresh/score.py name=.work/out.jsonl --cases .work/refs-unseen.jsonl

`refs-unseen.json` (60 pages on 38 sites, 14 of them posts on X, 420 drafts, 80 that refer to nothing) was written by an author
who had not seen the rules, on sites that appear in neither `catalog.py` nor `refs-dev.json` (X apart, with other authors).
Read its totals, never its cases, and never tune on it. Some of its sibling pages fit the same draft, so a perfect score is
not possible. The fresh set and its dev splits share one catalog: a gain there says little about new sites.

## A newer post on screen (23 Dec)

`tweets.py` writes 123 drafts, each with what it names in the history and without it, while a newer post on something else was
just on screen: "that tweet i saw about caching" must bring the older post, or nothing. Also weekdays, "someone" and handles
after "from", a post he wants written, a blog post and one page of yesterday beside "for this". `refs-named.json` (through
`refs.py`) names things by person, subject and kind without "i saw", English and Dutch. Both are for tuning, not held out.
The weekday drafts follow the clock: make the set on the day, in the time zone, of the replay.

    python3 Tests/Fresh/tweets.py .work/tweets.jsonl
    python3 Tests/Fresh/refs.py Tests/Fresh/refs-named.json .work/refs-named.jsonl --seed 61
