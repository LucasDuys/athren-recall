import AppKit
import Carbon

// lab.sh run terminal drafts. Fake writer, no user history, no Return.
extension TerminalLive {
    static func draftWriter(at cli: URL) throws {
        try #"""
        #!/bin/bash
        [[ " $* " == *" --input-format stream-json "* && " $* " == *" --no-session-persistence "* && "$*" != *"--json-schema"* ]] || exit 2
        printf '%s\n' "$PPID" > "$0.parent"
        while IFS= read -r line; do
          case "$line" in
            *'"/clear"'*)
              if [[ -f "$0.gate" && $(<"$0.gate") == release ]]; then printf cleared > "$0.gate"; fi
              answer="" ;;
            *)
              printf '%s\n' "$line" >> "$0.calls"
              if [[ -f "$0.gate" ]]; then
                printf waiting > "$0.gate"
                for ((i=0; i<200; i++)); do
                  [[ $(<"$0.gate") == release ]] && break
                  sleep 0.05
                done
                [[ $(<"$0.gate") == release ]] || exit 3
              else
                sleep 0.4
              fi
              answer="<reply>fix the menu spacing</reply>" ;;
          esac
          printf '{"type":"result","subtype":"success","is_error":false,"result":"%s"}\n' "$answer"
        done
        """#.write(to: cli, atomically: true, encoding: .utf8)
        try standIn(cli)
    }

    static func draftKey(_ pid: pid_t) async throws {
        for down in [true, false] {
            try check(NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, "Ghostty lost focus")
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_RightOption), keyDown: down)!
            event.type = .flagsChanged
            event.flags = down ? CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x40) : []
            event.post(tap: .cghidEventTap)
            try await wait(55)
        }
    }

    // lab.sh run terminal signed-drafts <sha256>. Only the staged app listens for the key.
    static func signedDrafts(_ expected: String, codex: Bool) async throws {
        let fm = FileManager.default
        try check(ProcessInfo.processInfo.environment["HOME"] == "/Users/admin" && fm.isExecutableFile(atPath: "/opt/homebrew/bin/tart-guest-agent")
            && app("com.mitchellh.ghostty") == nil, "Requires an idle disposable guest")
        let routes = try shell("/usr/sbin/netstat -nr -f inet")
        try check(routes.contains("Destination") && !routes.split(separator: "\n").contains { $0.hasPrefix("default ") },
                  "Use host-only guest networking")
        let bundle = "/Applications/Athren Recall.app", binary = bundle + "/Contents/MacOS/Recall"
        let digest = try shell("codesign --verify --deep --strict '\(bundle)' && shasum -a 256 '\(binary)'")
        try check(expected.count == 64 && digest.hasPrefix(expected + " "), "Wrong signed guest executable")

        let root = URL(fileURLWithPath: "/private/tmp/drafts-\(UUID().uuidString.prefix(16))")
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let provider = codex ? "codex" : "claude"
        let cli = root.appendingPathComponent(".local/bin/" + provider)
        try fm.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        if codex {
            try fm.copyItem(atPath: "/Users/admin/term/Standby.py", toPath: cli.path)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        } else { try draftWriter(at: cli) }
        try """
        auto-update = off
        confirm-close-surface = false
        quit-after-last-window-closed = true
        window-width = 104
        window-height = 30
        font-size = 13
        """.write(to: root.appendingPathComponent("ghostty"), atomically: true, encoding: .utf8)

        // The signed app needs the guest's login home. Redirect only the
        // disposable symlink made by tools.sh, never an installed client.
        let link = URL(fileURLWithPath: "/Users/admin/.local/bin/" + provider)
        let previous = link.appendingPathExtension(UUID().uuidString)
        let route = root.appendingPathComponent("route")
        try "#!/bin/bash\nexec '\(cli.path)' \"$@\"\n".write(to: route, atomically: true, encoding: .utf8)
        try standIn(route)
        try check(link.deletingLastPathComponent().resolvingSymlinksInPath().path == "/Users/admin/.local/bin"
            && (try? fm.destinationOfSymbolicLink(atPath: link.path)) == "../../tools/bin/" + provider,
            "Expected the disposable guest CLI link")
        try fm.moveItem(at: link, to: previous)
        defer {
            if (try? fm.destinationOfSymbolicLink(atPath: link.path)) == route.path { try? fm.removeItem(at: link) }
            try? fm.moveItem(at: previous, to: link)
        }
        try fm.createSymbolicLink(at: link, withDestinationURL: route)
        let recall = Process()
        recall.executableURL = URL(fileURLWithPath: binary)
        recall.currentDirectoryURL = root
        recall.arguments = ["--background-update", "-RecallDraftProvider", provider, "-seenDashboard", "YES", "-didCompleteRecallWelcome", "YES"]
        recall.environment = ["HOME": "/Users/admin", "USER": "admin", "LOGNAME": "admin",
                              "LANG": "en_US.UTF-8", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        recall.standardInput = FileHandle.nullDevice
        recall.standardOutput = FileHandle.nullDevice
        recall.standardError = FileHandle.nullDevice
        try recall.run()
        defer { if recall.isRunning { recall.terminate(); recall.waitUntilExit() } }
        func armed() -> Bool {
            recall.isRunning && app("nl.athren.recall")?.processIdentifier == recall.processIdentifier &&
                (try? String(contentsOf: cli.appendingPathExtension("parent"), encoding: .utf8)) == "\(recall.processIdentifier)\n"
        }
        for _ in 0..<120 {
            if !recall.isRunning || armed() { break }
            try await wait(100)
        }
        if !armed() {
            let parent = (try? String(contentsOf: cli.appendingPathExtension("parent"), encoding: .utf8))
            let id = recall.processIdentifier
            let message = try shell("/usr/bin/log show --style compact --last 1m --predicate 'processID == \(id) AND subsystem == \"nl.athren.recall\" AND eventMessage CONTAINS \"launched build\"'")
            print("Staged app · running", recall.isRunning, "pid matches", app("nl.athren.recall")?.processIdentifier == id,
                  "launched", message.contains("launched build"), "trusted", message.contains("trusted true"),
                  "fixture loaded", parent != nil, "parent matches", parent == "\(id)\n",
                  "store initialized", fm.fileExists(atPath: Memory.folder.appendingPathComponent("Memory.sqlite").path))
            throw Failure("The staged app did not start the controlled writer")
        }
        print("Signed Recall · \(expected) · controlled \(provider) writer ready")
        let calls = cli.appendingPathExtension("calls")
        enum Change: String { case none, stream, switched = "switch" }
        let protected: [(Bool, String, Change)] = [
            (true, "can you check", .none), (true, "", .none), (false, "please", .none),
            (true, "check", .stream), (true, "check", .switched),
        ]
        let cases = protected + [
            (true, "", .none), (true, "please", .none), (false, "", .none), (false, "please", .none),
            (true, "can you check", .none), (false, "can you check", .none),
            (true, "please", .stream), (true, "please", .switched),
            (true, "can you check", .stream), (true, "can you check", .switched),
            (true, "can you verify", .stream), (true, "can you verify", .switched),
        ]
        for (index, sample) in cases.enumerated() {
            let (main, start, change) = sample
            let concealed = index < protected.count
            let wrapped = start.hasPrefix("can you ")
            let label = "\(main ? "main" : "side") \(start.isEmpty ? "empty" : "prefix")"
                + (wrapped ? " wrapped labels" : "") + (concealed ? " private clipboard" : "")
                + (change == .none ? "" : " \(change.rawValue)")
            let ended = root.appendingPathComponent("exit-\(index)")
            let signal = root.appendingPathComponent(".signed-draft-turn"), gate = cli.appendingPathExtension("gate")
            defer { if change != .none { try? fm.removeItem(at: gate); try? fm.removeItem(at: signal) } }
            if change != .none {
                try (concealed ? "protected" : "armed").write(to: signal, atomically: true, encoding: .utf8)
                try "armed".write(to: gate, atomically: true, encoding: .utf8)
            }
            let pid = try await open("ghostty", "codex", "recall-app", split: true, narrow: main, paneExit: ended)
            defer { NSRunningApplication(processIdentifier: pid)?.terminate() }
            // Read the fixture columns directly, independent of Recall's pane selector.
            func shows(_ text: String, changed: Bool = false) -> Bool {
                let screen = tail(pid)
                let rows = screen.split(whereSeparator: \.isNewline).map {
                    $0.split(separator: "│", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                }.filter { $0.count == 3 && $0[0] == "Test list" }
                if change != .none {
                    let question = changed && change == .switched ? "› Check the toolbar" : "› Check this menu"
                    let answer = "• The spacing needs work" + (changed ? " near the logo" : "")
                    let hidden = text.hasPrefix("can you ")
                    let footer = hidden ? "⌃x a focus Command Center"
                        : text.hasPrefix("check") ? "tab to queue" : "tab to queue message · esc to interrupt"
                    guard screen.contains(footer),
                          rows.contains(where: { $0[1] == question }), rows.contains(where: { $0[1] == answer }) else { return false }
                }
                func last(_ col: Int) -> String? { rows.last { $0[col].hasPrefix("› ") }?[col] }
                return last(main ? 1 : 2) == "› " + text && last(main ? 2 : 1) == "› other prompt"
            }
            try check(shows("Ask a follow-up question") && armed(), "\(label) · fixture not ready")
            let board = NSPasteboard.general, ticket = concealed ? try protectedClipboard() : nil
            defer { if board.changeCount == ticket { board.clearContents() } }
            if start == "can you check", change == .none {
                // Tap before AX catches up. Polling for the full text hides a cached prefix.
                try await type(start, to: pid, hid: true, interval: 12, observe: { _ in })
            } else if !start.isEmpty {
                try await type(start, to: pid, hid: true)
                for _ in 0..<40 {
                    if shows(start) { break }
                    try await wait(50)
                }
                try check(shows(start), "\(label) · prefix missing")
            }
            let wanted = change == .switched ? start : (start.isEmpty ? "" : start + " ") + "fix the menu spacing"
            let began = Date().ms
            try await draftKey(pid)
            if change != .none {
                func state() -> String? { try? String(contentsOf: gate, encoding: .utf8) }
                func observe(_ detail: String, _ ready: () -> Bool) async throws {
                    for _ in 0..<80 {
                        if ready() { return }
                        try await wait(50)
                    }
                    throw Failure("\(label) · missing \(detail)")
                }
                // Require a genuine request before advancing the turn. Hold the
                // answer until the independent AX read sees the redrawn thread.
                try await observe("pending writer") { state() == "waiting" }
                let window = AX.node(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute)
                try change.rawValue.write(to: signal, atomically: true, encoding: .utf8)
                try await observe("redraw in the original pane") { shows(start, changed: true) }
                guard let window, let current = AX.node(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute),
                      CFEqual(window, current), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                    throw Failure("\(label) · focus moved during redraw")
                }
                try "release".write(to: gate, atomically: true, encoding: .utf8)
                // A failed or silent writer cannot pass the no-insertion control.
                try await observe("answer acknowledgment") { state() == "cleared" }
            }
            for _ in 0..<180 {
                if shows(wanted, changed: true) || fm.fileExists(atPath: ended.path) { break }
                try await wait(50)
            }
            let ms = Date().ms - began
            guard shows(wanted, changed: true) else {
                let count = (try? String(contentsOf: calls, encoding: .utf8))?.split(separator: "\n").count ?? 0
                throw Failure("\(label) · incorrect draft · requests \(count - index) · pane exited \(fm.fileExists(atPath: ended.path))")
            }
            // Pane.py exits on any CR/LF, even if Ghostty leaves the last frame visible.
            // Let the entire send countdown expire before touching the keyboard again.
            func staysPut() async throws {
                try await wait(AutoSend.seconds * 1000 + 800)
                try check(armed() && !fm.fileExists(atPath: ended.path) && shows(wanted, changed: true)
                    && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, "\(label) · submitted, duplicated or lost the draft")
            }
            try await staysPut()
            if change != .switched {
                try await draftKey(pid)
                try await staysPut()
            }
            if let ticket {
                try check(board.changeCount == ticket && board.string(forType: .string) == "fictional private item",
                          "Changed private clipboard")
            }
            let seen = try String(contentsOf: calls, encoding: .utf8).split(separator: "\n")
            guard seen.count == index + 1, let line = seen.last,
                  let body = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let message = body["message"] as? [String: Any], let text = message["content"] as? String else {
                throw Failure("\(label) · expected one writer request")
            }
            let typed = "typed the start of the prompt:"
            try check(text.contains("Platform: Agent") && text.contains("Check this menu") && text.contains("spacing needs work")
                && (start.isEmpty ? !text.contains(typed) : text.contains(typed + " \"\(start)\""))
                && !["unrelated", "other prompt", "Test list", "Ask a follow-up", "GPT-5 default", "Separate project", "Long project", "esc to interrupt"].contains(where: text.contains)
                && (change == .none || !wrapped || text.contains("both panel widths"))
                && (change == .none || !text.contains("near the logo") && !text.contains("Check the toolbar")),
                "\(label) · missing active context or wrong pane in writer request")
            let result = change == .switched ? "unchanged prefix · no paste" : "\(ms) ms · exact draft · repeat blocked"
                + (concealed ? " · clipboard unchanged" : change == .stream ? " · one bracketed paste" : "")
            print("PASS signed Ghostty · \(label) · 1 request · \(result) · no Return")
        }
        if codex {
            let used = try shell("/usr/bin/log show --style compact --last 5m --predicate 'processID == \(recall.processIdentifier) AND category == \"draft\" AND eventMessage == \"replies: used prepared Codex writer\"'")
            let count = used.split(separator: "\n").filter { $0.contains("used prepared Codex writer") }.count
            try check(count == cases.count, "Prepared Codex calls \(count) of \(cases.count)")
            print("PASS signed Codex · \(count) prepared writers · one turn each")
        }
    }

    static func promptDrafts() async throws {
        try shell("\(guest) setup")
        defer { _ = try? shell("\(guest) stop") }
        let fm = FileManager.default
        let cli = fm.temporaryDirectory.appendingPathComponent("fake-" + UUID().uuidString)
        let calls = cli.appendingPathExtension("calls")
        defer { for file in [cli, calls, cli.appendingPathExtension("parent")] { try? fm.removeItem(at: file) } }
        try draftWriter(at: cli)
        let session = ClaudeSession(cli: { cli }, timeout: 4, settle: .zero, arguments: ReplyWriter.arguments, rests: false)
        defer { session.close() }
        var p = prefs
        p.assist = false
        let (model, _) = try harness(p)
        try check(model.draftProvider == .claude, "Requires the isolated guest writer")
        let replies = Replies(model, session: session)
        replies.configure(p)
        defer { p.replies = false; replies.configure(p) }
        let cases = [(false, false, "can"), (true, false, ""), (true, false, "please"), (true, true, ""), (true, true, "can"),
                     (false, false, "can you check"), (false, false, "")]
        for (number, sample) in cases.enumerated() {
            let (split, narrow, start) = sample
            let concealed = !split && start != "can"
            let pid = try await open("ghostty", "codex", "recall-app", split: split, narrow: narrow)
            defer { NSRunningApplication(processIdentifier: pid)?.terminate() }
            let blank = InputTarget(prefs: p, enhance: false, automatic: true, dictation: true, requestedDraft: true)
            try check(blank?.terminalStart == (split ? "Ask a follow-up question" : "Ask Codex to do anything"), "Cannot verify blank prompt")
            if !start.isEmpty { try await type(start, to: pid, hid: true); try await wait(400) }
            let board = NSPasteboard.general, ticket = concealed ? try protectedClipboard() : nil
            defer { if board.changeCount == ticket { board.clearContents() } }
            let began = Date().ms
            var cue: Int64?, cueBeforeWriter = false
            replies.changed = { [weak replies] in
                guard replies?.drafting == true, cue == nil else { return }
                cue = Date().ms - began
                let count = (try? String(contentsOf: calls, encoding: .utf8))?.split(separator: "\n").count ?? 0
                cueBeforeWriter = count == number
            }
            defer { replies.changed = nil }
            func tap() async throws {
                let last = replies.placed?.at
                try await draftKey(pid)
                // A posted key can still be queued when the guest is busy.
                // Wait for this tap's result, not a momentarily idle writer.
                for _ in 0..<90 {
                    if !replies.pending, !replies.writing, replies.notice != nil || replies.placed?.at != last { return }
                    try await wait(100)
                }
            }
            try await tap()
            let elapsed = Date().ms - began
            let seen = (try? String(contentsOf: calls, encoding: .utf8))?.split(separator: "\n") ?? []
            let view = TerminalView(tail(pid), requested: true)
            let shown = view.flatMap { AX.agentLine(in: $0.text, whole: true, requested: true) }
            let expected = [start, "fix the menu spacing"].filter { !$0.isEmpty }.joined(separator: " ")
            try check(seen.count == number + 1 && shown == expected && replies.placed?.verified == true,
                      "Prompt \(number) · requests \(seen.count) · \(replies.notice ?? "no warning") · readback \(shown ?? "none")")
            try check(cueBeforeWriter, "The writer started before Right Option had visible feedback")
            if split, let request = seen.last {
                try check(request.contains("spacing needs work") && !request.contains("unrelated") && !request.contains("other prompt")
                          && !request.contains("Test list") && !request.contains("Ask a follow-up"), "Wrong pane or placeholder sent")
            }
            try await tap()
            let requests = try String(contentsOf: calls, encoding: .utf8).split(separator: "\n")
            let after = TerminalView(tail(pid), requested: true).flatMap { AX.agentLine(in: $0.text, whole: true, requested: true) }
            try check(requests.count == seen.count && after == shown && replies.notice == "Clear the prompt for another reply",
                      "A second tap must not duplicate the prompt or start a writer")
            if let ticket {
                try check(ticket == board.changeCount && board.string(forType: .string) == "fictional private item", "Private clipboard changed")
            }
            let edit = concealed ? "edit · private clipboard unchanged" : "paste"
            print("PASS Ghostty · \(narrow ? "wrapped main" : split ? "split fixture" : "Codex CLI") · \(start.isEmpty ? "empty" : "prefix") · 1 verified \(edit) · cue \(cue ?? -1) ms · \(elapsed) ms · repeat blocked")
        }
    }
}
