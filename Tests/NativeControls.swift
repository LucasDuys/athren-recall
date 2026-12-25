import AppKit
import SwiftUI
import Vision

// This harness can only address its own nonactivating panel. It renders a
// synthetic workspace into memory and locates controls in that rendering.
@main @MainActor enum NativeControls {
    static func main() async {
        do { try await run() } catch {
            print(error.localizedDescription)
            exit(1)
        }
    }

    // Check the selection fill on the first frame, even when the sidebar
    // returns to a previously mounted row before its press has settled.
    private static func checkSelection(_ panel: FixturePanel) async throws {
        func sample(_ selected: Bool, _ hover: Bool) -> some View {
            Color.clear.frame(width: 144, height: 48)
                .modifier(RecordHighlight(selected: selected, hovered: hover, radius: 13))
                .background(Color.white)
        }
        let view = NSHostingView(rootView: sample(false, false))
        view.frame = CGRect(x: 0, y: 0, width: 144, height: 48)
        panel.contentView?.addSubview(view)
        defer { view.removeFromSuperview() }
        for (selected, hover) in [(false, false), (true, false), (false, false), (false, true), (true, true), (false, false)] {
            view.rootView = sample(selected, hover)
            await Task.yield()
            view.layoutSubtreeIfNeeded()
            guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failure("Missing selection") }
            view.cacheDisplay(in: view.bounds, to: image)
            guard let light = image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)?.redComponent,
                  (selected || hover ? light < 0.2 : light > 0.95)
            else { throw Failure("Selection background and text changed on different frames.") }
        }
        print("Selection · 6 immediate hover and selection backgrounds")
    }

    static func run() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Assets.register()
        let db = try Memory(path: ":memory:", key: String(repeating: "5", count: 64))
        let model = try Workspace(db)
        model.dashboardVisible = true
        model.setup = .welcome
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
        try await checkSelection(panel)

        #if RECALL_LARGE_TEXT_TEST
            print("Isolated font stress test · body +15%, headings +8% · no system setting changed")
            let framePrefix = ".work/control-large-"
        #else
            let framePrefix = ".work/control-"
        #endif
        var words = [(String, CGRect, VNRecognizedText)]()
        func require(_ value: Bool, _ why: String) throws {
            if !value { throw Failure("Controls · " + why) }
        }
        func previewPixels() throws -> Data {
            host.layoutSubtreeIfNeeded()
            let rect = NSRect(x: 745, y: host.isFlipped ? 348 : box.height - 412, width: 116, height: 64)
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: rect) else { throw Failure("Missing sample") }
            host.cacheDisplay(in: rect, to: bitmap)
            guard let bytes = bitmap.bitmapData else { throw Failure("Missing sample pixels") }
            return Data(bytes: bytes, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        }
        func read(_ stage: String, wait: Int = 550) async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(wait))
            try require(!model.started && !panel.isKeyWindow && panel.alphaValue == 0 && panel.ignoresMouseEvents, "isolation")
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: box) else { throw Failure("No panel bitmap") }
            host.cacheDisplay(in: box, to: bitmap)
            guard let image = bitmap.cgImage else { throw Failure("No panel rendering") }
            if CommandLine.arguments.contains("--frames"), let data = bitmap.representation(using: .png, properties: [:]) {
                try data.write(to: URL(fileURLWithPath: framePrefix + stage + ".png"))
            }
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["en-US"]
            request.usesLanguageCorrection = false
            request.recognitionLevel = .accurate
            try VNImageRequestHandler(cgImage: image).perform([request])
            words = (request.results ?? []).compactMap { item in
                guard let line = item.topCandidates(1).first else { return nil }
                let rect = VNImageRectForNormalizedRect(item.boundingBox, Int(box.width), Int(box.height))
                return (line.string, rect, line)
            }
            try require(!words.isEmpty, "no rendered text at " + stage)
        }
        func find(_ name: String, region: CGRect? = nil) throws -> CGRect {
            let candidates = words.filter { region?.intersects($0.1) ?? true }
            if let exact = candidates.first(where: { $0.0.lowercased() == name.lowercased() }) { return exact.1 }
            // Adjacent labels can be recognized as a single line. Aim at
            // the requested word, never the center of the entire control.
            for match in candidates {
                // At larger text sizes Vision reads the UI tab as "Ul Motion".
                // A substring match would instead press the "ui" in useLiquid.
                let target = name == "UI"
                    ? match.0.range(of: #"\bU[Il]\b"#, options: .regularExpression)
                    : match.0.range(of: name, options: .caseInsensitive)
                guard let range = target else { continue }
                if let word = try match.2.boundingBox(for: range) {
                    return VNImageRectForNormalizedRect(word.boundingBox, Int(box.width), Int(box.height))
                }
            }
            if CommandLine.arguments.contains("--frames") { print(words.map(\.0)) }
            throw Failure("Missing rendered control · " + name)
        }
        // What the words beside the picture say, wherever a line breaks.
        func says(_ texts: [String], right: Bool = false) throws {
            let column = words.sorted { $0.1.midY > $1.1.midY }.compactMap { line -> String? in
                // Vision can read two columns as one line: then each word goes to the side it stands on.
                guard line.1.minX < 480, line.1.maxX > 560 else { return (right ? line.1.minX > 500 : line.1.minX < 480) ? line.0 : nil }
                return line.0.split(separator: " ").filter { word in
                    guard let place = try? line.2.boundingBox(for: word.startIndex..<word.endIndex) else { return false }
                    return (place.boundingBox.minX * box.width > 500) == right
                }.joined(separator: " ")
            }.joined(separator: " ")
                // Vision reads the capital I of "AI" as an l.
                .replacingOccurrences(of: #"\bAl\b"#, with: "AI", options: .regularExpression)
            for text in texts where column.range(of: text, options: .caseInsensitive) == nil { throw Failure("Setup does not say · \(text) · \(column)") }
        }
        let recordMotion = CommandLine.arguments.contains("--motion")
        var frames = [(time: Double, bitmap: NSBitmapImageRep)]()
        var recording = false
        func sampleHeader(_ seconds: Double) async throws {
            let rect = NSRect(x: 558, y: host.isFlipped ? 0 : box.height - 90, width: 466, height: 90)
            let start = CACurrentMediaTime()
            for i in 1...max(1, Int(seconds * 60)) {
                host.layoutSubtreeIfNeeded()
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: rect) else { throw Failure("No header bitmap") }
                host.cacheDisplay(in: rect, to: bitmap)
                frames.append((CACurrentMediaTime(), bitmap))
                // Yield even when rasterization takes more than the frame budget.
                // Otherwise the measurement itself prevents button release.
                let delay = start + Double(i) / 60 - CACurrentMediaTime()
                try await Task.sleep(for: .seconds(max(0.002, delay)))
            }
        }
        func press(_ point: CGPoint) async throws {
            try require(box.contains(point), "outside panel")
            let events: [NSEvent.EventType] = [.leftMouseDown, .leftMouseUp]
            for kind in events {
                guard
                    let event = NSEvent.mouseEvent(
                        with: kind, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                        eventNumber: 1, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0), event.window === panel
                else { throw Failure("Couldn’t address panel") }
                panel.sendEvent(event)
                if recording {
                    try await sampleHeader(kind == .leftMouseDown ? 0.12 : 0.5)
                } else {
                    try await Task.sleep(for: .milliseconds(38))
                }
            }
        }
        func click(_ label: String, x: CGFloat? = nil, y: CGFloat? = nil, wait: Int = 540) async throws {
            let point: CGPoint
            if let x, let y {
                point = CGPoint(x: x, y: y)
            } else {
                let frame = try find(label)
                point = CGPoint(x: x ?? frame.midX, y: frame.midY)
            }
            try await press(point)
            try await read(label.replacingOccurrences(of: " ", with: "-"), wait: wait)
        }
        // Nothing of this Mac decides what shows or is changed: no permission or login of his, and only made-up writers.
        var opens = false
        LoginItem.status = { opens ? .enabled : .notRegistered }
        LoginItem.change = { opens = $0 }
        var tools = DraftTools(codex: false, claude: true), signedIn = true
        model.readAccess = { false }
        model.trusted = false
        model.writer.detect = { tools }
        model.writer.status = { signedIn }
        model.writer.atLimit = { false }
        try await read("welcome", wait: 1150)
        // The first screen is one headline, one example and one true line. Under the button that agrees stands the one that opens
        // every sentence, both in view. The first button is not pressed here: it asks macOS for the permission.
        for label in ["Recall what you", "just saw", "Make this", "Reports", "Replay"] { _ = try find(label) }
        try says(["It stays on this Mac", "Claude and your AI apps get parts"])
        let allow = try find("Allow Accessibility"), more = try find("What stays")
        try require(more.minY > 24 && more.maxY < allow.minY && allow.minY - more.maxY < 40, "the sentences are not one click from the first button")
        try require(!words.contains { $0.0.contains("Git projects") }, "the sentences are open")
        try require(!model.prefs.daily_review && !model.prefs.replies_ahead, "review and prepared replies start off")
        model.set { $0.daily_review = true }
        for _ in 0..<40 where model.configuring { try await Task.sleep(for: .milliseconds(25)) }
        try require(model.prefs.daily_review, "review for this test")
        model.reviewSetup(.started)
        try require(!words.contains(where: { $0.0.contains("Suggest links") }), "the list of sources is open")
        try await click("What stays")
        // What stays on the left, what goes and to whom on the right: all of it in view without scrolling, above the button.
        try says(["mail and chats too", "webmail links from Chrome", "keeps this on this Mac", "Private windows are kept"] + (MacAccess.wisprInstalled ? ["Wispr Flow calls"] : []))
        try says(["what you typed", "name and email address", "You press Send", "names of your apps", "propose memories", "What they find goes to their AI"], right: true)
        try require(try find("Allow Accessibility").minY > 24, "the first button is below the window")
        // Every switch, further down in this low window.
        func down() async throws {
            guard let scroll = reviewScroll(host), let page = scroll.documentView else { throw Failure("The switches cannot be reached") }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, page.bounds.height - scroll.contentView.bounds.height)))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await read("What-stays-down", wait: 300)
        }
        try await down()
        try says(["Text on screen, mail and chats too", "Apps, windows and tabs", "My prompts to Claude Code and Codex", "Patterns in my Git projects", "Webmail links from Chrome",
                  "Suggest links while I write", "Screenshots with those links", "Some AI apps sync a draft before you send it", "AI apps can look things up"], right: true)
        for label in ["This Mac", "Make this"] { _ = try find(label) }
        _ = try find("Allow Accessibility")
        try require(panel.childWindows?.isEmpty != false, "sources created another window")
        try await click("Close")
        try require(!words.contains(where: { $0.0.contains("Suggest links") }), "the list did not close")
        print("Setup · live's welcome with one true line, every sentence and switch one click behind it, the buttons inside the 1024×654 panel")
        // Send only to this fixture's local event monitor. A left Option tap
        // must leave the sample blank. Right Option fills it once.
        func option(_ code: UInt16, device: UInt) throws {
            for down in [true, false] {
                let flags = NSEvent.ModifierFlags(rawValue: down ? NSEvent.ModifierFlags.option.rawValue | device : 0)
                guard let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                    characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code), event.window === panel
                else { throw Failure("Couldn’t address sample prompt") }
                NSApp.sendEvent(event)
            }
        }
        model.setup = .sample
        try await read("sample", wait: 850)
        try says(["Tap Right Option"])
        _ = try find("Which day")
        try option(58, device: 0x20)
        try await read("sample-left", wait: 450)
        try require(!words.contains(where: { $0.0.contains("Thursday") }) && model.setup == .sample, "left Option wrote a reply")
        let tapped = ContinuousClock.now
        try option(61, device: 0x40)
        try await read("sample-right", wait: 100)
        _ = try find("Thursday")
        let empty: [Entry] = try await db.read("list", ["filter": "all", "limit": 10])
        try require(empty.isEmpty, "the sample leaked into activity")
        for _ in 0..<60 where model.setup == .sample { try await Task.sleep(for: .milliseconds(50)) }
        try require(model.setup == .prepare, "the sample did not move on")
        try require(ContinuousClock.now - tapped >= .milliseconds(1500), "the reply went before he could read it")
        print("Setup · right Option replies within 100 ms, left Option does nothing, nothing saved")
        try await read("prepare", wait: 850)
        // Both answers with their times once the picture rests, and what Claude gets one click away.
        try await read("prepare-rest", wait: 3200)
        for label in ["Ready before you tap", "0.3 s", "Yes, ready", "No, on tap"] { _ = try find(label) }
        // In large text Vision leaves out the space.
        try require(words.contains { $0.0.range(of: #"^2 ?s\b"#, options: .regularExpression) != nil }, "the time of a reply after the tap")
        try require(words.filter { $0.0.contains("Thursday") }.count == 2, "both chats end with the reply")
        try await click("What Claude gets")
        try says(["each time you open it, click, scroll or stop typing", "if you never tap or send", "more of your Claude limit"])
        _ = try find("Yes, ready"); _ = try find("No, on tap")
        try await click("Close")
        try await click("Yes, ready", wait: 850)
        try require(model.prefs.replies_ahead && model.setup == .app, "yes")
        model.setup = .prepare
        try await read("prepare-again", wait: 850)
        try await click("No, on tap", wait: 850)
        try require(!model.prefs.replies_ahead && model.setup == .app, "no")
        try says(["Switch on"])
        _ = try find("Open System Settings")
        model.readAccess = { true }
        try await read("own-app", wait: 1500)
        try require(model.trusted, "the permission was not noticed")
        try says(["Now your own app"])
        _ = try find("Finish")
        // Off until he switches it on, there and then.
        try require(!opens, "Recall opens at login without a word from him")
        for wanted in [true, false] {
            let row = try find("Open at login"), parent = host.superview
            guard let toggle = stride(from: row.maxX + 4, to: row.maxX + 70, by: 4).lazy.compactMap({ x in
                parent.flatMap { host.hitTest($0.convert(CGPoint(x: x, y: row.midY), from: nil)) as? NSControl }
            }).first else { throw Failure("No switch for opening at login") }
            toggle.performClick(nil)
            try await read("open-at-login-\(wanted)", wait: 200)
            try require(opens == wanted && LoginItem.on == wanted, "the switch for opening at login does not turn it \(wanted ? "on" : "off")")
        }
        // Each state of the writer, and each one that goes by itself.
        tools = DraftTools(codex: false, claude: false)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await read("no-writer", wait: 850)
        try says(["not on this Mac yet"])
        _ = try find("Get Claude Code")
        tools = DraftTools(codex: false, claude: true); signedIn = false
        try await read("signed-out", wait: 2900)
        try says(["is signed out"])
        _ = try find("Sign in")
        signedIn = true
        try await read("signed-in", wait: 2900)
        try says(["Now your own app"])
        tools = DraftTools(codex: true, claude: false)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await read("only-codex", wait: 850)
        try await click("Use Codex", wait: 850)
        try require(model.currentWriter == .codex && model.setup == .app, "Codex was not chosen")
        try says(["Now your own app"])
        model.setDraftRouting(first: .claude, fallback: false)
        tools = DraftTools(codex: true, claude: true)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        model.firstReply()
        try await read("landed", wait: 850)
        try says(["Your reply is in", "Open at login"])
        try await click("Done", wait: 850)
        try require(model.setup == nil && model.displayed == .activity, "setup did not end")
        print("Setup · both answers, Accessibility given later, four states of the writer and the first own reply")

        // The real first button. Accessibility is left from an earlier install, so nothing but his agreement is missing.
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("controls-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        for key in [SetupStep.key, SetupStep.agreed, SetupStep.finished, MacAccess.later, "RecallConnectsAgents"] { UserDefaults.standard.removeObject(forKey: key) }
        let store = try Memory(path: ":memory:", key: String(repeating: "7", count: 64))
        let fresh = try Workspace(store)
        var working = 0
        fresh.work = { working += 1 }
        fresh.auto = AutoConnect(home: home, command: "/tmp/Recall", cli: { _ in nil }, locate: { $0 == "com.todesktop.230313mzl4w4u92" })
        fresh.readAccess = { true }
        fresh.trusted = true
        fresh.dashboardVisible = true
        fresh.writer.detect = { tools }
        fresh.writer.status = { true }
        Profile.of(store).writer = ProfileWriter(home: home, name: "Test Person", cli: { nil })
        let key = Replies(fresh, session: ClaudeSession(cli: { nil }), aheadSession: ClaudeSession(cli: { nil }))
        fresh.configChanged = { _ in fresh.configure(key) }
        fresh.launch(replay: false)
        host.rootView = Dashboard(model: fresh).environment(\.colorScheme, .light).ignoresSafeArea()
        try await read("agree", wait: 1100)
        try require(fresh.setup == .welcome && !fresh.started && working == 0, "Recall worked before he agreed")
        try require(key.monitor == nil, "a tap was heard before he agreed")
        try require(Profile.of(store).record == nil, "About you was written before he agreed")
        try require(fresh.auto?.done == false, "agents were connected before he agreed")
        // His no to the AI apps is kept as he gives it, not only at the next click.
        func flip() async throws {
            let row = try find("apps can look")
            let parent = host.superview
            guard let toggle = stride(from: CGFloat(870), to: 960, by: 6).lazy.compactMap({ x in
                parent.flatMap { host.hitTest($0.convert(CGPoint(x: x, y: row.midY), from: nil)) as? NSControl }
            }).first else { throw Failure("No switch for the AI apps") }
            toggle.performClick(nil)
            try await Task.sleep(for: .milliseconds(120))
        }
        try await click("What stays")
        try await down()
        try await flip()
        try require(!fresh.connects && !(try Workspace(store)).connects, "his no was not kept")
        try await flip()
        try require(fresh.connects && (try Workspace(store)).connects, "his yes was not kept")
        try await click("Close")
        try await click("Start", wait: 850)
        try require(fresh.setup == .sample && fresh.started && working == 1, "the first button started nothing")
        try require(key.monitor != nil, "the key stayed deaf")
        for _ in 0..<60 where Profile.of(store).record == nil || fresh.auto?.connected.isEmpty != false || !fresh.prefs.mcp { try await Task.sleep(for: .milliseconds(50)) }
        try require(fresh.auto?.connected == ["cursor"], "the AI apps were not connected after the first button: \(fresh.auto?.connected ?? [])")
        try require(fresh.prefs.mcp, "the AI apps are connected and may not look anything up")
        try require(Profile.of(store).record != nil, "About you was not there after the first button")
        fresh.stop()
        var off = fresh.prefs
        off.replies = false
        key.configure(off)
        host.rootView = Dashboard(model: model).environment(\.colorScheme, .light).ignoresSafeArea()
        try await read("agreed", wait: 850)
        print("Setup · nothing recorded, heard, written about him or connected before the first button, everything after it")
        if CommandLine.arguments.contains("--setup") { return }
        model.setup = nil
        let report = try await ReviewDay.load(db, on: Date())
        try require(report.events.map(\.action) == [.started, .practiced, .completed], "one practice event and none for left Option")
        model.requestedReview = true
        model.show(.settings)
        await model.loaded()
        try await read("daily-panel", wait: 750)
        // The panel loads its counts first. On a busy Mac that can take longer (22 Dec: build 58 and 59 both missed it).
        for _ in 0..<8 where (try? find("Record decisions")) == nil { try await read("daily-panel", wait: 500) }
        _ = try find("Agent access", region: CGRect(x: 0, y: 0, width: 232, height: box.height))
        _ = try find("Record decisions")
        _ = try find("Offers")
        _ = try find("Finished setup")
        _ = try find("Save day")
        try require(!model.requestedReview, "daily review shortcut was ignored")
        let sample = try find("Finished setup")
        try await click("Finished setup")
        _ = try find("Started setup")
        _ = try find("Tried sample")
        try await press(CGPoint(x: sample.midX, y: sample.midY))
        print("Daily review · setup recorded, direct Settings navigation passed")
        for i in 1...128 {
            let event = ReviewEvent(episode: Int64(i), channel: .typing, client: .codex, action: .offer, refs: 1)
            let saved: Bool = try db.request("reviewRecord", event.fields)
            try require(saved, "review fixture refused")
        }
        func refreshReview() async throws {
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            try await Task.sleep(for: .milliseconds(650))
            host.layoutSubtreeIfNeeded()
        }
        try await refreshReview()
        func reviewScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.bounds.width > 500 { return scroll }
            return view.subviews.lazy.compactMap(reviewScroll).first
        }
        guard let scroll = reviewScroll(host), let doc = scroll.documentView else { throw Failure("Daily history has no scroll view") }
        try require(doc.bounds.height > 2600, "Daily review requires another click for older decisions")
        // A native list estimates offscreen row heights. Keep scrolling as
        // measured rows replace the estimate, with no clicks or model calls.
        for _ in 0..<8 {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, doc.bounds.height - scroll.contentView.bounds.height)))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(95))
            host.layoutSubtreeIfNeeded()
            if scroll.documentVisibleRect.maxY >= doc.bounds.maxY - 1 { break }
        }
        try await read("daily-last")
        _ = try find("Finished setup")
        let reader = scroll.contentView.bounds.origin.y
        try await refreshReview()
        try require(abs(reader - scroll.contentView.bounds.origin.y) < 2, "Reopening an unchanged day moved the reader")
        try await read("daily-resumed")
        _ = try find("Finished setup")
        print("Daily review · 129 decisions · oldest visible without a click · reader stable on reactivation")
        if CommandLine.arguments.contains("--review-only") { return }
        for (i, entry) in [PracticeExample.post, PracticeExample.sidebar].enumerated() {
            var e = entry
            e.id = 0
            e.at = Date().ms - Int64(2500 - i * 1200)
            _ = try await db.remember(e)
        }
        model.show(.activity)
        await model.loaded()
        try await read("activity", wait: 850)
        if recordMotion { recording = true; try await sampleHeader(0.18) }
        for area in [Area.library, .memory, .activity] {
            try await click(area.rawValue, wait: recordMotion ? 160 : 540)
            try require(model.displayed == area, "failed to navigate to " + area.rawValue)
        }
        if recordMotion {
            try await click("Settings", x: 982, y: 596, wait: 160)
            try require(model.displayed == .settings, "missing settings")
            try await click("Activity", x: 685, y: 596, wait: 160)
            try require(model.displayed == .activity, "return from settings")
            try await sampleHeader(0.16)
            let dir = URL(fileURLWithPath: ".work/header")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var manifest = "ffconcat version 1.0\n"
            var distinct = Set<Data>()
            for (i, frame) in frames.enumerated() {
                guard let png = frame.bitmap.representation(using: .png, properties: [:]) else { throw Failure("Missing frame") }
                let duration = i + 1 == frames.count ? 0.35 : frames[i + 1].time - frame.time
                try png.write(to: dir.appendingPathComponent("\(i).png"))
                manifest += "file \(i).png\noption framerate 600\nduration \(duration)\n"
                distinct.insert(png)
            }
            try manifest.write(to: dir.appendingPathComponent("header.ffconcat"), atomically: true, encoding: .utf8)
            print(
                "Isolated AppKit header · Library → Memory → Activity → Settings → Activity · \(frames.count) samples, \(distinct.count) distinct PNGs"
            )
            print("Sample times include panel rasterization and waits for OCR. This is not a display frame-rate measurement.")
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                try require(distinct.count > 16, "missing transitions")
            }
            return
        }
        try await click("List")
        try require(!model.activityGrouped, "list view")
        try await click("Web pages")
        try await click("Pinned")
        try require(model.displayedFilter == "web" && model.displayedPinned && model.rows.isEmpty, "pinned web")
        try await click("Clear filters")
        try require(model.displayedFilter == "all" && !model.displayedPinned && !model.rows.isEmpty, "clear filters")
        // Restrict the OCR match to the toolbar before pressing its Sessions/List switch.
        let toolbar = CGRect(x: 700, y: box.height - 155, width: box.width - 700, height: 62)
        let switcher = try find("Sessions", region: toolbar)
        let global = try find("Sessions")
        print("Sessions · global hit \(Int(global.midX)), toolbar hit \(Int(switcher.midX))")
        try require(toolbar.contains(CGPoint(x: switcher.midX, y: switcher.midY)), "Sessions switcher outside toolbar")
        try await click("Sessions", x: switcher.midX, y: switcher.midY)
        try require(model.activityGrouped, "session view")
        print("Pressed Activity, Library, Memory, list, sessions and pinned Web · no global input or external effects")
        // "All" also appears in the date picker. Anchor the first line to
        // the next two labels so OCR can't choose the date control.
        let prompts = try find("Prompts"), web = try find("Web pages")
        let first = CGRect(x: prompts.minX, y: prompts.minY + (prompts.midY - web.midY), width: 18, height: prompts.height)
        let controls = try Area.activity.filters.map { ($0.id, $0.id == "all" ? first : try find($0.label)) }
        try await ActivityCheck.measure(model, panel: panel, controls: controls, volume: 360)
        model.show(.activity)
        await model.loaded()
        try await read("sidebar-after")
        _ = try await db.remember(Entry(kind: "prompt", app: "Codex", text: "I prefer a compact reports sidebar.", project: "Fixture"))
        await model.reloadDictionary()
        try await click("Memory")
        _ = try find("For review")
        try require(model.selected?.parent != nil && model.selected?.pinned == false, "suggestions must be inactive")
        try await click("Remember")
        try require(model.selected?.pinned == true, "approval did not persist")
        try await click("Stop using")
        try require(model.selected?.pinned == false, "disabling did not persist")
        try await click("Dismiss")
        try require(model.rows.isEmpty, "dismissed item is still in personal memory")
        try await click("Dismissed")
        try await click("Restore")
        try await click("Personal")
        try require(model.selected?.pinned == false, "restoring an item must not approve it")
        try await click("Dictation")
        let spelling = model.selected?.id
        try await click("Disable")
        try require(
            model.selected?.id == spelling && model.selected?.pinned == false && !model.dictionary.contains(where: { $0.id == spelling }),
            "inactive spelling vanished or remained active")
        guard let original = model.selected else { throw Failure("No spelling selected") }
        var edited = original
        edited.text = "Zephyr"
        await model.save(edited, replacing: original).value
        try await read("edited-spelling")
        try require(
            model.selected?.id == spelling && model.selected?.text == edited.text && model.selected?.pinned == false
                && !model.dictionary.contains(where: { $0.id == spelling }), "editing silently re-enabled a spelling or lost selection")
        try await click("Undo")
        try require(
            model.selected?.id == spelling && model.selected?.text == original.text && model.selected?.pinned == false && !model.canUndoEdit,
            "undo lost the previous disabled spelling")
        try await click("Enable")
        try require(model.dictionary.contains(where: { $0.id == spelling }), "enabled spelling is missing")
        print("Memory · remember, stop using, dismiss, restore, disable, edit, undo and re-enable a spelling passed")
        let fixtures = [
            ("UI", "interfaces", "Component", "Switch"),
            ("Features", "features", "Feature", "Timeline"),
            ("Backend", "backend", "Backend", "rrfFuse"),
            ("Motion", "motion", "Motion", "useLiquid"),
        ]
        let revision = String(repeating: "a1b2c3dd", count: 5)
        let previous = String(repeating: "c07acafe", count: 5)
        func patterns(_ commit: String) -> [Pattern] {
            fixtures.map { row in
                Pattern(
                    id: row.3, project: "Fixture", category: row.2, title: row.3,
                    summary: "", path: "Demo.swift", symbol: row.3, commit: commit, version: "1.0",
                    link: "https://github.com/example/fixture/blob/" + commit + "/Demo.swift",
                    preview: commit == previous ? "struct Earlier {}" : "struct Example {}", constraints: "",
                    dependencies: [], line: 42, at: Date().ms)
            }
        }
        let _: Int = try db.request("patterns", ["patterns": try patterns(previous).object(), "root": "/fixture"])
        let count: Int = try db.request("patterns", ["patterns": try patterns(revision).object(), "root": "/fixture"])
        try require(count == fixtures.count, "missing sample patterns")
        for (phrase, expected) in [
            ("Use the previous version of rrfFuse in Fixture", previous),
            ("Get rrfFuse from commit c07acafe", previous),
            ("Reuse Fixture rrfFuse", revision), ("Get rrfFuse from commit cafeffff", ""),
        ] {
            let result = try await Resolve.gather(
                memory: db, prefs: model.prefs, prompt: phrase, project: "Fixture", trail: [], words: [], start: Date().ms
            )
            .filter { $0.entry.source == "library" }
            if expected.isEmpty { try require(result.isEmpty, "current was substituted for an unavailable commit"); continue }
            try require(result.count == 1 && result[0].entry.url.contains(expected), "incorrect revision for " + phrase)
            if expected == previous {
                try require(
                    result[0].uncertain && !result[0].selected && Draft.line(result[0]).contains("Earlier c07acafe"),
                    "silent historical reference")
                try require(
                    Draft.automatic(.chosen(result[0].entry), trail: [], start: Date().ms, crossProject: true) == nil, "automatic revision")
            }
        }
        try await click("Library")
        for (tab, filter, _, symbol) in fixtures {
            try await click(tab)
            try require(
                model.displayedFilter == filter && model.selected?.patternSymbol == symbol,
                tab + " selection, got " + model.displayedFilter + " " + (model.selected?.patternSymbol ?? "none"))
            if let selected = model.selected {
                try require(Draft.line(Reference(entry: selected)).contains(symbol), "the linked symbol differs from the preview")
            }
            _ = try find("Show code")
            _ = try find("Open original")
            if tab == "UI" {
                let before = try previewPixels()
                try await click("UI example", x: 803, y: 275)
                let after = try previewPixels()
                try require(before != after, "the switch preview did not respond")
                try await click("Show code")
                _ = try find("Hide code")
                try await click("Hide code")
                _ = try find("Show code")
                try await click("Versions")
                try await click("Earlier")
                try require(model.selected?.earlierCommit == previous, "earlier version not opened")
                try await click("Earlier version")
                try await click("Current")
                try require(model.selected?.url.contains(revision) == true, "current version not restored")
                print("Versions · earlier commit, current, explicit lookup, unknown commit and review-only delivery passed")
            }
        }
        try await click("Web")
        try require(model.displayedFilter == "inspiration" && model.selected?.url == PracticeExample.post.url, "incorrect web source")
        _ = try find("Timeline animation")
        _ = try find("Open original")
        print("Library · UI, Features, Backend, Motion, Web, native sample, code disclosure and original link passed")
        model.readAccess = { false }
        model.trusted = false
        model.repairAccess()
        try await read("repair", wait: 850)
        try says(["Switch on"])
        _ = try find("Open System Settings")
        try await click("Back", wait: 750)
        try require(!model.repairingAccess && model.setup == nil && model.displayedFilter == "inspiration", "recovery restarted setup")
        _ = try find("Timeline animation")
        model.repairAccess()
        model.readAccess = { true }
        try await read("repaired", wait: 1500)
        try require(!model.repairingAccess && model.trusted && model.setup == nil, "the permission came back unnoticed")
        _ = try find("Timeline animation")
        print("Accessibility recovery returned to the original Web selection without replaying setup")
    }
}
