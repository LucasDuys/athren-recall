import Foundation
import CoreGraphics

@MainActor enum HybridTests {
    static func reuse(_ a: String, _ b: String) -> String {
        "Remember how we handled onboarding in \(a)? Let's use that approach here, but with the motion from the \(b) landing page."
    }

    static func run() async throws {
        try await cutoff()
        func check(_ ok: Bool, _ why: String) throws { if !ok { throw Failure("Hybrid recall · " + why) } }
        let db = try Memory(path: ":memory:", key: String(repeating: "6", count: 64))
        var prefs = Preferences()
        prefs.semantics = false
        let now = Date().ms
        let old = "https://x.com/bluefin/status/45123678"
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("recall-hybrid-\(UUID())")
        let folder = home.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        let event: [String: Any] = ["ts": yesterday.ms / 1000, "text": "Bluefin elastic tabs \(old)"]
        var line = try JSONSerialization.data(withJSONObject: event)
        line.append(10)
        try line.write(to: folder.appendingPathComponent("history.jsonl"))
        let report: ImportReport = try db.request("sync", ["home": home.path, "scope": "agents"])
        try check(report.added == 1 && report.errors.isEmpty, "synthetic history")
        let click = Entry(
            at: now - 900, kind: "click", app: "Google Chrome", title: "Operations", text: "Save · button",
            url: "https://ops.tandem.example/tasks", project: "Tandem Ops", source: "screen")
        let wrong = Entry(
            at: now - 3500, kind: "post", app: "Google Chrome", title: "Today's Bluefin elastic tabs",
            url: "https://x.com/bluefin/status/99123344", source: "screen")
        let trail = [
            Target(entry: wrong, start: wrong.at, end: wrong.at + 900, type: .glance),
            Target(entry: click, rect: CGRect(x: 20, y: 30, width: 70, height: 24), start: click.at, end: click.at, type: .click),
        ]
        func resolve(_ text: String, project: String = "Tandem Ops") async throws -> [Reference] {
            try await Resolve.gather(memory: db, prefs: prefs, prompt: text, project: project, trail: trail, words: [], start: now, now: now)
        }
        for query in ["Make this button like yesterday’s Bluefin tweet", "Apply the Bluefin tweet from yesterday to this button"] {
            let refs = try await resolve(query)
            try check(refs.filter(\.selected).map(\.entry.url) == [click.url, old], "current button plus yesterday's post")
            let safe = refs.compactMap { Draft.automatic($0, trail: trail, start: now, crossProject: false, now: now) }
            try check(safe.map(\.entry.url) == [click.url], "older links still need review")
            try check(Draft.compose(query, refs).hasPrefix(query + "\n\n"), "preserve the prompt")
        }
        let history = try await resolve("Find the Bluefin tweet from yesterday")
        try check(history.filter(\.selected).map(\.entry.url) == [old], "historical request ignores the pointer")
        let missing = try await resolve("Make this Bluefin button like yesterday’s unknown Nebula tweet")
        try check(!missing.contains(where: { $0.entry.kind == "post" }), "no weak historical substitute")

        let patterns: [[String: Any]] = ["driftGauge", "driftGaugeFactory"].map { name in
            [
                "id": name, "category": "Component", "project": "Tandem Ops", "title": "Displacement meter",
                "symbol": name, "summary": "Gauge", "path": "\(name).ts", "line": 7, "at": now,
                "link": "https://example.test/fixtures/\(name).ts",
            ]
        }
        let count: Int = try db.request("patterns", ["patterns": patterns, "root": "/fixtures"])
        try check(count == 2, "synthetic patterns")
        let matches = try await resolve("Find driftGauge")
        let exact = matches.filter { $0.entry.source == "library" }
        try check(exact.count == 1 && exact[0].selected && exact[0].entry.url.hasSuffix("/driftGauge.ts#L7"), "exact declaration")
        try check(Draft.automatic(exact[0], trail: trail, start: now, crossProject: true) == nil, "local code stays local")
        let foreign = try await resolve("driftGauge", project: "Fernworks")
        try check(foreign.count == 1 && foreign[0].uncertain && !foreign[0].selected, "cross-project review")
        let paired = try await resolve("Compare driftGauge with driftGaugeFactory and driftGauge")
        try check(paired.filter(\.selected).count == 2 && Set(paired.map(\.destination)).count == 2, "distinct symbols only")
        try check(try await resolve("Find driftGauge but don't attach context").isEmpty, "opt-out precedes library lookup")
        let other: [String: Any] = [
            "id": "pumice", "category": "Feature", "project": "Hawthorn", "title": "Shipment updates", "symbol": "trackParcel",
            "summary": "Trace a package", "path": "api.ts", "line": 12, "at": now, "link": "https://example.test/fixtures/api.ts",
        ]
        let _: Int = try db.request("patterns", ["patterns": [other], "root": "/other"])
        let prompt = "Reuse the Hawthorn trackParcel feature here."
        let limited = try await resolve(prompt, project: "Skylark")
        try check(limited.count == 1 && limited[0].uncertain && !limited[0].selected, "named project still needs access")
        prefs.cross_project = true
        let reuse = try await resolve(prompt, project: "Skylark")
        try check(reuse.count == 1 && reuse[0].selected && reuse[0].entry.url.hasSuffix("/api.ts#L12"), "named cross-project reuse")
        try check(Draft.automatic(reuse[0], trail: [], start: now, crossProject: true) == nil, "reuse does not confer sharing")
        prefs.cross_project = false
        prefs.library = false
        try check(try await resolve("Find driftGauge").isEmpty, "library disabled")
        prefs.library = true
        try check(try await resolve("Solve a quadratic equation").isEmpty, "unrelated query")
        let _: Bool = try db.request("reject", ["id": exact[0].entry.id])
        try check(try await resolve("Find driftGauge").isEmpty, "rejection and prefix collisions")
        try await revisionIntent()
        try await savedMotion()
        try await separateProjects("Fernworks", "Tandem")
        try await separateProjects("Petrel", "Windward")
        print("Hybrid pointing, history and exact pattern checks passed")
    }

    private static func savedMotion() async throws {
        let db = try Memory(path: ":memory:", key: String(repeating: "5", count: 64))
        var prefs = Preferences()
        prefs.visuals = true
        let _: Preferences = try db.request("configure", ["preferences": try prefs.object()])
        let url = "https://x.com/motion/status/8362316989937654301"
        let prompt = "the one that overshoots"
        let entry = Entry(
            at: Date().ms - 1800, kind: "clip", app: "Google Chrome", title: "Springy menu",
            text: "Peak change 6% · Motion overshoots by ≈55 pt at 0.50 s, then settles", url: url, source: "screen")
        func check(_ ok: Bool, _ why: String) throws { if !ok { throw Failure("Saved motion · " + why) } }
        func capture() throws -> Entry {
            let id: Int64 = try db.request("clip", ["event": try entry.object(), "details": ["frames": ["synthetic"]]])
            return try db.request("get", ["id": id])
        }
        func find(_ text: String) async throws -> [Reference] {
            try await Resolve.gather(memory: db, prefs: prefs, prompt: text, project: "", trail: [], words: [], start: Date().ms)
        }
        let saved = try capture()
        try await db.checkSources([saved])
        var wrong = entry
        wrong.id = saved.id
        do {
            try await db.checkSources([wrong])
            throw Failure("The unconfirmed clip timestamp was accepted.")
        } catch let error as Failure where error.localizedDescription.contains("source changed") {}
        _ = try await db.remember(Entry(at: Date().ms, kind: "page", app: "Google Chrome", title: "Jet overshoots the runway",
                                        url: "https://example.test/jet", source: "screen"))
        let refs = try await find(prompt)
        try check(Ghost.suggestions(refs).map(\.entry.id) == [saved.id], "only the saved measurement can be offered")
        try check(Draft.compose(prompt, refs) == prompt && refs.allSatisfy { !$0.selected }, "review first")
        var accepted = refs[0]
        accepted.selected = true; accepted.uncertain = false
        let composed = Draft.compose(prompt, [accepted])
        try check(composed.hasPrefix(prompt + "\n\n") && composed.contains("≈55 pt") && composed.contains(url), "Tab includes the evidence")
        try check(try await find(prompt + " the runway").allSatisfy { !$0.measuredMotion }, "unrelated meaning")
        let second = try capture()
        let tied = try await find(prompt)
        try check(Set(tied.map(\.entry.id)) == [saved.id, second.id] && Ghost.suggestions(tied).isEmpty, "no blind choice")
        let _: Bool = try db.request("forget", ["id": saved.id])
        do {
            try await db.checkSources([saved])
            throw Failure("Forgotten clip stayed valid.")
        } catch let error as Failure where error.localizedDescription.contains("source changed") {}
        try check(try await find(prompt).map(\.entry.id) == [second.id], "the other observation survives")
    }

    private static func cutoff() async throws {
        let db = try Memory(path: ":memory:", key: String(repeating: "6", count: 64))
        var prefs = Preferences()
        prefs.semantics = false
        let at = Date().ms - 30_000
        let post = Entry(
            at: at, kind: "post", app: "Google Chrome", title: "Bluefin elastic tabs animation",
            url: "https://x.com/bluefin/status/45123678", source: "screen")
        guard let saved = try await db.remember(post) else { throw Failure("Missing cutoff fixture") }
        let glimpse = Target(entry: saved, start: at, end: at, type: .glance)
        for trail in [[], [glimpse]] {
            func resolve(_ clock: Int64) async throws -> [Reference] {
                try await Resolve.gather(
                    memory: db, prefs: prefs, prompt: "Use the Bluefin elastic tabs animation from that tweet",
                    project: "", trail: trail, words: [], start: clock, now: clock)
            }
            guard try await resolve(at).contains(where: { $0.entry.url == post.url }) else { throw Failure("Missed the last valid visit") }
            guard try await resolve(at - 1).isEmpty else { throw Failure("A later visit changed an earlier prompt") }
        }
    }

    private static func revisionIntent() async throws {
        let db = try Memory(path: ":memory:", key: String(repeating: "8", count: 64))
        var prefs = Preferences()
        prefs.library = true; prefs.semantics = false
        let _: Preferences = try db.request("configure", ["preferences": try prefs.object()])
        let now = Date().ms
        func check(_ ok: Bool, _ why: String) throws { if !ok { throw Failure("Revision intent · " + why) } }
        func save(_ version: String, _ age: Int64, local: Bool = false) throws {
            let commit = String(repeating: version, count: 40)
            let row: [String: Any] = [
                "id": "request", "category": "Backend", "project": "Dune", "title": "Network retry implementation",
                "symbol": "retry", "summary": "Respect the request budget.", "path": "Net.swift", "line": 7,
                "version": version, "at": now - age, "commit": commit, "constraints": "Reads only.",
                "link": local ? "file:///fixture/Dune/Net.swift" : "https://github.com/example/demo/blob/\(commit)/Net.swift",
            ]
            let n: Int = try db.request("patterns", ["root": "/fixture/Dune", "patterns": [row]])
            try check(n == 1, "index")
        }
        func resolve(_ text: String, project: String = "Dune") async throws -> [Reference] {
            try await Resolve.gather(memory: db, prefs: prefs, prompt: text, project: project, trail: [], words: [], start: now, now: now)
        }
        let old = "Show the retry implementation from before the migration"
        let query = "Reuse our current retry implementation"
        try save("a", 86_400_000)
        try check(try await resolve(old).isEmpty, "never substitute a current implementation")
        try save("b", 50_000)
        let current = try await resolve(query)
        try check(current.count == 1 && current[0].selected && current[0].entry.url.contains(String(repeating: "b", count: 40)),
                  "same-project plain declaration")
        try check(Draft.automatic(current[0], trail: [], start: now, crossProject: false, now: now) == nil,
                  "matching a symbol grants no disclosure permission")
        let earlier = try await resolve(old)
        try check(earlier.count == 1 && earlier[0].entry.earlierCommit == String(repeating: "a", count: 40)
            && earlier[0].uncertain && !earlier[0].selected, "sole earlier revision for review")
        try check(try await resolve("Can we retry after lunch?").isEmpty, "ordinary verb")
        try check(try await resolve(query, project: "Rain").allSatisfy { !$0.selected }, "different project")
        try save("c", 1_000)
        try check(try await resolve(old).isEmpty, "unknown migration boundary")
        let exact = try await resolve("Show the retry implementation at commit aaaaaaaa")
        try check(exact.count == 1 && exact[0].entry.earlierCommit == String(repeating: "a", count: 40), "explicit revision")
        try save("d", 100, local: true)
        let local = try await resolve(query)
        let sha = String(repeating: "d", count: 40)
        try check(local.count == 1 && local[0].entry.libraryCommit == sha, "local revision")
        let row = local[0].entry
        let line = Draft.line(local[0])
        try check(line.contains("athren-recall://event/\(row.id)?commit=\(sha)") && !line.contains("/fixture/"), "local citation")
        try await db.checkSources([row])
        try save("e", 50, local: true)
        do {
            try await db.checkSources([row])
            throw Failure("A changed commit remained insertable.")
        } catch let error as Failure where error.localizedDescription.contains("source changed") {}
        let linked: Entry? = try await db.read("get", ["id": row.id, "commit": sha])
        try check(linked?.earlierCommit == sha && linked?.kind == "revision", "local citation follows prior commit")
        try await db.checkSources([linked!])
        let invalid: Entry? = try await db.read("get", ["id": row.id, "commit": String(repeating: "0", count: 40)])
        try check(invalid == nil, "missing citation never opens the current commit")
    }

    private static func separateProjects(_ first: String, _ second: String) async throws {
        func check(_ ok: Bool, _ why: String) throws { if !ok { throw Failure("Long-term recall · " + why) } }
        let db = try Memory(path: ":memory:", key: String(repeating: "6", count: 64))
        let now = Date().ms
        let day: Int64 = 86_400_000
        var prefs = Preferences()
        prefs.semantics = false
        prefs.days = 180
        func apply() throws { let _: Preferences = try db.request("configure", ["preferences": try prefs.object()]) }
        try apply()

        let home = FileManager.default.temporaryDirectory.appendingPathComponent("recall-reuse-\(UUID())")
        let folder = home.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let decision = "We decided to use a real task during onboarding"
        let event: [String: Any] = [
            "timestamp": now - 97 * day, "project": "/sandbox/" + first,
            "display": decision + ". Hedy is our product designer. I prefer a quiet welcome. When I say Rio bird, I mean Riobird.",
        ]
        var line = try JSONSerialization.data(withJSONObject: event)
        line.append(10)
        try line.write(to: folder.appendingPathComponent("history.jsonl"))
        func sync() throws -> ImportReport { try db.request("sync", ["home": home.path, "scope": "agents"]) }
        try check(try sync().added == 1, "read the dated prompt")
        let learned: [Entry] = try db.request("list", ["filter": "observed", "limit": 16])
        try check(Set(learned.map(\.kind)) == ["person", "preference", "correction", "decision"], "observations by type")
        func recall(_ prompt: String) async throws -> [Reference] {
            try await Resolve.gather(memory: db, prefs: prefs, prompt: prompt, project: "Indigo", trail: [], words: [], start: now, now: now)
        }
        let question = reuse(first, second)
        try check(try await recall("Who is Hedy?").isEmpty, "unendorsed person")
        for entry in learned { let _: Bool = try db.request("pin", ["id": entry.id]) }

        func pattern(_ project: String, _ name: String, _ title: String, _ kind: String, _ age: Int64) -> [String: Any] {
            [
                "id": project + name, "category": kind, "project": project, "title": title, "symbol": name,
                "summary": title, "path": name + ".tsx", "line": 22, "at": now - age,
                "link": "https://example.test/fixtures/\(project)/\(name).tsx",
            ]
        }
        // Both projects have both assets. Both decoys are more recent.
        let patterns = [
            pattern(first, "FirstRun", "Onboarding", "Feature", 110 * day),
            pattern(first, "Progress", "Landing page motion", "Motion", 4_000_000),
            pattern(second, "LandingReveal", "Landing page motion", "Motion", 27 * day),
            pattern(second, "CustomerFlow", "Onboarding", "Feature", 2 * day),
        ]
        let _: Int = try db.request("patterns", ["root": "/fixtures", "patterns": patterns])
        prefs.days = 30
        try apply()
        let locked = try await recall(question)
        try check(!locked.isEmpty && locked.allSatisfy { !$0.selected } && Draft.compose(question, locked) == question, "foreign review")
        prefs.cross_project = true
        try apply()
        let refs = try await recall(question)
        let chosen = refs.filter(\.selected)
        let expected = ["FirstRun", "LandingReveal"]
        try check(chosen.map(\.entry.kind) == ["decision", "feature", "motion"], "decision plus both implementations")
        try check(chosen.dropFirst().map(\.entry.patternSymbol) == expected, "avoid swapped projects")
        let body = Draft.compose(question, refs)
        try check(
            body.hasPrefix(question + "\n\n") && body.contains(decision) && body.contains("/\(first)/FirstRun.tsx#L22")
                && body.contains("/\(second)/LandingReveal.tsx#L22") && !body.contains("Hedy"), "only the requested excerpt and exact links")
        try check(refs.allSatisfy { Draft.automatic($0, trail: [], start: now, crossProject: true) == nil }, "no sharing by implication")
        let reverse = try await recall("Use the motion from the \(second) landing page with \(first) onboarding.")
        try check(reverse.filter(\.selected).map(\.entry.patternSymbol) == Array(expected.reversed()), "reverse order")
        try check(try await recall("Who is Hedy?").filter(\.selected).map(\.entry.kind) == ["person"], "endorsed role")
        try check(try await recall("What is my quiet welcome preference?").filter(\.selected).map(\.entry.kind) == ["preference"], "preference")
        try check(try await recall("Remember how we handled indexing in \(first)?").filter(\.selected).isEmpty, "unrelated decision")
        try check(try await recall("What is a hash map?").isEmpty, "next prompt")
        guard let parent = learned.first?.parent, let spelling = learned.first(where: { $0.kind == "correction" }) else {
            throw Failure("Missing source or correction")
        }
        let spoken = "Rio bird uses `Rio bird` in /Riobird/src."
        func corrected() throws -> String {
            let rules: [Entry] = try db.request("list", ["filter": "dictionary", "limit": 60])
            return Vocabulary.refine(spoken, corrections: rules)
        }
        try check(try corrected() == "Riobird" + spoken.dropFirst(8), "enabled dictionary preserves code")
        let _: Bool = try db.request("edit", ["id": spelling.id, "body": "RiobirdStudio"])
        try check(try corrected() == "RiobirdStudio" + spoken.dropFirst(8), "edit a spelling")
        let _: Bool = try db.request("pin", ["id": spelling.id])
        try check(try corrected() == spoken, "disable a spelling")
        let _: Bool = try db.request("forget", ["id": parent])
        prefs.days = 180
        try apply()
        _ = try sync()
        try check(try await recall("Who is Hedy?").isEmpty, "forget provenance and reindex")
        try check(try await recall(question).allSatisfy { $0.entry.source == "library" }, "forget includes decisions")
        try check(try corrected() == spoken, "forgotten dictionary remains absent")
        print("\(first) + \(second) · 1 hour to 110 days · 2 exact project links + endorsed decision, reversed, scoped, pruned, forgotten")
    }
}
