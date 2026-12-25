import Foundation

// No source identity, phrase, URL, project, query, screenshot or transcript
// belongs in these records. Slots are local to one displayed suggestion.
struct ReviewEvent: Codable, Equatable {
    enum Channel: String, Codable { case typing, voice, manual, agent, hook, setup }
    enum Client: String, Codable {
        case codex, claude, terminal, editor, other
        init(_ value: String?) {
            switch value?.lowercased() {
            case "codex", "codex cli", "codex-cli", "codex_mcp_client", "codex-mcp-client": self = .codex
            case "claude", "claude code", "claude-code", "claude-ai", "claude_code": self = .claude
            default: self = .other
            }
        }
        var name: String {
            switch self {
            case .codex: return "Codex"
            case .claude: return "Claude"
            case .terminal: return "Terminal"
            case .editor: return "Editor"
            case .other: return "Other"
            }
        }
    }
    enum Action: String, Codable {
        case offer, tab, manual, automatic, attempt, verified, unverified, failed, retry, retryVerified, retryUnverified
        case undo, dismiss, edit, timeout, choose, remove, swap, add, routeAuto, routeManual, routeChoice, noMatch, openReview
        case askClaude, claudeAnswered, claudeTimeout, claudeRefused
        case search, fetch, searchDenied, fetchDenied, save, saveDenied, provided, skipped, alreadyPresent, hookError
        case started, practiced, completed
    }

    // Only the DB assigns seq. A new random episode groups a single draft
    // or an MCP search and its fetches, never a person or thread.
    var seq: Int64?
    var at = Date().ms
    var episode: Int64
    var channel: Channel
    var client: Client
    var action: Action
    var refs = 0
    var slots = 0
    var ms = 0

    static func fresh() -> Int64 { Int64.random(in: 1...9_007_199_254_740_991) }

    var fields: [String: Any] {
        ["event": [
            "at": at, "episode": episode, "channel": channel.rawValue, "client": client.rawValue,
            "action": action.rawValue, "refs": min(64, max(0, refs)), "slots": slots,
            "ms": min(600_000, max(ms, 0)),
        ] as [String: Any]]
    }

    static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let duration = start.duration(to: .now).components
        return Int(duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000)
    }
}

@MainActor struct DraftReview {
    private var episode: Int64?
    private var shown = [String]()
    private var openOffer = false
    private var origin = ReviewEvent.Channel.typing
    private var attempt: ContinuousClock.Instant?

    mutating func begin(_ mode: ReviewEvent.Channel) { self = Self(); origin = mode }

    mutating func observe(
        _ action: ReviewEvent.Action, _ references: [Reference], in model: Workspace, target: InputTarget?,
        count: Int? = nil, elapsed: Int = 0
    ) {
        guard model.prefs.daily_review, !model.prefs.paused, !model.suspended, !model.configuring, model.setup == nil else { return }
        var ms = elapsed
        switch action {
        case .offer:
            guard !references.isEmpty, shown.isEmpty else { return }
            shown = references.prefix(16).map(\.id)
            openOffer = true
        case .edit, .dismiss, .timeout:
            guard openOffer else { return }
            openOffer = false
        case .openReview:
            guard openOffer else { return }
        case .tab, .automatic, .manual:
            openOffer = false
        case .attempt, .retry:
            attempt = .now
        case .verified, .unverified, .retryVerified, .retryUnverified, .failed:
            if let attempt { ms = ReviewEvent.milliseconds(since: attempt) }
            self.attempt = nil
        default: break
        }
        let id = episode ?? ReviewEvent.fresh()
        episode = id
        var client = ReviewEvent.Client(target?.client)
        if client == .other, let target {
            client = ReviewEvent.Client(target.app.name)
            if client == .other { client = target.app.terminal ? .terminal : .editor }
        }
        let slots = shown.enumerated().reduce(0) { bits, item in
            let hit = references.contains { $0.id == item.element && (action != .offer || $0.selected) }
            return hit ? bits | (1 << item.offset) : bits
        }
        let event = ReviewEvent(episode: id, channel: origin, client: client, action: action,
                                refs: count ?? references.count, slots: slots, ms: ms)
        model.memory.enqueueReview(event.fields)
    }
}

struct ReviewDay {
    let date: Date
    let events: [ReviewEvent]
    let groups: [[ReviewEvent]]
    let flagged: [[ReviewEvent]]
    let summary: [String: Int]

    // Build once, off the view's render path. A correction is a useful
    // review candidate, not proof the first suggestion was wrong.
    init(date: Date, events: [ReviewEvent]) {
        self.date = date
        self.events = events
        groups = Dictionary(grouping: events, by: \.episode).values.sorted { ($0.last?.seq ?? 0) > ($1.last?.seq ?? 0) }
        var flagged = [[ReviewEvent]]()
        var result = ["suggestedSources": 0, "emptySearches": 0]
        var times = [Int]()
        // A decision, a verified insertion, and a later undo are three
        // different facts. Never turn silence into an approval.
        for group in groups {
            var decision: ReviewEvent.Action?
            var verifiedAuto = false
            var inspect = false
            var searched = false
            for event in group {
                result[event.action.rawValue, default: 0] += 1
                if event.action == .verified { times.append(event.ms) }
                switch event.action {
                case .offer: result["suggestedSources", default: 0] += event.refs
                case .tab, .manual, .automatic: decision = event.action
                case .verified, .retryVerified:
                    if let decision {
                        result[decision.rawValue + "Verified", default: 0] += 1
                        verifiedAuto = decision == .automatic
                    }
                    decision = nil
                case .undo, .remove, .swap, .add, .choose:
                    if verifiedAuto {
                        result["changedAfterAutomatic", default: 0] += 1
                        verifiedAuto = false
                        inspect = true
                    }
                    if event.action == .undo || event.action == .remove || event.action == .swap { inspect = true }
                case .failed: decision = nil; inspect = true
                case .unverified, .retryUnverified, .noMatch, .searchDenied, .fetchDenied, .saveDenied, .hookError, .claudeTimeout, .claudeRefused:
                    inspect = true
                case .search:
                    searched = event.refs > 0
                    if !searched { result["emptySearches", default: 0] += 1; inspect = true }
                case .fetch:
                    if searched { result["searchesWithFetch", default: 0] += 1; searched = false }
                default: break
                }
            }
            if inspect { flagged.append(group) }
        }
        result["reviewCandidates"] = flagged.count
        if !times.isEmpty {
            times.sort()
            result["p95VerifiedMs"] = times[Int(ceil(Double(times.count) * 0.95)) - 1]
        }
        self.flagged = flagged
        summary = result
    }

    static func interval(_ day: Date, calendar: Calendar = .current) throws -> DateInterval {
        guard let interval = calendar.dateInterval(of: .day, for: day) else { throw Failure("Choose a local day.") }
        return interval
    }

    static func load(_ memory: Memory, on day: Date) async throws -> Self {
        let span = try interval(day)
        let end = min(span.end.ms, Date().ms + 1)
        var events = [ReviewEvent]()
        guard end > span.start.ms else { return Self(date: span.start, events: []) }
        while true {
            try Task.checkCancellation()
            let batch: [ReviewEvent] = try await memory.read("reviewDay", [
                "from": span.start.ms, "until": end, "after": events.last?.seq ?? 0,
            ])
            events.append(contentsOf: batch)
            if batch.count < 512 { break }
        }
        return Self(date: span.start, events: events)
    }

    // Export has day-local ordinals and minute offsets, never database IDs,
    // app labels, search arguments or source identifiers.
    func json(detail: Bool) throws -> Data {
        struct Action: Encodable {
            let minute: Int64
            let episode: Int
            let channel: ReviewEvent.Channel
            let client: ReviewEvent.Client
            let action: ReviewEvent.Action
            let count: Int
            let positions: [Int]
            let elapsedMs: Int
        }
        struct Report: Encodable {
            let schema = 1
            let day: String
            let timeZone = TimeZone.current.identifier
            let counts: [String: Int]
            var byClient = [String: [String: Int]]()
            var events: [Action]?
            var reviewEpisodes: [Int]?
        }
        var output = Report(day: Self.format.string(from: date), counts: summary)
        for event in events where event.channel != .setup {
            let client = event.channel == .hook ? "hook" : event.client.rawValue
            output.byClient[client, default: [:]][event.action.rawValue, default: 0] += 1
        }
        if detail {
            var index = [Int64: Int]()
            output.events = events.map { row in
                let ordinal = index[row.episode] ?? index.count + 1
                index[row.episode] = ordinal
                let positions = (0..<16).compactMap { row.slots & (1 << $0) != 0 ? $0 + 1 : nil }
                return Action(minute: (row.at - date.ms) / 60_000, episode: ordinal, channel: row.channel, client: row.client,
                              action: row.action, count: row.refs, positions: positions, elapsedMs: row.ms)
            }
            output.reviewEpisodes = flagged.compactMap { $0.first.flatMap { index[$0.episode] } }.sorted()
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = detail ? [] : [.prettyPrinted, .sortedKeys]
        return try encoder.encode(output)
    }

    static var format: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    static func printReport(_ arguments: [String]) async throws {
        let args = arguments.filter { $0 != "--events" }
        guard args.count <= 1 else { throw Failure("Choose one day and optionally --events.") }
        let date: Date
        switch args.first {
        case nil, "today": date = Date()
        case "yesterday": date = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
        case .some(let word):
            guard let day = format.date(from: word), format.string(from: day) == word else {
                throw Failure("Use today, yesterday, or YYYY-MM-DD.")
            }
            date = day
        }
        let db = try Memory(hook: true)
        let prefs: Preferences = try db.request("preferences")
        guard prefs.daily_review else { throw Failure("Daily review is off. Enable it in Settings first.") }
        let report = try await load(db, on: date)
        var data = try report.json(detail: arguments.contains("--events"))
        data.append(10)
        FileHandle.standardOutput.write(data)
    }
}
