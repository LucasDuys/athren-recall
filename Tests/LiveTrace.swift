import AppKit
import SwiftUI
import Vision

// L02–L06 and Q20. Start at the confirmed sample boundary, before
// Watcher serializes its writes. Never start the live watcher or import from
// the signed-in user's home. This does not measure OS event or agent delivery.
@main @MainActor enum LiveTrace {
    // A very fast import can finish before the next simulated visit begins.
    // Require 100 measured overlaps even when some of the 120 imports finish early.
    static let visits = 120
    nonisolated static let batch = 192

    static func main() async {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        Assets.register()
        do {
            if CommandLine.arguments.dropFirst().first == "--tab-timing" {
                try await run("baseline")
                try await run("current")
                return
            }
            if CommandLine.arguments.dropFirst().first == "--aged" {
                if CommandLine.arguments.count == 2 {
                    try await replay(Memory(path: ":memory:", key: String(repeating: "6", count: 64)), rows: 0)
                } else {
                    let url = URL(fileURLWithPath: CommandLine.arguments[2])
                    guard url.lastPathComponent == "replay", url.deletingLastPathComponent().lastPathComponent.hasPrefix("release-million-")
                    else {
                        throw Failure("Expected a disposable stress-test index")
                    }
                    try await replay(Memory(path: url.path, key: String(repeating: "0123456789abcdef", count: 4)), rows: 1_000_000)
                }
                return
            }
            for mode in ["idle", "indexing", "closed", "forward", "reverse", "controls"] {
                try await run(mode)
            }
            try await replay(Memory(path: ":memory:", key: String(repeating: "6", count: 64)), rows: 0)
        } catch {
            print("LiveTrace FAILED ·", error.localizedDescription)
            exit(1)
        }
    }

    static func run(_ mode: String) async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("RecallTrace-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: home) }
        let db = try Memory(path: home.appendingPathComponent("trace.sqlite").path, key: String(repeating: "6", count: 64))
        var p = Preferences()
        p.agents = true
        p.library = false
        p.repositories = []
        p.semantics = false
        p.learning = false
        p.excluded_domains = ["excluded.test"]
        let _: Preferences = try await db.read("configure", ["preferences": try p.object()])
        let model = try Workspace(db)
        defer { model.stop() }
        switch mode {
        case "baseline", "current": try await cadence(model, baseline: mode == "baseline")
        case "idle", "indexing", "closed": try await measure(model, mode, home)
        case "controls": try await controls(model)
        default: try await handoff(model, mode, home)
        }
    }

    static func page(_ title: String, _ url: String, _ at: Int64 = Date().ms) -> Target {
        let e = Entry(at: at, kind: "page", app: "Google Chrome", title: title, url: url, source: "screen")
        return Target(entry: e, start: at, end: at, type: .glance)
    }

    static func enqueue(_ watcher: Watcher, _ t: Target, delay: Int = 0) {
        watcher.enqueue(t.type) {
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            return t
        }
    }

    // One fresh batch per sample, via the same encrypted writer as capture.
    // Timestamp the actual read() call, not the creation/lifetime of the task.
    static func indexing(_ home: URL, _ db: Memory, _ index: Int, aged: Workspace? = nil) async throws -> Task<ClosedRange<Double>, Error> {
        let folder = home.appendingPathComponent(".codex")
        let path = folder.appendingPathComponent("history.jsonl")
        if index == 0 {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data().write(to: path)
        }
        let file = try FileHandle(forWritingTo: path)
        defer { try? file.close() }
        try file.seekToEnd()
        var body = ""
        let base = Date().ms / 1000 - 86400
        for k in 0..<batch {
            let n = index * batch + k
            body += "{\"ts\":\(base - Int64(n)),\"text\":\"Validate fixture archive packet \(n) against the reference checksum.\"}\n"
        }
        try file.write(contentsOf: Data(body.utf8))
        let (ready, signal) = AsyncStream<Void>.makeStream()
        let job = Task.detached {
            let begin = CACurrentMediaTime()
            signal.finish()
            let result: ImportReport = try await db.read(
                "sync", ["scope": "agents", "home": home.path, "snapshot": ""])
            let finish = CACurrentMediaTime()
            guard result.errors.isEmpty, result.added == batch else { throw Failure("Import \(index) added \(result.added) events") }
            if let aged {
                guard result.trimming == true else { throw Failure("What is past its days was not noticed") }
                await aged.refreshAfterImport(result, full: false)
            }
            return begin...finish
        }
        for await _ in ready {}
        try await Task.sleep(for: .milliseconds(1))
        return job
    }

    static func stats(_ samples: [Double]) -> String {
        let x = samples.sorted()
        func rank(_ p: Double) -> Double { x[Int(ceil(p * Double(x.count))) - 1] }
        return String(format: "n %d p50 %.1f p95 %.1f max %.1f ms", x.count, rank(0.5), rank(0.95), rank(1))
    }

    @MainActor final class Display {
        let window: NSWindow
        let host: NSHostingView<Dashboard>
        var last: Data?
        var changes = 0
        var labels = 0
        var retries = 0

        init(_ model: Workspace) {
            let box = NSRect(x: 0, y: 0, width: 1170, height: 792)
            window = NSWindow(contentRect: box, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            host = NSHostingView(rootView: Dashboard(model: model))
            host.sizingOptions = []
            host.frame = box
            window.contentView = host
        }

        func contains(_ value: String, in item: Any, depth: Int = 0) -> Bool {
            guard depth < 16, let node = item as? NSAccessibilityProtocol else { return false }
            let texts = [node.accessibilityLabel(), node.accessibilityTitle(), node.accessibilityValue() as? String]
            if texts.contains(where: { $0?.contains(value) == true }) { return true }
            return node.accessibilityChildren()?.contains { contains(value, in: $0, depth: depth + 1) } == true
        }

        // A changed bitmap alone can be blank during the first fade. Require
        // the title AND the site in the rendered row, including same-name tabs.
        func paint(_ entry: Entry) async throws -> Double {
            var lines = [String]()
            for attempt in 0..<6 {
                if attempt > 0 {
                    retries += 1
                    try await Task.sleep(for: .milliseconds(16))
                }
                let bitmap = try snapshot()
                let time = CACurrentMediaTime()
                guard let image = bitmap.cgImage, let bytes = bitmap.bitmapData else { throw Failure("No Activity pixels") }
                lines = try await Task.detached {
                    let request = VNRecognizeTextRequest()
                    request.recognitionLanguages = ["en-US"]
                    request.usesLanguageCorrection = false
                    request.recognitionLevel = .accurate
                    try VNImageRequestHandler(cgImage: image).perform([request])
                    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                }.value
                // Vision may read digits in pane0.test or pane1.test as letters.
                let sites = lines.map {
                    $0.replacingOccurrences(of: "O", with: "0").replacingOccurrences(of: "I", with: "1")
                        .replacingOccurrences(of: "l", with: "1")
                }
                guard lines.contains(entry.title), sites.contains(entry.site) else { continue }
                let data = Data(bytes: bytes, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
                if let last, last != data { changes += 1 }
                last = data
                if contains(entry.title, in: host) { labels += 1 }
                return time
            }
            throw Failure("Activity crop did not show \(entry.title) and \(entry.site) · \(lines)")
        }
        private func snapshot() throws -> NSBitmapImageRep {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            CATransaction.flush()
            // Session leads put the website before the title, to the left of
            // the flat list's time column. Include both without the icon.
            let box = NSRect(x: 256, y: host.isFlipped ? 195 : host.bounds.height - 283, width: 382, height: 88)
            guard !window.isVisible, let bitmap = host.bitmapImageRepForCachingDisplay(in: box) else {
                throw Failure("Offscreen Activity unavailable")
            }
            host.cacheDisplay(in: box, to: bitmap)
            return bitmap
        }
    }

    // Start the clock *before* the timer fires. Only the foreground tab and
    // five-millisecond browser read are simulated. No system events are sent.
    @MainActor private final class TabProbe {
        let watcher: Watcher
        let baseline: Bool
        var item: Target?
        var changed = 0.0, sampled: Double?
        var last: Int64 = 0
        var reads = 0
        var rate: Double { baseline ? 0.4 : TabPolling.interval }

        init(_ watcher: Watcher, baseline: Bool) { self.watcher = watcher; self.baseline = baseline }

        func tick() {
            guard var item else { return }
            let now = Date().ms, elapsed = now - last, idle = CACurrentMediaTime() - changed
            let due = baseline ? idle <= 12 && elapsed >= 340 : TabPolling.due(elapsed: elapsed, idle: idle)
            guard due else { return }
            last = now
            reads += 1
            if sampled == nil { sampled = CACurrentMediaTime() }
            item.start = now; item.end = now; item.entry.at = now
            LiveTrace.enqueue(watcher, item, delay: 5)
        }
    }

    private static func cadence(_ model: Workspace, baseline: Bool) async throws {
        let display = Display(model)
        defer { display.window.close() }
        model.dashboardVisible = true
        model.show(.activity, filter: "all")
        await model.loaded()
        display.host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(470))
        let probe = TabProbe(model.watcher, baseline: baseline)
        let timer = Timer(timeInterval: probe.rate, repeats: true) { _ in Task { @MainActor in probe.tick() } }
        timer.tolerance = probe.rate * 0.12
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }
        var pending = [Double](), ready = [Double](), painted = [Double]()
        for i in 0..<visits {
            try await Task.sleep(for: .milliseconds(10 + (i * 37) % 140))
            let slot = i % 15 == 2 ? i - 2 : i
            let name = i % 15 == 1 ? i - 1 : slot
            let change = page("Trace \(name) archive", "https://pane\(slot).test/view")
            let start = CACurrentMediaTime()
            probe.changed = start; probe.item = change; probe.sampled = nil
            while probe.sampled == nil && CACurrentMediaTime() - start < 1 { try await Task.sleep(for: .milliseconds(1)) }
            guard let detected = probe.sampled else { throw Failure("Sampling timed out") }
            pending.append((detected - start) * 1000)
            let trail = await model.watcher.recent(through: Date().ms)
            ready.append((CACurrentMediaTime() - start) * 1000)
            guard let e = trail.last?.entry, e.id > 0, e.url == change.entry.url, e.title == change.entry.title,
                trail.count == min(i + 1, 96)
            else { throw Failure("Unexpected foreground trail on \(i)") }
            await model.loaded()
            guard model.rows.first == e else { throw Failure("Unexpected first result on \(i)") }
            let time = try await display.paint(e)
            painted.append((time - start) * 1000)
        }
        print("Timer \(probe.rate)s · simulated tabs and 5 ms read · real storage and Vision checks · \(probe.reads) total reads")
        print("Switch to sample", stats(pending))
        print("Switch to resolver", stats(ready))
        print("Switch to painted title and site", stats(painted))
        guard baseline || painted.sorted()[Int(ceil(Double(visits) * 0.95)) - 1] <= 250 else { throw Failure("Slow Activity updates") }
    }


    static func measure(_ model: Workspace, _ mode: String, _ home: URL) async throws {
        let aged = mode == "million"
        let busy = mode == "indexing" || aged, closed = mode == "closed"
        let db = model.memory, watcher = model.watcher
        let display = closed ? nil : Display(model)
        defer { display?.window.close() }
        model.dashboardVisible = !closed
        if let display {
            model.show(.activity, filter: "all")
            await model.loaded()
            if aged && model.rows.count != 48 { throw Failure("Could not reopen the first 48 Activity rows") }
            display.host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(460))
        }
        var available = [Double](), painted = [Double](), imports = [Double]()
        var expected = [Entry]()
        for i in 0..<visits {
            let job = busy ? try await indexing(home, db, i, aged: aged ? model : nil) : nil
            let slot = i % 15 == 2 ? i - 2 : i  // A, B, A
            let name = i % 15 == 1 ? i - 1 : slot  // identical titles, distinct hosts
            let t = page("Trace \(name) archive", "https://pane\(slot).test/view")
            let begin = CACurrentMediaTime()
            enqueue(watcher, t, delay: i % 13 == 4 ? 37 : 0)
            if i % 3 == 0 { enqueue(watcher, t) }
            let trail = await watcher.recent(through: t.start)
            let ready = CACurrentMediaTime()
            let interval = try await job?.value
            let eligible = interval?.contains(begin) ?? true
            guard let e = trail.last?.entry, e.id > 0, e.at == t.start, e.title == t.entry.title, e.url == t.entry.url else {
                throw Failure("\(mode) resolver missed or misbound visit \(i) · \(model.problem)")
            }
            expected.append(e)
            guard trail.map(\.entry) == Array(expected.suffix(96)) else { throw Failure("\(mode) trail order or duplicate at \(i)") }
            if eligible {
                available.append(1000 * (ready - begin))
                if let interval { imports.append(1000 * (interval.upperBound - interval.lowerBound)) }
            }
            if let display {
                await model.loaded()
                guard model.displayedFilter == "all", model.rows.first == e else { throw Failure("\(mode) Activity missed visit \(i)") }
                let paintedAt = try await display.paint(e)
                if eligible { painted.append(1000 * (paintedAt - begin)) }
            } else {
                guard model.rows.isEmpty else { throw Failure("Hidden dashboard reloaded") }
                try await Task.sleep(for: .milliseconds(3))
            }
        }
        guard available.count >= 100 else { throw Failure("Only \(available.count) samples overlapped real sync calls") }
        let stored: [Entry] = try await db.read("list", ["filter": "all", "limit": 300])
        let newest = Array(expected.reversed())
        func fromTrace(_ e: Entry) -> Bool { e.source == "screen" && e.at >= expected[0].at }
        guard stored.filter(fromTrace) == newest, Set(newest.map(\.id)).count == visits else {
            throw Failure("\(mode) persisted visit order/count mismatch")
        }
        if closed {
            model.dashboardVisible = true
            model.show(.activity, filter: "all")
            await model.loaded()
        }
        while model.rows.count < visits && model.more {
            let before = model.rows.count
            model.refresh(append: true)
            await model.loaded()
            guard model.rows.count > before else { throw Failure("Pagination stalled") }
        }
        guard model.rows.filter(fromTrace) == newest else { throw Failure("\(mode) Activity order/count mismatch") }
        print(mode, visits, "visits · missed 0 duplicate 0 misordered 0 misbound 0 · resolver", stats(available))
        if let display {
            print(
                mode, "Activity offscreen layout + raster", stats(painted), "· changed row crops", display.changes,
                "of", visits - 1, "· AX labels", display.labels)
            guard display.changes == visits - 1 else { throw Failure("Unchanged Activity row pixels") }
            print(mode, "Vision verified", visits, "titles and sites · extra captures", display.retries)
        }
        if busy { print("Codex imported", batch * visits, "· overlapping sync intervals", stats(imports)) }
        if aged {
            func total() async throws -> Int { let summary: Summary = try await db.read("summary"); return summary.total }
            let left = try await total(), removed = 1_000_000 + (batch + 1) * visits - left
            // No import now: only the app's own steps, one a second.
            try await Task.sleep(for: .seconds(3))
            let alone = left - (try await total())
            print("At 1M · 48-row cold reopen ·", removed, "items past their days removed between foreground writes,", alone, "more without an import")
            guard removed > 0, alone > 0 else { throw Failure("The clean-up made no progress") }
        }
        // The p95 goal is measured from the confirmed sample boundary here.
        // A single multi-second stall must fail even when p95 looks healthy.
        for sample in [available, painted] where !sample.isEmpty {
            guard sample.filter({ $0 > 250 }).count * 20 <= sample.count, sample.allSatisfy({ $0 < 1000 }) else {
                throw Failure("\(mode) foreground update exceeded the latency budget")
            }
        }
    }

    static func handoff(_ model: Workspace, _ mode: String, _ home: URL) async throws {
        let w = model.watcher
        let now = Date().ms
        let reverse = mode == "reverse"
        let x = page("Timeline animation", "https://x.com/fixture/status/2130223343630475714", now - (reverse ? 1000 : 2140))
        let ops = page("Reports sidebar", "https://ops.tandem.example/reports", now - (reverse ? 2140 : 1000))
        let detour = page("Train times", "https://rail.test/weather", now - 1140)
        let order = reverse ? [ops, detour, x] : [x, detour, ops]
        let job = try await indexing(home, model.memory, 0)
        enqueue(w, order[0], delay: 32)
        enqueue(w, order[1])
        enqueue(w, order[2])
        w.transition(to: nil, at: now, trusted: true, protected: false)
        let begin = CACurrentMediaTime()
        let trail = await w.recent(through: now)
        let sync = try await job.value
        guard trail.map(\.entry.url) == order.map(\.entry.url), trail.map(\.duration) == [1000, 140, 1000] else {
            throw Failure("Delayed result crossed a visit")
        }
        let cutoff = await w.recent(through: order[0].start + 500)
        guard cutoff.count == 1, cutoff.first?.duration == 500 else { throw Failure("Future target leaked into earlier draft") }
        let prompt = "Use that animation on this sidebar."
        func resolve(_ text: String) async throws -> [Reference] {
            try await Resolve.gather(memory: model.memory, prefs: model.prefs, prompt: text, project: "", trail: trail, words: [], start: now)
        }
        let found = try await resolve(prompt)
        let auto = found.compactMap { Draft.automatic($0, trail: trail, start: now, crossProject: false) }
        let draft = Draft.compose(prompt, auto)
        guard auto.map(\.entry.url) == [x.entry.url, ops.entry.url], auto.map(\.label) == ["that animation", "this sidebar"],
            draft.hasPrefix(prompt), draft.contains(x.entry.url), draft.contains(ops.entry.url), !draft.contains(detour.entry.url)
        else { throw Failure("\(mode) wrong binding \(found.map { ($0.label, $0.entry.url, $0.selected) })") }
        let unrelated = try await resolve("Calculate the molar mass of helium.")
        guard unrelated.isEmpty else { throw Failure("Prompt carryover") }
        print(
            mode, "synthetic 1s visits · exact X → Reports sidebar · distractor and unrelated ignored · handoff began during sync",
            sync.contains(begin))
    }

    static func agedSurface(_ db: Memory) async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("RecallAged-\(UUID())")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: home) }
        let model = try Workspace(db)
        defer { model.stop() }
        try await measure(model, "million", home)
    }

    static func replay(_ db: Memory, rows: Int) async throws {
        let summary: Summary = try db.request("summary")
        guard summary.total == rows else { throw Failure("Unexpected initial corpus size") }
        if rows > 0 { try await agedSurface(db) }
        var prefs: Preferences = try db.request("preferences")
        let watcher = Watcher(memory: db, preferences: prefs)
        var saved = 0
        watcher.recorded = { _ in saved += 1 }
        let earlier = String(repeating: "c07acafe", count: 5)
        let current = String(repeating: "d472cafe", count: 5)
        func index(_ symbol: String, _ commit: String, ago: Int64) throws {
            let e = Pattern(
                id: symbol, project: "Horizon", category: "Component", title: "Reports sidebar", summary: "Reports navigation",
                path: "Panel.swift", symbol: symbol, commit: commit, version: "1.0",
                link: "https://github.com/example/ui/blob/" + commit + "/Panel.swift",
                preview: "struct " + symbol + (commit == earlier ? " { let old: Bool }" : " {}"),
                constraints: "", dependencies: [], line: 42, at: Date().ms - ago)
            let count: Int = try db.request("patterns", ["patterns": try [e].object(), "root": "/fixture"])
            guard count == 1 else { throw Failure("Index failed") }
        }
        let prompt = "Use that animation on this sidebar."
        func gather(_ text: String, _ now: Int64) async throws -> [Reference] {
            try await Resolve.gather(
                memory: db, prefs: prefs, prompt: text, project: "Horizon",
                trail: await watcher.recent(through: now), words: [], start: now, now: now)
        }
        func handoff(at now: Int64) async throws -> String {
            let x = page("Timeline animation", "https://x.com/fixture/status/2130223343630475714", now - 2140)
            let ops = page("Reports sidebar", "https://ops.tandem.example/reports", now - 1000)
            for t in [x, page("Rail", "https://rail.test/weather", now - 1140), ops] {
                enqueue(watcher, t)
                enqueue(watcher, t)
            }
            watcher.transition(to: nil, at: now, trusted: true, protected: false)
            let refs = try await gather(prompt, now)
            let live = await watcher.recent(through: now)
            let safe = refs.compactMap { Draft.automatic($0, trail: live, start: now, crossProject: false, now: now) }
            guard live.count <= 96, safe.map(\.entry.url) == [x.entry.url, ops.entry.url],
                safe.map(\.label) == ["that animation", "this sidebar"],
                refs.allSatisfy({ !$0.entry.url.contains(earlier) && $0.entry.kind != "revision" })
            else {
                throw Failure("Wrong destinations after \(saved) visits")
            }
            guard try await gather("Calculate the molar mass of helium.", now).isEmpty else { throw Failure("Context carried over") }
            return Draft.compose(prompt, safe)
        }
        try index("OldRail", earlier, ago: 8_000_000_000)
        let base = Date().ms - 55_000
        let before = try await handoff(at: base)
        for i in 0..<2400 {
            let t = page("Transit \(i)", "https://rail.test/view/\(i)", base + Int64(i * 20))
            enqueue(watcher, t)
            enqueue(watcher, t)
            if i % 16 == 15 { _ = await watcher.recent(through: t.start) }
        }
        try index("ReportsSidebar", earlier, ago: 30_000_000)
        try index("ReportsSidebar", current, ago: 3_600_000)
        let now = Date().ms
        let after = try await handoff(at: now)
        guard after == before, saved == 2406 else { throw Failure("Duplicate or stale visit · \(saved) writes") }
        let latest = try await gather("Find ReportsSidebar", now).filter { $0.entry.source == "library" }
        let stale = try await gather("Find OldRail", now)
        let oldQuery = "Use the previous version of ReportsSidebar"
        let history = try await gather(oldQuery, now).filter { $0.entry.source == "library" }
        guard latest.count == 1, latest[0].entry.url.contains(current), latest[0].selected,
            stale.isEmpty, history.count == 1, history[0].entry.earlierCommit == earlier,
            history[0].uncertain, !history[0].selected, Draft.compose(oldQuery, history) == oldQuery
        else { throw Failure("Unexpected revision after rename") }
        prefs.library = false
        let _: Preferences = try db.request("configure", ["preferences": try prefs.object()])
        guard try await gather(oldQuery, now).isEmpty else { throw Failure("History survived revocation") }
        print(
            "Aged replay · \(rows) initial rows, 2406 writes for 4812 samples, 2 identical links, rename and manual revision passed, revoked and unrelated empty"
        )
    }

    static func controls(_ model: Workspace) async throws {
        let w = model.watcher
        model.dashboardVisible = true
        model.show(.activity, filter: "all")
        await model.loaded()
        let late = page("Delayed sample", "https://late.test/")
        enqueue(w, late, delay: 38)
        try await Task.sleep(for: .milliseconds(2))
        func toggle() async throws {
            model.togglePause()
            while model.configuring { try await Task.sleep(for: .milliseconds(3)) }
        }
        try await toggle()
        guard model.prefs.paused else { throw Failure("Pause failed") }
        enqueue(w, page("Paused", "https://paused.test/"))
        let paused = await w.recent(through: Date().ms)
        try await toggle()
        try await Task.sleep(for: .milliseconds(45))
        // Failed foreground checks (background reload/cancelled swipe) yield no sample.
        w.enqueue(.glance) { nil }
        enqueue(w, page("Excluded", "https://sub.excluded.test/"))
        let hidden = await w.recent(through: Date().ms)
        let kept = page("Temporary marker", "https://once.test/")
        enqueue(w, kept)
        let trail = await w.recent(through: Date().ms)
        await model.loaded()
        guard paused.isEmpty, hidden.isEmpty, trail.count == 1, let e = trail.first?.entry, e.url == kept.entry.url, model.rows == [e]
        else { throw Failure("Private or paused sample retained, or resume failed") }
        enqueue(w, late, delay: 40)
        await model.change("forget", e).value
        let forgotten = await w.recent(through: Date().ms)
        await model.loaded()
        try await Task.sleep(for: .milliseconds(45))
        let rows: [Entry] = try await model.memory.read("list", ["filter": "all"])
        guard forgotten.isEmpty, rows.isEmpty, model.rows.isEmpty, model.problem.isEmpty else { throw Failure("Forgotten sample returned") }
        print("Pause, resume, nil foreground, delayed invalidation, private, excluded and forgotten samples absent")
    }
}
