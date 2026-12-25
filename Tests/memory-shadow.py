"""Synthetic, offline page-retrieval comparison. Never scans a user's history.

Run with an isolated RECALL_MODELS directory and a compiled MemoryShadow
executable. The optional encoder must already be on disk. No model is installed.
"""
import argparse
import json
import math
import os
from pathlib import Path
import random
import resource
import sqlite3
import subprocess
import tempfile
import time

# No target words in the first query. Keep lexical controls separate from
# paraphrases, assisted trials and unrelated requests.
POSITIVE = [
    ("Springy menu", "the one that overshoots", ""),
    ("Accordion navigation", "I want that expanding list where only one stays open", ""),
    ("Optimistic updates", "remember the one that changes immediately before the server replies", ""),
    ("Exponential backoff", "find the page about doubling the wait after each failed attempt", ""),
    ("Skeleton loader", "use the placeholder bars while waiting for the request", "grey shimmer as the data arrives"),
    ("Sliding drawer", "the panel that comes in from the right", "edge sheet coming in from the side"),
    ("Idempotency keys", "how did we prevent duplicate payments on retries", "prevent charging twice after a network failure"),
    ("Token bucket", "find the one about allowing a burst but limiting average traffic", "rate limits using a refilling pool"),
]
QUIET = ["write tests for an integer sum", "how many seconds are in an hour", "skip references and explain this function",
         "explain the difference between UTF-8 and ASCII", "what did the kestrel astronomer say", "fix the typo in your reply"]


def fixture(seed):
    rng = random.Random(seed)
    project = "Iris Lake Juno Cedar Pine Hill Ember River Valley Delta Ridge Lotus".split()
    topic = ["Typography settings", "Deployment history", "Billing pages", "Button focus", "Cache invalidation",
             "Toast notifications", "Weekly report", "Documentation index", "Audit log", "Email preview",
             "Login form", "Server metrics", "Settings modal", "Tasks overview", "Release notes", "Chart transitions",
             "Calendar controls", "Table sorting", "Icon sets", "Navigation tabs", "Onboarding", "API timeout",
             "User roles", "Drawer layout", "Form validation", "Sidebar animations", "Color contrast", "Backup checklist"]
    titles = ["Jet overshoots the runway", "Menu for spring", "Monthly traffic report", "Travel payment policy",
              "Drawer handles", "Pending charges", "Carbon budget overshoot", "Piano accordion lessons"]
    titles += [f"{rng.choice(project)} {rng.choice(topic)} {n}" for n in range(5000 - len(titles))]
    rng.shuffle(titles)
    # Times are distinct, older than all controls and strictly prior to the query.
    pages = []
    for i, title in enumerate([x[0] for x in POSITIVE] + titles):
        delta = len(POSITIVE) - i
        age = (4 + delta) * 86_400_000 if delta > 0 else 31_000 - delta * 35_000
        post = (i in (0, 1, 4, 5)) if delta > 0 else rng.randrange(3) == 0
        site = "https://x.com/demo/status/" if post else "https://docs.example.org/item/"
        pages.append(dict(title=title, url=site + str(i + 8_100_000), age=age))
    trials = [dict(query=q, wanted=i, group="bare" if not cue else "linked")
              for i, (_, q, cue) in enumerate(POSITIVE)]
    trials += [dict(query=f"find the {name.lower()} page", wanted=i, group="named")
               for i, (name, _, _) in enumerate(POSITIVE)]
    trials += [dict(query=q, wanted=-1, group="quiet") for q in QUIET]
    return pages, trials


def run(binary, pages, trials):
    with tempfile.TemporaryDirectory(prefix="recall-synthetic-") as home:
        now = time.time_ns() // 1_000_000
        db = sqlite3.connect(Path(home) / "Synthetic.sqlite")
        try:
            db.execute("CREATE TABLE urls(last_visit_time INTEGER,url TEXT,title TEXT,hidden INTEGER)")
            db.executemany("INSERT INTO urls VALUES(?,?,?,0)", [
                ((now - e["age"] + 11_644_473_600_000) * 1000, e["url"], e["title"]) for e in pages])
            db.commit()
        finally:
            db.close()
        body = {"pages": pages, "trials": [{k: t[k] for k in ("query", "order") if k in t} for t in trials]}
        result = subprocess.run([binary], check=True, input=json.dumps(body), text=True, stdout=subprocess.PIPE,
                                env=dict(os.environ, HOME=home, CFFIXED_USER_HOME=home, RECALL_SYNTHETIC_HOME=home))
        data = json.loads(result.stdout)
        if len(data) != len(trials) or any(len(row["seen"]) > 48 for row in data):
            raise RuntimeError("Incomplete or oversized replay")
        return data


def summaries(label, trials, results):
    for group in dict.fromkeys(t["group"] for t in trials):
        pairs = [(t["wanted"], r) for t, r in zip(trials, results) if t["group"] == group]
        print(label, group, "n", len(pairs), "candidate", sum(w in r["seen"] for w, r in pairs),
              "chosen", sum([w] == r["chosen"] for w, r in pairs), "other picks",
              sum(bool(r["chosen"]) and r["chosen"] != [w] for w, r in pairs),
              "eligible", sum([w] == r["automatic"] for w, r in pairs),
              "wrong eligible", sum(bool(r["automatic"]) and r["automatic"] != [w] for w, r in pairs),
              "silent", sum(not (r["offered"] or r["automatic"]) for _, r in pairs),
              "p95 ms", round(pct([r["ms"] for _, r in pairs]), 1), flush=True)


def pct(values, q=0.95):
    return sorted(values)[math.ceil(len(values) * q) - 1]


def fuse(ranks):
    scores = {}
    for branch in ranks:
        for i, index in enumerate(branch):
            scores[index] = scores.get(index, 0.) + 1 / (60 + i + 1)
    return sorted(scores, key=scores.get, reverse=True)[:48]


def compare(path, binary, pages, trials, results, reranker):
    # Weights and inferred text stay on this machine. Do not fetch a missing
    # file, run repository code or silently fall back to another encoder.
    if not (path / "model.safetensors").is_file():
        raise SystemExit("Local safetensors required")
    os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1", HF_HUB_DISABLE_TELEMETRY="1")
    import numpy as np
    import torch
    from sentence_transformers import SentenceTransformer

    torch.set_num_threads(3)
    start = time.perf_counter()
    model = SentenceTransformer(str(path.resolve()), device="cpu", local_files_only=True, trust_remote_code=False,
                                model_kwargs={"use_safetensors": True})
    print("load s", round(time.perf_counter() - start, 2), flush=True)

    def encode(strings):
        return model.encode(strings, batch_size=32, normalize_embeddings=True, show_progress_bar=False)

    def reduced(rows, dims):
        head = rows[:, :dims]
        return head / np.maximum(1e-12, np.linalg.norm(head, axis=1, keepdims=True))

    # Additional, dated observations tied to a known synthetic page only.
    # No link exists for the spring example. Never use target IDs as scores.
    observations = {i: cue for i, (_, _, cue) in enumerate(POSITIVE) if cue}
    observations.update({i: e["title"] + " saved as a design reference"
                         for i, e in enumerate(pages) if i % 53 == 13 and i >= len(POSITIVE)})
    ids = list(observations)
    start = time.perf_counter()
    cpu = time.process_time()
    keys = encode([e["title"] for e in pages] + list(observations.values()))
    print("index", len(keys), "wall s", round(time.perf_counter() - start, 2), "cpu s",
          round(time.process_time() - cpu, 2), "peak process MiB", round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 2**20), flush=True)
    queries, elapsed = [], []
    for trial in trials:
        start = time.perf_counter()
        queries.append(encode([trial["query"]])[0])
        elapsed.append(1000 * (time.perf_counter() - start))
    print("one query encode p50/p95/p99 ms", *(round(pct(elapsed, p), 2) for p in (0.50, 0.95, 0.99)), flush=True)
    recent = sorted(range(len(pages)), key=lambda i: pages[i]["age"])
    batches = {}
    for dims in (64, 128):
        index = reduced(keys, dims)
        runs, vector_ranks, search = [], [], []
        for j, (trial, query) in enumerate(zip(trials, reduced(np.stack(queries), dims))):
            start = time.perf_counter()
            scores = index @ query
            page_scores, evidence = scores[:len(pages)], scores[len(pages):]
            ranked = np.argsort(-page_scores, kind="stable").tolist()
            links = [ids[i] for i in np.argsort(-evidence)[:8] if evidence[i] > 0.4]
            # One semantic winner per six-hour window prevents a single
            # browsing episode from using the entire reranking budget.
            bins = {}
            for k in ranked:
                bins.setdefault(pages[k]["age"] // 21_600_000, k)
            lexical = [k for k in results[j]["seen"] if k not in recent[:40]]
            order = fuse([lexical, ranked[:48], recent[:12], list(bins.values())[:12], links])
            search.append(1000 * (time.perf_counter() - start))
            runs.append(dict(trial, order=order))
            if trial["wanted"] >= 0:
                vector_ranks.append(ranked.index(trial["wanted"]) + 1)
            if j == 0:
                print(dims, "spring vector rank", vector_ranks[-1], "fused",
                      order.index(0)+1 if 0 in order else "absent", "first", [pages[i]["title"] for i in order[:3]])
        print(dims, "vector ranks", vector_ranks, "fusion p95 ms", round(pct(search), 2),
              "index float32 bytes", index.nbytes, flush=True)
        batches[str(dims)] = runs
    for name, items in batches.items():
        data = run(binary, pages, items)
        summaries("reranker/" + name, items, data)
        print(name, "first case", data[0], flush=True)
    if reranker:
        from sentence_transformers import CrossEncoder

        if not (reranker / "model.safetensors").is_file():
            raise SystemExit("Local cross-encoder weights required")
        cross = CrossEncoder(str(reranker.resolve()), device="cpu", local_files_only=True, trust_remote_code=False,
                             model_kwargs={"use_safetensors": True})
        # Rank only. The scores are not calibrated for a write or for confidence.
        for branch, runs in batches.items():
            top = {}
            elapsed = []
            for t in runs:
                order = t["order"]
                pairs = [(t["query"], pages[i]["title"]) for i in order]
                start = time.perf_counter()
                scores = cross.predict(pairs, batch_size=32, show_progress_bar=False)
                elapsed.append((time.perf_counter()-start)*1000)
                if len(scores) != len(pairs) or not np.isfinite(scores).all():
                    raise RuntimeError("Bad cross-encoder result")
                best = order[np.argmax(scores)]
                top.setdefault(t["group"], []).append(best == t["wanted"])
            print("cross-encoder", branch, "top only",
                  {group: sum(picks) for group, picks in top.items() if group != "quiet"},
                  "p50/p95 ms", round(pct(elapsed, .50), 2), round(pct(elapsed), 2), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--model", type=Path)
    parser.add_argument("--reranker", type=Path)
    parser.add_argument("--seed", type=int, default=1215)
    args = parser.parse_args()
    if args.reranker is not None and args.model is None:
        parser.error("--reranker needs a local --model for candidate generation")
    if not os.environ.get("RECALL_MODELS"):
        raise SystemExit("Set RECALL_MODELS to a disposable local model store.")
    pages, trials = fixture(args.seed)
    results = run(args.binary, pages, trials)
    summaries("resolver", trials, results)
    print("first case", results[0], flush=True)
    if args.model is not None:
        compare(args.model, args.binary, pages, trials, results, args.reranker)


if __name__ == "__main__":
    main()
