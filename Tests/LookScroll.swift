import AppKit
import SwiftUI

// How long the main thread works per scroll step in the big screens, with a large made-up store. Nothing is shown: the
// window is never ordered in. Layout only (no drawing to a display), so real scrolling is at least this slow.
@MainActor enum LookScroll {
    static func scrolls(_ v: NSView) -> [NSScrollView] {
        if let s = v as? NSScrollView { return [s] }
        return v.subviews.flatMap { scrolls($0) }
    }
    static func stats(_ label: String, _ values: [Double]) {
        let sorted = values.sorted().map { ($0 * 10000).rounded() / 10 }
        guard !sorted.isEmpty else { return print(label, "nothing measured") }
        print(label, "· steps", sorted.count, "· ms median", sorted[sorted.count / 2], "p95", sorted[Int(Double(sorted.count - 1) * 0.95)], "max", sorted.last!,
              "· over 16.7 ms:", sorted.filter { $0 > 16.7 }.count)
    }
    static func run() async throws {
        var load = [Double](repeating: 0, count: 3); getloadavg(&load, 3); print("load", load.map { Int($0) })
        let memory = try LookPreview.store { $0.days = 365; $0.library = true; $0.repositories = []; $0.excluded_domains = (0..<60).map { "site-\($0).example" }; $0.daily_review = true }
        let now = Date().ms
        let kinds = ["page", "focus", "click", "prompt", "post", "mail"]
        var began = CACurrentMediaTime()
        for i in 0..<30_000 {
            let kind = kinds[i % 6]
            let e = Entry(at: now - Int64(i) * 47_000, kind: kind, app: ["Google Chrome", "Ghostty", "Codex"][i % 3], title: "Made-up visit \(i) to a page with a fairly ordinary title",
                          text: kind == "page" ? String(repeating: "Some words that were on the page. ", count: 20) : "Item \(i)",
                          url: ["page", "post", "mail"].contains(kind) ? "https://site-\(100 + i % 400).example/item/\(i)" : "", project: i % 5 == 0 ? "Billing" : "", source: kind == "prompt" ? "recall" : "screen")
            let _: Int64 = try memory.request("add", ["event": try e.object()])
        }
        for page in 0..<20 {
            let batch = LookPreview.patterns(100).enumerated().map { i, p in
                Pattern(id: "p-\(page)-\(i)", project: p.project, category: p.category, title: p.title, summary: p.summary, path: p.path, symbol: p.symbol, commit: p.commit, version: p.version,
                        link: "file:///made-up/\(page)/\(i).tsx", preview: p.preview, constraints: p.constraints, dependencies: p.dependencies, line: p.line, at: now - Int64(page * 100 + i) * 1000)
            }
            let _: Int = try memory.request("patterns", ["root": "/made-up-\(page)", "patterns": try batch.object()])
        }
        for i in 0..<600 {
            let _: Int64 = try await memory.read("saveMemory", ["event": try Entry(kind: ["preference", "decision", "convention"][i % 3], title: "Memory", text: "Made-up preference number \(i) about how lists should behave.", project: "Billing").object()])
        }
        for i in 0..<400 {
            for action in [ReviewEvent.Action.offer, .tab, .attempt, .verified] {
                let _: Bool = try memory.request("reviewRecord", ReviewEvent(episode: Int64(i + 1), channel: .typing, client: .codex, action: action, refs: 2, slots: 1, ms: i).fields)
            }
        }
        print("Store of 30,000 visits, 2,000 library items, 600 memories in", Int(CACurrentMediaTime() - began), "s")
        let model = try LookPreview.workspace(memory)
        let box = NSRect(x: 0, y: 0, width: 1170, height: 790)
        let window = NSWindow(contentRect: box, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: AnyView(Dashboard(model: model)))
        host.sizingOptions = []; host.frame = box
        window.contentView = host
        defer { window.close() }
        func update() { host.layoutSubtreeIfNeeded(); host.displayIfNeeded(); CATransaction.flush() }
        func timed(_ body: () -> Void) -> Double { let t = CACurrentMediaTime(); body(); update(); return CACurrentMediaTime() - t }
        func settle(_ ms: Int = 400) async throws { update(); try await Task.sleep(for: .milliseconds(ms)); update() }
        // Down by 60 points a step, a brisk flick at 60 frames a second, until `rows` are loaded or the end.
        func down(_ label: String, steps: Int, by: CGFloat = 60, count: () -> Int) async throws {
            var ticks = [Double](), marks = [(Int, Double)](), last = count()
            for _ in 0..<steps {
                guard let scroll = scrolls(host).filter({ $0.bounds.width > 300 }).max(by: { $0.bounds.width < $1.bounds.width }), let doc = scroll.documentView else { return print(label, "no scroll view") }
                let limit = max(0, doc.bounds.height - scroll.contentView.bounds.height), y = min(limit, scroll.contentView.bounds.minY + by)
                var t = timed { scroll.contentView.scroll(to: NSPoint(x: 0, y: y)); scroll.reflectScrolledClipView(scroll.contentView) }
                // What the step set going on the main thread (a new page of rows) counts too.
                for _ in 0..<3 { let s = CACurrentMediaTime(); await Task.yield(); update(); t += CACurrentMediaTime() - s }
                ticks.append(t)
                if count() != last { marks.append((count(), t)); last = count() }
                try await Task.sleep(for: .milliseconds(6))
                if y >= limit { try await Task.sleep(for: .milliseconds(30)); update() }
            }
            stats(label + " · \(count()) rows loaded", ticks)
            for part in [0, 1, 2, 3] { let n = ticks.count / 4; stats("   quarter \(part + 1)", Array(ticks[(part * n)..<((part + 1) * n)])) }
        }
        began = CACurrentMediaTime()
        model.show(.activity); await model.loaded(); update()
        print("Activity opens in", Int((CACurrentMediaTime() - began) * 1000), "ms"); try await settle()
        try await down("Activity, sessions", steps: 500) { model.rows.count }
        model.groupActivity(false); try await settle()
        try await down("Activity, list", steps: 900) { model.rows.count }
        began = CACurrentMediaTime()
        model.show(.library); await model.loaded(); update()
        print("Library opens in", Int((CACurrentMediaTime() - began) * 1000), "ms"); try await settle(900)
        try await down("Library", steps: 1600, by: 90) { model.rows.count }
        var clicks = [Double]()
        for i in 0..<12 { clicks.append(timed { model.selected = model.rows[i * 7] }); try await Task.sleep(for: .milliseconds(40)) }
        stats("Library, choose a row with \(model.rows.count) loaded", clicks)
        began = CACurrentMediaTime()
        model.show(.memory); await model.loaded(); update()
        print("Memory opens in", Int((CACurrentMediaTime() - began) * 1000), "ms"); try await settle()
        try await down("Memory", steps: 600, by: 90) { model.rows.count }
        for group in LookPreview.groups {
            model.show(.settings); await model.loaded()
            began = CACurrentMediaTime()
            host.rootView = AnyView(LookPreview.pane(model, group)); update()
            print("Settings,", group, "opens in", Int((CACurrentMediaTime() - began) * 1000), "ms"); try await settle(700)
            try await down("Settings, " + group, steps: 120, by: 40) { 0 }
        }
        precondition(!window.isVisible)
    }
}
