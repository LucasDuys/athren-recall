# Recall scenario replay

Run `bash Scripts/scenarios.sh development` to exercise 552 cases. Reserve `bash Scripts/scenarios.sh holdout` for the first evaluation after tuning. `bash Scripts/scenarios.sh all` runs all 828 cases, including holdout. Once inspected, holdout failures become ordinary regression cases. Retain the first held-out score separately if they inform a fix.

These are 69 contracts across 12 profiles, with 334 distinct prompt strings. Cases reuse wording to isolate changes in evidence, permissions and timing. Eight profiles share two product names. Four use unfamiliar names, domains, projects and several alternate phrasings. They are synthetic fixtures, so percentages describe this suite only.

The script first exports the contract from Swift with no app dependency. It verifies the SHA-256 of the entire manifest before building the resolver. A mismatch stops the run. Review any contract changes against the intended user behavior, preserve the original baseline and version the new fixture set before comparing scores.

## Evidence

The script prints the run directory under `.work`. It retains the full frozen manifest, per-case results with resolved dates and observation IDs, failure IDs, score breakdown and hashes of the replay binary and source files. A clean run exits 0. Contract failures exit 1. Invalid inputs and incomplete replay exit 2. A build failure exits with the failing tool's status.

Join `manifest.jsonl` and `results.jsonl` on `id`. Each sample's `at` is a millisecond offset from `timeBase`, normally the prompt start. Calendar anchors use local noon to avoid midnight boundaries. Materialized times in the result establish actual event order even where the samples were deliberately delivered out of order. Speech offsets are simulated. The manifest contains synthetic source text, permission choices, project, script, expected roles and forbidden IDs.

## What is exercised

* B01–B04 replay glances, distractions, revisits, ambiguity, corrections and timed targets through the normal Swift resolver, Rust index and draft eligibility check.
* B05–B06 use the real browser-history importer on synthetic SQLite files. They cover time ranges, sender ambiguity, disabled and excluded mail, an older post with a present target, and repository patterns with symbols, file, line, version and commit. Repository metadata is synthetic. Browser history provides mail titles and links only. The 24 positive title-only cases require zero preselection, exactly one correct private offer, unchanged words before approval, and one matching link after simulated approval. They remain outside the selected-ID numerator. A tied pair must never appear as an offer to approve both at once.
* B07–B09 cover unrelated requests, project scope, retained material, exclusions, private-window labels, pauses and sensitive URLs. Private labels and URL checks use the app's predicates. No OS permission or incognito-window test is implied.
* B10 verifies a positive agent fetch, deletion, fresh store connection, cursor reset, rescan, refused fetch and stale-receipt rejection. Repository tests first require both a denied grant and a denied fetch from the wrong root, then switch to the fixture's own project. All data lives in memory or an isolated temporary directory, including the duplicate local agent prompts.
* B11 exercises untrusted instructions in titles or visible excerpts. B12 tests the actual draft edit guard with unchanged and changed text, caret and selection. Cross-window, tab and terminal-pane identity remain live integration checks.
* B13 is the separate unfamiliar-profile split of the same contracts.

## Reading the numbers

Q11 counts role-correct, permitted attachments divided by all automatic attachments modeled for unchanged non-terminal drafts. **Eligible** applies the same test to the underlying candidates for every path. Q12 counts each required source once when the default selection contains the right source and, when specified, its matching cue. A review-only candidate is a miss. **Incl review** adds such candidates. Q13 counts unrelated prompts with any modeled automatic attachment. The report separately counts automatic attachments among unchanged non-terminal drafts, all eligible candidates on unrelated prompts, all unrelated prompts with a selection and ambiguous cases with no default selection. **Ambiguous reviewed** is the subset offered a choice. Zero denominators are untested. Check for setup failures before interpreting any ratio.

Timing begins at contextual resolution with a populated small fixture store. Processing includes formatting and source validation. Delays from speech transcription, draft debounce, Accessibility and delivery are outside this timing. All input modes and destination formats are simulated. No live agent, browser session, microphone, user history, clipboard or external account is accessed. API delivery, real Wispr dictation, real-world precision and large-index latency each need separate evidence.
