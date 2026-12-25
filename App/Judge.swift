import Foundation
import NaturalLanguage
import os

// Scores how well each page (or file window, or earlier prompt) fits a sentence that describes something seen.
// One score per candidate, higher fits better. A scorer brings its own thresholds,
// because scales differ between models. Everything stays on this Mac.
protocol CandidateScorer {
    var select: Double { get }  // offered as the pick at or above this
    var insert: Double { get }  // inserts on its own at or above this...
    var margin: Double { get }  // both need at least this lead over the runner-up
    var lone: Double { get }  // a page alone in its window has no runner-up: it needs this instead
    func scores(_ sentence: String, _ candidates: [Entry], now: Int64) -> [Double]
}

extension CandidateScorer {
    // Cosine scores carry no absolute meaning, so a lone page is never a clear fit for them.
    var lone: Double { .infinity }
}

// Rung 1: NLEmbedding sentence vectors, built in.
struct EmbeddingScorer: CandidateScorer {
    // Set on the describe eval's dev split, just above its decoys: 0.54 alone in a window,
    // a 0.13 lead at 0.44. Right picks there scored 0.38-0.79, so most stay unpicked.
    let select = 0.55
    let insert = 0.55
    let margin = 0.15
    private static let lock = NSLock()
    private static let model = NLEmbedding.sentenceEmbedding(for: .english)

    func scores(_ sentence: String, _ candidates: [Entry], now: Int64) -> [Double] {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        guard let model = Self.model, let q = model.vector(for: Judge.subject(sentence)) else { return candidates.map { _ in -1 } }
        return candidates.map { e in model.vector(for: Judge.text(e)).map { Judge.cosine(q, $0) } ?? -1 }
    }
}

#if RECALL_CONTEXTUAL_JUDGE
    // Rung 2, eval only: mean-pooled NLContextualEmbedding. Its assets download from Apple on first use.
    struct ContextualScorer: CandidateScorer {
        let select = 0.0
        let insert = 0.0
        let margin = 0.10
        private static let lock = NSLock()
        private static let model: NLContextualEmbedding? = {
            guard let e = NLContextualEmbedding(language: .english) else { return nil }
            if !e.hasAvailableAssets {
                let done = DispatchSemaphore(value: 0)
                e.requestAssets { _, _ in done.signal() }
                done.wait()
            }
            return (try? e.load()) == nil ? nil : e
        }()
        private static func pooled(_ s: String, _ e: NLContextualEmbedding) -> [Double]? {
            guard let r = try? e.embeddingResult(for: s, language: .english) else { return nil }
            var sum = [Double](repeating: 0, count: e.dimension), n = 0.0
            r.enumerateTokenVectors(in: s.startIndex..<s.endIndex) { v, _ in
                for i in v.indices { sum[i] += v[i] }
                n += 1
                return true
            }
            return n > 0 ? sum.map { $0 / n } : nil
        }
        func scores(_ sentence: String, _ candidates: [Entry], now: Int64) -> [Double] {
            Self.lock.lock()
            defer { Self.lock.unlock() }
            guard let e = Self.model, let q = Self.pooled(Judge.subject(sentence), e) else { return candidates.map { _ in -1 } }
            return candidates.map { Self.pooled(Judge.text($0), e).map { Judge.cosine(q, $0) } ?? -1 }
        }
    }
#endif

extension RerankScorer: CandidateScorer {
    static func candidate(_ e: Entry) -> String {
        [cut(title(e.title), 120), link(e.url).isEmpty ? squash(e.app) : link(e.url), visible(e.text, 160)].filter { !$0.isEmpty }
            .joined(separator: " | ")
    }
    func scores(_ sentence: String, _ candidates: [Entry], now: Int64) -> [Double] {
        guard let l = logits(sentence, candidates.map(Self.candidate)) else { return candidates.map { _ in 0 } }
        return Self.probabilities(l)
    }
    static func probabilities(_ logits: [Double]) -> [Double] { logits.map { 1 / (1 + exp(-$0)) } }
}

// Keep exactly the same model input and thresholds as the direct scorer
// used by the calibration tests. A broken or timed-out reply casts no vote.
struct LocalScorer: CandidateScorer {
    let process: RankProcess
    let select, insert, margin, lone: Double
    init?(binary: URL, folder: URL, thresholds t: [Double]) {
        guard t.count == 4, FileManager.default.isExecutableFile(atPath: binary.path) else { return nil }
        process = RankProcess(binary: binary, folder: folder)
        (select, insert, margin, lone) = (t[0], t[1], t[2], t[3])
    }

    func scores(_ sentence: String, _ candidates: [Entry], now: Int64) -> [Double] {
        let batch = RankWire.Batch(query: RerankScorer.sentence(sentence), candidates: candidates.map(RerankScorer.candidate))
        guard let values = process.logits(batch) else { return [] }
        return RerankScorer.probabilities(values)
    }
}

enum Judge {
    // The one place an on-device scorer plugs in: the fine-tuned reranker once ModelStore has installed it,
    // off until then. The built-in embeddings stay available to the describe eval (Scripts/check.sh --describe -D ...).
    #if RECALL_CONTEXTUAL_JUDGE
        nonisolated(unsafe) private static var current: (any CandidateScorer)? = ContextualScorer()
    #elseif RECALL_EMBEDDING_JUDGE
        nonisolated(unsafe) private static var current: (any CandidateScorer)? = EmbeddingScorer()
    #else
        nonisolated(unsafe) private static var current: (any CandidateScorer)? = ModelStore.serving()
    #endif
    private static let guardian = NSLock()
    // Set from the main actor when a download finishes, read by resolver tasks.
    static var scorer: (any CandidateScorer)? {
        get { guardian.withLock { current } }
        set { guardian.withLock { current = newValue } }
    }
    private static let log = Logger(subsystem: "nl.athren.recall", category: "draft")

    private static let past: Set<String> = [
        "ago", "yesterday", "earlier", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
    ]
    static let seeing: Set<String> = [
        "saw", "seen", "read", "watched", "looked", "viewed", "visited", "opened", "open", "reading", "watching", "looking",
        "browsing", "followed", "checked", "used", "listened",
    ]
    static func immediate(_ w: [String]) -> Bool {
        Pointing.justViewed(w, seeing) || w.indices.contains { i in
            i > 0 && w[i] == "ago" && ["moment", "moments", "second", "seconds", "minute"].contains(w[i - 1])
        }
    }

    // A day or a time ago: the screen of the last minutes is not what he means. "A moment ago" is that screen.
    static func dated(_ w: [String]) -> Bool {
        w.indices.contains { i in
            past.contains(w[i]) && !(w[i] == "ago" && i > 0 && ["moment", "moments", "second", "seconds", "minute"].contains(w[i - 1]))
        } || w.indices.contains {
            ["last", "this"].contains(w[$0]) && $0 + 1 < w.count && times(w[$0]).contains(w[$0 + 1])
                || w[$0] == "the" && w[$0...].starts(with: ["the", "other", "day"])
                || ["over", "from"].contains(w[$0]) && w[$0...].dropFirst().starts(with: ["the", "weekend"])
        }
    }
    // "Last night", "this morning": a time, not a pointer at the screen.
    static func times(_ word: String) -> Set<String> {
        word == "last" ? ["week", "weekend", "night", "month"] : ["morning", "afternoon", "evening", "week"]
    }
    // A time word ("a moment ago" too), or "I saw / I was reading / I had open / I just had open / I was just looking at".
    static func describes(_ w: [String]) -> Bool { !past.isDisjoint(with: w) || dated(w) || saw(w) }
    static func saw(_ w: [String]) -> Bool {
        w.indices.contains { i in
            seeing.contains(w[i]) && (1...3).contains { n in
                guard i >= n, w[i - n] == "i" else { return false }
                let between = w[(i - n + 1)..<i]
                // "When I open the dialog" says what he does. "I had open", "I was reading" says what he saw.
                return between.allSatisfy { ["was", "had", "have", "just"].contains($0) }
                    && (!["open", "reading", "looking"].contains(w[i]) || between.contains { $0 != "just" })
            }
        }
    }

    private static let filler: Set<String> = past.union(seeing).union([
        "i", "a", "an", "the", "that", "this", "it", "was", "had", "have", "from", "on", "at", "in", "of", "to", "for", "me", "my",
        "last", "week", "weeks", "day", "days", "hour", "hours", "minute", "minutes", "today", "one", "two", "three", "four", "five",
        "six", "seven", "eight", "nine", "ten", "few", "couple", "use", "find", "send", "add", "link", "pull", "up", "show", "again",
    ])
    // The sentence without its time phrase and verbs of seeing.
    static func subject(_ sentence: String) -> String {
        Pointing.tokens(String(sentence.prefix(500))).filter { !filler.contains($0) && !$0.allSatisfy(\.isNumber) }.joined(separator: " ")
    }
    // Titles only: the thresholds were measured on titles, and visible text shifts the scores.
    static func text(_ e: Entry) -> String { e.title }
    static func cosine(_ a: [Double], _ b: [Double]) -> Double {
        let dot = zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
        let norm = sqrt(a.reduce(0) { $0 + $1 * $1 }) * sqrt(b.reduce(0) { $0 + $1 * $1 })
        return norm > 0 ? dot / norm : -1
    }

    // Load the scorer and run it once, off the main thread, so the first judged prompt after launch
    // does not pay for loading the model (about half a second for the larger rerankers).
    @MainActor private static var warmup: Task<Void, Never>?
    @MainActor static func warm(onlyIfCold: Bool = false) {
        warmup?.cancel()
        warmup = Task.detached(priority: .utility) {
            let began = DispatchTime.now().uptimeNanoseconds
            guard !Task.isCancelled, let scorer else { return }
            let page = Entry(kind: "page", title: "Recall", url: "https://example.com/")
            if onlyIfCold {
                guard let local = scorer as? LocalScorer, local.process.logits(
                    .init(query: "warm up", candidates: [RerankScorer.candidate(page)]), onlyIfCold: true
                ) != nil else { return }
            } else if scorer.scores("warm up", [page], now: 0).count != 1 {
                log.notice("judge: local model unavailable")
                return
            }
            log.notice("judge: warm \(Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6, format: .fixed(precision: 0)) ms")
        }
    }

    @MainActor static func releaseModel() {
        guard Bundle.main.bundleIdentifier == "nl.athren.recall" else { return }
        warmup?.cancel()
        warmup = nil
        (scorer as? LocalScorer)?.process.close()
    }

    static let fit = "Fits what you described"
    // Set for this model on a fresh-set dev split (seed 5101), never on the frozen set: other prompts about the same
    // work scored up to 0.67 there, right windows led by 0.21-0.29 where the page margin (0.3) missed them.
    // ponytail: two constants beside Rerank.json's four; move them into the manifest when the model changes.
    static let promptBar = 0.7, windowMargin = 0.2
    // What he says he saw: the first page must lead the next by 2 in log odds (0.2 against 0.03), where a lead of 0.3 in
    // probability left most right pages unshown. A page of the sort he names counts 2 more in the ranking, never at the bar.
    // Set on the fresh-set dev splits and refs-dev.json (22 Dec): 1.5 and 3 gave 14 more and 14 fewer right picks in 1,600, 6 more and 2 fewer wrong.
    static let describedOdds = 2.0, sortOdds = 2.0
    // Under it a clear leader is still noise: 0.1, 0.15 and 0.2 each took 2 of 6 wrong picks from refs-dev.json and no right
    // one, 0.05 none. The lowest of them, as fainter right pages elsewhere score between 0.1 and 0.2.
    static let describedBar = 0.1
    static func odds(_ p: Double) -> Double { let q = min(max(p, 1e-6), 1 - 1e-6); return Foundation.log(q / (1 - q)) }
    // Six model batches, including the 40 most recent historical pages when space allows.
    static let limit = RankWire.limit

    // The best page from the window, selected when it clears the scorer's bar, and every page's score.
    // `confident` lets it insert on its own however old it is.
    static func pick(_ sentence: String, _ pages: [Entry], now: Int64, timeBound: Bool = false, described: Bool = false,
                     fits: ((Entry) -> Bool)? = nil) -> (pick: Reference?, scores: [Double]) {
        guard let scorer, !pages.isEmpty, !Task.isCancelled else { return (nil, []) }
        let began = DispatchTime.now().uptimeNanoseconds
        let s = scorer.scores(sentence, pages, now: now)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6
        guard !Task.isCancelled, s.count == pages.count, s.allSatisfy(\.isFinite) else { return (nil, []) }
        // Among pages about as likely, the one of the sort he named.
        let weight = pages.indices.map { odds(s[$0]) + (fits?(pages[$0]) == true ? sortOdds : 0) }
        let order = s.indices.sorted { weight[$0] > weight[$1] }
        let best = s[order[0]], lead = order.count > 1 ? best - s[order[1]] : best
        // An earlier prompt is its words; a page or a window is its title and link.
        var ref = Reference(entry: pages[order[0]], reason: fit, quote: pages[order[0]].isPrompt ? nil : "", selected: true)
        ref.fit = best; ref.modelOnly = true
        // A requested time interval is independent evidence. If it leaves one
        // candidate, require the normal lead over zero to suggest it. The
        // stricter lone-candidate threshold still governs automatic insertion.
        // A window or an earlier prompt never inserts on its own: a prompt needs a clear fit, lone or not, and a
        // window's title, which scores lower than a page's title and link, a smaller lead.
        let top = pages[order[0]]
        let timed = timeBound && scorer.lone.isFinite && !top.isPrompt
        let clear = lead >= (top.url.isEmpty && !top.isPrompt ? min(scorer.margin, windowMargin) : scorer.margin)
            || described && best >= describedBar && !top.isPrompt && scorer.lone.isFinite
                && (order.count == 1 || weight[order[0]] - weight[order[1]] >= describedOdds)
        let picked = order.count == 1 && !timed ? best >= (top.isPrompt ? promptBar : scorer.lone)
            : best >= (top.isPrompt ? max(scorer.select, promptBar) : scorer.select) && clear
        // Only a page can insert on its own; a window or a prompt stays a suggestion however well it fits.
        // The lead in odds only suggests: inserting still takes the lead in probability.
        // It is measured against every other page, not only the next in this order.
        let rival = order.dropFirst().map { s[$0] }.max() ?? 0
        ref.confident = picked && best - rival >= scorer.margin && !top.url.isEmpty && best >= (order.count == 1 ? max(scorer.lone, scorer.insert) : scorer.insert)
        log.notice("judge: \(pages.count) candidates \(ms, format: .fixed(precision: 1)) ms")
        return (picked ? ref : nil, s)
    }
}
