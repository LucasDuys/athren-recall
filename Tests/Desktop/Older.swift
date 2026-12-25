import AppKit

// Ladder level "older": pages seen hours to days ago arrive through the real Chrome history importer,
// then a descriptive prompt lands in a real text field (simulated finished dictation). Measures what Recall
// inserts on its own: right link, wrong link, unrelated prompts left alone, and time from the pause to the insert.
// Run in the VM lab only: Tests/VM/lab.sh run older [none|embedding|rerank]
@main @MainActor enum Older {
    struct Visit { let id: String; let days: Int; let hour: Int; let title: String; let url: String }
    struct Ask { let id: String; let prompt: String; let want: String? }  // want nil: the draft must stay as typed

    // days 0 = today at `hour` (or `hour` hours ago when negative). Pages and wording are not in any training set.
    static let visits = [
        Visit(id: "spring", days: 0, hour: -2, title: "A Friendly Introduction to Spring Physics • Josh W. Comeau",
              url: "https://www.joshwcomeau.com/animation/a-friendly-introduction-to-spring-physics/"),
        Visit(id: "toast", days: 1, hour: 10, title: "Sonner – An opinionated toast component for React", url: "https://sonner.emilkowal.ski/"),
        Visit(id: "search", days: 1, hour: 15, title: "Postgres full-text search is good enough – Neon",
              url: "https://neon.tech/blog/postgres-full-text-search-is-good-enough"),
        Visit(id: "mail", days: 1, hour: 18, title: "Inbox (3) – Gmail", url: "https://mail.google.com/mail/u/0/"),
        Visit(id: "splat", days: 2, hour: 11, title: "Introduction to 3D Gaussian Splatting – Hugging Face",
              url: "https://huggingface.co/blog/gaussian-splatting"),
        Visit(id: "bank", days: 2, hour: 16, title: "Triodos Bank – Internet Bankieren", url: "https://bankieren.triodos.nl/ib-seam/overzicht"),
        Visit(id: "linear", days: 3, hour: 12, title: "How Linear Builds Product – The Pragmatic Engineer",
              url: "https://newsletter.pragmaticengineer.com/p/linear"),
        Visit(id: "raft", days: 5, hour: 14, title: "Raft: Understandable Distributed Consensus", url: "https://thesecretlivesofdata.com/raft/"),
        Visit(id: "hig", days: 6, hour: 9, title: "Materials | Apple Developer Documentation",
              url: "https://developer.apple.com/design/human-interface-guidelines/materials"),
        // Other pages from the same days, so no window holds a lone page.
        Visit(id: "lofi", days: 0, hour: -5, title: "Lofi Girl - YouTube", url: "https://www.youtube.com/@LofiGirl"),
        Visit(id: "sorted", days: 1, hour: 12, title: "Array.prototype.toSorted() - JavaScript | MDN",
              url: "https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/Array/toSorted"),
        Visit(id: "phones", days: 2, hour: 13, title: "Sony WH-1000XM6 koptelefoon kopen? - Coolblue",
              url: "https://www.coolblue.nl/product/950123/sony-wh-1000xm6-zwart.html"),
        Visit(id: "zoo", days: 3, hour: 16, title: "Openingstijden | Diergaarde Blijdorp", url: "https://www.diergaardeblijdorp.nl/openingstijden"),
        Visit(id: "zed", days: 5, hour: 10, title: "Zed — The editor for what's next", url: "https://zed.dev/"),
        Visit(id: "testing", days: 6, hour: 15, title: "Swift Testing | Apple Developer Documentation",
              url: "https://developer.apple.com/documentation/testing"),
    ]
    static let asks = [
        Ask(id: "O1", prompt: "Use the spring physics article I read this morning for the sheet animation.", want: "spring"),
        Ask(id: "O2", prompt: "Add that React notification library I looked at yesterday to the settings page.", want: "toast"),
        Ask(id: "O3", prompt: "Compare our search with the postgres text search post I saw yesterday.", want: "search"),
        Ask(id: "O4", prompt: "Summarize the 3D scene reconstruction explainer from two days ago.", want: "splat"),
        Ask(id: "O5", prompt: "Put the newsletter piece on how that issue tracker company works from 3 days ago in the doc.", want: "linear"),
        Ask(id: "O6", prompt: "Use the interactive consensus algorithm walkthrough I saw 5 days ago in the onboarding docs.", want: "raft"),
        Ask(id: "O6b", prompt: "follow the apple guidance on translucent backgrounds i read 6 days ago for the new sidebar", want: "hig"),
        Ask(id: "O7", prompt: "Write a migration that adds an archived_at column to projects.", want: nil),
        Ask(id: "O8", prompt: "List the commits I made yesterday on the release branch.", want: nil),
        Ask(id: "O9", prompt: "The article about bonsai pruning I read two days ago.", want: nil),
        Ask(id: "O10", prompt: "Check the bank overview I had open two days ago.", want: nil),
    ]

    static func main() async {
        _ = NSApplication.shared
        do { try await test() } catch { print("Older test:", error.localizedDescription); exit(1) }
    }
    static func wait(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }

    static func time(_ v: Visit, now: Date) -> Int64 {
        if v.days == 0 && v.hour < 0 { return now.ms + Int64(v.hour) * 3_600_000 }
        let day = Calendar.current.date(byAdding: .day, value: -v.days, to: now)!
        return Calendar.current.date(bySettingHour: v.hour, minute: 0, second: 0, of: day)!.ms
    }

    static func test() async throws {
        guard !Session.locked && AXIsProcessTrusted() else { throw Failure("Needs an unlocked session and Accessibility.") }
        let now = Date()
        // Drafts go through the running app and its real clock, so the made-up day cannot be moved as in Tests/Describe.swift.
        guard Calendar.current.component(.hour, from: now) >= 6 else { notRun("today's page sits 2 hours back, so only after 06:00") }
        let scorer = CommandLine.arguments.dropFirst().first ?? "rerank"
        switch scorer {
        case "none": Judge.scorer = nil
        case "embedding": Judge.scorer = EmbeddingScorer()
        default:
            // End to end through the store: the release zip (served by lab.sh) is verified against
            // Resources/Rerank.json, installed into a store folder and loaded from there.
            let store = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".work/model-store")
            guard let m = ModelStore.manifest else { throw Failure("Resources/Rerank.json missing") }
            if ModelStore.installed(m.sha256, in: store) == nil {
                _ = try ModelStore.install(zip: URL(fileURLWithPath: ".work/Rerank.zip"), sha256: m.sha256, in: store)
            }
            guard let s = ModelStore.scorer(in: store) else { throw Failure("The installed model did not load") }
            Judge.scorer = s
        }
        let fm = FileManager.default
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        let home = cwd.appendingPathComponent(".work/older")
        try? fm.removeItem(at: home)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        let chrome = home.appendingPathComponent("History.sqlite")
        func sql(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }
        var statement = "CREATE TABLE urls(last_visit_time INTEGER,url TEXT,title TEXT,hidden INTEGER);"
        for v in visits {
            statement += "INSERT INTO urls VALUES(\((time(v, now: now) + 11_644_473_600_000) * 1000),\(sql(v.url)),\(sql(v.title)),0);"
        }
        let sqlite = Process()
        sqlite.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        sqlite.arguments = ["-batch", "-bail", "-init", "/dev/null", chrome.path, statement]
        try sqlite.run()
        sqlite.waitUntilExit()
        guard sqlite.terminationStatus == 0 else { throw Failure("Could not write the history snapshot") }

        let db = try Memory(path: ":memory:", key: String(repeating: "c", count: 64))
        var p = Preferences()
        p.browser = true
        p.semantics = false
        p.auto_insert = true // In process there is no key tap for Tab Tab.
        p.excluded_apps = NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier }
        let _: Preferences = try db.request("configure", ["preferences": try p.object()])
        let report: ImportReport = try db.request("sync", ["scope": "browser", "home": home.path, "snapshot": chrome.path])
        guard report.errors.isEmpty else { throw Failure("History import failed") }
        let stored: [Entry] = try db.request("list", ["filter": "search", "limit": 100])
        print("Scorer", scorer, "· imported", report.added, "pages · missing", visits.filter { v in !stored.contains { $0.url == v.url } }.map(\.id))

        let field = Process()
        field.executableURL = cwd.appendingPathComponent(".work/Local Field.app/Contents/MacOS/Local Field")
        field.arguments = ["900"]
        field.standardOutput = FileHandle.nullDevice; field.standardError = FileHandle.nullDevice
        let prior = NSWorkspace.shared.frontmostApplication
        let workspace = try Workspace(db)
        let watcher = workspace.watcher
        let editor = DraftController(workspace)
        watcher.propose = { candidate, changed in
            if field.isRunning && candidate.app.pid == field.processIdentifier { editor.assist(candidate, changed: changed) }
        }
        defer {
            watcher.reset(restart: false)
            if field.isRunning { field.terminate() }
            _ = prior?.activate(options: [])
        }
        try field.run()
        try await wait(900)
        let input = field.processIdentifier
        guard let app = NSRunningApplication(processIdentifier: input), app.activate(options: []) else { throw Failure("Field did not start") }
        try await wait(400)
        watcher.testPIDs = [input]
        watcher.start()
        try await wait(600)
        let ax = AXUIElementCreateApplication(input)
        guard let box = AX.node(ax, kAXFocusedUIElementAttribute) else { throw Failure("No focused prompt field") }
        func value() -> String { AX.value(box, kAXValueAttribute) as? String ?? "" }

        var right = 0, wrong = 0, untouched = 0, positives = 0, unrelated = 0, times = [Double]()
        for ask in asks {
            guard AXUIElementSetAttributeValue(box, kAXValueAttribute as CFString, "" as CFString) == .success else { throw Failure("Could not clear") }
            editor.cancel()
            try await wait(700)
            guard Foreground.current?.pid == input else { throw Failure("The field lost focus") }
            let began = DispatchTime.now().uptimeNanoseconds
            guard AXUIElementSetAttributeValue(box, kAXSelectedTextAttribute as CFString, ask.prompt as CFString) == .success else {
                throw Failure("Could not simulate dictation")
            }
            var ms: Double? = nil
            // Up to 8 s of wall time, like the Live level allows under load (an AX read can take 100 ms in the VM).
            while Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6 < 8000 {
                try await wait(50)
                let now = value()
                if now != ask.prompt && now.hasPrefix(ask.prompt) {
                    ms = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6
                    break
                }
            }
            try await wait(300)
            let text = value()
            let links = visits.filter { text.contains($0.url) }.map(\.id)
            let offered = editor.references.filter(\.selected).compactMap { r in visits.first { $0.url == r.entry.url }?.id }
            if let want = ask.want {
                positives += 1
                if links == [want] { right += 1 }
                if links.contains(where: { $0 != want }) { wrong += 1 }
            } else {
                unrelated += 1
                if links.isEmpty && text == ask.prompt { untouched += 1 } else { wrong += links.isEmpty ? 0 : 1 }
                if text != ask.prompt { print("  changed to:", text.debugDescription) }
            }
            if let ms, !links.isEmpty { times.append(ms) }
            print(ask.id, "want", ask.want ?? "-", "inserted", links, "offered", offered, ms.map { String(format: "%.0f ms", $0) } ?? "no insert")
            if editor.canUndo { editor.undo(); try await wait(300) }
        }
        times.sort()
        let p50 = times.isEmpty ? 0 : times[times.count / 2], p95 = times.isEmpty ? 0 : times[min(times.count - 1, times.count * 95 / 100)]
        print(String(format: "older · %@ · right inserted %d/%d · wrong inserts %d · unrelated untouched %d/%d · pause to insert p50 %.0f ms p95 %.0f ms",
                     scorer, right, positives, wrong, untouched, unrelated, p50, p95))
        if wrong > 0 { exit(1) }
    }
}
