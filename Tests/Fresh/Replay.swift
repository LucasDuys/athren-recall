import Foundation

// Fresh held-out set (17 Dec): run the local picker end to end on each frozen case and write what it picked.
// Synthetic only: in-memory database, synthetic Chrome history and agent prompt files in a temporary home,
// screen and file windows stored through the same "permitted" + "add" path as live sampling, model from
// RECALL_MODELS. No app, Keychain, screen, VM or real store.
// Run: Tests/fresh.sh [cases.jsonl] [out.jsonl]
// Ask Claude (17 Dec): RECALL_ASK=claude asks the real Claude Code CLI through ClaudeSession, exactly as the app does,
// one ask at a time, counting every ask in RECALL_ASK_LEDGER and stopping at RECALL_ASK_CAP or on a login, plan or
// limit message. RECALL_ASK=every is a stub that picks every page it is shown (no Claude). RECALL_ONLY=<ids file>.

private struct Item: Decodable {
    let id, source, title, url, app, text: String
    let ago: Int?  // seconds before the draft starts, or
    let day: Int?, clock: Int?  // calendar days back and seconds after midnight
    let seconds: Int  // how long it was on screen (screen and file only)
}

private struct Case: Decodable {
    let id, prompt, input: String
    let stamps: [[Double]]  // per word: start, end in seconds after the draft starts (native-timed only)
    let items: [Item]
}

private final class Capture: CandidateScorer {
    let base: any CandidateScorer
    var select: Double { base.select }
    var insert: Double { base.insert }
    var margin: Double { base.margin }
    var lone: Double { base.lone }
    var pages = [Entry](), values = [Double]()
    init(_ base: any CandidateScorer) { self.base = base }
    func scores(_ sentence: String, _ candidates: [Entry], now: Int64) -> [Double] {
        let v = base.scores(sentence, candidates, now: now)
        pages = candidates; values = v
        return v
    }
}

private final class Asked: @unchecked Sendable {
    var outcome = "", ms = 0, sent = 0, picks: [Int]?, stop = false
}

@main private enum Replay {
    static func main() async {
        do { try await run() } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(2)
        }
    }

    static func run() async throws {
        let args = CommandLine.arguments
        if args.dropFirst().first == "--claude-arguments" {  // the exact CLI arguments the app uses, for Tests/Ask/latency.py
            print(String(decoding: try JSONSerialization.data(withJSONObject: ClaudeSession.arguments), as: UTF8.self))
            return
        }
        guard args.count == 3 else { throw Failure("Use Replay <cases.jsonl> <out.jsonl>") }
        var cases = try Data(contentsOf: URL(fileURLWithPath: args[1])).split(separator: 10).map { try JSONDecoder().decode(Case.self, from: Data($0)) }
        let env = ProcessInfo.processInfo.environment
        if let only = env["RECALL_ONLY"] {
            let ids = Set(try String(contentsOfFile: only, encoding: .utf8).split(whereSeparator: \.isWhitespace).map(String.init))
            cases = cases.filter { ids.contains($0.id) }
        }
        let mode = env["RECALL_ASK"] ?? ""
        let ledger = URL(fileURLWithPath: env["RECALL_ASK_LEDGER"] ?? ".work/ask/calls.jsonl")
        let cap = Int(env["RECALL_ASK_CAP"] ?? "") ?? 300
        let asked = Asked()
        var current = ""
        func append(_ row: [String: Any], to url: URL) {
            guard var line = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) else { return }
            line.append(10)
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line); try? h.close() } else { try? line.write(to: url) }
        }
        var ask: AskClaude.Asker?
        switch mode {
        case "": break
        case "every": ask = { request in Array(0..<min(Draft.maxReferences, request.pages.count)) }
        case "recorded":  // Claude's recorded answers from the ledger, for rerunning changed code without new calls
            var answers = [String: (pages: Int, picks: [Int])]()
            for line in ((try? String(contentsOf: ledger, encoding: .utf8)) ?? "").split(separator: "\n") {
                guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], row["mode"] == nil,
                      row["outcome"] as? String == "answered", let id = row["id"] as? String, let n = row["pages"] as? Int,
                      let picks = row["picks"] as? [Int] else { continue }
                answers[id] = (n, picks)
            }
            ask = { request in
                guard let a = answers[current], a.pages == request.pages.count else { asked.outcome = "unrecorded"; return nil }
                asked.outcome = "answered"; asked.sent = a.pages
                return a.picks
            }
        case "claude":
            try FileManager.default.createDirectory(at: ledger.deletingLastPathComponent(), withIntermediateDirectories: true)
            ask = { request in
                let used = ((try? String(contentsOf: ledger, encoding: .utf8)) ?? "").split(separator: "\n").count
                guard used < cap else { asked.outcome = "budget"; asked.stop = true; return nil }
                let text = AskClaude.message(request)
                let reply = await ClaudeSession.shared.ask(text, pages: request.pages.count)
                (asked.outcome, asked.ms, asked.sent, asked.picks) = (reply.outcome.rawValue, reply.ms, request.pages.count, reply.picks)
                if reply.outcome != .resting {
                    append(["at": Date().ms, "id": current, "outcome": reply.outcome.rawValue, "ms": reply.ms, "pages": request.pages.count,
                            "picks": reply.picks ?? [], "message": text], to: ledger)
                }
                if reply.outcome == .refused { asked.stop = true }
                return reply.picks
            }
        default: throw Failure("RECALL_ASK is claude, every, recorded or unset")
        }
        print("ask", mode.isEmpty ? "off" : mode, "floor", AskClaude.floor, "cases", cases.count)
        // "this morning" items sit before 12:00 and "yesterday" means the calendar day before: run in the afternoon or evening.
        let hour = Calendar.current.component(.hour, from: Date())
        guard (12...23).contains(hour), Calendar.current.component(.hour, from: Date().addingTimeInterval(Double(cases.count) * (mode == "claude" ? 3 : 0.2))) >= 12
        else { notRun("only between 12:00 and 23:30 local time") }
        // Rules only when no model is installed in RECALL_MODELS (reported, so a missing model is never silent).
        var capture: Capture?
        if let base = ModelStore.scorer() {
            capture = Capture(base)
            Judge.scorer = capture
            _ = capture!.scores("warm up", [Entry(kind: "page", title: "Recall", url: "https://example.com/")], now: 0)
        }
        print("model", capture == nil ? "none (rules only)" : "loaded", ModelStore.manifest?.sha256.prefix(12) ?? "-")
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("RecallFresh-" + UUID().uuidString)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        var lines = [String](), missing = 0
        for c in cases {
            let home = scratch.appendingPathComponent(c.id)
            try fm.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: home) }
            // The draft starts just after setup. The store dates a screen sample by its own clock when the given time is more
            // than 60 s off, so screen and file items stay within the last 60 s of real time (the generator keeps them <= 55 s).
            var start = Date().ms + 400
            func at(_ i: Item) -> Int64 {
                if let ago = i.ago { return start - Int64(ago) * 1000 }
                let day = Calendar.current.date(byAdding: .day, value: -(i.day ?? 0), to: Date(timeIntervalSince1970: Double(start) / 1000))!
                let t = i.clock ?? 0
                return Calendar.current.date(bySettingHour: t / 3600, minute: t / 60 % 60, second: t % 60, of: day)!.ms
            }
            let pages = c.items.filter { $0.source == "page" }, prompts = c.items.filter { $0.source == "prompt" }
            if !pages.isEmpty {
                func sql(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }
                var statement = "CREATE TABLE urls(last_visit_time INTEGER,url TEXT,title TEXT,hidden INTEGER);"
                for p in pages { statement += "INSERT INTO urls VALUES(\((at(p) + 11_644_473_600_000) * 1000),\(sql(p.url)),\(sql(p.title)),0);" }
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
                process.arguments = ["-batch", "-bail", "-init", "/dev/null", home.appendingPathComponent("Synthetic.sqlite").path, statement]
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { throw Failure("Could not write synthetic history") }
            }
            for (folder, claude) in [(".claude", true), (".codex", false)] {
                let mine = prompts.filter { ($0.app == "Claude Code") == claude }
                guard !mine.isEmpty else { continue }
                try fm.createDirectory(at: home.appendingPathComponent(folder), withIntermediateDirectories: true)
                var file = Data()
                for p in mine {
                    let row: [String: Any] = claude ? ["timestamp": at(p), "display": p.text, "project": "/fixtures/use"]
                        : ["ts": at(p) / 1000, "text": p.text]
                    file.append(try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]))
                    file.append(10)
                }
                try file.write(to: home.appendingPathComponent(folder + "/history.jsonl"))
            }
            let db = try Memory(path: ":memory:", key: String(repeating: "5d", count: 32))
            var prefs = Preferences()
            prefs.browser = true
            prefs.agents = true
            prefs.activity = true
            prefs.mail = c.items.contains { $0.url.hasPrefix("https://mail.google.com/") }  // Gmail in Chrome history is mail
            prefs = try db.request("configure", ["preferences": try prefs.object()])
            if !pages.isEmpty || !prompts.isEmpty {
                let report: ImportReport = try db.request("sync", [
                    "scope": "all", "home": home.path, "snapshot": pages.isEmpty ? "" : home.appendingPathComponent("Synthetic.sqlite").path,
                ])
                guard report.errors.isEmpty else { throw Failure("Synthetic history failed to import: \(report.errors)") }
            }
            let stored: [Entry] = try db.request("list", ["filter": "search", "limit": 200])
            start = max(start, Date().ms + 400)  // screen samples older than 60 s are dated by the store's clock: keep them before the draft
            var keys = [Int64: String](), absent = [String]()
            var trail = Trail()
            // Oldest first, like live sampling.
            for item in c.items.sorted(by: { at($0) < at($1) }) {
                var row: Entry?
                switch item.source {
                case "page": row = stored.first { $0.source == "browser" && $0.url == item.url }
                case "prompt": row = stored.first { $0.kind == "prompt" && $0.text == item.text }
                default:
                    // A file or terminal window is a focus; a chat line seen on screen (WhatsApp) is a message.
                    let kind = ["file": "focus", "message": "message"][item.source] ?? "page"
                    let event = Entry(at: at(item), kind: kind, app: item.app, title: item.title,
                                      text: item.text, url: item.url, project: "", source: "screen")
                    if let safe: Entry = try db.request("permitted", ["event": try event.object()], as: Entry?.self) {
                        row = try await db.remember(safe)
                    }
                    if let row {
                        trail.add(Target(entry: row, rect: .zero, start: at(item), end: at(item) + Int64(item.seconds) * 1000, type: .glance))
                    }
                }
                if let row { keys[row.id] = item.id } else { absent.append(item.id) }
            }
            // The list above holds 200 rows: a longer history is checked by its count alone.
            if c.items.count > 200 { absent = [] }
            missing += absent.count
            func key(_ e: Entry) -> String { keys[e.id] ?? c.items.first { $0.url == e.url && !e.url.isEmpty }?.id ?? "other" }
            capture?.pages = []; capture?.values = []
            let words = c.stamps.enumerated().compactMap { n, s in
                n < c.prompt.split(whereSeparator: \.isWhitespace).count
                    ? SpokenWord(word: String(c.prompt.split(whereSeparator: \.isWhitespace)[n]), start: s[0], end: s[1]) : nil
            }
            let live = trail.recent
            let end = c.stamps.last.map { start + Int64(($0[1] + 0.18) * 1000) } ?? start
            current = c.id
            (asked.outcome, asked.ms, asked.sent, asked.picks) = ("", 0, 0, nil)
            if mode == "claude" { ClaudeSession.shared.warm() }  // the app warms the session as each draft is followed
            let began = DispatchTime.now().uptimeNanoseconds
            let refs = try await Resolve.gather(memory: db, prefs: prefs, prompt: c.prompt, project: "", trail: live, words: words,
                                                start: start, now: end, ask: ask)
            let ms = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6
            let selected = refs.filter(\.selected)
            let inserted = selected.compactMap { Draft.automatic($0, trail: live, start: start, crossProject: false, now: end) }
            // What live typing would put up (ghost text or the review pop-up) in an agent prompt Recall can type into.
            let shown = refs.map(\.forReview)
            let offer = await Ghost.review(shown, passive: true, draft: c.prompt) != nil ? shown : await Ghost.live(shown, draft: c.prompt, safe: inserted)
            let row: [String: Any] = [
                "id": c.id, "picked": selected.map { key($0.entry) }, "inserted": inserted.map { key($0.entry) },
                "live": offer.map { key($0.entry) }, "choice": offer.isEmpty ? await Ghost.choice(shown).map { key($0.entry) } : [],
                "offered": refs.map { key($0.entry) }, "why": refs.map(\.reason), "absent": absent, "ms": ms,
                "asked": asked.outcome, "ask_ms": asked.ms, "sent": asked.sent,
                "judged": (capture?.pages ?? []).enumerated().map { i, e in ["key": key(e), "score": capture!.values[i]] as [String: Any] },
            ]
            lines.append(String(decoding: try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), as: UTF8.self))
            if mode == "claude" { print(c.id, asked.outcome.isEmpty ? "local" : asked.outcome, asked.ms, "ms", selected.map { key($0.entry) }) }
            if asked.stop { print("STOP:", asked.outcome, "at", c.id); break }
        }
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: URL(fileURLWithPath: args[2]))
        print("wrote \(lines.count) cases to \(args[2]) · items not stored: \(missing)")
    }
}
