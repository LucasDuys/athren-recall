import AppKit
import Carbon
import ImageIO

extension TerminalLive {
    // Guest-only replay through the real Watcher with an isolated store. A
    // resolved pair alone cannot prove that each visit or screenshot survived.
    static func visits(_ given: [String]) async throws {
        if given.first == "cold" { return try await coldVisits(given.dropFirst().first.flatMap(Int.init) ?? 10) }
        // `full`: Chrome in full screen, where its tab strip and toolbar are windows of their own.
        let full = given.first == "full", args = full ? Array(given.dropFirst()) : given
        let cycles = args.first.flatMap(Int.init) ?? 12
        let rates = args.count <= 1 ? [300, 1000, 2000] : args.dropFirst().compactMap(Int.init)
        try check((1...12).contains(cycles) && !rates.isEmpty && rates.count <= 5 && rates.allSatisfy((200...2500).contains),
                  "Use visits [cycles 1–12] [durations in ms].")
        try check(CGPreflightScreenCaptureAccess(), "The guest probe needs screen access.")
        let proof = VisualProof(), browser = try Browser(proof: proof)
        defer { browser.stop() }
        try await browser.glance([700, 500, 500], verify: true, keyboard: true)
        if full {
            let window = AX.node(AXUIElementCreateApplication(browser.pid), kAXFocusedWindowAttribute)
            try check(window.map { AXUIElementSetAttributeValue($0, "AXFullScreen" as CFString, kCFBooleanTrue) == .success } == true, "Chrome refused full screen.")
            try await wait(3000)
            let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            let page = AX.webArea(window, focus: focused(browser.pid)).map(AX.frame) ?? .zero
            print("FULL window", window.map(AX.frame) ?? .zero, "page", page, "listed", VisualClip.Window.target(browser.pid, front: browser.pid, list: rows)?.frame ?? .zero)
        }
        let (space, _) = try harness(prefs)
        let watcher = space.watcher
        watcher.testPIDs = [browser.pid]
        var written = [Int64: Int64](), pictures = [Int64: (Int64, String)]()
        let names = ["start", "post", "ops"]
        let keys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3]
        watcher.recorded = { written[$0.id] = Date().ms }
        Shots.captured = { e, data in
            let time = Date().ms
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil), full ? image.height > 470 : (400...470).contains(image.height)
            else { pictures[e.id] = (time, "invalid"); return }
            pictures[e.id] = (time, proof.label(image))
        }
        defer {
            watcher.reset(restart: false)
            Shots.captured = nil
            Shots.removeAll()
        }
        watcher.start()
        try await wait(800)
        struct Visit {
            let index, dwell: Int
            let key, shown: Int64
        }
        var visits = [Visit]()
        for step in 0..<(cycles * rates.count) {
            let dwell = rates[step % rates.count]
            for i in step.isMultiple(of: 2) ? [0, 1, 2] : [0, 2, 1] {
                guard let front = Foreground.current, front.pid == browser.pid, !Session.locked else { throw Failure("Chrome lost focus.") }
                let key = Date().ms
                post(keys[i], .maskCommand, to: browser.pid, hid: true)
                var presented = false
                for _ in 0..<50 {
                    try await wait(14)
                    // Independent of the watcher's notifications. The app must
                    // identify the correct visit even on the way back.
                    if ChromeTab.current(front) == browser.pages[i] { presented = true; break }
                }
                try check(presented, "Chrome did not present tab \(i).")
                visits.append(Visit(index: i, dwell: dwell, key: key, shown: Date().ms))
                try await wait(dwell)
                try check(front.isFront && ChromeTab.current(front) == browser.pages[i], "Unexpected tab change.")
            }
        }
        let end = Date().ms
        _ = await watcher.recent(through: end)
        let saved: [Entry] = try await space.memory.read("list", ["filter": "web", "limit": 300])
        var misses = 0, incorrect = 0, absent = 0, duplicates = 0
        for (index, visit) in visits.enumerated() {
            let stop = index + 1 < visits.count ? visits[index + 1].key : end
            let entries = saved.filter { $0.at >= visit.key && $0.at < stop && $0.url == browser.pages[visit.index] }
            duplicates += max(0, entries.count - 1)
            let entry = entries.first
            if entry == nil { misses += 1 }
            let at = entry.flatMap { written[$0.id] }
            let shot = entry.flatMap { pictures[$0.id] }
            if visit.index != 0 {
                if let shot {
                    if shot.1 != names[visit.index] { incorrect += 1 }
                } else { absent += 1 }
            }
            print("VISIT", index, visit.dwell, names[visit.index], visit.shown - visit.key, entries.count,
                  entry.map { $0.at - visit.key } ?? -1, at.map { $0 - visit.key } ?? -1,
                  shot.map { $0.0 - visit.key } ?? -1, shot?.1 ?? "absent")
        }
        print("VISITS", visits.count, "missing", misses, "duplicates", duplicates,
              "missing pictures", absent, "of", visits.count * 2 / 3, "incorrect", incorrect)
        try check(misses == 0 && duplicates == 0 && absent == 0 && incorrect == 0, "Incomplete visit sequence.")
    }

    // Chrome just started, a page looked at for one second, then away. Its document can appear after the first look.
    static func coldVisits(_ rounds: Int) async throws {
        try check(CGPreflightScreenCaptureAccess(), "The guest probe needs screen access.")
        var kept = 0
        for round in 1...rounds {
            let proof = VisualProof(), browser = try Browser(proof: proof)
            defer { browser.stop() }
            let (space, _) = try harness(prefs)
            let watcher = space.watcher
            var labels = [String: String]()
            Shots.captured = { e, data in
                guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
                labels[e.url] = proof.label(image)
            }
            defer { watcher.reset(restart: false); Shots.captured = nil; Shots.removeAll() }
            for _ in 0..<60 where NSRunningApplication(processIdentifier: browser.pid)?.isFinishedLaunching != true { try await wait(50) }
            watcher.testPIDs = [browser.pid]
            watcher.start()
            try await activate(browser.pid)
            for key in [kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_1] {
                post(key, .maskCommand, to: browser.pid, hid: true)
                try await wait(1000)
            }
            let found = [labels[browser.pages[1]] ?? "absent", labels[browser.pages[2]] ?? "absent"]
            kept += found == ["post", "ops"] ? 1 : 0
            print("COLD", round, found.joined(separator: " "))
        }
        print("COLD starts", rounds, "with both pictures", kept)
        try check(kept == rounds, "A page right after the browser started has no picture.")
    }
}
