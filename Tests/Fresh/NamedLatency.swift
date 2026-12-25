import Foundation

// How long Resolve.gather takes per keystroke on a store the size of a real one, for drafts that name something
// ("rob's yeti post") and drafts that do not. Synthetic only: an in-memory store filled through the browser-history
// importer and the screen path, the model from RECALL_MODELS, no app, Keychain or screen.
// Run: RECALL_MODELS=<isolated store> Tests/named-latency.sh [pages]
@main private enum NamedLatency {
    static func main() async {
        do { try await run() } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(2)
        }
    }

    static func run() async throws {
        let pages = Int(CommandLine.arguments.dropFirst().first ?? "") ?? 40_000
        // On a busy Mac: the fastest of this many tries per word, so another process does not count as ours.
        let tries = Int(CommandLine.arguments.dropFirst(2).first ?? "") ?? 1
        if let base = ModelStore.scorer() { Judge.scorer = base; _ = base.scores("warm up", [Entry(kind: "page", title: "Recall", url: "https://example.com/")], now: 0) }
        print("model", Judge.scorer == nil ? "none (rules only)" : "loaded")
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("RecallLatency-" + UUID().uuidString)
        try fm.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: home) }
        // Browser history: X posts, Gmail threads and ordinary pages over 30 days, with the words a naming draft uses
        // spread through them (rob, yeti, stripe, tariff, robot*, robust*).
        var rng = SystemRandomNumberGenerator()
        let now = Date().ms
        let people = ["rob", "flo", "dan", "wren", "marlowe", "noor", "hugo", "mila", "pieter", "jan"]
        let topics = ["yeti footage", "loading states", "spring physics", "pricing tiers", "tariff codes", "robotics results", "robustness overview",
                      "launch video", "onboarding flow", "customs regulation", "dock offsets", "release notes", "swift menus", "eval numbers"]
        func sql(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }
        var statement = "CREATE TABLE urls(last_visit_time INTEGER,url TEXT,title TEXT,hidden INTEGER);BEGIN;"
        for i in 0..<pages {
            let at = now - Int64.random(in: 60_000...(30 * 86_400_000), using: &rng)
            let who = people[i % people.count], topic = topics[(i / 3) % topics.count]
            let (url, title): (String, String) = switch i % 5 {
            case 0: ("https://x.com/\(who)/status/\(2_100_000_000_000_000_000 + i)", "\(who) on X: \"\(topic) \(i)\" / X")
            case 1: ("https://mail.google.com/mail/u/0/#inbox/FMfcgz\(100_000 + i)", "Re: \(topic) \(i) - owner@example.com - Gmail")
            default: ("https://site\(i % 400).example.com/\(topic.replacingOccurrences(of: " ", with: "-"))/\(i)", "\(topic.capitalized) \(i) | Site \(i % 400)")
            }
            statement += "INSERT INTO urls VALUES(\((at + 11_644_473_600_000) * 1000),\(sql(url)),\(sql(title)),0);"
        }
        statement += "COMMIT;"
        let history = home.appendingPathComponent("History.sqlite")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = ["-batch", "-bail", "-init", "/dev/null", history.path]
        let input = Pipe()
        process.standardInput = input
        try process.run()
        input.fileHandleForWriting.write(Data(statement.utf8)); try input.fileHandleForWriting.close()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure("Could not write synthetic history") }
        let db = try Memory(path: ":memory:", key: String(repeating: "7a", count: 32))
        var prefs = Preferences()
        prefs.browser = true; prefs.agents = true; prefs.activity = true; prefs.mail = true; prefs.semantics = false
        prefs = try db.request("configure", ["preferences": try prefs.object()])
        let began = DispatchTime.now().uptimeNanoseconds
        let report: ImportReport = try db.request("sync", ["scope": "all", "home": home.path, "snapshot": history.path])
        guard report.errors.isEmpty else { throw Failure("Import failed: \(report.errors)") }
        // Pages read on screen, with their visible text (the rows the wider read decodes).
        let body = String(repeating: "rob said the yeti footage looks real, robotics on the pricing page and the tariff codes again. ", count: Int(CommandLine.arguments.dropFirst(3).first ?? "") ?? 16)
        for i in 0..<4_000 {
            let who = people[i % people.count], topic = topics[i % topics.count]
            _ = try await db.remember(Entry(at: now - 30_000, kind: "page", app: "Google Chrome", title: "\(topic.capitalized) notes \(i) — \(who)", text: body,
                                            url: "https://notes.example.com/\(i)", source: "screen"))
        }
        let summary: [Entry] = try db.request("list", ["filter": "search", "limit": 1])
        print("store", pages, "history rows +", 4_000, "screen pages with text · filled in",
              String(format: "%.0f", Double(DispatchTime.now().uptimeNanoseconds - began) / 1e9), "s", summary.isEmpty ? "(empty?)" : "")

        let naming = ["look at rob post for inspiration his latest post the yeti post", "use rob's yeti post as the example",
                      "use the stripe pricing tiers page as the reference", "Hugo's email about the tariff codes has the numbers",
                      "de mail van Hugo over de tarieven heeft de bedragen", "use rob's tweet as the hook"]
        let plain = ["fix the dock offset bug when the window moves between spaces", "write the release notes for build 52 in plain words",
                     "run the evals again and tell me if anything moved", "the onboarding flow asks for screen recording too early"]
        // Loose references read the whole time they name for the sort of page and its subject. No recipe is there to find.
        let loose = ["that twitter post i saw earlier about pricing tiers, do the same here", "pak die video van gisteren over loading states",
                     "use the recipe i looked at the other day as sample data", "the article from about a week ago on tariff codes"]
        func measure(_ drafts: [String]) async throws -> [Double] {
            var ms = [Double]()
            for draft in drafts {
                let words = draft.split(separator: " ")
                let start = Date().ms
                // One match per word typed, as the live watch does while he types.
                for k in 1...words.count {
                    let prompt = words.prefix(k).joined(separator: " ")
                    var best = Double.infinity
                    for _ in 0..<tries {
                        let t = DispatchTime.now().uptimeNanoseconds
                        _ = try await Resolve.gather(memory: db, prefs: prefs, prompt: prompt, project: "", trail: [], words: [], start: start, now: Date().ms)
                        best = min(best, Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6)
                    }
                    ms.append(best)
                }
            }
            return ms
        }
        func stats(_ label: String, _ values: [Double]) {
            let s = values.sorted()
            print(label, "· n", s.count, "· p50", String(format: "%.1f", s[s.count / 2]), "ms · p95", String(format: "%.1f", s[Int(Double(s.count - 1) * 0.95)]),
                  "ms · max", String(format: "%.1f", s.last!), "ms")
        }
        _ = try await measure(["warm the store"])
        for round in 1...2 {
            stats("naming drafts, round \(round)", try await measure(naming))
            stats("plain drafts, round \(round)", try await measure(plain))
            stats("loose drafts, round \(round)", try await measure(loose))
        }
    }
}
