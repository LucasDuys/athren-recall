import AppKit
import Carbon

extension TerminalLive {
    // Read the lead row of the signed guest through Accessibility. Keep
    // Chrome in front and Recall visible beside it for the entire sequence.
    // No database, logs, focus changes or refresh buttons during measurement.
    static func dashboard(_ args: [String]) async throws {
        let history = args == ["history"]
        let cycles = history ? 9 : args.first.flatMap(Int.init) ?? 12
        let rates = history ? [400, 400, 400] : args.count <= 1 ? [300, 1000, 2000] : args.dropFirst().compactMap(Int.init)
        try check((1...12).contains(cycles) && !rates.isEmpty && rates.count <= 5 && rates.allSatisfy((200...2500).contains),
                  "Use dashboard [cycles 1–12] [durations in ms] or dashboard history.")
        guard let installed = app("nl.athren.recall"), installed.bundleURL?.path == "/Applications/Athren Recall.app" else {
            throw Failure("Open the signed guest app on All activity first.")
        }
        let pid = installed.processIdentifier, recall = AXUIElementCreateApplication(pid)
        try shell("/usr/bin/open '/Applications/Athren Recall.app'")
        try await activate(pid)
        try await wait(600)
        guard let window = AX.node(recall, kAXFocusedWindowAttribute), AX.string(window, kAXTitleAttribute) == "Athren Recall" else {
            throw Failure("No Recall dashboard in this guest.")
        }
        var corner = CGPoint(x: 8, y: 48)
        guard let position = AXValueCreate(.cgPoint, &corner),
              AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position) == .success
        else { throw Failure("Could not place the dashboard beside Chrome.") }
        try await wait(400)
        let bounds = AX.frame(window)
        let point = CGPoint(x: bounds.minX + 379, y: bounds.minY + 245)
        let browser = try Browser()
        defer { browser.stop() }
        try await browser.glance([600, 500, 700], verify: true, keyboard: true)
        let names = ["timetable", "animation for the activity", "ops · sidebar"]
        let keys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3]
        let system = AXUIElementCreateSystemWide()
        func visible(at position: CGPoint? = nil) throws -> Int? {
            let point = position ?? point
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
                  let hit else { return nil }
            var owner: pid_t = 0
            guard AXUIElementGetPid(hit, &owner) == .success, owner == pid else { throw Failure("Activity is obscured.") }
            var node: AXUIElement? = hit
            for _ in 0..<4 {
                guard let e = node else { break }
                let role = AX.string(e, kAXRoleAttribute)
                if role == "AXScrollArea" || role == "AXWindow" { break }
                let frame = AX.frame(e)
                if frame.height < 132 && frame.contains(point) {
                    for key in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute] {
                        let label = AX.string(e, key).lowercased()
                        if let index = names.firstIndex(where: { label.contains($0) }) { return index }
                    }
                }
                node = AX.node(e, kAXParentAttribute)
            }
            return nil
        }
        try check(try visible() == 2, "Open the unfiltered session list at the top. The initial visible Ops row is missing.")
        var misses = 0, wrong = 0, latencies = [Int64](), fromForeground = [Int64]()
        for step in 0..<(cycles * rates.count) {
            let dwell = rates[step % rates.count]
            // In the paging test, only visit the timetable in the warm-up.
            // Finding it later requires crossing the real 48-row boundary.
            let sequence = history ? [1, 2] : (step.isMultiple(of: 2) ? [0, 1, 2] : [0, 2, 1])
            for i in sequence {
                guard let front = Foreground.current, front.pid == browser.pid, !Session.locked else { throw Failure("Chrome lost focus.") }
                let start = Date().ms
                post(keys[i], .maskCommand, to: browser.pid, hid: true)
                var presented = false
                for _ in 0..<50 {
                    try await wait(14)
                    if ChromeTab.current(front) == browser.pages[i] { presented = true; break }
                }
                try check(presented, "Chrome did not present tab \(i).")
                let shown = Date().ms, until = shown + Int64(dwell)
                var appeared: Int64?
                while Date().ms < until {
                    if try visible() == i { appeared = Date().ms; break }
                    try await wait(12)
                }
                if let appeared {
                    latencies.append(appeared - start)
                    fromForeground.append(appeared - shown)
                } else { misses += 1 }
                try await wait(max(0, Int(until - Date().ms)))
                if try visible() != i { wrong += 1 }
                try check(front.isFront && ChromeTab.current(front) == browser.pages[i], "Unexpected foreground change.")
                print("ACTIVITY", step, dwell, i, shown - start, appeared.map { $0 - start } ?? -1)
            }
        }
        func times(_ values: [Int64]) -> String {
            let a = values.sorted()
            return a.isEmpty ? "none" : [0.5, 0.95, 1].map { String(a[Int(ceil($0 * Double(a.count))) - 1]) }.joined(separator: "/")
        }
        print("Signed Activity · \(latencies.count)/\(latencies.count + misses) · wrong at end \(wrong) · key to row \(times(latencies)) ms · confirmed tab to row \(times(fromForeground)) ms")
        try check(misses == 0 && wrong == 0, "A foreground visit did not reach the live dashboard.")
        guard history else { return }
        try await activate(pid)
        let middle = CGPoint(x: point.x, y: bounds.midY)
        let source = CGEventSource(stateID: .hidSystemState)
        func wheel(_ delta: Int32) async throws {
            try check(installed.isActive && !Session.locked && AX.frame(window) == bounds, "Guest dashboard moved or lost focus.")
            _ = try visible(at: middle)  // require that Recall owns the pointer target
            guard let scroll = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0)
            else { throw Failure("Could not create wheel event.") }
            scroll.location = middle
            scroll.post(tap: .cghidEventTap)
            try await wait(180)
        }
        func marker() throws -> CGPoint? {
            for y in stride(from: point.y + 35, to: bounds.maxY - 38, by: 20) {
                let at = CGPoint(x: point.x, y: y)
                if try visible(at: at) == 0 { return at }
            }
            return nil
        }
        try check(try marker() == nil, "First page contains the old tab before scrolling.")
        var anchor: CGPoint?
        for _ in 0..<30 {
            try await wheel(-260)
            if let found = try marker() { anchor = found; break }
        }
        guard let anchor else { throw Failure("The old tab never appeared while scrolling past 48 events.") }
        try await activate(browser.pid)
        post(kVK_ANSI_1, .maskCommand, to: browser.pid, hid: true)
        try await wait(800)
        try check(Foreground.current.flatMap(ChromeTab.current) == browser.pages[0], "New tab was not active.")
        try check(try visible(at: anchor) == 0 && visible() != 0, "An incoming visit displaced the reader.")
        try await activate(pid)
        for _ in 0..<14 { try await wheel(800) }
        try check(try visible() == 0, "Returning to the top did not catch up.")
        print("Signed history · 54 consecutive changes, automatic paging, stable reader, automatic catch-up · wheel only")
    }
}
