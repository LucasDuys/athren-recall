import AppKit
import Carbon

extension TerminalLive {
    // Use the installed app's own search field and visible inspector, never
    // open its database or assume the harness's observer represents delivery.
    static func verifyActivity(_ recall: NSRunningApplication, marker: String, expected: [String], strict: Bool) async throws {
        let verify = try await activitySearch(recall, marker: marker)
        var missing = [Int]()
        let topic = try await verify("indigo \(marker)", expected.first { $0.contains("indigo") })
        for (i, row) in expected.enumerated() {
            if try await !verify("\(marker) line\(i + 101)", row) { missing.append(i + 1) }
        }
        for word in ["offscreen", "sidebar", "unsent"] {
            try check(try await !verify("\(marker) \(word)", nil), "An excluded control reached the signed dashboard.")
        }
        print("Activity · \(expected.count - missing.count)/\(expected.count) exact · topic \(topic) · missed \(missing) · 0/3 foreign")
        if strict { try check(missing.isEmpty && topic, "The installed app missed a displayed row.") }
    }

    static func activitySearch(_ recall: NSRunningApplication, marker: String) async throws -> (String, String?) async throws -> Bool {
        let pid = recall.processIdentifier
        try shell("/usr/bin/open '/Applications/Athren Recall.app'")
        try await activate(pid)
        let app = AXUIElementCreateApplication(pid)
        // A cold open can finish the window animation after activation.
        // Require Activity's actual search field before using its shortcut.
        func ready(_ window: AXUIElement) -> Bool {
            var queue = [window], index = 0
            while index < min(queue.count, 180) {
                let element = queue[index]
                index += 1
                if AX.string(element, kAXRoleAttribute) == "AXTextField",
                   AX.string(element, kAXPlaceholderValueAttribute) == "Search activity" { return true }
                queue += AX.value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            }
            return false
        }
        for _ in 0..<30 {
            if let window = AX.node(app, kAXFocusedWindowAttribute), AX.string(window, kAXTitleAttribute) == "Athren Recall",
               recall.isActive, ready(window) { break }
            try await wait(100)
        }
        guard let window = AX.node(app, kAXFocusedWindowAttribute), AX.string(window, kAXTitleAttribute) == "Athren Recall", ready(window) else {
            throw Failure("Open Activity before checking the installed guest.")
        }
        try check(recall.isActive, "Activate the guest Recall window.")
        post(kVK_ANSI_F, .maskCommand, to: pid)
        for _ in 0..<20 {
            if AX.string(focused(pid), kAXPlaceholderValueAttribute) == "Search activity" { break }
            try await wait(80)
        }
        guard let field = focused(pid), AX.string(field, kAXRoleAttribute) == "AXTextField",
              AX.string(field, kAXPlaceholderValueAttribute) == "Search activity"
        else { throw Failure("The guest did not focus Search activity.") }
        func inSearch() -> Bool {
            guard recall.isActive, !Session.locked, let now = focused(pid), CFEqual(field, now),
                  let active = AX.node(app, kAXFocusedWindowAttribute), CFEqual(window, active) else { return false }
            return true
        }
        func result(_ row: String?) -> Bool? {
            var queue = [window], remaining = 360
            while let element = queue.popLast(), remaining > 0 {
                remaining -= 1
                if AX.string(element, kAXRoleAttribute) == "AXStaticText" {
                    let text = AX.string(element, kAXValueAttribute)
                    if text == "No matching items" { return false }
                    if let row, text == row { return true }
                    if row == nil && text.contains(marker) { return true }
                }
                queue += AX.value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            }
            return nil
        }
        func verify(_ query: String, row: String?) async throws -> Bool {
            try check(inSearch(), "Activity search lost focus.")
            post(kVK_ANSI_A, .maskCommand, to: pid)
            try await wait(18)
            try check(inSearch(), "Activity search changed.")
            try await type(query, to: pid)
            try await wait(320)
            for attempt in 0..<12 {
                try check(inSearch() && AX.string(field, kAXValueAttribute) == query, "Activity search text changed.")
                if let found = result(row), found || attempt >= 4 { return found }
                try await wait(80)
            }
            throw Failure("The installed inspector exposed neither a matching row nor a no-results state.")
        }
        return verify
    }
}
