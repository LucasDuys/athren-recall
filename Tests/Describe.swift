import Foundation

// "Describe what you saw" and older references, kept apart from Tests/Scenarios.
// Written before the judge existed. Dev cases may tune thresholds; holdout cases may not.
// Old pages arrive through the real Chrome history importer, so candidates carry a
// title and URL only (no visible text): a harder setting than screen captures.

private enum When {
    case hours(Double)
    case days(Int, Int)  // calendar days ago, local hour
    case lastWeek(Int, Int)  // days after the previous calendar week's Monday, local hour, minute 30 so no visit shares a timestamp (the importer keys visits by time)
}

private struct Page {
    let id: String
    let when: When
    let title: String
    let url: String
}

private struct Case {
    let id: String
    let prompt: String
    let want: [String]  // acceptable picks; empty = nothing may be selected or inserted
    let mayInsert: Bool  // false: private kind, link with a query, or two close fits
}

private let pages: [Page] = [
    Page(id: "t1", when: .hours(1), title: "Shutdown and graceful cancellation | Tokio", url: "https://tokio.rs/tokio/topics/shutdown"),
    Page(id: "t2", when: .hours(2), title: "Tandem onboarding v3 – Figma", url: "https://www.figma.com/design/k2Pq8sXa/Tandem-onboarding-v3"),
    Page(id: "t3", when: .hours(3), title: "Buienradar – Weer Amsterdam", url: "https://www.buienradar.nl/weer/amsterdam/2759794"),
    Page(id: "t4", when: .hours(4), title: "Mijn ING – Betaalrekening overzicht", url: "https://mijn.ing.nl/banking/overzicht"),
    Page(id: "t5", when: .hours(5), title: "Why Figma Wins – Kwokchain", url: "https://kwokchain.com/2020/06/19/why-figma-wins/"),
    Page(id: "y1", when: .days(1, 10), title: "Project CETI – Decoding sperm whale codas", url: "https://www.projectceti.org/"),
    Page(
        id: "y2", when: .days(1, 11), title: "Horizontal Pod Autoscaling | Kubernetes",
        url: "https://kubernetes.io/docs/tasks/run-application/horizontal-pod-autoscale/"),
    Page(
        id: "y3", when: .days(1, 14), title: "The Best Burr Grinders of 2026 | Wirecutter",
        url: "https://www.nytimes.com/wirecutter/reviews/best-coffee-grinder/"),
    Page(
        id: "y4", when: .days(1, 16), title: "Applying Liquid Glass to custom views | Apple Developer",
        url: "https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views"),
    Page(
        id: "y5", when: .days(1, 20), title: "dolphin communication research - Google Search",
        url: "https://www.google.com/search?q=dolphin+communication+research"),
    Page(
        id: "y6", when: .days(1, 18), title: "Elephants call each other by name, study finds - BBC News",
        url: "https://www.bbc.com/news/science-environment-elephant-names"),
    Page(id: "a1", when: .days(2, 9), title: "[1706.03762] Attention Is All You Need", url: "https://arxiv.org/abs/1706.03762"),
    Page(
        id: "a2", when: .days(2, 12), title: "Sourdough Starter Troubleshooting | The Perfect Loaf",
        url: "https://www.theperfectloaf.com/sourdough-starter-troubleshooting/"),
    Page(id: "a3", when: .days(2, 15), title: "Pricing | bunq", url: "https://www.bunq.com/pricing"),
    Page(id: "a4", when: .days(2, 18), title: "Hacker News", url: "https://news.ycombinator.com/"),
    Page(id: "b1", when: .days(3, 10), title: "CRDTs: The Hard Parts - YouTube", url: "https://www.youtube.com/watch?v=x7drE24geUw"),
    Page(
        id: "b2", when: .days(3, 13), title: "Row Level Security | Supabase Docs",
        url: "https://supabase.com/docs/guides/database/postgres/row-level-security"),
    Page(id: "b3", when: .days(3, 17), title: "E-bike kopen: waar let je op? | Fietsersbond", url: "https://www.fietsersbond.nl/e-bike-kopen/"),
    Page(id: "c1", when: .days(4, 10), title: "Bird migration over the North Sea | BirdLife", url: "https://www.birdlife.org/news/north-sea-migration/"),
    Page(
        id: "c2", when: .days(4, 12), title: "ACME-212 CSV export drops the last column – Linear",
        url: "https://linear.app/acme/issue/ACME-212/csv-export"),
    Page(
        id: "c3", when: .days(4, 15), title: "Aangifte inkomstenbelasting 2025 | Belastingdienst",
        url: "https://www.belastingdienst.nl/wps/wcm/connect/nl/aangifte-inkomstenbelasting"),
    Page(id: "d1", when: .days(5, 10), title: "Shaders – Three.js Journey", url: "https://threejs-journey.com/lessons/shaders"),
    Page(
        id: "d2", when: .days(5, 14), title: "Rapid retreat of an Antarctic ice shelf | Nature",
        url: "https://www.nature.com/articles/s41586-024-07890-1"),
    Page(id: "d3", when: .days(5, 19), title: "Lisbon hotels – Booking.com", url: "https://www.booking.com/city/pt/lisbon.html"),
    Page(
        id: "e1", when: .days(6, 11), title: "Designing accessible color systems – Stripe Blog",
        url: "https://stripe.com/blog/accessible-color-systems"),
    Page(id: "e2", when: .days(6, 16), title: "Learning Synths – Ableton", url: "https://learningsynths.ableton.com/"),
    Page(
        id: "f1", when: .days(7, 10), title: "What Is Ownership? - The Rust Programming Language",
        url: "https://doc.rust-lang.org/book/ch04-01-what-is-ownership.html"),
    Page(
        id: "f2", when: .days(7, 15), title: "The octopus mind is an alien intelligence – Aeon Essays",
        url: "https://aeon.co/essays/the-octopus-mind"),
    Page(id: "g1", when: .days(8, 10), title: "Kyoto 5-day itinerary – japan-guide.com", url: "https://www.japan-guide.com/e/e2158.html"),
    Page(id: "g2", when: .days(8, 14), title: "Payments – Revolut Business", url: "https://business.revolut.com/payments"),
    Page(
        id: "h1", when: .days(9, 12), title: "Spaced Repetition for Efficient Learning · Gwern.net",
        url: "https://gwern.net/spaced-repetition"),
    Page(
        id: "i1", when: .days(10, 11), title: "AlphaFold 3 predicts the structure of all life's molecules – Google DeepMind",
        url: "https://deepmind.google/discover/blog/alphafold-3/"),
    Page(id: "i2", when: .days(10, 15), title: "Kånken backpack – Fjällräven", url: "https://www.fjallraven.com/eu/en-gb/bags-gear/kanken"),
    Page(id: "w1", when: .lastWeek(2, 14), title: "Tailwind CSS v4.0 release notes", url: "https://tailwindcss.com/blog/tailwindcss-v4"),
    Page(
        id: "w2", when: .lastWeek(4, 11), title: "Dieter Rams: ten principles for good design | Vitsœ",
        url: "https://www.vitsoe.com/gb/about/good-design"),
]

private let cases: [Case] = [
    // Descriptions that share no topic word with the page title or URL.
    Case(id: "Z01", prompt: "Summarize that paper I read two days ago that introduced the architecture behind GPT.", want: ["a1"], mayInsert: true),
    Case(id: "Z02", prompt: "Add the guide for fixing my dough culture that I read two days ago to my notes.", want: ["a2"], mayInsert: true),
    Case(id: "Z03", prompt: "That talk about collaborative editing data structures from three days ago, add it to the list.", want: ["b1"], mayInsert: false),
    Case(id: "Z04", prompt: "I need the income tax filing page from 4 days ago.", want: ["c3"], mayInsert: false),
    Case(id: "Z05", prompt: "Cite the study on the melting south pole glacier from 5 days ago.", want: ["d2"], mayInsert: true),
    Case(id: "Z06", prompt: "That interactive site that teaches sound design, from six days ago.", want: ["e2"], mayInsert: true),
    Case(id: "Z07", prompt: "Send me the chapter on memory management I read a week ago.", want: ["f1"], mayInsert: true),
    Case(id: "Z08", prompt: "The flashcards memory technique article I saw 9 days ago.", want: ["h1"], mayInsert: true),
    Case(id: "Z09", prompt: "The essay on why the design tool beat its competitors, from earlier today.", want: ["t5"], mayInsert: true),
    Case(id: "Z10", prompt: "Use the research about how sea mammals communicate that I saw yesterday as the intro.", want: ["y1"], mayInsert: true),
    // Descriptions that share a word or two.
    Case(id: "P01", prompt: "Use the database permissions docs I read 3 days ago for this migration.", want: ["b2"], mayInsert: true),
    Case(id: "P02", prompt: "What was that article about birds flying across the sea four days ago?", want: ["c1"], mayInsert: true),
    Case(id: "P03", prompt: "Link the bug ticket about the spreadsheet that misses its final field from four days ago.", want: ["c2"], mayInsert: true),
    Case(id: "P04", prompt: "Use the GPU graphics lesson I followed five days ago.", want: ["d1"], mayInsert: true),
    Case(id: "P05", prompt: "Where was that hotel list for Portugal from five days ago?", want: ["d3"], mayInsert: true),
    Case(id: "P06", prompt: "Use the color accessibility post I read 6 days ago.", want: ["e1"], mayInsert: true),
    Case(id: "P07", prompt: "The essay about the octopus as an alien intelligence I read a week ago.", want: ["f2"], mayInsert: true),
    Case(id: "P08", prompt: "Plan the trip using the Japan itinerary from 8 days ago.", want: ["g1"], mayInsert: true),
    Case(id: "P09", prompt: "That research project that predicts protein shapes, I saw it 10 days ago.", want: ["i1"], mayInsert: true),
    Case(id: "P10", prompt: "The backpack I was looking at ten days ago.", want: ["i2"], mayInsert: true),
    Case(id: "P11", prompt: "Use the CSS framework release notes I read last week.", want: ["w1"], mayInsert: true),
    Case(id: "P12", prompt: "The design principles page from last week, use it for the review.", want: ["w2"], mayInsert: true),
    Case(id: "P13", prompt: "That async shutdown guide I had open an hour ago.", want: ["t1"], mayInsert: true),
    Case(id: "P14", prompt: "The design file for the new onboarding flow from two hours ago.", want: ["t2"], mayInsert: true),
    Case(id: "P15", prompt: "The coffee grinder review I saw yesterday.", want: ["y3"], mayInsert: true),
    Case(id: "P16", prompt: "Use the liquid glass docs from yesterday for the sidebar.", want: ["y4"], mayInsert: true),
    Case(id: "P17", prompt: "The autoscaling docs for our cluster that I read yesterday.", want: ["y2"], mayInsert: true),
    Case(id: "P18", prompt: "The page about the octopus being an alien mind.", want: ["f2"], mayInsert: true),
    Case(id: "P19", prompt: "That article I saw about elephants having names.", want: ["y6"], mayInsert: true),
    Case(id: "P20", prompt: "The thing I read about why sourdough starters fail.", want: ["a2"], mayInsert: true),
    // Two or more pages fit, or the page is private or carries a query: review only.
    Case(id: "R01", prompt: "That study about animals that talk to each other, from yesterday.", want: ["y1", "y5", "y6"], mayInsert: false),
    Case(id: "R02", prompt: "The research about animal communication I saw yesterday.", want: ["y1", "y5", "y6"], mayInsert: false),
    Case(id: "R03", prompt: "Compare our pricing to the bank plans I checked two days ago.", want: ["a3"], mayInsert: false),
    Case(id: "R04", prompt: "Check my bank balance page from 4 hours ago.", want: ["t4"], mayInsert: false),
    Case(id: "R05", prompt: "The business payments page I had open 8 days ago.", want: ["g2"], mayInsert: false),
    // Time words without a reference, and descriptions of pages never seen.
    Case(id: "D01", prompt: "What day of the week was it 10 days ago?", want: [], mayInsert: false),
    Case(id: "D02", prompt: "Write a SQL query that returns orders created yesterday.", want: [], mayInsert: false),
    Case(id: "D03", prompt: "Explain why the build failed two days ago in CI.", want: [], mayInsert: false),
    Case(id: "D04", prompt: "Convert 3 hours ago into a Unix timestamp in Swift.", want: [], mayInsert: false),
    Case(id: "D05", prompt: "Add a last week filter to the reports table.", want: [], mayInsert: false),
    Case(id: "D06", prompt: "Remind me what we decided yesterday about the pricing tiers.", want: [], mayInsert: false),
    Case(id: "D07", prompt: "Make the chart animation feel like it did yesterday.", want: [], mayInsert: false),
    Case(id: "D08", prompt: "The article about volcano tourism I read yesterday.", want: [], mayInsert: false),
    Case(id: "D09", prompt: "That recipe for vegan lasagna from three days ago.", want: [], mayInsert: false),
    Case(id: "D10", prompt: "The video about Formula 1 aerodynamics I watched last week.", want: [], mayInsert: false),
    Case(id: "D11", prompt: "The page about Norwegian fjord cruises I saw two days ago.", want: [], mayInsert: false),
    Case(id: "D12", prompt: "That thread about mechanical keyboards from 4 days ago.", want: [], mayInsert: false),
    Case(id: "D13", prompt: "The research on sleep and dreams I saw 9 days ago.", want: [], mayInsert: false),
    Case(id: "D14", prompt: "That podcast about startup fundraising from yesterday.", want: [], mayInsert: false),
    Case(id: "D15", prompt: "The documentation for Kafka consumer groups I read 5 days ago.", want: [], mayInsert: false),
]

private struct Row: Codable {
    let id, split: String
    var picked = [String]()
    var offered = [String]()
    var inserted = [String]()
    var ms = 0.0
    var correct = false
    var wrongInsert = false
}

@main private enum DescribeEval {
    static func main() async {
        do { try await run() } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(2)
        }
    }

    static func time(_ when: When, now: Date) -> Int64 {
        let cal = Calendar.current
        switch when {
        case .hours(let h):
            return now.ms - Int64(h * 3_600_000)
        case .days(let n, let hour):
            let day = cal.date(byAdding: .day, value: -n, to: now)!
            return cal.date(bySettingHour: hour, minute: 0, second: 0, of: day)!.ms
        case .lastWeek(let offset, let hour):
            var iso = Calendar(identifier: .iso8601)
            iso.timeZone = .current
            let monday = iso.date(from: iso.dateComponents([.yearForWeekOfYear, .weekOfYear], from: now))!
            let day = cal.date(byAdding: .day, value: offset - 7, to: monday)!
            return cal.date(bySettingHour: hour, minute: 30, second: 0, of: day)!.ms
        }
    }

    static func run() async throws {
        // The made-up day ends at three in the afternoon, at whatever hour this runs: the last time it was that late here.
        let now = Calendar.current.nextDate(after: Date(), matching: DateComponents(hour: 15, minute: 0), matchingPolicy: .nextTime, direction: .backward)!
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("RecallDescribe-" + UUID().uuidString)
        try fm.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: home) }
        let chrome = home.appendingPathComponent("Synthetic.sqlite")
        func sql(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }
        var statement = "CREATE TABLE urls(last_visit_time INTEGER,url TEXT,title TEXT,hidden INTEGER);"
        for page in pages {
            statement += "INSERT INTO urls VALUES(\((time(page.when, now: now) + 11_644_473_600_000) * 1000),\(sql(page.url)),\(sql(page.title)),0);"
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = ["-batch", "-bail", "-init", "/dev/null", chrome.path, statement]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure("Could not write synthetic browser history") }

        let db = try Memory(path: ":memory:", key: String(repeating: "5d", count: 32))
        var prefs = Preferences()
        prefs.browser = true
        prefs = try db.request("configure", ["preferences": try prefs.object()])
        let report: ImportReport = try db.request("sync", ["scope": "browser", "home": home.path, "snapshot": chrome.path])
        guard report.errors.isEmpty else { throw Failure("Synthetic history failed to import") }
        let stored: [Entry] = try db.request("list", ["filter": "search", "limit": 100])
        let ids = Dictionary(uniqueKeysWithValues: pages.compactMap { p in stored.first { $0.url == p.url }.map { ($0.id, p.id) } })
        guard ids.count == pages.count else {
            throw Failure("Imported \(ids.count) of \(pages.count) pages, missing \(pages.filter { p in !ids.values.contains(p.id) }.map(\.id))")
        }
        func key(_ r: Reference) -> String { ids[r.entry.id] ?? "other" }

        var rows = [Row]()
        for (n, c) in cases.enumerated() {
            var row = Row(id: c.id, split: n.isMultiple(of: 2) ? "dev" : "holdout")
            let t = now.ms
            let began = DispatchTime.now().uptimeNanoseconds
            let refs = try await Resolve.gather(memory: db, prefs: prefs, prompt: c.prompt, project: "", trail: [], words: [], start: t, now: t)
            row.ms = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6
            let selected = refs.filter(\.selected)
            row.picked = selected.map(key)
            row.offered = refs.map(key)
            row.inserted = selected.compactMap { Draft.automatic($0, trail: [], start: t, crossProject: false, now: t) }.map(key)
            row.wrongInsert = row.inserted.contains { !c.mayInsert || !c.want.contains($0) }
            row.correct = c.want.isEmpty ? row.picked.isEmpty : row.picked.count == 1 && c.want.contains(row.picked[0])
            rows.append(row)
        }

        func line(_ label: String, _ rs: [Row]) -> String {
            let byId = Dictionary(uniqueKeysWithValues: cases.map { ($0.id, $0) })
            let positive = rs.filter { !byId[$0.id]!.want.isEmpty }
            let decoys = rs.filter { byId[$0.id]!.want.isEmpty }
            let insertable = positive.filter { byId[$0.id]!.mayInsert }
            let times = rs.map(\.ms).sorted()
            func pct(_ p: Double) -> String { String(format: "%.1f", times[max(0, Int(ceil(p * Double(times.count))) - 1)]) }
            return [
                label,
                "correct \(rs.filter(\.correct).count)/\(rs.count)",
                "found \(positive.filter(\.correct).count)/\(positive.count)",
                "in pop-up \(positive.filter { r in r.offered.contains { byId[r.id]!.want.contains($0) } }.count)/\(positive.count)",
                "inserted right \(insertable.filter { !$0.inserted.isEmpty && !$0.wrongInsert }.count)/\(insertable.count)",
                "wrong inserts \(rs.filter(\.wrongInsert).count)",
                "decoys selected \(decoys.filter { !$0.picked.isEmpty }.count)/\(decoys.count)",
                "decoys eligible \(decoys.filter { !$0.inserted.isEmpty }.count)/\(decoys.count)",
                "ms p50 \(pct(0.5)) p95 \(pct(0.95))",
            ].joined(separator: "  |  ")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let out = try rows.map { String(decoding: try encoder.encode($0), as: UTF8.self) }.joined(separator: "\n") + "\n"
        try fm.createDirectory(atPath: ".work", withIntermediateDirectories: true)
        try Data(out.utf8).write(to: URL(fileURLWithPath: ".work/describe-results.jsonl"))
        print(line("all", rows))
        print(line("dev", rows.filter { $0.split == "dev" }))
        print(line("holdout", rows.filter { $0.split == "holdout" }))
        for r in rows where !r.correct || r.wrongInsert {
            print(r.id, r.split, "picked", r.picked, "offered", r.offered, "inserted", r.inserted)
        }
        if rows.contains(where: \.wrongInsert) { exit(1) }
    }
}
