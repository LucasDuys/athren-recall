import AppKit
import Carbon

// Synthetic conversations only. The fixture records its own display order.
// No personal accounts, data directories, browser profiles or hosted models.
extension TerminalLive {
    static func scroll(_ args: [String]) async throws {
        guard NSHomeDirectory() == "/Users/admin", FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.recall-lab-ready"),
            !Session.locked, AXIsProcessTrusted(), args.count >= 5, ["web", "native"].contains(args[0]),
            let dwell = Int(args[1]), (60...5000).contains(dwell), ["forward", "reverse"].contains(args[2]),
            ["overlap", "disjoint"].contains(args[3]), ["wheel", "keyboard", "drag"].contains(args[4])
        else { throw Failure("Use the unlocked lab guest. scroll native|web ms forward|reverse overlap|disjoint wheel|keyboard|drag") }
        let web = args[0] == "web", reverse = args[2] == "reverse", stride = args[3] == "overlap" ? 3 : 6
        let installed = args.contains("installed")
        let repeated = args.contains("repeated")
        try check(!repeated || (!installed && stride == 3 && !args.contains("off")), "Use a repeated scroll with overlap in the isolated observer.")
        let recall = app("nl.athren.recall")
        if installed {
            try check(!web && !args.contains("inspect") && !args.contains("off")
                      && recall?.bundleURL?.path == "/Applications/Athren Recall.app",
                      "Open the installed guest app on Activity. Only the native fixture has a real source identity.")
        } else {
            try check(recall == nil, "Quit the installed guest app to use an isolated observer.")
        }
        let fm = FileManager.default, prior = NSWorkspace.shared.frontmostApplication
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        let root = fm.temporaryDirectory.appendingPathComponent("Passages-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        let trace = root.appendingPathComponent("visible"), content = root.appendingPathComponent("rows")
        let marker = String(UUID().uuidString.prefix(7)).lowercased()
        let rows = (0..<30).map { i in
            if repeated && i != 2 * stride + 2 { return "Sounds good 👍" }
            return "Row \(i + 1) \(marker) line\(i + 101) \(i == 2 * stride + 2 ? "choose indigo for onboarding" : "regular ticket")"
        }
        let client = Process(), server = Process()
        for p in [client, server] {
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        }
        defer {
            if client.isRunning && Foreground.current?.pid == client.processIdentifier { _ = prior?.activate(options: []) }
            for p in [client, server] where p.isRunning { p.terminate() }
            try? fm.removeItem(at: root)
        }
        try Data().write(to: trace)
        try rows.joined(separator: "\n").write(to: content, atomically: true, encoding: .utf8)
        let fixture = [marker, args[3], args[2], trace.path, content.path] + ["long", "repeated", "labelled", "whatsapp"].filter { args.contains($0) }
        if web {
            let port = String(Int.random(in: 51800..<58500))
            server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            server.arguments = ["/Users/admin/term/Feed.py", port] + fixture
            try server.run()
            try await wait(250)
            try check(server.isRunning, "The loopback fixture failed to launch.")
            client.executableURL = URL(fileURLWithPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
            client.arguments = [
                "--user-data-dir=" + root.appendingPathComponent("profile").path, "--no-first-run", "--no-default-browser-check",
                "--disable-sync", "--disable-background-networking", "--disable-component-update", "--disable-extensions",
                "--force-renderer-accessibility", "--window-size=1040,780", "--window-position=80,80", "--new-window",
                "http://127.0.0.1:\(port)/recall-fixture-chat.html",
            ]
        } else {
            client.executableURL = cwd.appendingPathComponent(".work/Messages Sample.app/Contents/MacOS/Feed")
            client.arguments = fixture
        }
        let key = String(repeating: "d", count: 64), path = root.appendingPathComponent("test.sqlite").path
        let db = try Memory(path: path, key: key)
        var prefs = Preferences()
        prefs.assist = false; prefs.semantics = false; prefs.visible_text = !args.contains("off")
        let _: Preferences = try db.request("configure", ["preferences": try prefs.object()])
        let watcher = Watcher(memory: db, preferences: prefs)
        var saved: [(Entry, Int64)] = []
        watcher.recorded = { saved.append(($0, Date().ms)) }
        if args.contains("idle") {
            let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .init(rawValue: UInt32.max)!)
            if idle < 13 { try await wait(Int((13 - idle) * 1000) + 10) }
            try check(CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .init(rawValue: UInt32.max)!) >= 12,
                      "The disposable guest was not idle.")
        }
        try client.run()
        let pid = client.processIdentifier
        watcher.testPIDs = [pid]
        for _ in 0..<90 {
            if !client.isRunning || ((try? Data(contentsOf: trace).isEmpty) == false && Foreground.current?.pid == pid) { break }
            try await wait(60)
        }
        try await wait(230)
        guard client.isRunning, let app = Foreground.current, app.pid == pid, (web ? app.chrome : app.messaging),
            let window = AX.node(app.element, kAXFocusedWindowAttribute)
        else { throw Failure("Synthetic chat did not become the foreground conversation.") }
        let frame = AX.frame(window)
        let point = CGPoint(x: frame.minX + frame.width * 0.68, y: frame.midY)
        let source = CGEventSource(stateID: .hidSystemState)
        func mouse(_ type: CGEventType, _ at: CGPoint) throws {
            try check(Foreground.current?.pid == pid, "Lost focus. Input stopped.")
            CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        if !args.contains("idle") { try mouse(.mouseMoved, point) }
        if args.contains("inspect") {
            let root = web ? AX.webArea(window, focus: nil) : window
            if let root {
                let viewport = AX.messages(root, window: window, app: app, tab: nil)
                print(
                    "VISIBLE \(viewport?.rows.map { rows.firstIndex(of:$0).map { $0 + 1 } ?? -1 } ?? []) partial \(viewport?.partial ?? true)")
            }
        }
        let dbBytes = {
            ["", "-wal", "-shm"].reduce(Int64.zero) { total, suffix in
                total + (((try? fm.attributesOfItem(atPath: path + suffix))?[.size] as? NSNumber)?.int64Value ?? 0)
            }
        }
        let bytes = dbBytes(), before = try processCost()
        let start = Date().ms
        if !installed { watcher.start() }
        defer { watcher.reset(restart: false) }
        let count = stride * 4 + 6
        var displayed = start
        for step in 0..<5 {
            let deadline = displayed + Int64(dwell + (step == 2 && args.contains("pause") ? 1900 : 0))
            try await wait(max(0, Int(deadline - Date().ms)))
            guard step < 4 else { break }
            try check(Foreground.current?.pid == pid, "Lost focus while scrolling.")
            switch args[4] {
            case "keyboard":
                post(reverse ? kVK_PageUp : kVK_PageDown, to: pid, hid: true)
            case "drag":
                let end = CGPoint(x: point.x, y: point.y + (reverse ? -64 : 64))
                try mouse(.leftMouseDown, point)
                try await wait(22)
                try mouse(.leftMouseDragged, end)
                try await wait(22)
                try mouse(.leftMouseUp, end)
            default:
                guard
                    let wheel = CGEvent(
                        scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1,
                        wheel1: reverse ? 64 : -64, wheel2: 0, wheel3: 0)
                else { throw Failure("Could not create scroll input.") }
                wheel.location = point
                wheel.post(tap: .cghidEventTap)
            }
            // Time each exposure from the fixture's own display receipt.
            // A delayed frame must not steal time from the next one.
            let limit = Date().ms + 700
            while Date().ms < limit {
                let ack = try String(contentsOf: trace, encoding: .utf8).split(separator: "\n").last?.split(separator: " ") ?? []
                if ack.count == 2, Int(ack[0]) == step + 1, let ms = Int64(ack[1]) {
                    displayed = ms
                    break
                }
                try await wait(8)
            }
            try check(displayed >= deadline, "Fixture did not display the next view.")
        }
        let end = Date().ms
        let after = try processCost(), stored = dbBytes() - bytes
        client.terminate()
        try await wait(300)
        watcher.reset(restart: false)
        let steps = try String(contentsOf: trace, encoding: .utf8).split(separator: "\n").map {
            $0.split(separator: " ").compactMap { Int64($0) }
        }
        try check(steps.map(\.first) == [0, 1, 2, 3, 4] && steps.allSatisfy { $0.count == 2 }, "Fixture displayed \(steps.count)/5 views.")
        let allowed = Array(rows.prefix(count))
        if installed, let recall {
            let intervals = zip(steps.dropFirst().map { $0[1] } + [end], steps.map { $0[1] }).map { $0 - $1 }
            print("Displayed ms \(intervals) · installed guest \(recall.processIdentifier)")
            try await verifyActivity(recall, marker: marker, expected: allowed, strict: dwell >= 400)
            return
        }
        if args.contains("whatsapp") {
            // One item for the chat: every displayed row once, in order, who and when. No partial view.
            let opened = try Memory(path: path, key: key, readOnly: true)
            let listed: [Entry] = try opened.request("list", ["filter": "all", "limit": 50])
            let items = listed.filter { $0.kind == "message" }
            let wanted = allowed.enumerated().map { "Fixture 14:\(11 + $0.offset): \($0.element)" }
            let lines = items.first?.text.components(separatedBy: "\n") ?? []
            let details: [String: Bool]? = items.first.flatMap { try? opened.request("details", ["id": $0.id]) }
            print("WHATSAPP \(args.prefix(5).joined(separator: " ")) items \(items.count) title \(items.first?.title == "Fixture") lines \(lines.count)/\(wanted.count) in order \(lines == wanted) duplicate \(lines.count - Set(lines).count) partial \(details?["partial"] == true)")
            try check(items.count == 1 && items[0].title == "Fixture" && lines == wanted && details?["partial"] != true,
                      "A WhatsApp chat was not one complete, ordered item.")
            return
        }
        let observed = saved.filter { !$0.0.text.isEmpty }
        let seen = observed.compactMap { allowed.firstIndex(of: $0.0.text) }
        let leaked = observed.filter { $0.0.kind != "message" || !allowed.contains($0.0.text) }.count
        let ids = Set(seen)
        let expected = 2 * stride + 2
        let opened = try Memory(path: path, key: key, readOnly: true)
        let found = try await opened.matches("find the message about onboarding")
        let topic = found.filter { $0.event.text == rows[expected] }
        if repeated {
            // Same words can be visible on multiple *different* rows. Score
            // each observation batch against newly exposed row positions.
            let batches = Dictionary(grouping: observed, by: { $0.0.at }).sorted { $0.key < $1.key }
            var exposed = Set<Int>()
            let wanted = (0..<5).map { step in
                let first = (reverse ? 4 - step : step) * stride
                return (first..<(first + 6)).filter { exposed.insert($0).inserted }.map { allowed[$0] }
            }
            let actual = batches.map { $0.value.map { $0.0.text } }
            print("REPEATED \(args[0]) \(args[2]) batches \(actual.map(\.count)) foreign \(leaked) middle \(topic.count)")
            try check(actual == wanted && leaked == 0 && topic.count == 1 && topic[0].event.personal,
                      "Repeated replies lost position, duplicated or crossed the pane.")
            return
        }
        let elapsed = steps.dropFirst().map { $0[1] } + [end]
        let intervals = zip(elapsed, [start] + elapsed.dropLast()).map { Int($0 - $1) }
        let missing = (0..<count).filter { !ids.contains($0) }.map { $0 + 1 }
        let latencies = observed.compactMap { record, ms -> Int64? in
            guard let i = allowed.firstIndex(of: record.text) else { return nil }
            let page = (0..<5).first { n in
                let first = (reverse ? 4 - n : n) * stride
                return (first..<(first + 6)).contains(i)
            }
            return page.map { ms - ($0 == 0 ? start : steps[$0][1]) }
        }.sorted()
        func percentile(_ fraction: Double) -> Int64 {
            latencies.isEmpty ? -1 : latencies[Int(ceil(Double(latencies.count) * fraction)) - 1]
        }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let cpu = after.ri_user_time - before.ri_user_time + after.ri_system_time - before.ri_system_time
        let cpuMs = cpu * UInt64(timebase.numer) / UInt64(timebase.denom) / 1_000_000
        print("COST \(args[0]) \(dwell) \(prefs.visible_text ? "on" : "off") wallMs \(end - start) cpuMs \(cpuMs) rss \(after.ri_resident_size) wakes \(after.ri_interrupt_wkups - before.ri_interrupt_wkups) writes \(after.ri_diskio_byteswritten - before.ri_diskio_byteswritten) growth \(stored) energyNJ \(after.ri_energy_nj - before.ri_energy_nj) savedP50 \(percentile(0.5)) savedP95 \(percentile(0.95))")
        if args.contains("inspect") {
            for (record, observedAt) in observed {
                let i = rows.firstIndex(of: record.text).map { $0 + 1 } ?? -1
                let known = rows.enumerated().filter { record.text.contains($0.element) }.map { $0.offset + 1 }
                let tag = ["offscreen", "private sidebar", "unsent draft", "Notes"].first { record.text.contains($0) } ?? "-"
                print("ID \(i) ms \(observedAt - start) \(record.kind) length \(record.text.count) merged \(known) control \(tag)")
            }
        }
        print(
            "SCROLL \(args.prefix(5).joined(separator: " ")) hits \(ids.count)/\(count) duplicate \(seen.count - ids.count) foreign \(leaked) middle \(topic.count) ms \(intervals) missing \(missing)"
        )
        try check(leaked == 0, "A foreign row, clipped row or private control reached storage.")
        try check(ids.count == seen.count, "Overlapping views stored duplicate messages.")
        try check(
            topic.allSatisfy { $0.event.personal } && (!ids.contains(expected) || topic.count == 1),
            "Incorrect private search result after reopen.")
        if !prefs.visible_text {
            try check(observed.isEmpty && topic.isEmpty, "Visible text off still retained a message.")
        } else if dwell >= 400 { try check(missing.isEmpty, "A displayed row did not reach storage.") }
    }
}
