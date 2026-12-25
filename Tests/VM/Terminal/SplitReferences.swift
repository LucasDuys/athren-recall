import AppKit
import Carbon

// lab.sh run terminal split-references. The guest runs a raw TTY fixture, never a CLI.
extension TerminalLive {
    static func splitReferences() async throws {
        let fm = FileManager.default
        try check(ProcessInfo.processInfo.environment["HOME"] == "/Users/admin"
            && fm.isExecutableFile(atPath: "/opt/homebrew/bin/tart-guest-agent")
            && app("com.mitchellh.ghostty") == nil, "Requires an idle disposable guest")
        let root = URL(fileURLWithPath: "/private/tmp/references-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        try """
        auto-update = off
        confirm-close-surface = false
        quit-after-last-window-closed = true
        window-width = 104
        window-height = 30
        font-size = 13
        """.write(to: root.appendingPathComponent("ghostty"), atomically: true, encoding: .utf8)

        Judge.scorer = nil
        var p = prefs
        p.screenshots = false
        p.replies = false
        p.auto_insert = true // Even with this preference, a split pane requires explicit acceptance.
        let (model, editor) = try harness(p)
        let panels = Panels(editor)
        model.watcher.start()
        defer { model.watcher.reset(restart: false); editor.cancel(); withExtendedLifetime(panels) {} }
        // Configuring exclusions invalidates message observations at or before that millisecond.
        try await wait(10)
        let message = Entry(at: Date().ms, kind: "message", app: "WhatsApp", title: "Board games", source: "screen")
        let rows = ["Message from Miro Reed, shorten the schedule, 13:06, Received in Board games",
                    "Your message, all set, 13:07, Sent to Board games, Read"]
        guard let labels = ChatBubble.conversation(rows)?.lines else { throw Failure("Invalid group fixture") }
        let saved: [Entry] = try await model.memory.read("passages", [
            "event": try message.object(), "rows": labels, "partial": false, "conversation": true,
        ])
        try check(saved.count == 1, "Missing synthetic WhatsApp conversation")
        let page = Entry(at: Date().ms, kind: "page", app: "Google Chrome", title: "Northwind pricing",
                         url: "https://northwind.test/pricing", source: "screen")
        guard let stored = try await model.memory.remember(page) else { throw Failure("Missing synthetic page") }

        for chat in [true, false] {
            let prompt = chat ? "fix what miro said" : "use the Northwind pricing page"
            let ended = root.appendingPathComponent(chat ? "chat-exit" : "link-exit")
            let pid = try await open("ghostty", "codex", "recall-app", named: chat, split: true, paneExit: ended, referencePane: true)
            defer { editor.cancel(); NSRunningApplication(processIdentifier: pid)?.terminate() }
            // Read the fixture columns independently of Recall's pane selector and paste receipt.
            func shows(_ expected: String) -> Bool {
                let columns = tail(pid).split(whereSeparator: \.isNewline).map {
                    $0.split(separator: "│", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                }.filter { $0.count == 3 && $0[0] == "Test list" }
                guard let start = columns.lastIndex(where: { $0[1] == "› other prompt" }),
                      let end = columns.lastIndex(where: { $0[1] == "GPT-5 default" }), start < end else { return false }
                let lines = columns[start..<end]
                return lines.dropFirst().allSatisfy { $0[1].isEmpty } && flat(lines.map { $0[2] }.joined()) == flat("› " + expected)
                    && !fm.fileExists(atPath: ended.path) && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            }
            // Seeing the prompt in the first AX read does not guarantee that
            // the new window's title and both columns have arrived yet.
            let title = chat ? "Codex" : "Menu spacing"
            for _ in 0..<40 {
                if shows("Ask a follow-up question") && windowTitle(pid).contains(title) { break }
                try check(!fm.fileExists(atPath: ended.path), "Split fixture exited during startup")
                try await wait(50)
            }
            try check(shows("Ask a follow-up question"), "Wrong split fixture or focus at startup")
            try check(windowTitle(pid).contains(title), "Missing \(title) title at startup")
            model.watcher.testPIDs = [pid]
            model.watcher.switchApp()
            try await wait(600)
            try await type(prompt, to: pid, hid: true)
            for _ in 0..<90 {
                if editor.surface == .proposal && editor.prompt == prompt && !editor.busy { break }
                try await wait(100)
            }
            try await wait(1300) // Beyond the normal automatic-insertion delay.
            guard editor.surface == .proposal, editor.prompt == prompt, shows(prompt), let input = editor.target,
                  input.app.pid == pid, input.pane?.index == 2, !input.canAutoInsert, input.sendKey == nil,
                  let ghost = editor.ghost else {
                throw Failure("Missing offer or changed split prompt · surface \(editor.surface) · \(editor.references.count) sources")
            }
            let visible = input.agentWindow(prefs: p)?.visible ?? ""
            try check(visible.contains("spacing needs work") && !["unrelated", "other prompt", "Test list"].contains(where: visible.contains),
                      "Other pane in context or missing active turn")
            if chat {
                try check(editor.references.map(\.entry.id) == [saved[0].id] && editor.references[0].needsConsent
                    && editor.selected.isEmpty && editor.hint == "Private message" && !ghost.keys.live && ghost.popupNames == nil,
                    "Group message should open unselected local review only")
                print("PASS split Codex · group sender · private review only · no paste or Tab shortcut")
                continue
            }
            try check(ghost.keys.ready && ghost.popupNames == [page.title] && editor.references.map(\.entry.id) == [stored.id],
                      "Expected only the named page on Tab Tab")
            post(kVK_Tab, to: pid, hid: true)
            try await wait(85)
            post(kVK_Tab, to: pid, hid: true)
            for _ in 0..<70 {
                if editor.surface == .inserted || fm.fileExists(atPath: ended.path) { break }
                try await wait(100)
            }
            let expected = "\(prompt) \(Draft.header) 1. \(page.title) · \(page.url)"
            try check(editor.surface == .inserted && !editor.unverified && editor.selected.map(\.entry.id) == [stored.id],
                      "Tab Tab did not verify the named link · surface \(editor.surface) · \(editor.hint)")
            try await wait(AutoSend.seconds * 1000 + 500)
            try check(shows(expected) && editor.surface != .sending, "Prompt changed, duplicated, or a submission key reached the fixture")
            print("PASS split Codex · unbranded title · idle unchanged · Tab Tab verified one named link · no submission")
        }
    }
}
