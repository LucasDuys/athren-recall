import Foundation

// Measure what a typist can actually accept, not just what the search index returns.
@main @MainActor struct ReferenceEval {
    struct Scores: CandidateScorer {
        var wrong: String
        let select = 0.05, insert = 0.96, margin = 0.3, lone = 0.99
        func scores(_ sentence: String, _ candidates: [Entry], now: Int64) -> [Double] {
            candidates.map { !wrong.isEmpty && $0.url == wrong ? 0.999 : 0.001 }
        }
    }

    // Optional live calls use only these synthetic inputs and the same writer as the app.
    static func replies(_ provider: DraftProvider) async throws {
        precondition(Profile.text.isEmpty)
        let background = String(repeating: "Background on the old Atlas prototype. ", count: 60)
        let cases: [(ReplyPlatform, String, String, String, String)] = [
            (.whatsapp, "The old plan said Monday. Correction: we moved to Thursday. Which day is it now?", "it’s ", "thursday", "monday"),
            (.linkedin, background + "The new demo is called Lantern. What is the new name?", "the new name is ", "lantern", "atlas"),
            (.email, background + "Use only the corrected code LX-742. Which code should I put on the form?", "Please use ", "LX-742", "atlas"),
            (.agent, "The dock is clipping on the larger screen. The popup size is already fixed. What should I fix next?", "fix the ", "dock|clip", #"(?<!without )\b(?:change|changing|resize|resizing|shrink|reduce|fix) (?:the )?popup\b"#)
        ]
        defer { if provider == .claude { ReplyWriter.claude.close() } }
        var failed = 0
        for (platform, text, prefix, required, rejected) in cases {
            let context = ReplyContext(platform: platform, thread: [ThreadLine(mine: false, text: text)], notes: prefix)
            var problem: String?
            let draft = await ReplyWriter.write(context, book: StyleBook(), provider: provider, unavailable: { problem = $0 })
            if let issue = problem ?? ReplyWriter.problem(ReplyWriter.claude, provider: provider) {
                print(provider, issue); exit(2)
            }
            let answer = draft?.reply ?? ""
            let ok = answer.range(of: required, options: [.regularExpression, .caseInsensitive]) != nil
                && answer.range(of: rejected, options: [.regularExpression, .caseInsensitive]) == nil && !answer.lowercased().hasPrefix(prefix.lowercased())
            print(ok ? "PASS" : "MISS", provider, platform, draft?.ms ?? 0, "ms", answer)
            if !ok { failed += 1 }
        }
        if failed > 0 { exit(1) }
    }

    static func main() async throws {
        if CommandLine.arguments.count > 1 {
            guard CommandLine.arguments.count == 2, let provider = DraftProvider(rawValue: CommandLine.arguments[1]),
                provider != .automatic else { print("Expected codex or claude"); exit(2) }
            return try await replies(provider)
        }
        let rounds = Int(ProcessInfo.processInfo.environment["RECALL_ROUNDS"] ?? "3") ?? 3
        let depth = min(3, max(0, Int(ProcessInfo.processInfo.environment["RECALL_DEPTH"] ?? "3") ?? 3))
        var failures = [[String: String]]()
        var checks = 0, errors = 0, durations = [Double]()
        let saved = Judge.scorer
        defer { Judge.scorer = saved }
        for seed in 0..<max(1, min(rounds, 30)) {
            Resolve.wider.clear()
            let memory = try Memory(path: ":memory:", key: String(repeating: "6", count: 64))
            var prefs = Preferences()
            prefs.semantics = false
            let author = ["fernquay","cedarhill","reedpath"][seed % 3]
            let topic = ["origami","lantern","marigold"][seed % 3]
            let base = Date().ms
            func post(_ user: String, _ id: Int, _ body: String, _ age: Int64) -> Entry {
                Entry(at: base - age, kind: seed % 2 == 0 ? "post" : "page", app: "Google Chrome", title: "\(user) on X: \"\(body)\" / X",
                      url: "https://x.com/\(user)/status/\(id)", source: "screen")
            }
            let target = post(author, 900100 + seed, "\(topic) dashboard with a ribbon transition", 40000)
            let other = post("riverboat", 900200 + seed, "coffee grinder review", 9000)
            let trail = [Target(entry: target, start: target.at, end: target.at + 6000, type: .glance)]
            let decoy = [Target(entry: other, start: other.at, end: other.at + 5000, type: .glance)]
            let key = target.url
            var visited = Set<String>()
            func test(_ draft: String, _ expected: String, _ trail: [Target] = [], wrong: String = "", level: Int = 0) async throws {
                // Expand each seed through independent transformations. Always exercise
                // the base case first, then explore its descendants up to a fixed depth.
                let identity = [draft, expected, wrong, trail.map { $0.entry.url }.joined(), String(prefs.paused), prefs.excluded_domains.joined()].joined(separator: "|")
                guard visited.insert(identity).inserted else { return }
                Judge.scorer = Scores(wrong: wrong)
                let now = Date().ms + 100
                let t = DispatchTime.now().uptimeNanoseconds
                let refs = try await Resolve.gather(memory: memory, prefs: prefs, prompt: draft, project: "", trail: trail, words: [], start: now, now: now)
                let safe = refs.filter(\.selected).compactMap { Draft.automatic($0, trail: trail, start: now, crossProject: false, now: now) }
                let shown = refs.map(\.forReview)
                let review = Ghost.review(shown, passive: true, draft: draft)
                let live = Ghost.live(shown, draft: draft, safe: safe)
                let actual = review ?? live.map(\.entry.url).joined(separator: ",")
                // Recreate Tab acceptance by ID and verify the actual composed text.
                // No screenshot lookup or system pasteboard access in the harness.
                let ids = Set(live.map(\.id))
                let accepted = shown.map { ref -> Reference in
                    var item = ref
                    item.selected = ids.contains(item.id) && !item.entry.conversation
                    if item.selected { item.uncertain = false }
                    return item
                }
                let composed = Draft.compose(draft, accepted, screenshots: false)
                let inserted = expected.hasPrefix("https://")
                    ? composed.hasPrefix(draft) && composed.components(separatedBy: expected).count == 2
                    : composed == draft
                durations.append(Double(DispatchTime.now().uptimeNanoseconds - t)/1e6)
                checks += 1
                if !inserted || actual != expected || safe.contains(where: { $0.entry.url != expected || $0.entry.personal })
                    || (expected == "Private message" && (shown.contains(where: \.selected) || Draft.compose(draft, shown, screenshots: false) != draft)) {
                    errors += 1
                    failures.append(["seed": String(seed), "draft": draft, "expected": expected, "actual": actual, "decoy": wrong, "composed": composed])
                    print("MISS",seed,draft,"expected", expected, "got",actual, "found", refs.map { "\($0.entry.title) · \($0.reason)" })
                }
                if level < depth {
                    let mutations = [[draft.uppercased(), draft.capitalized],
                                     ["please " + draft + "?", draft + "…"],
                                     ["  " + draft.replacingOccurrences(of: " ", with: "  ") + "  ", draft + "\n"]]
                    for variant in mutations[level] where variant != draft {
                        try await test(variant, expected, trail, wrong: wrong, level: level + 1)
                    }
                }
            }
            _ = try await memory.remember(target)
            for draft in ["use that tweet","use that twitter post","use the X post I just saw","like that post on twitter","use the last tweet I saw"] {
                try await test(draft, key, trail)
            }
            try await test("use that tweet", key)
            try await test("like that Twitter post", key)
            _ = try await memory.remember(other)
            for draft in ["use @\(author)'s post","use the tweet by @\(author)","use \(author)'s twitter post","use the X post from \(author)",
                          "like that tweet about \(topic)","use that \(topic) tweet","use the twitter post about \(topic)",
                          "look at the post on X about \(topic)","use the \(topic) post I saw on twitter","use that \(topic) dashboard tweet",
                          "use that tweet from @\(author) about \(topic)"] {
                try await test(draft, key, decoy)
                try await test(draft, key, [], wrong: other.url)
            }
            for draft in ["write a tweet about \(topic)", "don't use the tweet about \(topic)", "build an X post editor", "fix the twitter post button", "post this on twitter", "update the dashboard", "twitter api rate limits"] {
                try await test(draft, "")
            }
            // A strong topic match does not turn the thing being made into a source.
            for draft in ["write a page about \(topic)", "edit our \(topic) page", "fix the \(topic) page",
                          "post this on X", "can you post about \(topic) today", "the \(topic) video is too long",
                          "write a script that exports the \(topic) dashboard", "draft a message to Miro about \(topic)",
                          "write the \(topic) email template", "add retries to the email sender", "add a \(topic) page that lists the orders"] {
                try await test(draft, "", trail, wrong: key)
            }
            for draft in ["write a page using the tweet by @\(author)", "make a post like that tweet",
                          "update our landing page based on the \(topic) tweet"] {
                try await test(draft, key, trail, wrong: other.url)
            }
            try await test("use that tweet", "")
            try await test("use the tweet about snowshoeing", "", decoy, wrong: other.url)
            try await test("use the tweet by @riverboat about \(topic)", "", trail, wrong: other.url)
            try await test("use the tweet about \(topic) yesterday", "", trail)
            try await test("use the last tweet I saw", other.url)
            try await test("use that tweet", other.url, trail + decoy)
            let twin = post("paperfold", 900300 + seed, "\(topic) exhibit", 200000)
            _ = try await memory.remember(twin)
            try await test("use the tweet about \(topic)", "", [], wrong: twin.url)
            try await test("use the tweet from @\(author) about \(topic)", key, [], wrong: twin.url)
            prefs.excluded_domains = ["x.com"]
            try await test("use the \(topic) tweet", "", trail)
            prefs.excluded_domains = []
            prefs.paused = true
            try await test("use that tweet", "", trail)
            prefs.paused = false
            let chat = Entry(at: base - 500, kind: "message", app: "WhatsApp", title: "Miro Reed", source: "screen")
            let _: [Entry] = try await memory.read("passages", ["event": try chat.object(), "rows": ["The panel needs less padding"], "partial": false, "conversation": true])
            for draft in ["fix what miro said","what did Miro Reed say?", "fix what miro said about padding",
                          "Miro’s message says to use less padding", "check Miro Reed's message"] {
                try await test(draft, "Private message")
            }
            for draft in ["fix what they said", "tell Miro the news", "fix what mir said", "write a message to Miro about the padding"] {
                try await test(draft, "")
            }
        }
        let sorted = durations.sorted()
        print("Reference eval: \(checks-errors)/\(checks), \(errors) failures, p95 \(sorted[sorted.count*95/100]) ms (synthetic, fixed ranker)")
        let report = try JSONSerialization.data(withJSONObject: ["cases": checks, "failures": failures,
            "depth": depth, "rounds": rounds, "p95ms": sorted[sorted.count*95/100]], options: [.prettyPrinted, .sortedKeys])
        try report.write(to: URL(fileURLWithPath: ".work/reference-eval.json"), options: .atomic)
        if errors != 0 { exit(1) }
    }
}
