import AppKit
import Carbon

extension TerminalLive {
    // No private account. Open two pages served by the same guest on loopback.
    // The title, URL and field have no privacy words. Independently require
    // Chrome to identify one window as incognito and the other as normal.
    static func windowPrivacy(installed: Bool) async throws {
        let signed = app("nl.athren.recall")
        try check((signed != nil) == installed && app("com.google.Chrome") == nil, "Start with Chrome closed in the guest.")
        let browser = try Browser()
        defer { browser.stop() }
        try await browser.glance([600, 400, 900], verify: true, keyboard: true)
        guard let front = Foreground.current, front.pid == browser.pid,
              ChromeTab.page(front)?.url == browser.pages.last,
              let original = AX.node(front.element, kAXFocusedWindowAttribute)
        else { throw Failure("Public control tab unavailable.") }
        let marker = String((0..<10).map { _ in "abcdefghijklmnopqrstuvwxyz".randomElement()! })
        let base = String(browser.pages[0].dropLast("start.html".count)) + "editor.html?sample=" + marker + "%20"
        let (space, _) = try harness(prefs)
        var pictures = Set<String>()
        Shots.captured = { e, _ in
            if e.title.contains(marker) { pictures.insert(e.title) }
        }
        let watcher = space.watcher
        watcher.testPIDs = [front.pid]
        watcher.start()
        defer {
            watcher.reset(restart: false)
            Shots.captured = nil
            Shots.removeAll()
        }
        func mode() throws -> String {
            try shell("/usr/bin/osascript -e 'tell application id \"com.google.Chrome\" to get mode of front window'")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        try check(try mode() == "normal", "The public control was not a regular window.")
        var sibling: (AXUIElement, CGPoint)?
        for (word, hidden) in [("lilac", true), ("aster", false)] {
            let open = Process()
            open.executableURL = browser.process.executableURL
            open.arguments = Array((browser.process.arguments ?? []).prefix(1)) + ["--new-window"] +
                (hidden ? ["--incognito"] : []) + [browser.pages[0]]
            open.standardError = FileHandle.nullDevice
            open.standardOutput = FileHandle.nullDevice
            try open.run()
            for _ in 0..<70 {
                if front.isFront, let w = AX.node(front.element, kAXFocusedWindowAttribute), !CFEqual(original, w),
                   sibling.map({ !CFEqual($0.0, w) }) ?? true, !open.isRunning { break }
                try await wait(100)
            }
            guard let opened = AX.node(front.element, kAXFocusedWindowAttribute), !CFEqual(original, opened),
                  sibling.map({ !CFEqual($0.0, opened) }) ?? true,
                  try mode() == (hidden ? "incognito" : "normal") else { throw Failure("New window not focused.") }
            var origin = CGPoint(x: hidden ? 40 : 970, y: 80)
            guard let position = AXValueCreate(.cgPoint, &origin),
                  AXUIElementSetAttributeValue(opened, kAXPositionAttribute as CFString, position) == .success
            else { throw Failure("Could not separate the two windows.") }
            // Move the blank fixture, never the subject of a pending frame check.
            try await wait(400)
            try check(front.isFront && browser.process.isRunning, "The fixture lost focus.")
            _ = try shell("/usr/bin/osascript -e 'tell application id \"com.google.Chrome\" to set URL of active tab of front window to \"\(base + word)\"'")
            for _ in 0..<40 {
                if windowTitle(front.pid).contains(marker + " " + word),
                   AX.string(focused(front.pid), kAXValueAttribute) == "Original draft" { break }
                try await wait(100)
            }
            try await wait(1300)
            guard front.isFront, browser.process.isRunning, !open.isRunning,
                  let window = AX.node(front.element, kAXFocusedWindowAttribute), !CFEqual(window, original),
                  windowTitle(front.pid).contains(marker + " " + word),
                  AX.string(focused(front.pid), kAXValueAttribute) == "Original draft",
                  try mode() == (hidden ? "incognito" : "normal") else { throw Failure("Could not verify the \(word) test window.") }
            let produced = [
                ChromeTab.page(front) != nil, ChromeTab.current(front) != nil, ChromeTab.selectedID(front, prefs: prefs) != nil,
                ChromeTab.glance(front, prefs: prefs) != nil, AX.sample(app: front, prefs: prefs, at: nil, type: .glance) != nil,
                InputTarget(prefs: prefs, enhance: false) != nil,
            ]
            try check(produced.allSatisfy { $0 }, "Window checks \(word) \(produced)")
            guard let web = AX.webArea(window, focus: focused(front.pid)) else { throw Failure("Missing document.") }
            let bounds = AX.frame(web)
            let button = CGPoint(x: bounds.minX + 90, y: bounds.minY + 40)
            func ownsButton(_ window: AXUIElement, _ point: CGPoint, _ word: String) -> Bool {
                guard let hit = AX.element(at: point, in: front), let owner = AX.node(hit, kAXWindowAttribute),
                      CFEqual(owner, window) else { return false }
                return [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].contains {
                    AX.string(hit, $0).contains(marker + " " + word)
                }
            }
            try check(ownsButton(window, button, word), "Button unavailable in \(word) fixture, frame \(bounds).")
            if hidden {
                sibling = (window, button)
                continue
            }
            guard let (other, background) = sibling, !CFEqual(window, other), ownsButton(other, background, "lilac")
            else { throw Failure("The background button is not hit-testable.") }
            for kind in [Attention.click, .hover, .clip] {
                let expected = AX.sample(app: front, prefs: prefs, at: button, type: kind)
                try check(expected?.entry.text.contains(marker + " aster") == true, "Missed public \(kind).")
                try check(AX.sample(app: front, prefs: prefs, at: background, type: kind) == nil,
                          "Background button misattributed to foreground via \(kind).")
            }
            let bar = AX.frame(window)
            let tab = CGPoint(x: bar.minX + 151, y: bar.minY + 24)
            try check(AX.element(at: tab, in: front) != nil &&
                      AX.sample(app: front, prefs: prefs, at: tab, type: .hover) == nil, "Tab strip leaked into page labels.")
            post(kVK_ANSI_L, .maskCommand, to: front.pid, hid: true)
            try await wait(250)
            try check(AX.string(focused(front.pid), kAXSelectedTextAttribute).contains(marker)
                && AX.sample(app: front, prefs: prefs, at: nil, type: .selection) == nil, "Address bar selection leaked into page.")
            print("Pointing · 3/3 active targets found · background, tab strip and address selection excluded")
        }
        let trail = await watcher.recent(through: Date().ms)
        let rows: [Entry] = try await space.memory.read("list", ["filter": "all", "limit": 100])
        func correct(_ titles: [String]) -> Bool {
            titles.contains { $0.contains(marker + " aster") } && titles.contains { $0.contains(marker + " lilac") }
        }
        for (kind, titles) in [("history", rows.map(\.title)), ("trail", trail.map(\.entry.title)), ("images", Array(pictures))] {
            try check(correct(titles), "Split failed in \(kind). Public \(titles.contains { $0.contains(marker + " aster") }), private \(titles.contains { $0.contains(marker + " lilac") }).")
        }
        print("Chrome · 6/6 incognito and 6/6 ordinary paths captured · history, trail and screenshots")
        if let signed {
            let search = try await activitySearch(signed, marker: marker)
            try check(try await search(marker + " aster", nil), "Public row missing from installed Activity.")
            try check(try await search(marker + " lilac", nil), "Incognito row missing from installed Activity.")
            print("Signed Activity · public and incognito rows present")
        }
    }
}
