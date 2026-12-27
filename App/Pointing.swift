import Foundation

struct SpokenWord: Equatable, Sendable {
    let word: String
    let start: Double
    let end: Double
}

enum Attention: Int, Sendable { case glance, hover, click, selection, clip }

// An AX observation in transit. Passage text is stored only after the
// ordinary privacy filter accepts it. The watcher retains just row hashes.
struct MessageViewport: Equatable, Sendable {
    let identity: Int
    var rows: [String]
    var partial = false
    var handles: [Int] = []
    // The conversation's name, when its rows already say who and when. A WhatsApp row says it in its own label.
    var chat: String?

    // Rows top to bottom, with those something covers. At an end that is the header or the composer: not seen yet, the
    // next view reads them. Between two seen rows (a menu, a floating date) the row belongs to what he is reading.
    static func seen(_ covered: [Bool]) -> Range<Int> {
        guard let first = covered.firstIndex(of: false), let last = covered.lastIndex(of: false) else { return 0..<0 }
        return first..<(last + 1)
    }

    static func visibleText(_ rect: CGRect, in clip: CGRect) -> Bool {
        // A clipped AX label can still expose the entire offscreen sentence.
        rect.width > 2 && rect.height >= 6 && rect.minY > clip.minY + 1 && rect.maxY < clip.maxY - 1
            && rect.minX >= clip.minX && rect.maxX <= clip.maxX
    }
}

struct MessageOverlap {
    private var identity: Int?
    private var previous = [Int]()
    private var handles = [Int]()

    // Compare ordered, contiguous overlap in either direction. A set of
    // labels loses repeated replies. Newly exposed occurrences must survive.
    mutating func additions(_ view: MessageViewport) -> [Int] {
        let next = view.rows.map(\.hashValue)
        let current = view.handles.count == next.count && Set(view.handles).count == next.count ? view.handles : []
        defer { identity = view.identity; previous = next; handles = current }
        guard identity == view.identity, !previous.isEmpty, !next.isEmpty else { return Array(next.indices) }
        // A run of identical replies can scroll by a few rows without a
        // single text change. Require a consistent shift of unique handles,
        // corroborated by two unchanged rows. Remounts fall back to text.
        if !current.isEmpty, !handles.isEmpty {
            let shifts = current.indices.compactMap { i in handles.firstIndex(of: current[i]).map { $0 - i } }
            if let shift = shifts.first, shift != 0, shifts.allSatisfy({ $0 == shift }) {
                let shared = current.indices.filter { handles.indices.contains($0 + shift) }
                if shared.count == shifts.count, shared.filter({ next[$0] == previous[$0 + shift] }).count >= 2 {
                    return next.indices.filter { !previous.indices.contains($0 + shift) || previous[$0 + shift] != next[$0] }
                }
            }
        }
        if previous == next { return [] }
        var best = 0..<0
        for offset in (1 - next.count)..<previous.count {
            let start = max(0, -offset), end = min(next.count, previous.count - offset)
            guard end - start > best.count, previous[(start + offset)..<(end + offset)].elementsEqual(next[start..<end]) else { continue }
            best = start..<end
        }
        // A changed row between two stationary neighbors is an edit.
        if previous.count == next.count && previous.first == next.first && previous.last == next.last {
            return next.indices.filter { next[$0] != previous[$0] }
        }
        return next.indices.filter { !best.contains($0) }
    }
}

struct Target: Identifiable, Equatable, Sendable {
    var entry: Entry
    var rect: CGRect = .zero
    var pid: Int32 = 0
    var start: Int64
    var end: Int64
    var type: Attention
    // In-memory boundary only. An earlier link remains available when explicitly requested.
    var beforeHandoff = false
    // Ephemeral Chromium tab identity, never written to the index.
    var tabID: String?
    var viewport: MessageViewport?
    // An excluded page is on screen inside this one: no picture.
    var foreign = false
    // The window as it calls itself, when its title was not fit to keep.
    var window: Int?
    var id: String {
        if entry.kind == "message" { return entry.id > 0 ? "message:\(entry.id)" : "\(pid)|\(entry.at)|\(entry.title)|\(entry.text)" }
        let location = type == .glance || rect.isEmpty ? "" : "|\(Int(rect.midX/8)),\(Int(rect.midY/8))"
        return "\(entry.app)|\(entry.url)|\(entry.title)|\(entry.text.prefix(120))" + location
    }
    var page: String { entry.app + "|" + (entry.url.isEmpty ? entry.title : entry.url) }
    var isPost: Bool { entry.kind == "post" || entry.site == "x.com" && entry.url.contains("/status/") }
    var evidence: String { "\(entry.title) \(entry.text.prefix(500)) \(entry.url) \(entry.project) \(entry.app)".lowercased() }
    var duration: Int64 { max(0, end - start) }
    var agent: Bool { Self.isAgent(entry) }
    static func isAgent(_ entry: Entry) -> Bool {
        entry.parent == nil && (Foreground.isT3Code(entry.app) || AppRecognition.agentHistory(entry.app)
            || ["codex", "claude", "claude code", "chatgpt", "grok bot", "athren recall", "wispr flow"].contains(entry.app.lowercased()))
            || ["chatgpt.com", "claude.ai", "grok.com"].contains(entry.site)
    }
}

struct Trail {
    static let lifetime: Int64 = 180_000
    // How far back a draft looks for what you pointed at: a look, a detour and 90 s of thought.
    static let window: Int64 = 150_000
    private(set) var recent = [Target]()
    private var open = Set<Attention>()
    mutating func clear() { recent.removeAll(); open.removeAll() }
    mutating func delivered(through cutoff: Int64) {
        for i in recent.indices where recent[i].end <= cutoff { recent[i].beforeHandoff = true }
    }
    mutating func remove(_ entry: Entry) {
        open.removeAll()
        recent.removeAll { target in
            let item = target.entry
            return item.id == entry.id || item.parent == entry.id
                || (!entry.url.isEmpty && item.url == entry.url)
                || (entry.url.isEmpty && item.app == entry.app && item.title == entry.title)
        }
    }
    mutating func add(_ t: Target) {
        recent.removeAll { $0.end < t.start - Self.lifetime }
        let continuing = !open.insert(t.type).inserted
        if continuing, let n = recent.lastIndex(where: { $0.type == t.type }),
            recent[n].id == t.id, recent[n].tabID == t.tabID, t.start - recent[n].end <= 1600, t.type != .click
        {
            recent[n].end = max(recent[n].end, t.end)
            if t.entry.id > 0 { recent[n].entry = t.entry }
            if t.rect != .zero { recent[n].rect = t.rect }
            return
        }
        recent.append(t)
        if recent.count > 96 { recent.removeFirst(recent.count - 96) }
    }
    // The same visit, read again once the page had loaded: keep where it began, take the new read.
    mutating func refill(_ old: Target, with new: Target) {
        guard let i = recent.lastIndex(where: { $0.type == .glance && $0.id == old.id && $0.tabID == old.tabID && $0.entry.id == old.entry.id })
        else { add(new); return }
        recent[i].entry = new.entry
        recent[i].end = max(recent[i].end, new.end)
        open.insert(.glance)
    }
    // A still pointer is not sampled again. While it rests, its target lasts.
    mutating func rest(_ time: Int64) {
        guard open.contains(.hover), let i = recent.lastIndex(where: { $0.type == .hover }) else { return }
        recent[i].end = max(recent[i].end, time)
    }
    // A positive recheck of the same selected tab extends one visit. A delayed
    // confirmation cannot reopen a closed visit or lengthen its successor.
    mutating func stillViewing(_ target: Target, at time: Int64) {
        guard open.contains(.glance), let i = recent.lastIndex(where: { $0.type == .glance }),
            recent[i].id == target.id, recent[i].entry.id == target.entry.id, time >= recent[i].end
        else { return }
        recent[i].end = time
    }
    mutating func leave(_ time: Int64) {
        for kind in [Attention.glance, .hover] where open.remove(kind) != nil {
            if let i = recent.lastIndex(where: { $0.type == kind }), time - recent[i].end < 1400 {
                recent[i].end = max(recent[i].end, time)
            }
        }
    }
}

struct Reference: Identifiable, Equatable {
    var id: String
    var entry: Entry
    var label: String
    var reason: String
    var quote: String
    var selected: Bool
    var uncertain = false
    var measuredMotion: Bool { entry.kind == "clip" && reason == "Measured motion" }
    var personalApproved = false
    var needsConsent: Bool { entry.personal && !personalApproved }
    var forReview: Reference {
        guard needsConsent else { return self }
        var copy = self
        copy.selected = false
        copy.uncertain = true
        copy.reason = "Private · review excerpt"
        return copy
    }
    static func chosen(_ item: Entry) -> Reference {
        var result = Reference(entry: item, reason: "Chosen by you")
        result.personalApproved = item.personal
        return result
    }
    static func ago(_ ms: Int64) -> String {
        let s = max(0, ms) / 1000
        if s < 2 { return "just now" }
        if s < 60 { return "\(s) s ago" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 86_400 { return "\(s / 3600) h ago" }
        return s < 172_800 ? "1 day ago" : "\(s / 86_400) days ago"
    }
    static func said(_ word: String) -> String { "You said '\(word)'" }
    // Why a target from the trail was picked, in plain words: what you did there and when.
    // `viewed`: all the time the page was in front, since a visit can be recorded in pieces.
    static func why(_ t: Target, said word: String?, spoken: String?, last: Bool, viewed: Int64 = 0, now: Int64) -> String {
        let parts = t.entry.text.components(separatedBy: " · ")
        var label = parts.count > 1 || t.type == .click ? parts[0].trimmingCharacters(in: .whitespaces) : ""
        if label.count > 24 { label = String(label.prefix(23)) + "…" }
        let seconds = (t.type == .glance ? max(viewed, t.duration) : t.duration) / 1000
        let held = seconds >= 1 ? " \(seconds) s" : ""
        let what: String
        switch t.type {
        case .hover: what = (label.isEmpty ? "Pointer rested" : "Pointer on " + label) + held
        case .click: what = label.isEmpty ? "You clicked here" : "You clicked " + label
        case .selection: what = "Text you selected"
        case .clip: what = "Your clip"
        case .glance: what = spoken != nil ? "On screen" : word.map(said) ?? (held.isEmpty ? "Viewed briefly" : "Viewed" + held)
        }
        let when =
            spoken.map { "as you said '\($0)'" }
            ?? (last && t.type == .glance ? (t.entry.url.isEmpty ? "last window you viewed" : "last page you viewed") : ago(now - t.end))
        return what + " · " + when
    }
    var rank = 0
    var confident = false  // judged a clear fit: may insert on its own however old
    var modelOnly = false  // No independent pointing evidence. Only a confident model match may insert.
    var choice = false  // One of two or three posts his words fit equally well: his to choose (Resolve.gather).
    var named = false  // The one item his words describe (Pointing.described), decided once in Resolve.gather.
    var pointed = false  // Pointing.resolve matched it to a pointing word ("this page", "that animation"), not a bare kind word.
    var fit: Double?  // the model's score for this page against the whole draft, 0...1, when it read the draft
    var bounds: CGRect = .zero
    var wordTime: Double?
    var alternatives = [Target]()
    var imageWindow: Entry?
    var attribution: Entry {
        var source = entry
        let time = wordTime.map { String(format: "%.2f s · ", $0) } ?? ""
        if !label.isEmpty { source.cue = time + label }
        return source
    }
    var title: String {
        if entry.kind == "click" && !entry.text.isEmpty { return entry.text }
        return entry.headline
    }
    var destination: String {
        if entry.kind == "clip", entry.id > 0 { return "clip:\(entry.id)" }
        if entry.kind == "message" { return entry.id > 0 ? "message:\(entry.id)" : "\(entry.app)|\(entry.at)|\(entry.title)|\(entry.text)" }
        if ["click", "clip", "selection"].contains(entry.kind) { return "\(entry.url)|\(entry.kind)|\(entry.text.prefix(120))|\(bounds)" }
        if !entry.url.isEmpty { return entry.url }
        return "\(entry.app)/\(entry.title)/\(entry.text.prefix(100))"
    }
    init(entry: Entry, label: String = "", reason: String = "", quote: String? = nil, selected: Bool = true) {
        self.entry = entry
        id = "record-\(entry.id)"
        self.label = label
        self.reason = reason
        self.quote = quote ?? String(entry.text.prefix(350))
        self.selected = selected
    }
    init(hit: Match) {
        self.init(entry: hit.event, reason: hit.reason, quote: hit.quote, selected: hit.selected)
        rank = hit.score
        uncertain = hit.reason == "Two close matches" || hit.reason == "Different project" || hit.reason == "Check spelling"
        if hit.reason == "Check spelling" || measuredMotion { selected = false; uncertain = true }
    }
    mutating func choose(_ candidate: Target) {
        entry = candidate.entry
        imageWindow = nil
        modelOnly = false; confident = false; fit = nil
        personalApproved = candidate.entry.personal
        bounds = candidate.rect
        quote = String(candidate.entry.text.prefix(350))
        selected = true
        uncertain = false
        reason = "Chosen by you"
    }
}

enum Pointing {
    private struct Slot {
        let phrase: String
        let keys: [String]
        let time: Int64?
        var correction = false
        var implicit = false
        var visual = false
        var ui = false
        var email = false
    }

    static func tokens(_ s: String) -> [String] {
        s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
    // One typo in a longer word: two letters swapped ("animatoin"), one missing or one extra,
    // and in words of seven letters or more one wrong letter.
    static func close(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard min(a.utf8.count, b.utf8.count) >= 5, abs(a.utf8.count - b.utf8.count) <= 4 else { return false }
        let x = Array(a), y = Array(b)
        guard min(x.count, y.count) >= 5, abs(x.count - y.count) <= 1 else { return false }
        var i = 0
        while i < min(x.count, y.count), x[i] == y[i] { i += 1 }
        if x.count != y.count { return x.count > y.count ? x[(i + 1)...] == y[i...] : x[i...] == y[(i + 1)...] }
        if i + 1 < x.count, x[i] == y[i + 1], x[i + 1] == y[i], x[(i + 2)...] == y[(i + 2)...] { return true }
        return x.count >= 7 && x[(i + 1)...] == y[(i + 1)...]
    }
    // A misspelt cue word reads as the word he meant.
    static func spelled(_ word: String) -> String {
        guard word.count >= 5, !visualWords.contains(word), !uiWords.contains(word) else { return word }
        return visualWords.union(uiWords).sorted().first { close(word, $0) } ?? word
    }
    private static let visualWords: Set<String> = [
        "animation", "motion", "transition", "movement", "video", "tweet", "twitter", "post", "effect", "clip", "spring", "easing",
    ]
    // These words also name nonvisual concepts (email bounce, analytics
    // rates). Require both an observation cue and motion evidence.
    private static let motion: Set<String> = ["animation", "animate", "animated", "motion", "movement", "transition", "easing", "spring", "effect"]
    private static let styles: Set<String> = ["bounce", "fade", "snap", "tilt", "wobble", "pulse"]
    private static let uiWords: Set<String> = [
        "sidebar", "dashboard", "ops", "app", "menu", "buttons", "button", "list", "dropdown", "navigation", "toolbar", "panel", "toggle",
        "layout", "header", "component",
    ]
    // A sidebar, header or panel is a region of a page. A control on its own (a button elsewhere) is not one.
    private static let regions: Set<String> = ["sidebar", "header", "panel", "navigation", "toolbar", "list", "layout"]
    private static func interface(_ evidence: String, for keys: [String]) -> Bool {
        let kinds = uiWords.filter { evidence.contains($0) }
        let wanted = regions.intersection(keys)
        return wanted.isEmpty ? !kinds.isEmpty : !wanted.isDisjoint(with: kinds) || !kinds.isDisjoint(with: ["dashboard", "ops", "app"])
    }
    private static let relation: Set<String> = [
        "on", "for", "onto", "to", "apply", "like", "from", "and", "but", "then", "keep", "with", "instead", "actually", "into", "than",
    ]
    private static let deictics: Set<String> = ["this", "that", "these", "those", "here", "there"]
    // "mention that the notes moved", "tell the team that the release moved", "make sure that there are no duplicates": a
    // "that" before a subject opens a clause and points at nothing, but only after a verb of saying, seeing or checking, a
    // conjunction, or a noun ("the team"). Anywhere else it points ("push that a bit lower", "isn't that the same font",
    // "make that a button"), as does "that a bit / the same / the way / all the way / every time" and "that," with a comma.
    // Read from the raw text, before words are split.
    private static let saying: Set<String> = [
        "mention", "mentions", "mentioned", "say", "says", "said", "tell", "tells", "told", "note", "notes", "noted", "notice", "noticed",
        "ensure", "ensures", "sure", "know", "knows", "knew", "think", "thinks", "thought", "confirm", "confirms", "confirmed", "check",
        "checks", "checked", "verify", "verifies", "mean", "means", "assume", "hope", "realize", "realise", "explain", "explains",
        "remember", "see", "saw", "seen", "find", "found", "guess", "believe", "feel", "agree", "decide", "decided", "prove", "so", "and",
        "but", "or",
    ]
    private static let determiners: Set<String> = [
        "the", "a", "an", "my", "our", "your", "his", "her", "their", "its", "this", "these", "those", "each", "every",
    ]
    private static let clause = try! NSRegularExpression(
        pattern: #"\bthat\s+(?:there(?=['’]s\b|\s+(?:is|are|was|were|isn|aren|wasn|weren|will|would|should|must|may|might|can|could)\b)|(?=(?:the|a|an|we|you|it|i|they|he|she|my|our|your|his|her|their|its|every|each|no|all|nothing|everything|someone|people)\b))"#,
        options: [.caseInsensitive])
    private static let manner = try! NSRegularExpression(
        pattern: #"\s+(?:a\s+(?:bit|little|few|lot)|the\s+(?:same|way)|all\s+(?:the\s+way|over)|every\s+time)\b"#, options: [.caseInsensitive])
    private static func unclause(_ text: String) -> String {
        let ns = text as NSString
        var out = "", last = 0
        for m in clause.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let rest = NSRange(location: m.range.location + 4, length: ns.length - m.range.location - 4)
            if manner.firstMatch(in: text, options: .anchored, range: rest) != nil { continue }
            let before = ns.substring(to: m.range.location)
            // Only spaces between the word before and "that": "the team, that the" keeps its comma's reading.
            guard let end = before.last(where: { !$0.isWhitespace }), end.isLetter || end.isNumber || end == "'" || end == "’" else { continue }
            let words = before.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "’") }.map(String.init)
            guard let prev = words.last,
                saying.contains(prev) || words.count >= 2 && determiners.contains(words[words.count - 2]) && !determiners.contains(prev)
            else { continue }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }
    // A named speaker can point at a conversation even when the draft omits the app.
    // Keep this narrow: no pronouns, ordinary mentions, partial verbs or text inside code.
    static func speaker(_ prompt: String) -> [String]? {
        let words = tokens(contextQuery(prompt))
        let name: [String]
        if let i = words.lastIndex(of: "what"), words.count >= i + 3 {
            let question = words[i + 1] == "did"
            let start = i + (question ? 2 : 1)
            guard let end = words[start...].firstIndex(of: question ? "say" : "said"), (1...2).contains(end - start),
                end + 1 == words.count || words[end + 1] == "about" else { return nil }
            name = Array(words[start..<end])
        } else if let i = words.firstIndex(of: "message"), i >= 2, words[i - 1] == "s" {
            // “Ari's message says …” names a speaker even when the words after it are a paraphrase.
            let start = words[..<(i - 1)].lastIndex { ["check", "read", "use", "from", "summarize", "to", "please"].contains($0) }.map { $0 + 1 } ?? 0
            guard (1...2).contains(i - 1 - start) else { return nil }
            name = Array(words[start..<(i - 1)])
        } else { return nil }
        let skip = ["the", "a", "they", "she", "you", "someone", "this", "that", "claude", "codex", "agent", "chatgpt", "grok", "gemini"]
        guard name.allSatisfy({ $0.count >= 3 && $0.allSatisfy(\.isLetter) && !skip.contains($0) }) else { return nil }
        return name
    }

    // "write an email to…", "kun je een mail schrijven", "schedule a call": every mail, call or chat the draft mentions is
    // one it asks to make: a making verb, then a/an/een with only describing words before the noun, or a Dutch making verb
    // after it. "a reply to the email", "a summary of the call", "an email from Hugo", "I had a meeting" are his.
    static func asksForNew(_ prompt: String) -> Bool {
        let ts = tokens(prompt), kinds: Set<String> = ["email", "mail", "call", "meeting", "message", "bericht", "berichtje"]
        let named = ts.indices.filter { kinds.contains(ts[$0]) }
        return !named.isEmpty && named.allSatisfy { fresh(ts, $0) }
    }
    // The noun at `i` is one the draft asks to make ("write a post", "maak een pagina", "kun je een mail schrijven").
    private static func fresh(_ ts: [String], _ i: Int) -> Bool {
        let making: Set<String> = [
            "write", "draft", "compose", "send", "schedule", "book", "make", "create", "build", "record", "publish", "post", "schrijf", "stuur", "maak", "plan",
        ]
        let after: Set<String> = ["schrijven", "sturen", "versturen", "maken", "plannen", "opstellen"]
        let joins: Set<String> = [
            "the", "de", "het", "this", "that", "these", "those", "deze", "die", "dat", "to", "of", "op", "about", "over", "on", "for", "from",
            "with", "in", "at", "by", "van", "naar", "met", "voor", "aan", "om", "his", "her", "their", "my", "our", "your", "its", "zijn",
            "haar", "hun", "mijn", "ons", "onze", "jouw", "uw",
        ]
        guard i + 1 == ts.count || !["from", "van"].contains(ts[i + 1]),
            let a = ts[max(0, i - 4)..<i].lastIndex(where: { ["a", "an", "een"].contains($0) }),
            ts[(a + 1)..<i].allSatisfy({ !joins.contains($0) })
        else { return false }
        return ts[max(0, a - 3)..<a].contains(where: making.contains) || ts[(i + 1)..<min(ts.count, i + 3)].contains(where: after.contains)
            || a > 0 && ts[a - 1] == "add" && ["page", "site", "website", "script"].contains(ts[i])
    }
    // "Turn that article into a tweet", "summarize it as a tweet", "maak er een tweet van": the noun at `i` is what he wants made.
    // "I read in a tweet that ..." is one he saw.
    private static func output(_ ts: [String], _ i: Int) -> Bool {
        let article = ts[max(0, i - 3)..<i].lastIndex { ["a", "an", "een"].contains($0) }
        // "A tweet by rob", "een tweet van rob", "a tweet i saw": somebody else's.
        if i + 1 < ts.count, ["by", "from", "i", "ik", "that", "die"].contains(ts[i + 1]) || ts[i + 1] == "van" && i + 2 < ts.count && ts[i + 2] != "¶" { return false }
        // What it is made of stands in the same draft: "use the kubernetes article for a tweet". Not "look for a tweet".
        let made = ts.indices.contains { $0 != i && (named[ts[$0]] ?? []).contains("page") }
        if let article, !ts[(article + 1)..<i].contains(where: { plain.contains($0) || $0 == "¶" }) {
            if article > 0, ["into", "as", "als"].contains(ts[article - 1]) { return true }
            if article > 0, ["for", "voor", "naar", "in"].contains(ts[article - 1]) {
                return made && Set(ts[max(0, article - 5)..<article]).isDisjoint(with: Judge.seeing.union([
                    "said", "says", "say", "zag", "las", "like", "as", "zoals", "look", "search", "zoek", "find", "vind",
                ]))
            }
            // "Maak van dat artikel een tweet": the Dutch object comes last.
            return ts[..<article].contains("maak") && (ts[..<article].contains("van") || i + 1 < ts.count && ts[i + 1] == "van")
        }
        return i > 0 && ["into", "as", "als"].contains(ts[i - 1])
    }
    // The draft without the post he wants made, for the model: it reads "a tweet" as the thing to look for.
    static func sources(_ draft: String) -> String {
        let ts = tokens(draft)
        guard ts.indices.contains(where: { ["tweet", "post", "thread"].contains(ts[$0]) && (output(ts, $0) || fresh(ts, $0)) }),
              SourceHint.mentions(SourceHint.words(draft)).contains(where: { !$0.noun.x }) else { return draft }  // only when he names what it is made of
        let kind = #"(?:an?|een) (?:[\w-]+ )?(?:tweet|x post|twitter post|thread|post on x)\b"#
        var out = draft
        for pattern in [#"(?i)\b(?:into|as|for|als|naar|voor) "# + kind, #"(?i)^\s*(?:write|draft|make|schrijf|maak) "# + kind + #"(?: (?:about|over|from|van|on|with|met))?"#,
                        #"(?i)(?<=^maak van .{1,120}) "# + kind] {
            out = out.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return out.contains(where: \.isLetter) ? out : draft
    }
    // What a kind word names: "rob's post", "the stripe pricing page", "Hugo's email", "die pagina van stripe".
    static let named: [String: Set<String>] = [
        "post": ["post"], "posts": ["post"], "tweet": ["post"], "tweets": ["post"], "thread": ["post"], "video": ["post", "page"],
        "page": ["page"], "tab": ["page"], "pagina": ["page"], "site": ["page"], "website": ["page"], "article": ["page"], "artikel": ["page"],
        "doc": ["page", "focus"], "docs": ["page", "focus"], "document": ["page", "focus"], "file": ["page", "focus"],
        "bestand": ["page", "focus"], "pdf": ["page", "focus"], "deck": ["page", "focus"], "email": ["mail"], "mail": ["mail"],
        "message": ["message"], "bericht": ["message"],
    ]
    // More kinds of page, much used for his own work too: they name one only with whose it is or that he saw it ("the pr by
    // piotr", "the dashboard i looked at"), never "the issue with the build" or "we need a dashboard".
    private static let sorted: Set<String> = [
        "pr", "request", "issue", "ticket", "repo", "repository", "dashboard", "recipe", "recept", "paper", "talk", "podcast", "episode", "changelog", "figma",
    ]
    // Words for a page or a file by its sort, English and Dutch (SourceHint says which pages each one fits).
    static let sorts: Set<String> = [
        "tweet", "post", "thread", "blog", "blogpost", "article", "story", "piece", "essay", "artikel", "nieuwsartikel", "nieuwsbericht", "stuk",
        "video", "talk", "clip", "filmpje", "podcast", "episode", "aflevering", "paper", "study", "issue", "report", "ticket", "question", "pr",
        "request", "repo", "repository", "docs", "documentation", "documentatie", "guide", "tutorial", "reference", "notes", "changelog", "listing",
        "ad", "advertentie", "package", "webshop", "recipe", "recept", "map", "kaart", "dashboard", "course", "cursus", "calculator", "converter",
        "rfc", "spec", "license", "licentie", "design", "mockup", "figma", "file", "page", "spreadsheet", "sheet", "slides", "deck",
        "presentation", "pdf", "folder", "bug",
    ]
    private static let work: Set<String> = [
        "fix", "change", "update", "edit", "add", "remove", "delete", "write", "rewrite", "make", "build", "create", "redo", "improve",
        "refactor", "design", "style", "ship", "rename", "finish", "polish", "implement", "draft", "translate", "maak", "schrijf",
        "verander", "verbeter", "bouw", "pas",
    ]
    // “Post” after a subject, a modal or “let's” is a verb, not a document.
    private static func posting(_ ts: [String], _ i: Int) -> Bool {
        guard ["post", "posts"].contains(ts[i]) else { return false }
        return i == 0 || [
            "¶", "to", "please", "and", "then", "can", "could", "you", "i", "we", "they", "he", "she", "lets", "let", "will", "ll", "should",
            "would", "must", "also", "just", "now", "gonna", "ik", "jij", "wij", "zal", "ga", "gaan", "moet", "kun", "kunnen", "even",
        ].contains(ts[i - 1]) || i >= 2 && ts[i - 1] == "s" && ts[i - 2] == "let"
    }

    // If every item is an output, a popular page on the same topic is not a source.
    // Decide before retrieval so a strong lexical or model match cannot put it back.
    static func workOnly(_ ts: [String]) -> Bool {
        // “A script that exports the report”: the report is part of the script. Other sorts count only on their own.
        let own = ts.indices.filter { named[ts[$0]] != nil || ts[$0] == "script" }
        let items = own.isEmpty ? ts.indices.filter { sorts.contains(ts[$0]) } : own
        guard !items.isEmpty, Set(ts).isDisjoint(with: [
            "use", "using", "like", "match", "from", "by", "based", "according", "reference", "link", "attach", "copy", "reuse",
            "reply", "respond", "summarize", "translate", "rewrite", "said", "sent", "shared", "previous", "latest", "last", "again", "remember", "recall",
            "gebruik", "zoals", "van", "die", "dat", "deze",
        ]) else { return false }
        for i in ts.indices where deictics.contains(ts[i]) {
            if i > 0, ts[i] == "this", posting(ts, i - 1),
                i + 1 == ts.count || ["on", "to", "now", "today"].contains(ts[i + 1]) { continue }
            // The relative clause in “a script that exports …” doesn't point at the screen.
            if i > 0, ts[i] == "that", i + 1 < ts.count,
                (ts[i - 1] == "if" || items.contains(i - 1) && fresh(ts, i - 1)),
                named[ts[i + 1]] == nil, !visualWords.contains(ts[i + 1]), !uiWords.contains(ts[i + 1]) { continue }
            return false
        }
        return items.allSatisfy { i in
            if fresh(ts, i) || posting(ts, i) { return true }
            if ts[i] == "script" { return false }
            if ts.dropFirst(i + 1).starts(with: ["is", "too"]) || ts.dropFirst(i + 1).first == "needs" { return true }
            if ["mail", "email"].contains(ts[i]), i + 1 < ts.count, ["sender", "template"].contains(ts[i + 1]) {
                return ts.prefix(i).contains(where: work.contains)
            }
            guard let verb = ts[max(0, i - 6)..<i].lastIndex(where: work.contains) else { return false }
            let object = ts[(verb + 1)..<i]
            return ["the", "our", "my", "de", "het", "ons", "onze", "mijn"].contains(object.first ?? "")
                && !object.dropFirst().contains(where: plain.contains)
        }
    }
    private static let plain: Set<String> = [
        "the", "a", "an", "and", "or", "but", "to", "of", "in", "on", "at", "for", "with", "from", "by", "about", "as", "is", "are", "was",
        "were", "be", "been", "it", "its", "this", "that", "these", "those", "his", "her", "their", "my", "our", "your", "we", "you", "i",
        "he", "she", "they", "me", "him", "them", "us", "s", "look", "use", "check", "see", "get", "put", "add", "take", "show", "give",
        "want", "need", "needs", "like", "make", "write", "send", "fix", "update", "change", "open", "had", "have", "has", "example",
        "so", "just", "also", "please", "can", "could", "would", "should", "will", "into", "up", "out", "over", "then", "than", "there",
        "here", "what", "which", "who", "how", "when", "where", "all", "some", "any", "one", "more", "most", "very", "new", "old",
        "great", "good", "best", "nice", "today", "yesterday", "morning", "afternoon", "evening", "week", "ago", "earlier", "time",
        "latest", "last", "recent", "newest", "posted", "sent", "shared", "wrote", "als", "de", "het", "een", "van", "die", "dat",
        "deze", "met", "naar", "voor", "op", "en", "zijn", "mijn", "ons", "onze", "je", "ik", "wij", "voorbeeld", "kijk", "gebruik",
        "laatste", "nieuwste", "vanochtend", "gisteren", "no", "not", "niet", "geen", "never", "nooit",
        "says", "said", "shows", "wants", "looks", "means", "mentions", "lists", "gives", "goes", "gets", "makes", "explains", "heeft", "zegt",
    ]
    static func common(_ w: String) -> Bool { plain.contains(w) }
    // "Caching" and "cache", "hiring" and "hire", "tests" and "testing" share this.
    static func root(_ w: String) -> String {
        for end in ["ing", "ed", "es", "er", "s", "e"] where w.hasSuffix(end) && w.count - end.count >= 3 { return String(w.dropLast(end.count)) }
        return w
    }
    // The name of a site: "wired" of www.wired.com, "supabase" of docs.supabase.com.
    private static func owner(_ e: Entry) -> [String] {
        let parts = e.site.split(separator: ".").map(String.init)
        return parts.count > 1 && parts[parts.count - 2].count > 2 ? [parts[parts.count - 2]] : []
    }
    // "animation" and "animating": the same start of a longer word.
    static func akin(_ a: String, _ b: String) -> Bool { a.count >= 6 && b.count >= 6 && a.prefix(5) == b.prefix(5) }
    // What he wants done with it: "find the tweet", "pak die tweet". Neither its author nor its subject.
    private static let asking: Set<String> = ["find", "grab", "link", "copy", "pull", "share", "attach", "cite", "quote", "zoek", "pak", "deel", "kopieer"]
    // When he saw it says nothing about who wrote it or what it is about: "that tweet from two days ago about agents".
    private static let timing: NSRegularExpression = {
        let n = #"(?:half an?|half|an?|one|two|three|four|five|six|seven|eight|nine|ten|twenty|thirty|\d+(?:[.,]\d+)?|a few|a couple of|een half|een paar|een|twee|drie|vier|vijf|zes|zeven|acht|tien)"#
        let unit = "(?:seconds?|minutes?|mins?|hours?|days?|weeks?|months?|minuut|minuten|uur|dag|dagen|week|weken|maand|maanden)"
        let day = "(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday|maandag|dinsdag|woensdag|donderdag|vrijdag|zaterdag|zondag)"
        let month = "(?:january|february|march|april|may|june|july|august|september|october|november|december|januari|februari|maart|mei|juni|juli|augustus|oktober)"
        let part = "(?: (?:morning|afternoon|evening|night|ochtend|middag|avond))?"
        return try! NSRegularExpression(
            pattern: #"\b(?:(?:from|van|since|sinds) )?(?:the day before yesterday|the other day|(?:about |around |ongeveer )?\#(n)(?: ?(?:or|of|to|tot|-|–) ?\#(n))? \#(unit)(?: or (?:two|so))? (?:ago|geleden)|(?:last|past|this|vorige|afgelopen|deze) (?:night|morning|afternoon|evening|week|weekend|month|maand|\#(day)\#(part))|yesterday\#(part)|earlier(?: today)?|today|tonight|gisteren\#(part)|gisteravond|gisterenavond|eergisteren|vanochtend|vanmorgen|vanmiddag|vanavond|vannacht|vandaag|eerder)(?:['’]s)?\b"#
                // On its own a weekday or a month can be the subject ("the tweet about monday mornings").
                + #"|\b(?:from|van|on|op) (?:(?:the|het) )?(?:weekend|\#(day)\#(part)|\#(month)(?: \d{1,2}(?:st|nd|rd|th)?)?|(?:the )?\d{1,2}(?:st|nd|rd|th)? (?:of )?\#(month)|laatst|daarnet|zojuist|zonet|net)\b|\b\#(day)['’]s\b"#,
            options: [.caseInsensitive])
    }()
    // The draft without its times: "claude 2 days ago" names no second version of it.
    static func untimed(_ draft: String) -> String {
        timing.stringByReplacingMatches(in: draft, range: NSRange(draft.startIndex..., in: draft), withTemplate: "")
    }
    private static func stem(_ w: String) -> String { w.count > 3 && w.hasSuffix("s") ? String(w.dropLast()) : w }

    // “The Acme export docs” names more than Acme. Likewise, a prompt about
    // login tests is not the previous prompt about logout tests. Reject partial
    // names without requiring a paraphrase to repeat words from the source.
    static func partialName(_ words: [String], in entry: Entry) -> Bool {
        guard entry.isPrompt || entry.kind == "page" else { return false }
        let label = entry.isPrompt ? entry.text : entry.title + " " + entry.site + " " + (URL(string: entry.url)?.path ?? "")
        let source = Set(tokens(label).map(stem))
        func partial(_ phrase: ArraySlice<String>) -> Bool {
            // "The engineering blog post": what sort of page it is does not stand on it.
            let names = phrase.filter { $0.count > 2 && !plain.contains($0) && !sorts.contains($0) && !$0.allSatisfy(\.isNumber) }.map(stem)
            guard (2...5).contains(names.count) else { return false }
            let hits = names.map { name in
                source.contains(name) || name.count > 4 && source.contains {
                    close(name, $0) || name.count >= 8 && $0.count >= 8 && name.prefix(6) == $0.prefix(6)
                }
            }
            if entry.isPrompt { return hits.contains(true) && hits.contains(false) }
            guard hits[0] else { return false }
            // A release can be titled with only its product and version.
            // Require every component together in the title, not a URL path.
            if names.count == 2, names.last == "release", phrase.last == "release" {
                let version = phrase.dropLast()
                let title = tokens(entry.title)
                if version.count > 1, version.dropFirst().allSatisfy({ $0.allSatisfy(\.isNumber) }),
                   title.indices.contains(where: { title[$0...].starts(with: version) }) { return false }
            }
            if names[0].contains(where: \.isNumber) { return false }
            // A publisher and a shared noun can surround the actual subject.
            // One omitted generic word in a longer title is weak evidence.
            return !hits.dropFirst().contains(true) || hits.filter { !$0 }.count >= 2
        }
        if entry.isPrompt {
            guard let start = words.firstIndex(of: "about"), words[..<start].contains(where: { ["asked", "prompt", "request"].contains($0) })
            else { return false }
            var topic = words[(start + 1)...].prefix { !plain.contains($0) && !["now", "again", "¶"].contains($0) }
            // “Moving settings to SQLite” can be “Migrate settings to SQLite”.
            // Only discount the action when the destination also matches.
            if topic.count > 1, topic.first?.hasSuffix("ing") == true, topic.endIndex + 1 < words.count,
               ["to", "with"].contains(words[topic.endIndex]) {
                let destination = words[topic.endIndex + 1]
                if destination.count > 2, !plain.contains(destination), source.contains(stem(destination)) {
                    topic = topic.dropFirst()
                }
            }
            return partial(topic)
        }
        for i in words.indices where i > 0 && sorts.contains(words[i]) {
            let prefix = words[..<i].suffix(6)
            guard let start = prefix.lastIndex(where: { ["the", "that"].contains($0) }) else { continue }
            let phrase = words[(start + 1)..<i]
            if Set(phrase).isDisjoint(with: relation.union(["of", "in", "at", "by", "about", "or", "i", "a", "is", "¶"])), partial(phrase) { return true }
        }
        return false
    }
    // Keep an explicit byline and the subject of a named recent page binding even if a different
    // candidate wins on timing or model score. A mention in the body of a post is not a byline.
    struct Description {
        var winner: Reference?
        var twitter = false
        static func status(_ e: Entry) -> Bool {
            ["x.com", "twitter.com"].contains(e.site) && e.url.contains("/status/")
        }
        var postAuthors = Set<String>(), postTopic = Set<String>(), pageTopic = Set<String>()
        // Even a paraphrase needs evidence for both halves of “cache is broken” or “cache and latency”.
        var postParts = [Set<String>]()
        func coversParts(_ e: Entry) -> Bool {
            guard !postParts.isEmpty else { return true }
            let words = said(e)
            return postParts.allSatisfy { part in part.contains { stands($0, in: words) } }
        }
        // Only "that tweet", with nothing that says which: the last one he saw.
        var bare = false
        // "That tweet where she says ...": something says which, in words no rule can read. Only the model can tell.
        var unread = false
        // The winner rests on one word beside its sort: only trusted when everything he saw was looked at.
        var thin = false
        // It rests on that, or on a word much used for his own work ("the pr by piotr"): the model has to find it likely too,
        // or nothing is named. Less so when he says he saw it or whose it is.
        var modest = false, vouched = false
        // "The tweet from a woman who ...": he says whose it is in words that name nobody, and nothing it is about.
        var loose = false
        // Two or three posts his words fit equally well.
        var tied = [Reference]()
        // Other sorts of page the draft refers to as well: "reply to that tweet with the kubernetes article".
        var others = [SourceHint.Mention]()
        // How much of what he says it is about stands in it: 1 is every word, or that he says nothing about it.
        func told(_ e: Entry) -> Double {
            guard !postTopic.isEmpty else { return 1 }
            let says = said(e)
            return Double(postTopic.filter { stands($0, in: says) }.count) / Double(postTopic.count)
        }
        func wrote(_ e: Entry) -> Bool {
            let by = authors(e)
            return postAuthors.contains { name in by.contains { close(name, $0) } }
        }
        func conflicts(_ e: Entry) -> Bool {
            if twitter, ["page", "post"].contains(e.kind) {
                if !Self.status(e) { return others.isEmpty || SourceHint.excludes(others, e) }
                // "The tweet about dashboards being emails": most of what he recalls is in the post, seldom every word.
                if told(e) < 0.5 { return true }
            }
            if !postAuthors.isEmpty, e.kind == "post" || Self.status(e) {
                if !wrote(e) { return true }
                return told(e) == 0
            }
            return !pageTopic.isEmpty && ["page", "post"].contains(e.kind)
                && pageTopic.intersection(said(e).stems).count < min(2, pageTopic.count)
        }
    }
    // One item the draft describes by author, topic or recency without "this" or "that" pointing at it ("look at rob post,
    // his latest post, the yeti post"; "Hugo's email about the tariff codes"; "the last email from NORTHWIND";
    // "I saw a post from rob about yeti"). Words beside the kind word must be in the item's title or text: two of them,
    // or one with an author or a recency word. A tie stays quiet unless he asks for the latest. Work on his own
    // thing names nothing: "write a post", "write the launch post", "fix the customs code page", "the demo video needs
    // captions", "our pricing page", "the post office". "his latest" counts only after a person: a capitalised name, an
    // @handle, or an author of one of the items ("rob" of "rob on X: …").
    static func described(_ draft: String, among refs: [Reference]) -> Reference? {
        description(draft, among: refs).winner
    }
    static func description(_ draft: String, among refs: [Reference]) -> Description {
        var result = Description()
        // "¶" ends a clause, so "that tweet about agents, apply it here" is not about "apply". "@mara_vance" is one name.
        let plainly = untimed(draft)
        let ts = SourceHint.words(!plainly.contains("@") ? plainly : plainly.replacingOccurrences(of: #"(?<=@\w{0,15})_"#, with: "", options: .regularExpression))
        result.pageTopic = pageSubject(ts)
        // After the noun: "i saw", "die ik las", "on x". What it is about can follow.
        let platform: Set<String> = ["twitter", "x"], beside: Set<String> = ["on", "op", "from", "van"]
        func past(_ start: Int) -> Int {
            var k = start
            while k < ts.count, k < start + 7 {
                if beside.contains(ts[k]), k + 1 < ts.count, platform.contains(ts[k + 1]) { k += 2 }
                else if seen.contains(ts[k]) { k += 1 } else { break }
            }
            return k
        }
        // "From the guy who writes about caching", "where she talks about caching": the subject further on in the same clause.
        func subject(_ start: Int) -> Int? {
            for k in start..<min(ts.count, start + 6) {
                if follows.contains(ts[k]), k > start || !["say", "says", "said", "zegt", "zei"].contains(ts[k]) { return nil }
                if ["about", "over"].contains(ts[k]) { return k }
            }
            return nil
        }
        // "Reply to that tweet with the kubernetes article": the words after "with" are another thing, not what the tweet says.
        func another(_ k: Int) -> Bool {
            !["about", "over", "from", "by", "van"].contains(ts[k])
                && ts[(k + 1)..<min(ts.count, k + 6)].prefix { $0 != "¶" && !follows.contains($0) }.contains(where: sorts.contains)
        }
        let tails: Set<String> = ["from", "by", "van", "of", "with", "about", "over", "met", "on", "op"]
        let mine: Set<String> = ["our", "my", "your", "ons", "onze", "mijn", "we"]
        let articles: Set<String> = ["the", "a", "an", "de", "het", "een", "this", "that", "these", "those", "die", "dat", "deze"]
        let candidates = refs.filter { !$0.entry.rejected && $0.entry.validLocation }
        let writers = Set(candidates.flatMap { authors($0.entry) }).subtracting(plain)
        let people = capitalised(draft).union(writers).subtracting(plain)
        // A negation that governs the phrase: "don't use rob's post", "not the yeti post", "niet de", "geen". Not "no, use…",
        // "don't forget rob's post", "rob won", "regulation No 952/2013".
        func negated(_ lead: Int) -> Bool {
            guard lead >= 0, lead < ts.count else { return false }
            let w = ts[lead]
            if ["not", "niet", "geen", "nooit", "never", "without", "zonder"].contains(w) { return true }
            // "no yeti posts from rob"; not "regulation No 952/2013". "No, use…" never reaches here: "no" is not the phrase's lead.
            if w == "no" { return !(lead + 1 < ts.count && ts[lead + 1].first?.isNumber == true) }
            // "instead of rob's post", "rather than", "except", "skip", "avoid", "in plaats van", "behalve": not this one.
            if ["except", "skip", "avoid", "behalve", "excluding"].contains(w) { return true }
            if lead > 0, w == "of" && ts[lead - 1] == "instead" || w == "than" && ts[lead - 1] == "rather" { return true }
            if lead > 1, w == "van", ts[lead - 1] == "plaats", ts[lead - 2] == "in" { return true }
            guard !["forget", "miss", "vergeet"].contains(w), lead > 0 else { return false }
            let before = ts[lead - 1]
            return ["not", "never", "niet", "nooit"].contains(before)
                || before == "t" && lead > 1 && ["don", "doesn", "didn", "won", "can", "shouldn", "wouldn"].contains(ts[lead - 2])
        }
        var kinds = Set<String>(), words = Set<String>(), topic = Set<String>(), author = false, recent = false, tweets = [Int]()
        var limits = [SourceHint.Noun](), any = false, known = [SourceHint.Noun](), kindred = [SourceHint.Noun]()
        // "Make the article about the cable into a tweet": the verb is about the tweet, the article is his source.
        let making = ts.indices.contains { ["tweet", "post", "thread"].contains(ts[$0]) && output(ts, $0) }
        for i in ts.indices {
            let phrase = ts[i] == "request" && i > 0 ? ts[i - 1] + " request" : ts[i]
            let sort = sorted.contains(ts[i]) ? SourceHint.noun(phrase) : nil
            guard let kind = named[ts[i]] ?? sort.map({ _ in ["page"] }), !fresh(ts, i), !output(ts, i) else { continue }
            if posting(ts, i) { continue }
            // "the demo video needs captions": his own thing.
            if i + 1 < ts.count, ["needs", "need", "should", "must", "moet"].contains(ts[i + 1]) { continue }
            // `near`: what the phrase says about the item; `whose`: who wrote or sent it ("rob's", "from NORTHWIND", "rob posted").
            var near = Set<String>(), whose = Set<String>(), latest = false, own = false, possessive = false, j = ts[i] == "request" ? i - 2 : i - 1
            while j >= 0, i - j <= 5 {
                let w = ts[j]
                if w == "¶" { break }
                // "rob's", never "let's", "it's", "that's".
                if w == "s", j > 0 {
                    if !plain.contains(ts[j - 1]), !asking.contains(ts[j - 1]), !["let", "it", "that", "there", "here", "what", "who", "where", "how"].contains(ts[j - 1]) {
                        whose.insert(ts[j - 1]); possessive = true
                    }
                    break
                }
                if ["latest", "last", "recent", "newest", "laatste", "nieuwste"].contains(w) { latest = true } else if w != "most" {
                    if mine.contains(w) { own = true; break }
                    if plain.contains(w) || asking.contains(w) || w == "did" || w == "does" { break }
                    near.insert(w)
                }
                j -= 1
            }
            if own { continue }
            // The word that opens the phrase: "fix the … page" is work on his own; "rob posted a video" names the author.
            let at = possessive ? j - 2 : j >= 0 && articles.contains(ts[j]) ? j - 1 : j
            if negated(at) || negated(j) { continue }
            let next = past(i + 1), saw = ts[(i + 1)..<max(next, i + 1)].contains { Judge.seeing.contains($0) || ["zag", "las", "keek", "bekeek"].contains($0) }
            // "Add the tweet i saw to the readme" is about one he saw all the same.
            if at >= 0, work.contains(ts[at]), !saw, !(making && ["make", "maak"].contains(ts[at])), !(sort != nil && possessive) { continue }
            if at > 0, ["posted", "shared", "sent", "wrote", "tweeted"].contains(ts[at]), !plain.contains(ts[at - 1]) { whose.insert(ts[at - 1]) }
            // "The x post", "that post on x", "that thread i saw on twitter"; not "that post about why x beats y".
            let tweet = ts[i] == "tweet" || ["post", "thread"].contains(ts[i]) && (i > 0 && platform.contains(ts[i - 1])
                || (i + 1..<min(ts.count, i + 7)).contains { ts[$0] == "twitter" || ts[$0] == "x" && beside.contains(ts[$0 - 1]) })
            var k = next < ts.count && !tails.contains(ts[next]) && ts[next] != "¶" ? subject(next) ?? next : next
            if k < ts.count, tails.contains(ts[k]), !(tweet && another(k)) {
                var from = ["from", "by", "van"].contains(ts[k])
                k += 1
                // "About how people hire", "about why the cache ...": what follows is still the subject.
                func open() { let end = min(ts.count, k + 3); while k < end, opening.contains(ts[k]) { k += 1 } }
                if !from { open() }
                let limit = k + 6
                var previous = Set<String>()
                func finishPart() {
                    let part = near.subtracting(previous).filter(says)
                    if !part.isEmpty { result.postParts.append(Set(part.map(stem))) }
                    previous = near
                }
                while k < min(ts.count, previous.isEmpty ? limit : limit + 6), ts[k] != "¶", !handing.contains(ts[k]) {
                    if tweet, !near.isEmpty, ["is", "was", "are", "were", "being", "and"].contains(ts[k]) {
                        if ts[k] == "and" {
                            guard k + 1 < ts.count, !SourceHint.actions.contains(ts[k + 1]), !work.contains(ts[k + 1]),
                                  !asking.contains(ts[k + 1]), !another(k) else { break }
                        }
                        k += 1
                        if ts[k...].starts(with: ["a", "bit", "of"]) { k += 3 }
                        if k < ts.count, determiners.contains(ts[k]) { k += 1 }
                        guard k < ts.count, !plain.contains(ts[k]), says(ts[k]) else { break }
                        finishPart()
                        near.insert(ts[k])
                    } else if from && (anyone.contains(ts[k]) || ["a", "an", "een", "some"].contains(ts[k])) || k > 0 && whose.contains(ts[k - 1]) && anyone.contains(ts[k]) {
                        // "From someone", "from the vercel team": no name, and nothing it says.
                        if anyone.contains(ts[k]) { from = false }
                    } else if !plain.contains(ts[k]) {
                        // The first word after "from", "by" or "van" is who, with a last name after it; what follows is about the item.
                        if from || k > 0 && whose.contains(ts[k - 1]) && writers.contains(ts[k]) { whose.insert(ts[k]); from = false } else { near.insert(ts[k]) }
                    } else if ["from", "by", "van"].contains(ts[k]), k + 1 < ts.count, writers.contains(ts[k + 1]) {
                        from = true  // "about yeti from rob", never "from react to vue"
                    } else if !tails.contains(ts[k]) && !["the", "de", "het", "new"].contains(ts[k]) {
                        guard near.isEmpty, let on = subject(k) else { break }
                        k = on + 1; from = false; open()
                        continue
                    }
                    k += 1
                }
                if !previous.isEmpty { finishPart() }
            } else if k + 1 < ts.count, !plain.contains(ts[k]), !tails.contains(ts[k]), ts[k] != "¶", ["posted", "sent", "shared", "wrote"].contains(ts[k + 1]) {
                whose.insert(ts[k])
            }
            // "his latest post": a person named earlier in the draft.
            if near.isEmpty, whose.isEmpty,
                latest || ts[max(0, i - 3)..<i].contains(where: { ["his", "her", "their", "zijn", "haar", "hun"].contains($0) }) {
                whose = Set(ts.prefix(i)).intersection(people)
            }
            if tweet {
                result.twitter = true; tweets.append(i)
                result.loose = whose.isEmpty && near.filter(says).isEmpty && next < ts.count && ["from", "by", "van"].contains(ts[next])
                near.subtract(platform); whose.subtract(platform)
                near = near.filter(says)
                result.postTopic.formUnion(near.map(stem))
                let that = latest || j >= 0 && ["the", "that", "this", "de", "die", "deze"].contains(ts[j])
                if near.isEmpty, whose.isEmpty {
                    if next == ts.count || follows.contains(ts[next]) || another(next) { result.bare = that } else { result.unread = that }
                }
            }
            // Two letters say enough about a post ("ai"), not about a page: "uk" stands on every page of gov.uk.
            near = near.filter { tweet ? says($0) : $0.count > 2 }; whose = whose.filter { $0.count > 2 }
            guard !near.isEmpty || !whose.isEmpty else { continue }
            if sort != nil, whose.isEmpty, !saw { continue }
            result.vouched = result.vouched || saw || !whose.isEmpty
            if kind.contains("post"), !whose.isEmpty {
                result.postAuthors.formUnion(whose); result.postTopic.formUnion(near.map(stem))
            }
            if kind == ["page"], near.count >= 2 || !near.isDisjoint(with: people),
                i + 1 < ts.count, ts[i + 1] == "i", ts.dropFirst(i + 2).prefix(3).contains("just") {
                result.pageTopic.formUnion(near.map(stem))
            }
            kinds.formUnion(kind); words.formUnion(near.map(stem)); topic.formUnion(near.map(stem)); words.formUnion(whose.map(stem))
            author = author || !whose.isEmpty; recent = recent || latest
            if let sort { limits.append(sort) } else { any = true }
            if let sort = sort ?? SourceHint.noun(ts[i]) { kindred.append(sort) }
            // "The ferry article i read": one word is enough beside a sort, when he says he saw it.
            if !tweet, near.count == 1, whose.isEmpty, saw, let sort = sort ?? SourceHint.noun(ts[i]), !sort.weak { known.append(sort) }
        }
        if result.twitter { result.others = SourceHint.mentions(ts).filter { m in !m.noun.x && !tweets.contains { (m.start..<m.end).contains($0) } } }
        guard !words.isEmpty else { return result }
        // "rob's yeti post" is never rob's other post: when the phrase says what the item is about, it must say that.
        // On X one shared word is not enough to be the one: every word of the subject has to be in the post.
        func tells(_ e: Entry) -> Bool {
            !result.twitter || result.told(e) == 1
        }
        var thin = Set<String>()
        let scored = candidates.filter { r in any || limits.contains { $0.fits(r.entry) } }.filter { tells($0.entry) && (kinds.contains($0.entry.kind) || result.twitter && Description.status($0.entry)) && !result.conflicts($0.entry) }.map { r -> (Reference, Int) in
            // "The wired article", "the supabase page": whose it is, as a name would say.
            let home = r.entry.kind == "page" && (kindred.isEmpty || kindred.contains { $0.fits(r.entry) }) ? owner(r.entry) : []
            let says = said(r.entry)
            func told(_ w: String) -> Bool { says.stems.contains(w) || home.contains(w) || result.twitter && stands(w, in: says) }
            guard topic.isEmpty || topic.contains(where: told) else { return (r, 0) }
            let n = words.filter(told).count
            if n == 1, words.count == 1, !words.isDisjoint(with: home) { thin.insert(r.destination); result.vouched = true; return (r, 2) }
            if n == 1, words.count == 1, known.contains(where: { $0.fits(r.entry) }), !Set(tokens(r.entry.title)).isDisjoint(with: tokens(draft).filter { words.contains(stem($0)) }) {
                thin.insert(r.destination)
                return (r, 2)
            }
            return (r, n)
        }.filter { $0.1 >= 2 || $0.1 == 1 && (author || recent || result.twitter) }
        guard let top = scored.map(\.1).max() else { return result }
        let tied = scored.filter { $0.1 == top }.map(\.0)
        result.modest = !limits.isEmpty
        if tied.count == 1 {
            result.winner = tied[0]; result.thin = thin.contains(tied[0].destination); result.modest = result.modest || result.thin
            return result
        }
        guard recent else {
            if result.twitter, tied.count <= 3 { result.tied = tied }
            return result
        }
        // The latest posted: X status ids are time-ordered; otherwise when he saw it.
        func posted(_ r: Reference) -> Int64 {
            r.entry.url.components(separatedBy: "/status/").dropFirst().first.flatMap { Int64($0.prefix { $0.isNumber }) } ?? 0
        }
        let latest = tied.allSatisfy { posted($0) > 0 } ? tied.max { posted($0) < posted($1) } : tied.max { $0.entry.at < $1.entry.at }
        if let latest, tied.filter({ posted($0) == posted(latest) && $0.entry.at == latest.entry.at }).count == 1 { result.winner = latest }
        return result
    }
    // Between the noun and what it is about: "i just saw", "die ik gisteren las", "i found".
    private static let seen: Set<String> = Judge.seeing.union([
        "found", "liked", "bookmarked", "starred", "i", "ik", "we", "ve", "d", "was", "had", "have", "heb", "just", "net", "zonet", "al", "that", "which", "die", "dat", "at", "zag", "las", "keek", "bekeek", "gezien", "gelezen",
    ])
    // Nobody in particular: no author, and no word that stands in what they wrote.
    private static let anyone: Set<String> = [
        "someone", "somebody", "anyone", "people", "person", "guy", "man", "woman", "girl", "dude", "team", "account", "iemand", "mensen", "vent", "kerel", "vrouw",
    ]
    private static let opening: Set<String> = ["how", "why", "what", "when", "where", "that", "the", "a", "an", "my", "our", "hoe", "waarom", "wat", "dat", "de", "het", "een", "people", "mensen"]
    // After a bare "that tweet": it ends there, or says what to do with it. Not "that tweet where she explains ...".
    private static let follows: Set<String> = [
        "¶", "in", "to", "for", "as", "and", "then", "say", "says", "said", "into", "onto", "here", "again", "please", "en", "als", "naar", "voor", "hier", "zegt", "zei", "erbij", "toe", "aan", "samen", "eens", "even", "is", "was",
    ]
    // Dutch puts the end of the verb after the noun: "pak de tweet van rob erbij", "voeg hem toe aan".
    private static let handing: Set<String> = ["erbij", "toe", "aan", "bij", "op", "om", "uit", "samen", "eens", "even"]
    // A word that can stand in what the item says: two letters are enough for "ai", not for what "i've" leaves.
    private static func says(_ w: String) -> Bool {
        w.count > 2 || w.count == 2 && w.allSatisfy(\.isLetter) && !["ve", "ll", "re", "im", "ok", "vs", "id", "am", "if", "do", "go", "er", "al", "te", "om", "of", "bv"].contains(w)
    }
    // The words of the draft that an item shares (what decided `described` for it), for a wider read of the history.
    static func deciding(_ draft: String, _ e: Entry) -> [String] {
        let own = Set(about(e) + (e.kind == "page" ? owner(e) : []))
        var seen = Set<String>()
        return tokens(draft).filter { $0.count > 2 && !plain.contains($0) && named[$0] == nil && own.contains($0) && seen.insert($0).inserted }
    }
    // "Rob", "@robquill" in the draft. A capital after a line break, ".", "!", "?", ":" or "-" only starts a sentence.
    private static func capitalised(_ draft: String) -> Set<String> {
        var out = Set<String>(), before: Character = "."
        var word = ""
        for c in draft + " " {
            if c.isLetter || c.isNumber || c == "@" || c == "_" { word.append(c); continue }
            if let first = word.first {
                if first == "@" { out.insert(String(word.dropFirst()).lowercased()) }
                else if first.isUppercase, !".!?:-\n\r\"“(".contains(before) { out.insert(word.lowercased()) }
                before = word.last!
                word = ""
            }
            if !c.isWhitespace || c.isNewline { before = c }
        }
        return out
    }
    // Every word he types asks again about the same posts, each with up to 7,800 characters of text: split them once.
    private static let guardian = NSLock()
    // `head`: its title and the start of its text, where the post itself stands. Only there a slip or another form counts:
    // below it are the answers of others, and comparing every word of those took 70 ms for each word he typed.
    private typealias Said = (stems: Set<String>, roots: Set<String>, head: Set<String>)
    nonisolated(unsafe) private static var split = [String: Said]()
    private static func said(_ e: Entry) -> Said {
        let key = "\(e.id)|\(e.url)|\(e.title)|\(e.text.utf8.count)|\(e.text.hashValue)"
        if let hit = guardian.withLock({ split[key] }) { return hit }
        let all = about(e).map(stem), stems = Set(all), title = tokens(e.title).count
        let found: Said = (stems, Set(stems.map(root)), Set(all.prefix(title + 60) + all.suffix(1)))
        guardian.withLock {
            if split.count > 256 { split.removeAll() }
            split[key] = found
        }
        return found
    }
    // He forgot or cleared something: nothing of it stays here either.
    static func forget() { guardian.withLock { split.removeAll() } }
    private static func stands(_ w: String, in said: Said) -> Bool {
        said.stems.contains(w) || said.roots.contains(root(w)) || said.head.contains { close(w, $0) || akin(w, $0) }
    }
    // What an item says, and for an X post its author's handle ("@robquill's latest post").
    private static func about(_ e: Entry) -> [String] {
        var words = tokens(e.title + " " + e.text)
        if e.site == "x.com" || e.site == "twitter.com", let handle = URL(string: e.url)?.pathComponents.dropFirst().first,
            !["i", "home", "search", "explore"].contains(handle) {
            words.append(handle.lowercased())
        }
        return words
    }
    // Who wrote an X post, from the status URL or the byline before the post text.
    private static func authors(_ e: Entry) -> [String] {
        guard ["post", "page"].contains(e.kind), e.site == "x.com" || e.site == "twitter.com" else { return [] }
        var names = [String]()
        if let path = URL(string: e.url)?.pathComponents, path.count >= 4, path[2] == "status", path[1] != "i" {
            let handle = path[1].lowercased()
            names += [handle, handle.replacingOccurrences(of: "_", with: "")] + handle.split(separator: "_").map(String.init).filter { $0.count > 2 }
        }
        let head = e.title.components(separatedBy: " on X").first ?? ""
        if head.count < e.title.count || head.hasSuffix(") / X") && head.contains(" (@") {
            names += tokens(head.components(separatedBy: " (@").first ?? head).filter { !plain.contains($0) }
        }
        return names
    }
    // The draft points at something on screen rather than naming a topic.
    static func pointsAtScreen(_ prompt: String) -> Bool {
        let words = Set(tokens(unclause(prompt)))
        return !words.isDisjoint(with: deictics)
            || words.contains("just") && !words.isDisjoint(with: ["saw", "seen", "viewed", "visited", "opened", "read", "looked"])
    }
    // “This page and the Stripe pricing page” asks for both. “This page about Stripe pricing” asks for one.
    static func asksForBoth(_ ts: [String]) -> Bool {
        // "Put it in the deck" is where it goes.
        let sources = ts.indices.filter { i in
            named[ts[i]].map { !$0.isDisjoint(with: ["page", "post"]) } ?? false && Set(ts[max(0, i - 3)..<i]).isDisjoint(with: ["in", "into", "onto", "naar"])
        }
        guard let a = sources.first, let b = sources.last, a < b else { return false }
        return ts[(a + 1)..<b].contains { ["and", "plus", "with", "like", "alongside", "en", "met", "zoals"].contains($0) }
    }
    private static let comparisonVerbs: Set<String> = ["move", "look", "feel", "behave", "work", "animate"]
    private static let ignored: Set<String> = [
        "the", "on", "one", "of", "by", "for", "to", "is", "and", "like", "but", "me", "it", "a", "can", "i", "you", "we", "just", "use",
        "this", "that", "these", "those", "here", "there", "next", "instead",
    ]
    // A code sample supplies its own referent. Look for independent visual
    // instructions around it and always keep the caller's original draft.
    // "this.items" is code; "use it for this." ends a sentence.
    static func contextQuery(_ prompt: String) -> String {
        guard !prompt.utf8.contains(0), recall_declines_context(prompt) == 0 else { return "" }
        guard
            prompt.contains("`") || prompt.range(of: #"this\.[A-Za-z_$]"#, options: .regularExpression) != nil
                || prompt.contains("this[") || prompt.contains("this?.")
                || prompt.contains("this ==") || prompt.contains("this::")
        else { return prompt }
        let tick = Character("`")
        let outside = prompt.split(separator: tick, omittingEmptySubsequences: false).enumerated()
            .compactMap { $0.offset.isMultiple(of: 2) ? String($0.element) : nil }.joined(separator: " ")
            .replacingOccurrences(of: #"(?i)\bthis\s*(?:\?\.|\.[A-Z_]|\[|===?|::)"#, with: " ", options: .regularExpression)
        let terms = Set(tokens(outside))
        if terms.isDisjoint(with: uiWords) && terms.isDisjoint(with: visualWords)
            && terms.isDisjoint(with: ["page", "link", "tab", "selection", "email", "prompt", "earlier", "yesterday", "previous", "message"])
        {
            return ""
        }
        return outside
    }
    private static func slots(_ prompt: String, _ timed: [SpokenWord], _ start: Int64) -> [Slot] {
        let ts = tokens(unclause(contextQuery(prompt))).map(spelled)
        let all = Set(ts)
        // Historical cues belong to the time-filtered index, never a current pointer. "A moment ago" also keeps a
        // pointing word such as "link it here" from naming a target: the model reads the screen of the last minutes.
        if !all.isDisjoint(with: ["ago", "yesterday", "earlier", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"])
            || ts.indices.contains(where: {
                $0 + 1 < ts.count && (ts[$0] == "last" && ["week", "month", "night"].contains(ts[$0 + 1])
                    || ts[$0] == "this" && ["morning", "afternoon", "evening", "week"].contains(ts[$0 + 1]))
            })
        {
            return []
        }
        let marks = timed.flatMap { w in tokens(w.word).map { ($0, start + Int64((w.start + w.end) * 500)) } }
        let witnessed = !all.isDisjoint(with: deictics) || !all.isDisjoint(with: ["saw", "seen", "viewed", "actually", "instead"])
        let named = witnessed && all.isDisjoint(with: ["rate", "rates", "smtp", "email", "mail", "delivery"])
            ? all.intersection(styles) : []
        let visuals = visualWords.union(named)
        var mark = 0, output = [Slot](), correction = false
        func add(_ i: Int, implicit: Bool = false) {
            var j = i + 1
            while j < ts.count && j < i + 5 && !deictics.contains(ts[j]) && !relation.contains(ts[j]) { j += 1 }
            let modifier = named.contains(ts[i]) && i > 0 && ["single", "double", "triple"].contains(ts[i - 1])
            var label = Array(ts[(modifier ? i - 1 : i)..<j])
            if label.count > 1, label.last == "please" { label.removeLast() }
            if j < ts.count, ts[j] == "like", label.count > 1, let verb = label.last, comparisonVerbs.contains(verb) {
                label.removeLast()
            }
            if ["here", "there"].contains(ts[i]), i >= 2, ["from", "in", "over"].contains(ts[i - 1]) {
                label = [ts[i - 2], ts[i - 1], ts[i]]
            }
            let words = label.filter { !ignored.contains($0) }
            let keys = Set(words)
            var time: Int64?
            if let idx = marks.indices.dropFirst(mark).first(where: { marks[$0].0 == ts[i] }) {
                mark = idx + 1; time = marks[idx].1
            }
            if implicit && output.last?.keys == words { return }
            output.append(
                Slot(
                    phrase: label.joined(separator: " "), keys: words, time: time, correction: correction, implicit: implicit,
                    visual: !keys.isDisjoint(with: visuals), ui: !keys.isDisjoint(with: uiWords),
                    email: !keys.isDisjoint(with: ["email", "mail", "message"])))
            correction = false
        }
        for i in ts.indices {
            if ts[i] == "actually" || ts[i] == "rather" { correction = true; continue }
            if deictics.contains(ts[i]) {
                add(i)
            } else if ts[i] == "one" && correction {
                add(i)
            } else if (visuals.contains(ts[i]) || uiWords.contains(ts[i])),
                (i == 0 || !deictics.contains(ts[i - 1])),
                !output.contains(where: { $0.keys.contains(ts[i]) }),
                !all.isDisjoint(with: ["use", "apply", "copy", "like", "match", "put", "bring", "transfer", "adapt", "reuse", "move", "add"]),
                (!all.isDisjoint(with: visuals) || !output.isEmpty)
            {
                add(i, implicit: true)
            }
        }
        return Array(output.prefix(6))
    }

    // The words a draft points with ("that animation"), as the cue shows them; empty when it points at nothing.
    static func pointed(_ prompt: String) -> String {
        let cues = slots(prompt, [], 0)
        return (cues.first { !$0.implicit } ?? cues.first)?.phrase ?? ""
    }

    // “I just had open”, “I was just on”: only a verb belonging to the viewer.
    static func justViewed(_ query: [String], _ verbs: Set<String>) -> Bool {
        query.indices.contains { i in
            verbs.contains(query[i]) && (2...3).contains { n in
                i >= n && query[i - n] == "i" && query[(i - n + 1)..<i].contains("just")
                    && query[(i - n + 1)..<i].allSatisfy { ["was", "had", "have", "just"].contains($0) }
            }
        }
    }

    // “The page I just viewed about tides” is narrower than “the page
    // I just viewed”. The subject belongs to the page, not another object.
    private static let viewed: Set<String> = ["open", "on", "reading", "looking", "read", "saw", "viewed", "visited", "opened"]
    private static func pageSubject(_ words: [String]) -> Set<String> {
        let pages: Set<String> = ["page", "tab", "link", "website"]
        for i in words.indices where i > 0 && ["about", "regarding", "called", "named"].contains(words[i]) {
            let lead = words[..<i].suffix(7)
            let previous = words[i - 1]
            let viewing = viewed.contains(previous) || previous == "at" && ["looking", "looked"].contains(lead.dropLast().last ?? "")
            let direct = pages.contains(previous) && lead.dropLast().last == "this"
            guard direct || viewing && lead.contains("just") && lead.contains("i")
                && (lead.contains(where: pages.contains) || lead.contains("what")) else { continue }
            let topic = words[(i + 1)...].drop(while: { ["the", "a", "an"].contains($0) }).prefix { !plain.contains($0) && $0 != "¶" }
            return Set(topic.prefix(5).map(stem))
        }
        return []
    }

    static func resolve(_ prompt: String, timed: [SpokenWord] = [], start: Int64, trail: [Target], now: Int64) -> [Reference] {
        let cues = slots(prompt, timed, start)
        let points = trail.filter { !$0.agent && !$0.entry.conversation && $0.end >= start - Trail.window && $0.start <= now + 200 && !$0.entry.rejected }
            .sorted { $0.start < $1.start }
        let query = tokens(contextQuery(prompt)).map(spelled)
        guard !query.isEmpty else { return [] }
        // A direct request for the most recent tab names a visit, not a topic.
        // Do not substitute an earlier page if the last visit is private.
        // So does a bare "this page", "the tab I was just on", "the page I just had open", "what I was just reading"
        // or "what's on my screen". A reference that names content ("the landing page of that stats tool I just had
        // open") is left to the model.
        let words = Set(query)
        func at(_ i: Int, _ s: Set<String>) -> Bool { query.indices.contains(i) && s.contains(query[i]) }
        let thisPage = query.indices.contains { at($0, ["this"]) && at($0 + 1, ["page", "tab"]) }
        let thePage = query.indices.contains { at($0, ["the"]) && at($0 + 1, ["page", "tab"]) && at($0 + 2, ["i"]) }
            && justViewed(query, viewed)
        let theLink = query.indices.contains { at($0, ["the"]) && at($0 + 1, ["website", "link"]) && at($0 + 2, ["i"]) }
            && justViewed(query, ["looking", "read", "saw", "viewed", "visited", "opened"])
        let reading = query.indices.contains { at($0, ["what"]) && at($0 + 1, ["i"]) } && justViewed(query, ["reading", "looking", "read"])
        let onScreen = query.indices.contains {
            at($0, ["what"]) && at($0 + 1, ["s", "is"]) && at($0 + 2, ["on"]) && at($0 + 3, ["my"]) && at($0 + 4, ["screen"])
        }
        // A trailing subject still has to match. Recency alone cannot turn
        // “the page I just read about X” into a reference to a different topic.
        let qualified = !pageSubject(query).isEmpty
        if !qualified && (thisPage || thePage || theLink || reading || onScreen) {
            let request = !words.isDisjoint(with: ["use", "reference", "summarize", "attach", "include", "show", "share", "link"])
                || thePage && words.contains("add")
            if request, words.isDisjoint(with: uiWords), words.isDisjoint(with: visualWords),
                words.isDisjoint(with: ["yesterday", "week", "not", "except", "avoid", "don't", "never", "previous", "instead"])
            {
                guard let last = points.last(where: { $0.type == .glance && !$0.entry.url.isEmpty }),
                    ["page", "post"].contains(last.entry.kind), !last.entry.personal,
                    last.entry.source == "screen"
                else { return [] }
                let certain = last.duration >= 250 && now - last.end <= 60_000
                var match = Reference(
                    entry: last.entry, label: query.contains("tab") ? "tab" : "page",
                    reason: certain ? "Last page you viewed · " + Reference.ago(now - last.end) : "Check tab", selected: certain)
                match.uncertain = !certain; match.pointed = true
                match.rank = certain ? 98 : 35
                match.alternatives = Array(
                    points.reversed().filter {
                        $0.type == .glance && !$0.entry.personal && ["post", "page"].contains($0.entry.kind) && !$0.entry.url.isEmpty
                    }.prefix(4))
                return [match]
            }
        }
        guard !cues.isEmpty else { return [] }
        let meaningful = points.filter { $0.type != .glance || $0.isPost || $0.duration > 180 || !$0.entry.url.isEmpty }
        let candidates = meaningful.isEmpty ? points : meaningful
        let reverse = query.indices.contains { i in
            guard ["this", "these"].contains(query[i]) else { return false }
            let after = query.dropFirst(i + 1).prefix(5)
            guard let like = after.firstIndex(of: "like"), like + 1 < after.endIndex else { return false }
            return ["that", "those"].contains(query[like + 1]) && after[..<like].allSatisfy { !deictics.contains($0) }
        }
        let roleCount = cues.filter { !$0.correction }.count
        let backtrack = query.contains("previous") || query.contains("prior")
        // A new sequence of foreground pages after a long break is stronger
        // than last task's near-identical pair. Never resolve a tie between two
        // clips in the same sequence by position, or override word timings.
        var currentRun: Int64?
        if timed.isEmpty, !backtrack, query.contains("just") || roleCount > 1,
            Set(query).isDisjoint(with: ["yesterday", "earlier", "before", "ago", "week", "last", "old"]) {
            var nearest: Int64?
            var newPages = Set<String>()
            for item in candidates.reversed() where item.type == .glance && !item.entry.url.isEmpty {
                // Only a new multi-page sequence can separate two otherwise
                // identical tasks this quickly. Never break ties within it.
                if let nearest, nearest - item.end >= 12_000 || item.beforeHandoff && newPages.count >= max(2, roleCount) {
                    currentRun = nearest
                    break
                }
                if nearest == nil && start - item.end > 15_000 { break }
                if !item.beforeHandoff && item.duration >= 260 { newPages.insert(item.page) }
                nearest = item.start
            }
        }
        // A brief tab cycle is still a candidate, but needn't displace an ordered pair.
        let deliberate = candidates.filter { $0.type != .glance || $0.duration >= 300 }
        let ordered = deliberate.count >= cues.count ? deliberate : candidates
        let specifics: Set<String> = {
            guard let idx = query.firstIndex(where: { ["from", "about", "by"].contains($0) }),
                !Set(query.prefix(idx)).isDisjoint(with: ["tweet", "twitter", "post", "email", "mail", "message"])
            else { return [] }
            return Set(query.dropFirst(idx + 1).prefix(while: { !["on", "to", "apply", "use", "for", "and"].contains($0) }))
                .subtracting(ignored).subtracting([
                    "x", "twitter", "week", "weekend", "today", "morning", "earlier", "yesterday", "last", "recently", "saw",
                ])
        }()
        // "That looks better, now do this": "that" names something nobody saw, so "this" is no second of a pair either.
        func found(_ cue: Slot) -> Bool {
            let keys = cue.keys.filter { !plain.contains($0) }
            return cue.visual || cue.ui || cue.email || candidates.contains { t in !Set(tokens(t.evidence)).isDisjoint(with: keys) }
        }
        let paired = cues.count > 1 && cues.allSatisfy { $0.correction || $0.keys.isEmpty || found($0) }
        var output = [Reference](), used = Set<String>()
        var lastChoice: Target?
        for (index, cue) in cues.enumerated() {
            let previous = output.last
            let previousTarget =
                cue.correction && backtrack
                ? lastChoice.flatMap { choice in
                    candidates.last {
                        $0.start < choice.start && $0.id != choice.id && $0.entry.app == choice.entry.app
                            && (choice.type == .glance ? $0.type == .glance : $0.type != .glance && $0.page == choice.page)
                    }
                } : nil
            // A word timestamp without a contemporaneous target is still a reference to earlier views.
            let anchor = cue.time.flatMap { time in
                candidates.contains { t in t.end >= start && t.end >= time - 950 && t.start <= time + 950 } ? time : nil
            }
            // In “reuse <feature> here”, here usually means the current project.
            // A word aligned to a real target can override that reading.
            if anchor == nil, roleCount == 1, cue.phrase == "here",
                !Set(query).isDisjoint(with: ["implementation", "pattern", "feature", "project", "reuse", "architecture", "template"])
            {
                continue
            }
            let timedAnchor = anchor ?? start
            let style = styles.intersection(cue.keys)
            let count = Set(["single", "double", "triple"]).intersection(cue.keys)
            let rows = candidates.compactMap { t -> (Target, Int, [String], Bool)? in
                if used.contains(t.id) || t.entry.kind == "message" || (t.entry.kind == "mail" && !cue.email) { return nil }
                let evidence = t.evidence
                if (cue.visual || cue.email), !specifics.isEmpty, specifics.isDisjoint(with: Self.tokens(evidence)) { return nil }
                let words = Set(tokens(evidence))
                if cue.visual && !style.isEmpty {
                    guard style.isSubset(of: words), count.isSubset(of: words), !words.isDisjoint(with: motion) || t.type == .clip,
                          words.isDisjoint(with: ["rate", "rates", "smtp"]) else { return nil }
                }
                // "Be" in a title is no match. The word still says that he names something: "that was good" is no bare "that".
                let matches = cue.keys.filter { key in
                    !plain.contains(key) && (words.contains(key) || key.count > 3 && key.hasSuffix("s") && words.contains(String(key.dropLast()))
                        || key.count >= 5 && words.contains { close(key, $0) })
                }
                let hit = matches.count
                let sameCategory =
                    cue.visual && (t.isPost || t.type == .clip || visualWords.contains(where: evidence.contains))
                    || cue.ui && !t.isPost && Self.interface(evidence, for: cue.keys)
                    || cue.email && t.entry.kind == "mail"
                if cue.email && t.entry.kind != "mail" { return nil }
                if cue.ui && t.isPost && !cue.visual { return nil }
                let age = max(0, now - t.end)
                let delta = max(0, max(t.start - timedAnchor, timedAnchor - t.end))
                var score = min(hit, 3) * 35 + (sameCategory ? 32 : 0)
                score += min(Int(t.duration / 85), 12) + (t.type == .click || t.type == .selection ? 13 : 0)
                score += age < 5000 ? 13 : age < 30_000 ? 9 : age < 45_000 ? 4 : 0
                score += min(9, 3 * max(0, points.filter { $0.page == t.page && $0.type == .glance }.count - 1))
                if let currentRun, t.type == .glance, t.end < currentRun { score -= 24 }
                if reverse && anchor == nil && index == 1 && (t.isPost || t.type == .clip) { score += 28 }
                if t.type == .glance && t.duration < 260 { score -= 12 }
                if anchor != nil {
                    if delta > 2300 && !sameCategory && hit == 0 { return nil }
                    score += delta < 175 ? 68 : delta < 460 ? 49 : delta < 950 ? 25 : delta < 1500 ? 9 : 0
                    if t.type != .glance && delta < 460 { score += 15 }
                } else {
                    if !cue.keys.isEmpty && hit == 0 && !sameCategory && !cue.correction && !(t.type != .glance && cues.count >= 2) {
                        return nil
                    }
                    let expected = reverse ? ordered.count - index - 1 : ordered.count - (backtrack ? roleCount : cues.count) + index
                    // Order resolves unnamed "this ... that". It cannot tell two
                    // equally matching named pages apart during a detour.
                    // What he rested on or clicked he points at, whatever he calls it ("keep the spacing from here").
                    if cues.count > 1, !cue.correction, cue.keys.isEmpty && paired || t.type != .glance,
                        ordered.indices.contains(expected), ordered[expected] == t { score += 19 }
                    if t.type == .hover && age > 35_000 { score -= 16 }
                    if cue.keys.isEmpty && cues.count == 1 && t.type == .glance && !cue.correction && age > 10_000 { return nil }
                }
                if cue.correction && backtrack {
                    guard t == previousTarget else { return nil }
                    score += 54
                } else if cue.correction, let prior = previous {
                    guard t.entry.app == prior.entry.app, t.entry.url == prior.entry.url, t.type != .glance else { return nil }
                    let distance = hypot(t.rect.midX - prior.bounds.midX, t.rect.midY - prior.bounds.midY)
                    if query.contains("next") || query.contains("adjacent") {
                        guard distance > 2 && distance < 520, !t.rect.isEmpty, !prior.bounds.isEmpty else { return nil }
                    }
                    if distance > 2 && distance < 520 { score += 28 }
                }
                return (t, score, matches, hit > 0 || sameCategory)
            }.sorted { lhs, rhs in lhs.1 == rhs.1 ? lhs.0.end > rhs.0.end : lhs.1 > rhs.1 }
            var unique = Set<String>()
            let options = rows.filter { unique.insert($0.0.id).inserted }
            guard let (t, score, matched, fits) = options.first, score >= 24 else {
                if cue.correction, let i = output.indices.last {
                    output[i].selected = false; output[i].uncertain = true; output[i].reason = "Choose the corrected target"
                }
                continue
            }
            // A runner-up that shares neither a word nor a kind with the cue, only timing, is no rival.
            let ambiguous =
                options.dropFirst().first.map {
                    (!fits || $0.3)
                        && (score - $0.1 < 10 && $0.0.page != t.page || score - $0.1 < 6 && $0.0.type != .glance && t.type != .glance)
                } ?? false
            // A single untimed glance cannot establish two different sources. An implicit
            // category ("add an effect") or a partially matched name also needs corroboration.
            let subject = Set(cue.keys.prefix { !visualWords.contains($0) && !uiWords.contains($0) })
            // "That new loading animation": "new" is no evidence, and nothing missing either when the page says it.
            let unmet = subject.subtracting(matched).filter { key in !(plain.contains(key) && tokens(t.evidence).contains(key)) }
            let partial = t.type == .glance && anchor == nil && !cue.correction
                && (roleCount > candidates.count || roleCount == 1 && (cue.implicit || !unmet.isEmpty))
            let weak = partial || ambiguous || score < 40 || (t.type == .glance && t.duration < 200 && score < 75)
            if cue.correction && !output.isEmpty { output.removeLast() }
            let last = !points.contains {
                $0.type == .glance && $0.start > t.start && $0.page != t.page && $0.entry.url.isEmpty == t.entry.url.isEmpty
            }
            let spoken = anchor == nil ? nil : Self.tokens(cue.phrase).first
            var ref = Reference(
                entry: t.entry, label: cue.correction ? previous?.label ?? cue.phrase : cue.phrase,
                reason: ambiguous
                    ? "Two close matches"
                    : Reference.why(
                        t, said: matched.first, spoken: spoken, last: last,
                        viewed: points.filter { $0.type == .glance && $0.page == t.page }.reduce(0) { $0 + $1.duration }, now: now),
                selected: !weak)
            ref.id = "target-\(index)-\(t.start)"
            ref.uncertain = weak; ref.pointed = !cue.implicit
            ref.modelOnly = partial && !ambiguous
            ref.bounds = t.rect
            ref.wordTime = cue.time.map { Double($0 - start) / 1000 }
            ref.alternatives = options.prefix(4).map { $0.0 }
            ref.rank = score
            output.append(ref)
            lastChoice = t
            used.insert(t.id)
        }
        return output
    }
}
