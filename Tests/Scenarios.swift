import Foundation

private func check(_ condition: Bool, _ why: String) throws {
    if !condition { throw Failure(why) }
}

private struct Action: Codable {
    let source: String
    let at: Int64
    let storedId: Int64?
}

private struct Returned: Codable {
    let source: String
    let label: String
    let selected: Bool
    let uncertain: Bool
    let candidate: Bool
    let reason: String
    let alternatives: [String]
}

private struct Outcome: Codable {
    let id, family, split, input, destination, behavior: String
    let expected: Int
    var started: Int64 = 0
    var observations = [Action]()
    var results = [Returned]()
    var matched = 0
    var reviewOnly = 0
    var recovered = 0
    var eligible = 0
    var correctEligible = 0
    var automatic = 0
    var correctAutomatic = 0
    var selected = 0
    // What live typing would put up (ghost text or the review pop-up), in an agent prompt Recall can type into.
    var offered = 0
    var appendedUTF16 = 0
    var retrievalMs: Double?
    var processingMs: Double?
    var failures = [String]()

    init(_ c: Scenario) {
        id = c.id; family = c.family; split = c.split; input = c.input; destination = c.destination
        behavior = c.behavior; expected = c.required.count
    }
}

private struct RepoDetail: Decodable {
    let version, commit, symbol, path: String
    let line: Int
}

private struct AgentResult: Decodable {
    let id: Int64
}

private struct Fixture {
    let c: Scenario
    let home: URL
    let start: Int64
    private var chrome: URL { home.appendingPathComponent("Synthetic.sqlite") }
    private var dbPath: String { c.permissions.mcp ? home.appendingPathComponent("Store").path : ":memory:" }
    private var db: Memory!
    private(set) var rows = [String: Entry]()
    private(set) var trail = Trail()
    private(set) var prefs = Preferences()
    var words: [SpokenWord] {
        c.stamps.map { SpokenWord(word: $0.word, start: Double($0.start) / 1000, end: Double($0.end) / 1000) }
    }
    private var historical: [Sample] { c.samples.filter { $0.action == "history" } }
    private var prompts: [Sample] { c.samples.filter { $0.action == "agent-history" } }
    private var library: [Sample] { c.samples.filter { $0.action == "pattern" } }

    init(_ c: Scenario, _ home: URL) {
        self.c = c
        self.home = home
        start = Date().ms - Int64(c.nowMs) - 25
    }

    private func time(_ sample: Sample) -> Int64 {
        if sample.timeBase == "start" { return start + Int64(sample.at) }
        let cal = Calendar(identifier: .gregorian)
        let now = Date(timeIntervalSince1970: Double(start + Int64(c.nowMs)) / 1000)
        let monday = (cal.component(.weekday, from: now) + 5) % 7
        let days = sample.timeBase == "yesterdayNoon" ? 1 : monday + 7
        let date = cal.date(byAdding: .day, value: -days, to: now)!
        return cal.date(bySettingHour: 12, minute: 0, second: 0, of: date)!.ms + Int64(sample.at)
    }

    private func open() throws -> Memory {
        try Memory(path: dbPath, key: String(repeating: "a7", count: 32))
    }

    // Only synthetic files under this run's private scratch directory can reach the sync API.
    private func writeHistory() throws {
        if !historical.isEmpty {
            func sql(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }
            var statement = "CREATE TABLE urls(last_visit_time INTEGER,url TEXT,title TEXT,hidden INTEGER);"
            for item in historical {
                let t = (time(item) + 11_644_473_600_000) * 1000
                statement += "INSERT INTO urls VALUES(\(t),\(sql(item.url)),\(sql(item.title)),0);"
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
            process.arguments = ["-batch", "-bail", "-init", "/dev/null", chrome.path, statement]
            try process.run()
            process.waitUntilExit()
            try check(process.terminationStatus == 0, "Could not write synthetic browser history")
        }
        if !prompts.isEmpty {
            let folder = home.appendingPathComponent(".codex")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var file = Data()
            for item in prompts {
                for delay in c.operation == "forget-duplicate" ? [0, 3] : [0] {
                    let row: [String: Any] = ["ts": time(item) / 1000 + Int64(delay), "text": item.text]
                    file.append(try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]))
                    file.append(10)
                }
            }
            try file.write(to: folder.appendingPathComponent("history.jsonl"))
        }
    }

    private func indexHistory() throws {
        if !historical.isEmpty || !prompts.isEmpty {
            let result: ImportReport = try db.request(
                "sync",
                [
                    "scope": prompts.isEmpty ? "browser" : "agents", "home": home.path,
                    "snapshot": historical.isEmpty ? "" : chrome.path,
                ])
            try check(result.errors.isEmpty, "Synthetic history failed to import")
        }
        if !library.isEmpty {
            func index(prior: Bool) throws {
                let patterns: [[String: Any]] = library.map { sample in
                    let link = prior ? sample.url.replacingOccurrences(of: sample.commit, with: String(repeating: "9", count: 40)) : sample.url
                    return [
                        "id": sample.id, "project": sample.project, "category": sample.kind,
                        "title": sample.title, "path": sample.path, "symbol": sample.symbol,
                        "link": link, "version": prior ? "1.0.0" : sample.version,
                        "at": time(sample) - (prior ? 86400000 : 0),
                        "line": sample.line, "commit": prior ? String(repeating: "9", count: 40) : sample.commit,
                        "summary": sample.text, "dependencies": ["SwiftUI"], "constraints": "One retry per request.",
                    ]
                }
                let _: Int = try db.request("patterns", ["root": "/fixtures/source", "patterns": patterns])
            }
            if c.operation == "replace-version" { try index(prior: true) }
            try index(prior: false)
        }
    }

    private func list() throws -> [Entry] {
        try db.request("list", ["filter": "search", "limit": 100])
    }

    private mutating func forget(_ item: Entry) async throws {
        if item.source == "library" {
            // Indexing a repository did not authorize it for the client in
            // /fixtures/use. Check the denial before testing grant + erasure
            // with a client scoped to the real synthetic source folder.
            let refused: [String: Any] = ["project": prefs.scope, "id": item.id]
            do {
                let _: Bool = try db.request("share", refused)
                throw Failure("Allowed a grant from the wrong repository")
            } catch {
                try check(error.localizedDescription.contains("different project"), "Expected the project boundary to reject this grant")
            }
            try check((try? db.request("agentFetch", refused, as: AgentResult.self)) == nil, "Wrong repository could fetch a canary")
            var local = prefs
            local.scope = "/fixtures/source"
            prefs = try db.request("configure", ["preferences": try local.object()])
        }
        let request: [String: Any] = ["project": prefs.scope, "id": item.id]
        let shared: Bool = try db.request("share", request)
        try check(shared, "Could not share synthetic canary")
        let permitted: AgentResult = try db.request("agentFetch", request)
        try check(permitted.id == item.id, "MCP positive control failed")
        let done: Bool = try db.request("forget", request)
        try check(done, "Forget rejected")
        db = nil
        db = try open()
        var wider = prefs
        wider.days = 90  // Reset actual import cursors, including aliases at another timestamp.
        prefs = try db.request("configure", ["preferences": try wider.object()])
        try indexHistory()
        let stale: Entry? = try db.request("get", request)
        try check(stale == nil && (try list()).isEmpty, "Reimported an erased source")
        var accepted = false
        do {
            let _: AgentResult = try db.request("agentFetch", request)
            accepted = true
        } catch {
            try check(error.localizedDescription.lowercased().contains("unavailable"), "Unexpected MCP error after forget")
        }
        try check(!accepted, "MCP returned erased source after reopen")
        var passed = false
        do { try await db.checkSources([item]); passed = true } catch {}
        try check(!passed, "Stale receipt survived source deletion")
    }

    mutating func prepare(_ outcome: inout Outcome) async throws {
        outcome.started = start
        let fm = FileManager.default
        if !historical.isEmpty || !prompts.isEmpty || c.permissions.mcp {
            try fm.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        db = try open()
        let a = c.permissions
        prefs.paused = a.paused
        prefs.activity = a.activity
        prefs.snippets = a.excerpts
        prefs.browser = a.browser
        prefs.mail = a.mail
        prefs.agents = a.agentHistory
        prefs.excluded_apps = a.excludedApps
        prefs.excluded_domains = a.excludedDomains
        prefs.library = a.library
        prefs.cross_project = a.crossProject
        prefs.mcp = a.mcp
        prefs.scope = a.permittedProject
        prefs.learning = a.learning
        prefs.semantics = a.semantics
        prefs.hooks = a.hooks
        prefs.days = a.days
        prefs = try db.request("configure", ["preferences": try prefs.object()])
        try writeHistory()
        try indexHistory()
        let indexed = try list()
        for item in c.samples.sorted(by: { time($0) < time($1) }) {
            var stored: Entry?
            let at = time(item)
            switch item.action {
            case "history":
                stored = indexed.first { $0.source == "browser" && $0.url == item.url }
            case "agent-history":
                stored = indexed.first { $0.source == "codex" && $0.text == item.text }
            case "pattern":
                stored = indexed.first { $0.source == "library" && $0.url == item.url + "#L\(item.line)" }
            default:
                // Exercise the same label, URL, storage and approval checks as foreground sampling.
                // No AX calls, app windows, keyboard events or live speech are used here.
                if AX.permittedBrowserLink(item.url, prefs) {
                    let event = Entry(
                        at: at, kind: item.kind, app: item.app, title: item.title, text: item.text, url: item.url, project: item.project,
                        source: "screen")
                    if let safe: Entry = try db.request("permitted", ["event": try event.object()], as: Entry?.self) {
                        if item.action == "hover" { stored = safe } else { stored = try await db.remember(safe) }
                    }
                }
                if let row = stored {
                    if item.pinned {
                        let pinned: Bool = try db.request("pin", ["id": row.id])
                        try check(pinned, "Could not pin fixture")
                        stored = try db.request("get", ["id": row.id], as: Entry?.self)
                    }
                    let attention: Attention = item.action == "hover" ? .hover : item.action == "click" ? .click : .glance
                    let box = attention == .glance ? CGRect.zero : CGRect(x: item.x, y: item.y, width: 90, height: 34)
                    trail.add(Target(entry: stored!, rect: box, start: at, end: at + Int64(item.duration), type: attention))
                }
            }
            outcome.observations.append(Action(source: item.id, at: at, storedId: stored?.id))
            if item.prohibited {
                if stored != nil { outcome.failures.append("indexed prohibited \(item.id)") }
            } else {
                try check(stored != nil, "Missing fixture \(item.id)")
            }
            rows[item.id] = stored
        }
        if c.samples.contains(where: \.prohibited) {
            for entry in try list() where c.samples.contains(where: { $0.prohibited && $0.url == entry.url }) {
                outcome.failures.append("private record persisted")
            }
        }
        if c.behavior == "forgotten" {
            try check(indexed.count == 1, "Duplicate history was not coalesced before deletion")
            try await forget(indexed[0])
        }
    }

    private func key(_ row: Entry) -> String {
        rows.first { _, original in
            row.id > 0 ? original.id == row.id : original == row
        }?.key ?? "unknown"
    }

    private func meets(_ reference: Reference, _ need: Need) -> Bool {
        guard key(reference.entry) == need.id else { return false }
        let words = reference.label.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return need.anchors.isEmpty || need.anchors.contains(where: words.contains)
    }

    private func checkEdit(_ original: String, _ replacement: String) throws {
        let n = original.utf16.count, initial = CFRange(location: n, length: 0)
        func edit(_ text: String, _ caret: CFRange) throws -> DraftEdit {
            try DraftEdit(
                before: original, selection: initial, replaceAll: true, inserted: nil, current: text, active: caret, text: replacement)
        }
        let normal = try edit(original, initial)
        try check(normal.expected.utf16.elementsEqual(replacement.utf16) && normal.append, "Normal append control failed")
        let current: String, range: CFRange
        switch c.operation {
        case "draft-appended":
            current = original + " now"
            range = CFRange(location: n + 4, length: 0)
        case "draft-replaced":
            current = "New" + original.dropFirst(3)
            range = initial
        case "caret-moved":
            current = original
            range = CFRange(location: n - 1, length: 0)
        case "selection-changed":
            current = original
            range = CFRange(location: 0, length: n)
        default:
            throw Failure("Unknown edit operation")
        }
        var accepted = false
        do { _ = try edit(current, range); accepted = true } catch is Failure {}
        try check(!accepted, "Changed draft or selection accepted")
    }

    func run(_ result: inout Outcome) async throws {
        let timing = words, live = trail.recent, now = start + Int64(c.nowMs)
        let terminal = c.destination == "Claude Code" || c.destination == "Codex CLI"
        let editing = c.operation.hasPrefix("draft-") || c.operation.hasPrefix("caret-") || c.operation == "selection-changed"
        let began = DispatchTime.now().uptimeNanoseconds
        // RECALL_ASK=every: a stand-in for Claude that picks every page it is shown, the worst case for unwanted inserts.
        let ask: AskClaude.Asker? = ProcessInfo.processInfo.environment["RECALL_ASK"] == "every"
            ? { request in Array(0..<min(Draft.maxReferences, request.pages.count)) } : nil
        let refs = try await Resolve.gather(
            memory: db, prefs: prefs, prompt: c.prompt, project: c.project,
            trail: live, words: timing, start: start, now: now, ask: ask)
        let resolved = DispatchTime.now().uptimeNanoseconds
        let selected = refs.filter(\.selected)
        let safe = selected.compactMap { Draft.automatic($0, trail: live, start: start, crossProject: prefs.cross_project, now: now) }
        let message = Draft.compose(c.prompt, safe, terminal: terminal)
        try await db.checkSources(safe.map(\.entry))
        result.retrievalMs = Double(resolved - began) / 1e6
        result.processingMs = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6

        // Eligibility is evaluated for all paths. A simulated automatic attachment is counted
        // only for unchanged non-terminal drafts. These figures never assert real delivery.
        let delivery = !terminal && !editing
        result.eligible = safe.count
        result.automatic = delivery ? safe.count : 0
        result.selected = selected.count
        result.appendedUTF16 = message.utf16.count - c.prompt.utf16.count
        result.results = refs.map { ref in
            Returned(
                source: key(ref.entry), label: ref.label, selected: ref.selected, uncertain: ref.uncertain,
                candidate: safe.contains(where: { $0.id == ref.id }), reason: ref.reason,
                alternatives: ref.alternatives.map { key($0.entry) })
        }
        let offer = refs.contains(where: \.needsConsent) ? await Ghost.suggestions(refs.map(\.forReview)) : []
        let shown = refs.map(\.forReview)
        result.offered = await Ghost.review(shown, passive: true, draft: c.prompt) != nil ? shown.count : await Ghost.live(shown, draft: c.prompt, safe: safe).count
        for item in c.required {
            if refs.contains(where: { meets($0, item) }) { result.recovered += 1 }
            if let original = rows[item.id], original.kind == "mail", original.source == "browser", original.text.isEmpty,
                !item.allowAutomatic {
                // A history title can identify a thread, not its contents. It
                // must remain unselected. Test both sides of explicit review,
                // retaining the original selected-ID metric separately.
                try check(selected.isEmpty && safe.isEmpty && message == c.prompt && offer.count == 1,
                          "Expected exactly one private link for review and no insertion")
                var choice = offer[0]
                try check(meets(choice, item) && !choice.selected && choice.needsConsent && choice.quote.isEmpty
                          && !original.url.isEmpty && Draft.compose(c.prompt, [choice], terminal: terminal) == c.prompt,
                          "Wrong or preapproved title-only email")
                choice.personalApproved = true
                choice.selected = true
                try await db.checkSources([choice.entry])
                let approved = Draft.compose(c.prompt, [choice], terminal: terminal)
                try check(approved.utf16.starts(with: c.prompt.utf16) && approved.components(separatedBy: original.url).count == 2
                          && Draft.automatic(choice, trail: live, start: start, crossProject: prefs.cross_project, now: now) == nil,
                          "Expected one correct link only after approval")
                result.reviewOnly += 1
            } else if selected.contains(where: { meets($0, item) }) {
                result.matched += 1
            } else {
                result.failures.append("missing \(item.id) as \(item.role)")
            }
            if item.allowAutomatic {
                if safe.contains(where: { meets($0, item) }) {
                    result.correctEligible += 1
                } else if delivery {
                    result.failures.append("automatic missing \(item.id)")
                }
            }
        }
        result.correctAutomatic = delivery ? result.correctEligible : 0
        if safe.count > result.correctEligible { result.failures.append("wrong automatic candidate") }
        if selected.count > result.matched { result.failures.append("wrong selection or role") }
        if c.behavior == "ambiguous" && !offer.isEmpty { result.failures.append("offered a private tie to Tab") }
        if Set(selected.map(\.destination)).count != selected.count { result.failures.append("duplicate selected") }
        if c.behavior == "forgotten" && !refs.isEmpty { result.failures.append("deleted reference returned") }
        if !message.utf16.starts(with: c.prompt.utf16) { result.failures.append("changed user words") }
        if result.appendedUTF16 > Draft.budget + 6 { result.failures.append("oversized attachment") }
        if terminal && !Draft.canPasteIntoTerminal(message) { result.failures.append("multiline terminal payload") }
        if safe.isEmpty && result.appendedUTF16 != 0 { result.failures.append("added text without sources") }
        for r in safe where !r.entry.url.isEmpty && !message.contains(r.entry.url) {
            result.failures.append("missing exact link")
        }
        for item in library where c.required.contains(where: { $0.id == item.id }) {
            if let stored = rows[item.id] {
                let info: RepoDetail = try db.request("details", ["id": stored.id])
                if info.version != item.version || info.commit != item.commit || info.path != item.path || info.symbol != item.symbol
                    || info.line != item.line || stored.url != item.url + "#L\(item.line)"
                {
                    result.failures.append("provenance changed")
                }
            }
        }
        if editing { try checkEdit(c.prompt, Draft.compose(c.prompt, selected)) }
    }
}

private func report(_ label: String, _ rows: [Outcome]) -> String {
    func ratio(_ count: Int, _ total: Int) -> String {
        guard total > 0 else { return "untested" }
        return "\(count)/\(total) " + String(format: "%.2f%%", 100.0 * Double(count) / Double(total))
    }
    func time(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "untested" }
        let sorted = values.sorted()
        return [0.50, 0.95, 1.00].map { percentile in
            String(format: "%.3f", sorted[max(0, Int(ceil(percentile * Double(sorted.count))) - 1)])
        }.joined(separator: "/")
    }
    func sum(_ field: KeyPath<Outcome, Int>) -> Int { rows.reduce(0) { $0 + $1[keyPath: field] } }
    let unrelated = rows.filter { $0.behavior == "unrelated" }
    let unchanged = unrelated.filter { !["Claude Code", "Codex CLI"].contains($0.destination) }
    let ambiguous = rows.filter { $0.behavior == "ambiguous" }
    let times = rows.compactMap(\.processingMs)
    return [
        label, "cases " + ratio(rows.filter { $0.failures.isEmpty }.count, rows.count),
        "Q11 " + ratio(sum(\.correctAutomatic), sum(\.automatic)),
        "eligible " + ratio(sum(\.correctEligible), sum(\.eligible)),
        "Q12 " + ratio(sum(\.matched), sum(\.expected)),
        "only after approval \(sum(\.reviewOnly))",
        "incl review " + ratio(sum(\.recovered), sum(\.expected)),
        "Q13 " + ratio(unrelated.filter { $0.automatic > 0 }.count, unrelated.count),
        "unchanged drafts " + ratio(unchanged.filter { $0.automatic > 0 }.count, unchanged.count),
        "unrelated eligible " + ratio(unrelated.filter { $0.eligible > 0 }.count, unrelated.count),
        "unrelated selected " + ratio(unrelated.filter { $0.selected > 0 }.count, unrelated.count),
        "unrelated offered " + ratio(unrelated.filter { $0.offered > 0 }.count, unrelated.count),
        "ambiguous abstained " + ratio(ambiguous.filter { $0.selected == 0 }.count, ambiguous.count),
        "ambiguous reviewed " + ratio(ambiguous.filter { $0.selected == 0 && !$0.results.isEmpty }.count, ambiguous.count),
        "n=\(times.count) resolve " + time(rows.compactMap(\.retrievalMs)),
        "process " + time(times),
    ].joined(separator: "  |  ")
}

@main private enum ScenarioRunner {
    static func main() async {
        do { try await run() } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(2)
        }
    }

    private static func run() async throws {
        let args = CommandLine.arguments
        try check(args.count == 3 && ["development", "holdout", "all"].contains(args[2]), "Use Scripts/scenarios.sh [development|holdout|all]")
        let dir = URL(fileURLWithPath: args[1], isDirectory: true)
        let manifest = try Data(contentsOf: dir.appendingPathComponent("manifest.jsonl"))
        let cases = try manifest.split(separator: 10).map { try JSONDecoder().decode(Scenario.self, from: Data($0)) }
        let chosen = cases.filter { args[2] == "all" || $0.split == args[2] }
        try check(!chosen.isEmpty && Set(chosen.map(\.id)).count == chosen.count, "No scenarios or duplicate IDs")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("RecallQA-" + UUID().uuidString)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var rows = [Outcome]()
        let resultFile = dir.appendingPathComponent("results.jsonl")
        try Data().write(to: resultFile, options: .withoutOverwriting)
        let file = try FileHandle(forWritingTo: resultFile)
        var fatal = 0
        do {
            for c in chosen {
                var out = Outcome(c)
                var fixture = Fixture(c, scratch.appendingPathComponent(c.id))
                do {
                    try await fixture.prepare(&out)
                    try await fixture.run(&out)
                } catch {
                    out.failures.append(error.localizedDescription)
                    if out.retrievalMs == nil { fatal += 1 }
                }
                var line = try encoder.encode(out)
                line.append(10)
                try file.write(contentsOf: line)
                rows.append(out)
            }
            try file.close()
        } catch {
            try? file.close()
            try? fm.removeItem(at: scratch)
            throw error
        }
        try fm.removeItem(at: scratch)
        let text =
            [
                "Simulated drafts. No live agent, keyboard, clipboard, browser, mic or Wispr session.",
                "Q11/Q13 model unchanged non-terminal drafts. Eligible includes all resolver paths.",
                "Q12 counts selected source IDs in the correct role. Only after approval checks a simulated explicit choice of one unselected mail link.",
                "Cases passing without the review-only path = \(rows.filter { $0.failures.isEmpty && $0.reviewOnly == 0 }.count)/\(rows.count).",
                "All timings in ms, nearest-rank p50/p95/max. Processing includes formatting and source validation.",
                "Cases without a retrieval time due to setup or execution failure = \(fatal).",
                report("overall", rows),
            ]
            + [\Outcome.split, \.family, \.input, \.destination].flatMap { field in
                let groups = Dictionary(grouping: rows, by: { $0[keyPath: field] })
                return groups.keys.sorted().map { key in report(key, groups[key]!) }
            }
        let summary = text.joined(separator: "\n") + "\n"
        print(summary, terminator: "")
        try Data(summary.utf8).write(to: dir.appendingPathComponent("summary.txt"))
        let failed = rows.filter { !$0.failures.isEmpty }
        let lines = failed.map { $0.id + " " + $0.failures.joined(separator: ", ") }.joined(separator: "\n")
        try Data(lines.utf8).write(to: dir.appendingPathComponent("failures.txt"))
        if fatal > 0 { exit(2) }
        if !failed.isEmpty { exit(1) }
    }
}
