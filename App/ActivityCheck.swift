import SwiftUI
import Vision

// Checks render here. Keep it off every display, even transparent and behind
// other windows: a test window on screen once froze a display.
final class FixturePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func orderBack(_ sender: Any?) {
        setFrameOrigin(NSPoint(x: -6000, y: -6000))
        guard !NSScreen.screens.contains(where: { $0.frame.intersects(frame) }) else { fatalError("Fixture panel would be on a display.") }
        super.orderBack(sender)
        guard screen == nil else { close(); fatalError("Fixture panel is on a display.") }
    }
}

// A release diagnostic that exercises only a transparent, non-key panel.
// No global event posting, permission prompts, live database or screen reads.
@MainActor enum ActivityCheck {
    static func run() async throws {
        let db = try Memory(path: ":memory:", key: String(repeating: "5", count: 64))
        let model = try Workspace(db)
        model.dashboardVisible = true
        model.setup = nil
        let box = NSRect(x: 0, y: 0, width: 1024, height: 654)
        let host = NSHostingView(rootView: Dashboard(model: model).environment(\.colorScheme, .light).ignoresSafeArea())
        host.sizingOptions = []
        let panel = FixturePanel(
            contentRect: box, styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.contentView = host
        panel.orderBack(nil)
        defer { panel.close() }
        model.show(.activity)
        await model.loaded()
        try await Task.sleep(for: .milliseconds(650))
        let controls = Area.activity.filters.enumerated().map { i, item in
            (item.id, CGRect(x: 64, y: box.height - 190 - CGFloat(i * 40), width: 20, height: 16))
        }
        try await measure(model, panel: panel, controls: controls, volume: 10_000)
    }

    static func measure(_ model: Workspace, panel: FixturePanel, controls: [(String, CGRect)], volume: Int) async throws {
        guard let host = panel.contentView, !model.started, !panel.isKeyWindow, panel.ignoresMouseEvents, panel.alphaValue == 0,
            controls.count == 5 else { throw Failure("Use an isolated Activity panel.") }
        let box = host.bounds
        let db = model.memory
        func require(_ value: Bool, _ why: String) throws {
            if !value { throw Failure("Controls · " + why) }
        }
        func press(_ point: CGPoint) async throws -> CFTimeInterval {
            var up = CACurrentMediaTime()
            try require(box.contains(point), "outside panel")
            let events: [NSEvent.EventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
            for kind in events {
                let position = kind != .leftMouseDown ? CGPoint(x: point.x + 1, y: point.y - 1) : point
                guard
                    let event = NSEvent.mouseEvent(
                        with: kind, location: position, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                        eventNumber: 1, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0), event.window === panel
                else { throw Failure("Couldn’t address panel") }
                if kind == .leftMouseUp { up = CACurrentMediaTime() }
                panel.sendEvent(event)
                if kind == .leftMouseDown { try await Task.sleep(for: .milliseconds(12)) }
            }
            return up
        }
        let base = Date().ms
        func fixture(_ i: Int) -> Entry {
            // Live capture re-dates events older than a minute. Leave time
            // for the UI checks before adding the older, concurrent rows.
            let at = base - Int64(i * (volume > 360 ? 1 : 45))
            switch i % 3 {
            case 0:
                return Entry(at: at, kind: "prompt", app: "Codex", text: "Review spacing \(i)", source: "recall")
            case 1:
                return Entry(at: at, kind: "page", app: "Google Chrome", title: "Website visit \(i)",
                             url: "https://github.com/demo/app/issues/\(i)", source: "screen")
            default:
                return Entry(at: at, kind: "focus", app: "Ghostty", title: "Console window \(i)", source: "screen")
            }
        }
        var photographed: Int64 = 0
        for i in 0..<volume {
            let id: Int64 = try db.request("add", ["event": try fixture(i).object()])
            if i == 1 { photographed = id }
        }
        model.changed()
        await model.loaded()
        try await Task.sleep(for: .milliseconds(40))
        // Capture the actual list pixels before OCR. Reading model.loaded() alone
        // misses entrances that leave the list blank after data has arrived.
        func capture(_ area: CGRect) throws -> NSBitmapImageRep {
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: area) else { throw Failure("No panel sample") }
            host.cacheDisplay(in: area, to: bitmap)
            return bitmap
        }
        let body = CGRect(x: ActivityRail.width + 44, y: host.isFlipped ? 184 : box.height - 310, width: 322, height: 126)
        let prior = Shots.folder
        Shots.folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { Shots.removeAll(); Shots.folder = prior }
        guard let visit: Entry = try await db.read("get", ["id": photographed]),
              let jpeg = try capture(body).representation(using: .jpeg, properties: [:]) else { throw Failure("Missing synthetic visit") }
        Shots.remember(visit, jpeg: jpeg)
        Shots.keep([visit])
        var latency = [Double](), selection = [Double](), samples = [(String, CGImage)]()
        for i in 0..<45 {
            let (id, rect) = controls[(i + 1) % controls.count]
            let points = [rect.midX, 44, 174, 33, rect.minX + 1, 142]
            let x = points[(i / controls.count) % points.count]
            let up = try await press(.init(x: x, y: rect.midY))
            await Task.yield()
            try require(model.filter == id, "missed press \(i) on \(id) at x \(x), y \(rect.midY)")
            let y = host.isFlipped ? box.height - rect.midY : rect.midY
            // Sample the empty trailing inset. The longer Apps & actions
            // label puts white glyphs in the middle of the selected button.
            let patch = try capture(.init(x: ActivityRail.width - 4, y: y - 2, width: 6, height: 4))
            let light = patch.colorAt(x: 2, y: 1)?.usingColorSpace(.deviceRGB)?.redComponent ?? 1
            try require(light < 0.55, "filter \(id) has not highlighted after mouse up (\(light))")
            selection.append((CACurrentMediaTime() - up) * 1000)
            while model.displayedFilter != id && CACurrentMediaTime() - up < 2 {
                try await Task.sleep(for: .milliseconds(1))
            }
            guard let sample = try capture(body).cgImage else { throw Failure("Could not read the results") }
            latency.append((CACurrentMediaTime() - up) * 1000)
            try require(model.displayedFilter == id && !model.rows.isEmpty, "stale filter \(i) on \(id)")
            if id == "screenshots" { try require(model.rows.map(\.id) == [photographed], "wrong screenshot filter") }
            samples.append((id == "web" || id == "screenshots" ? "website" : id == "activity" ? "console" : "spacing", sample))
        }
        latency.sort(); selection.sort()
        print(String(format: "Sidebar · 45/45 presses, \(volume) visits · mouse up to highlight p95 %.1f ms, results ms median %.1f p95 %.1f max %.1f",
                     selection[42], latency[22], latency[42], latency[44]))
        let indexing = Task {
            for i in volume..<(volume + 240) {
                let event = fixture(i)
                let saved = try await db.remember(event)
                try require(saved?.at == event.at, "concurrent test row lost its original timestamp")
            }
        }
        for i in 0..<40 {
            let (id, rect) = controls[(i + 1) % controls.count]
            _ = try await press(.init(x: rect.midX, y: rect.midY))
            await Task.yield()
            try require(model.filter == id, "missed rapid press \(i) on \(id)")
        }
        await model.loaded()
        try await indexing.value
        try require(model.displayedFilter == "all" && model.rows.first?.text == "Review spacing 0", "last click lost to stale page")
        print("40 rapid presses while writing 240 more visits, no waits for previous results, final filter and first row verified")
        for (i, pair) in samples.enumerated() {
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["en-US"]; request.usesLanguageCorrection = false
            request.recognitionLevel = .accurate
            try VNImageRequestHandler(cgImage: pair.1).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ").lowercased()
            try require(text.contains(pair.0), "unreadable results for \(pair.0) at press \(i) · \(text.prefix(140))")
        }
        print("Vision read all 45 matching filters from the first sampled results frame")
        try require(selection[42] < 17 && latency[42] < 100, "sidebar stalled")
        if volume >= 10_000 {
            try await branches(model, panel: panel, press: press)
        }
    }

    // Test the same release views with a long prompt-free interval above
    // the short Codex sessions. Keep all input inside this non-key fixture.
    private static func branches(
        _ model: Workspace, panel: FixturePanel, press: (CGPoint) async throws -> CFTimeInterval
    ) async throws {
        guard let host = panel.contentView else { throw Failure("No test panel.") }
        func check(_ ok: Bool, _ why: String) throws {
            if !ok { throw Failure("Session navigation · " + why) }
        }
        func settle() async throws {
            await model.loaded()
            try await Task.sleep(for: .milliseconds(90))
            host.layoutSubtreeIfNeeded()
        }
        func click(_ x: CGFloat, _ y: CGFloat) async throws {
            _ = try await press(CGPoint(x: x, y: host.bounds.height - y))
            try await settle()
        }
        enum TestKey: UInt16 {
            case left = 123, right, down, up, enter = 36, space = 49, sidebar = 1
            var character: String {
                switch self {
                case .left: "\u{f702}"
                case .right: "\u{f703}"
                case .down: "\u{f701}"
                case .up: "\u{f700}"
                case .enter: "\r"
                case .space: " "
                case .sidebar: "s"
                }
            }
        }
        func key(_ input: TestKey) async throws {
            let code = input.rawValue, text = input.character
            let flags: NSEvent.ModifierFlags = input == .sidebar ? [.control, .command] : code >= 123 ? [.function, .numericPad] : []
            for kind in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(
                    with: kind, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: panel.windowNumber, context: nil, characters: input == .sidebar ? "\u{13}" : text,
                    charactersIgnoringModifiers: text, isARepeat: false, keyCode: code),
                    event.window === panel, !panel.isKeyWindow, NSApp.keyWindow == nil
                else { throw Failure("Keyboard check lost its isolated window.") }
                if input == .sidebar {
                    if kind == .keyDown { try check(panel.performKeyEquivalent(with: event), "sidebar shortcut ignored") }
                } else { panel.sendEvent(event) }
            }
            try await settle()
        }
        let now = Date().ms
        let first = model.rows.first?.at ?? now
        let span = max(0, min(80, now - first - 1))
        var ids = [Int64]()
        for i in 0..<76 {
            let entry = Entry(at: now - min(Int64(i), span), kind: "page", app: "Google Chrome", title: "Sidebar issue \(i)",
                url: "https://github.com/demo/app/issues/test-\(i)", source: "screen")
            let id: Int64 = try model.memory.request("add", ["event": try entry.object()])
            ids.append(id)
        }
        model.changed()
        try await settle()
        let tree = model.tree
        try check(tree.periods.count >= 2 && tree.periods[0].count == ids.count, "missing interval")
        let period = tree.periods[0], second = tree.periods[1]
        try check(WebsiteMarks.name(for: period.badge) == "github", "web visit used a browser mark")
        let prior = model.selected?.id
        let firstSession = 186 + CGFloat(Area.activity.filters.count * 40)
        try await click(ActivityRail.width + 9, firstSession)
        try check(tree.opened.contains(period.id) && tree.selected == 0 && model.selected?.id == prior, "arrow changed the selection")
        try await click(88, firstSession)
        try check(tree.selected == period.id && model.displayedPeriod == period, "session press missed")
        // Right into Prompts, Down to Web, Space to open. Fold that session,
        // open the next one and return using only the keyboard.
        for input: TestKey in [.right, .down, .space] { try await key(input) }
        try check(tree.selected == period.id && model.displayedFilter == "web", "Space did not select Web")
        for input: TestKey in [.down, .down, .enter] { try await key(input) }
        try check(tree.selected == period.id && model.displayedFilter == "screenshots" && model.rows.isEmpty, "Screenshots crossed sessions")
        for input: TestKey in [.up, .up, .space] { try await key(input) }
        try check(tree.selected == period.id && model.displayedFilter == "web", "Space did not return from Screenshots")
        for input: TestKey in [.left, .left] { try await key(input) }
        try check(!tree.opened.contains(period.id) && model.displayedFilter == "web", "Left did not fold without selecting")
        for input: TestKey in [.down, .enter] { try await key(input) }
        try check(tree.selected == second.id && model.selected?.id == second.lastId, "Return opened the previous session")
        for input: TestKey in [.up, .right, .right, .down, .enter] { try await key(input) }
        try check(tree.selected == period.id && model.displayedFilter == "web", "keyboard return to Web")
        print("Native keyboard · arrows, Space, Screenshots, fold, Down, Return to another session and back to Web")
        func scrolls(_ view: NSView) -> [NSScrollView] {
            if let scroll = view as? NSScrollView { return [scroll] }
            return view.subviews.flatMap(scrolls)
        }
        func timeline() throws -> NSScrollView {
            guard let scroll = scrolls(host).first(where: {
                $0.bounds.width > 285 && ($0.documentView?.bounds.height ?? 0) > 1600
            }) else { throw Failure("Long Activity scroll view is missing.") }
            return scroll
        }
        try check(model.rows.count == 48 && model.more, "session eagerly loaded its entire history")
        let list = try timeline()
        guard let height = list.documentView?.bounds.height else { throw Failure("Activity history is missing.") }
        let edge = height - list.contentView.bounds.height - 80
        list.contentView.scroll(to: NSPoint(x: 0, y: edge))
        list.reflectScrolledClipView(list.contentView)
        try await settle()
        try check(model.rows.count == 76 && Set(model.rows.map(\.id)) == Set(ids) && !model.more, "scroll did not load the next page")
        try check(abs(list.contentView.bounds.minY - edge) < 3, "loading older visits moved the reader")
        print("Native scroll · loaded 48 → 76 distinct visits without a click or scroll jump")
        list.contentView.scroll(to: NSPoint(x: 0, y: 920))
        list.reflectScrolledClipView(list.contentView)
        try await settle()
        try await click(387, 337)
        let y = list.contentView.bounds.origin.y
        guard let item = model.selected else { throw Failure("Click did not select a visit.") }
        try check(y > 700 && item.id != model.rows.first?.id && item.site == "github.com", "select after scrolling")
        let selected = item.id
        let revision = model.revision
        try await click(46, 124)
        try check(tree.collapsed && model.selected?.id == selected && model.revision == revision, "collapse changed selection")
        let collapsedY = try timeline().contentView.bounds.origin.y
        try check(abs(collapsedY - y) < 3, "collapse moved from \(y) to \(collapsedY)")
        model.filterActivity("all", pinned: false, session: second.id)
        try await settle()
        try check(model.selected?.id == second.lastId, "second session did not open")
        model.filterActivity("web", pinned: false, session: period.id)
        try await settle()
        try check(model.selected?.id == selected && model.rows.count == 76, "lost GitHub selection or loaded tail")
        let restored = try timeline().contentView.bounds.origin.y
        try check(abs(restored - y) < 3, "returned to \(restored), expected \(y)")
        try await click(46, 124)
        try check(!tree.collapsed && tree.opened.contains(period.id) && model.selected?.id == selected, "restore tree")
        let expandedY = try timeline().contentView.bounds.origin.y
        try check(abs(expandedY - y) < 3, "expand moved from \(y) to \(expandedY)")
        print("Native timeline position · before \(y) collapsed \(collapsedY) returned \(restored) expanded \(expandedY)")
        // A delayed restoration can end at the right position after showing
        // a different row. Check intermediate clip bounds as well as the end.
        @MainActor final class Movement { var peak: CGFloat = 0 }
        let movement = Movement()
        for anchor in [y, 48, 1324, 0, 2125, y] {
            // End the previous resize transaction before the next direct scroll.
            CATransaction.flush()
            await Task.yield()
            let view = try timeline(), clip = view.contentView
            clip.scroll(to: NSPoint(x: 0, y: anchor))
            view.reflectScrolledClipView(clip)
            try await settle()
            let start = clip.bounds.minY
            try check(abs(start - anchor) < 3, "test scroll reached \(start) instead of \(anchor)")
            let center = NotificationCenter.default
            let token = center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { note in
                MainActor.assumeIsolated {
                    if let changed = note.object as? NSClipView {
                        movement.peak = max(movement.peak, abs(changed.bounds.minY - start))
                    }
                }
            }
            defer { center.removeObserver(token) }
            for collapsed in [true, false] {
                try await key(.sidebar)
                let offset = try timeline().contentView.bounds.minY
                try check(tree.collapsed == collapsed && abs(offset - start) < 3, "Control-Command-S moved \(start) to \(offset)")
                try check(movement.peak < 3, "sidebar jumped \(movement.peak) points during resize at \(start)")
            }
        }
        print("Sidebar resize · 12 keyboard changes across 5 depths, peak intermediate movement \(movement.peak) pt")
        try check(model.selected?.id == selected && model.filter == "web", "navigation changed a filter")
        guard let rail = scrolls(host).first(where: {
            $0.bounds.width < 260 && ($0.documentView?.bounds.height ?? 0) > 600
        }), let height = rail.documentView?.bounds.height else { throw Failure("Long session rail is missing.") }
        let before = tree.periods.map(\.id)
        let tail = height - rail.contentView.bounds.height - 44
        rail.contentView.scroll(to: NSPoint(x: 0, y: tail))
        rail.reflectScrolledClipView(rail.contentView)
        try await settle()
        try check(tree.periods.count > before.count && tree.periods.prefix(before.count).map(\.id) == before,
                  "scrolling the rail did not append the previous sessions")
        try check(Set(tree.periods.map(\.id)).count == tree.periods.count && model.selected?.id == selected &&
                  tree.current == period && abs(rail.contentView.bounds.minY - tail) < 3, "paging sessions lost position or selection")
        print("Native sidebar scroll · \(before.count) → \(tree.periods.count) sessions, no clicks, same selected visit")
        // Cross the old page boundary using only real key events. A lazy
        // container can discard focus while the next session is being mounted.
        rail.contentView.scroll(to: .zero)
        rail.reflectScrolledClipView(rail.contentView)
        try await settle()
        try await click(88, firstSession)
        let newestSession = SessionPath(branch: period.id, filter: "all")
        let older = SessionPath(branch: tree.periods[before.count].id, filter: "all")
        let order = tree.paths
        guard let start = order.firstIndex(of: newestSession), let end = order.firstIndex(of: older), start < end else {
            throw Failure("Missing keyboard destinations.")
        }
        for _ in start..<end { try await key(.down) }
        try await key(.enter)
        try check(tree.selected == older.branch && model.displayedFilter == "all", "keyboard lost an offscreen session")
        for _ in start..<end { try await key(.up) }
        try await key(.enter)
        try check(tree.selected == period.id && model.displayedFilter == "all", "keyboard did not return to first session")
        print("Native sidebar keyboard · \(end - start) steps each way across two pages")
        print("Session panel · disclosure, branch and collapse clicks, GitHub mark, 76 visits across pages, choice restoration and Control-Command-S verified")
    }
}
