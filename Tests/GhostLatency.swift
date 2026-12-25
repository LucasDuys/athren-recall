import AppKit
import ApplicationServices

// The ghost against a real field in another process. A fixture field, off every screen and
// never activated, takes one character at a time. This process sees each change through
// Accessibility the way the app does and runs the real Ghost: edited, the Watcher's quick
// 20 ms, the prompt field's reads replayed, the real resolver, offer (caret, frame, overlay
// window, all off screen). Then Tab, Esc, a backspace and a send against the same field.
// No key is sent to any app and no event tap is installed: keys go straight to GhostKeys.
@main @MainActor enum GhostLatency {
    static func main() async {
        if CommandLine.arguments.dropFirst().first == "--field" { field() }
        do { try await run() } catch { print("Ghost latency:", error.localizedDescription); exit(1) }
    }
    static var uptime: UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    private final class Offscreen: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }
    // The fixture: one line on stdin per keystroke, its uptime stamp back just before the edit.
    static func field() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let window = Offscreen(contentRect: NSRect(x: -6000, y: 400, width: 590, height: 160), styleMask: [.borderless], backing: .buffered, defer: false)
        window.ignoresMouseEvents = true
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 590, height: 160))
        view.font = .systemFont(ofSize: 16)
        view.isAutomaticTextReplacementEnabled = false; view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false; view.isContinuousSpellCheckingEnabled = false
        view.setAccessibilityLabel("Prompt")
        window.contentView?.addSubview(view)
        guard window.screen == nil, NSScreen.screens.allSatisfy({ !$0.frame.intersects(window.frame) }) else { exit(3) }
        window.orderFrontRegardless()
        guard window.screen == nil else { window.orderOut(nil); exit(3) }
        window.makeFirstResponder(view)
        Thread.detachNewThread {
            while let line = readLine(strippingNewline: true) {
                DispatchQueue.main.async {
                    if line == "clear" || line == "back" {
                        // As typing would: through the text system, so the field reports the change.
                        let all = NSRange(location: 0, length: (view.string as NSString).length)
                        if line == "clear" { view.insertText("", replacementRange: all) } else { view.deleteBackward(nil) }
                        print(line)
                    } else {
                        let stamp = uptime
                        view.insertText(line == "space" ? " " : line, replacementRange: NSRange(location: NSNotFound, length: 0))
                        print(stamp)
                    }
                    fflush(stdout)
                }
            }
            exit(0)
        }
        print("ready"); fflush(stdout)
        app.run()
        exit(0)
    }

    static func stats(_ label: String, _ values: [Double]) -> (p50: Double, p95: Double) {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { print(label, "· no samples"); return (.infinity, .infinity) }
        let p50 = sorted[sorted.count / 2], p95 = sorted[Int(Double(sorted.count - 1) * 0.95)]
        print(label, "· n", sorted.count, "· p50", String(format: "%.1f", p50), "ms · p95", String(format: "%.1f", p95), "ms · max",
              String(format: "%.1f", sorted.last!), "ms")
        return (p50, p95)
    }

    static var drawn: NSBitmapImageRep?
    static func run() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        guard AXIsProcessTrusted() else { throw Failure("Needs Accessibility for the test runner.") }
        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        child.arguments = ["--field"]
        child.standardInput = input; child.standardOutput = output; child.standardError = FileHandle.nullDevice
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        final class Stamps: @unchecked Sendable {
            let lock = NSLock()
            var lines = [String]()
        }
        let stamps = Stamps()
        output.fileHandleForReading.readabilityHandler = { handle in
            let text = String(decoding: handle.availableData, as: UTF8.self)
            stamps.lock.withLock { stamps.lines += text.split(separator: "\n").map(String.init) }
        }
        func next() async throws -> String {
            for _ in 0..<400 {
                if let line = stamps.lock.withLock({ stamps.lines.isEmpty ? nil : stamps.lines.removeFirst() }) { return line }
                try await Task.sleep(for: .milliseconds(5))
            }
            throw Failure("The fixture field stopped answering.")
        }
        guard try await next() == "ready" else { throw Failure("The fixture field refused to open off screen.") }
        func send(_ line: String) { input.fileHandleForWriting.write(Data((line + "\n").utf8)) }

        // The field through Accessibility, as the Watcher binds it.
        let app = AXUIElementCreateApplication(child.processIdentifier)
        var field: AXUIElement?
        for _ in 0..<40 where field == nil {
            // A locked session can expose AXApplication as its own window and child.
            guard !Session.locked else { notRun("unlock the test desktop to measure the ghost") }
            var queue = (AX.value(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
            var seen: Set<AXUIElement> = [app]
            while !queue.isEmpty, field == nil, seen.count < 64 {
                let node = queue.removeFirst()
                guard seen.insert(node).inserted else { continue }
                if AX.string(node, kAXRoleAttribute) == "AXTextArea" { field = node }
                queue += (AX.value(node, kAXChildrenAttribute) as? [AXUIElement]) ?? []
            }
            if field == nil { try await Task.sleep(for: .milliseconds(50)) }
        }
        guard let field else { throw Failure("The fixture field is not in the accessibility tree.") }

        final class Changes {
            var waiting: CheckedContinuation<UInt64, Never>?
            var key = 0
        }
        let changes = Changes()
        var observer: AXObserver?
        let callback: AXObserverCallback = { _, _, _, context in
            let stamp = GhostLatency.uptime
            let box = Unmanaged<Changes>.fromOpaque(context!).takeUnretainedValue()
            MainActor.assumeIsolated {
                box.waiting?.resume(returning: stamp); box.waiting = nil
            }
        }
        guard AXObserverCreate(child.processIdentifier, callback, &observer) == .success, let observer,
            AXObserverAddNotification(observer, field, kAXValueChangedNotification as CFString, Unmanaged.passUnretained(changes).toOpaque())
                == .success
        else { throw Failure("No value notifications from the fixture field.") }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        defer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }

        // Two pages just seen, as the trail holds them.
        let db = try Memory(path: ":memory:", key: String(repeating: "6", count: 64))
        var prefs = Preferences()
        prefs.semantics = false
        let start = Date().ms
        var trail = [Target]()
        for (seen, entry) in [(6000, PracticeExample.post), (2500, PracticeExample.sidebar)] {
            var e = entry
            e.id = 0; e.at = start - Int64(seen)
            guard let saved = try await db.remember(e) else { throw Failure("Fixture history refused.") }
            trail.append(Target(entry: saved, start: e.at, end: e.at + 1200, type: .glance))
        }

        // The real ghost, wired as the app wires it, minus the key tap.
        let model = try Workspace(db)
        let draft = DraftController(model)
        let ghost = Ghost(draft)
        draft.ghost = ghost
        ghost.prompt = field
        func offscreen() throws {
            let frame = ghost.overlay.panel.frame
            guard ghost.overlay.panel.screen == nil, NSScreen.screens.allSatisfy({ !$0.frame.intersects(frame) }) else {
                ghost.overlay.hide()
                throw Failure("The ghost would land on a screen.")
            }
        }
        var match = [Double](), follow = [Double](), notify = [Double](), resolve = [Double]()
        var label: String?
        var links = [Reference]()
        func type(_ line: String) async throws -> (typed: UInt64, changed: UInt64) {
            changes.key += 1
            let key = changes.key
            let changed: UInt64 = await withCheckedContinuation { waiting in
                changes.waiting = waiting
                send(line)
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    guard changes.key == key else { return }
                    changes.waiting?.resume(returning: 0); changes.waiting = nil
                }
            }
            let reply = try await next()
            guard changed > 0 else { throw Failure("No value change from the fixture field after \(reply)") }
            return (UInt64(reply) ?? changed, changed)
        }
        func text() throws -> String {
            guard let value = AX.value(field, kAXValueAttribute) as? String else { throw Failure("Unreadable fixture text") }
            return value
        }
        func offer() throws -> Ghost.Placement? {
            let placement = ghost.offer(links, pid: child.processIdentifier, field: field, text: try text(), terminal: false)
            try offscreen()
            return placement
        }
        let sentence = "Use that animation on the sidebar."
        for _ in 0..<4 {
            send("clear")
            _ = try await next()
            ghost.withdraw(soft: false)
            label = nil
            for character in sentence {
                // Typing pace: the last keystroke's notifications settle first.
                try await Task.sleep(for: .milliseconds(70))
                let (typed, changed) = try await type(character == " " ? "space" : String(character))
                guard changed > typed else { throw Failure("A stale value change") }
                let ms = { (end: UInt64) in Double(end - typed) / 1_000_000 }
                notify.append(ms(changed))
                let shown = ghost.overlay.panel.isVisible, x = ghost.overlay.panel.frame.minX
                let quick = ghost.edited(field)
                if shown {
                    guard ghost.overlay.panel.isVisible, ghost.overlay.panel.frame.minX > x else { throw Failure("The ghost did not follow the caret.") }
                    try offscreen()
                    follow.append(ms(uptime))
                }
                guard quick else { continue }
                try await Task.sleep(for: .milliseconds(20))
                // InputTarget's reads of the prompt field, replayed against the real field.
                for key in [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute,
                            "AXDOMIdentifier", kAXSubroleAttribute, kAXValueAttribute, kAXSelectedTextAttribute] { _ = AX.value(field, key) }
                _ = AX.range(field, kAXSelectedTextRangeAttribute)
                var settable: DarwinBoolean = false
                AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &settable)
                let current = try text()
                let before = uptime
                let found = try await Resolve.gather(memory: db, prefs: prefs, prompt: current, project: "", trail: trail, words: [], start: start)
                let safe = found.filter(\.selected).compactMap { Draft.automatic($0, trail: trail, start: start, crossProject: false) }
                resolve.append(Double(uptime - before) / 1_000_000)
                guard !safe.isEmpty else { ghost.withdraw(); continue }
                links = safe
                label = Ghost.label(Ghost.names(safe))
                guard try offer() == .inline, ghost.overlay.label.stringValue == label else { throw Failure("No ghost at the fixture's caret.") }
                match.append(ms(uptime))
            }
        }

        print("Last ghost ·", label ?? "none")
        _ = stats("Keystroke to AX value notification", notify)
        _ = stats("Resolve (real matcher)", resolve)
        _ = stats("Keystroke to ghost following the caret", follow)
        let shown = stats("Keystroke to ghost matched and drawn (incl. 20 ms wait)", match)
        guard match.count >= 60, label?.contains("Reports sidebar") == true else { throw Failure("Too few ghosts: \(match.count)") }

        // Tab Tab: one accept, the ghost gone, the next Tab the app's.
        let pid = child.processIdentifier, tab = GhostRules.tab, esc = GhostRules.escape
        func press(_ key: Int64) async -> Bool {
            let taken = ghost.keys.handle(.keyDown, key: key, flags: [], repeating: false, target: pid)
            _ = ghost.keys.handle(.keyUp, key: key, flags: [], repeating: false, target: pid)
            for _ in 0..<5 { await Task.yield() }
            try? await Task.sleep(for: .milliseconds(5))
            return taken
        }
        guard try offer() == .inline, await press(tab), await press(tab), !ghost.overlay.panel.isVisible, !(await press(tab)) else {
            throw Failure("Tab Tab did not take the ghost exactly once.")
        }
        // Esc holds for this draft, through a backspace, until the field is emptied.
        guard try offer() == .inline, await press(esc), !ghost.overlay.panel.isVisible, try offer() == .dismissed else {
            throw Failure("Esc did not drop the ghost for this draft.")
        }
        _ = try await type("back")
        _ = ghost.edited(field)
        guard try offer() == .dismissed else { throw Failure("A backspace brought a dismissed ghost back.") }
        _ = try await type("clear")
        _ = ghost.edited(field)
        for character in sentence { _ = try await type(character == " " ? "space" : String(character)) }
        guard try offer() == .inline else { throw Failure("A new draft stayed dismissed.") }
        // A backspace or a send drops a live ghost at once; the re-match brings it back.
        _ = try await type("back")
        _ = ghost.edited(field)
        guard !ghost.overlay.panel.isVisible, !ghost.keys.live else { throw Failure("The ghost outlived a backspace.") }
        guard try offer() == .inline else { throw Failure("No ghost after the re-match.") }
        _ = try await type("clear")
        _ = ghost.edited(field)
        guard !ghost.overlay.panel.isVisible, !ghost.keys.live, !(await press(esc)) else { throw Failure("The ghost outlived a send.") }
        print("Ghost behaviour on the fixture field · Tab Tab once, Esc for the draft, backspace and send drop it")
        drawn = ghost.overlay.label.bitmapImageRepForCachingDisplay(in: ghost.overlay.label.bounds)
        if let drawn { ghost.overlay.label.cacheDisplay(in: ghost.overlay.label.bounds, to: drawn) }

        // The last ghost as drawn, for a look: grey text on a clear background.
        guard let drawn, let png = drawn.representation(using: .png, properties: [:]),
            (0..<drawn.pixelsWide).contains(where: { x in (0..<drawn.pixelsHigh).contains { drawn.colorAt(x: x, y: $0)?.alphaComponent ?? 0 > 0.3 } })
        else { throw Failure("The ghost drew nothing.") }
        try png.write(to: URL(fileURLWithPath: ".work/ghost.png"))
        guard shown.p50 < 100 else { throw Failure("Ghost slower than 100 ms at the median") }
    }
}
