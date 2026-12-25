import AppKit
import Carbon

// lab.sh run terminal claude-drafts [scene words]. The real Claude Code CLI in its fullscreen layout, as wide as on a
// desktop monitor, with a custom status line, against the loopback model (Receiver.py answers by the first word of the
// request). Right Option goes through the real monitor; the writer is a local script. Only a scene that counts what became
// of the draft presses Return after it.
extension TerminalLive {
    struct ClaudeScene {
        let name: String
        var ask = "", settle = 1800
        var typed = ""
        // Typed after the tap, while the draft is written.
        var after = ""
        var wants: Outcome = .draft
        // What the writer must have been told about the screen.
        var told = ""
        // nil: the local script's answer. Otherwise written on this Mac, without a request.
        var draft: String?
        // Another app takes the front while the draft is written.
        var leaves = false
        // A request before the last one, and keys that answer a question of Claude's or take a completion.
        var first = "", keys = [Int]()
        // Text that comes in after the last Return without a key of his: Edit > Paste, as dictation and drops do.
        var pasted = "", dictated = false
        // What the box must hold before the tap, when that is not what he typed.
        var shows: String?
        var untold = ""
        // Claude Code outside its full screen: still running, ended, or started again in the same window.
        enum Inline { case running, ended, restarted }
        var inline: Inline?
        // Two terminals in the one Ghostty field.
        var panes = ""
        // What he does with the draft before Return (nil: nothing, "": sent as it is), and what Recall must count.
        var edit: String?, clears = false, fate = StyleBook.Fate.kept
        // "Prepare replies before I tap" is on: the draft must be there before the tap, by a request of its own.
        var ahead = false
        // A key while Recall gets ready, taken back at once. It must start again by itself.
        var nudge = false
        // He looks at another app and comes back.
        var away = false
        // He throws the draft away and taps for another one within ten seconds.
        var again = false
        // What moved on the screen between the finished turn and the tap, without a word of his (each of these once left a tap
        // without its ready reply, or gave it one for another turn).
        enum Meanwhile { case scrolls, otherTab, hint }
        var meanwhile: Meanwhile?
        enum Outcome: Equatable { case draft, untouched, notice }
    }
    static let claudeScenes = [
        ClaudeScene(name: "new session, empty", draft: "Look through this project and tell me what to work on next."),
        ClaudeScene(name: "new session, typed", typed: "make the menu"),
        ClaudeScene(name: "finished, empty", ask: "fix the menu", told: "32 points"),
        ClaudeScene(name: "finished, typed", ask: "fix the menu", typed: "now", told: "32 points"),
        ClaudeScene(name: "suggested prompt, empty", ask: "fix the footer", settle: 7000, told: "32 points", first: "fix the menu", shows: "run the layout check"),
        ClaudeScene(name: "suggested prompt after an answered question", ask: "ask me about the menu", settle: 2500, told: "32 points", first: "fix the menu", keys: [kVK_ANSI_1], shows: "run the layout check"),
        ClaudeScene(name: "pasted without a key", ask: "fix the footer", told: "please also check the header", first: "fix the menu", pasted: "please also check the header"),
        ClaudeScene(name: "dictated with Command-V over a suggestion", ask: "fix the footer", settle: 7000, told: "please also check the header", first: "fix the menu",
                    pasted: "please also check the header", dictated: true),
        ClaudeScene(name: "pasted over a suggestion", ask: "fix the footer", settle: 7000, told: "please also check the header", first: "fix the menu", pasted: "please also check the header"),
        ClaudeScene(name: "completion taken with Return", ask: "fix the menu", typed: "look at @docs/hea", told: "header.md", keys: [kVK_DownArrow, kVK_Return], shows: "look at @docs/header.md"),
        ClaudeScene(name: "secret in the answer", ask: "show the settings", told: "show the settings", untold: "tulip"),
        ClaudeScene(name: "secret in the request and the answer", ask: "show the settings, password: tulip-gate-3", draft: "What is done now and what is still open?"),
        ClaudeScene(name: "secret in the request and the answer, typed", ask: "show the settings, password: tulip-gate-3", typed: "also", told: "\\\"also\\\"", untold: "tulip"),
        ClaudeScene(name: "words about secrets, empty", ask: "fix the auth flow", told: "A wrong password shows an error"),
        ClaudeScene(name: "words about secrets, typed", ask: "fix the auth flow", typed: "now the API key", told: "now the API key"),
        ClaudeScene(name: "suggested prompt after paging", ask: "fix the footer", settle: 1500, told: "32 points", first: "fix the menu", keys: [kVK_PageUp, kVK_PageDown],
                    shows: "run the layout check"),
        ClaudeScene(name: "file list open", ask: "fix the menu", typed: "look at @docs/hea", told: "32 points"),
        ClaudeScene(name: "command list open", typed: "/mod", wants: .notice),
        ClaudeScene(name: "inline, file list open", ask: "fix the menu", typed: "look at @docs/hea", told: "32 points", inline: .running),
        ClaudeScene(name: "inline, command list open", typed: "/mod", wants: .notice, inline: .running),
        ClaudeScene(name: "inline, typed", ask: "fix the menu", typed: "now", told: "32 points", inline: .running),
        ClaudeScene(name: "inline, suggested prompt", ask: "fix the footer", settle: 7000, told: "32 points", first: "fix the menu", shows: "run the layout check", inline: .running),
        ClaudeScene(name: "inline, started again under its old frame", ask: "fix the menu", typed: "now", inline: .restarted),
        ClaudeScene(name: "inline, a shell after Claude Code ended", ask: "fix the menu", wants: .notice, inline: .ended),
        ClaudeScene(name: "tmux, two Claude Codes side by side", wants: .notice, panes: "side"),
        ClaudeScene(name: "tmux, the keyboard in a shell below", wants: .notice, panes: "shell-below"),
        ClaudeScene(name: "tmux, the keyboard in a shell above", wants: .notice, panes: "shell-above"),
        ClaudeScene(name: "thinking, empty", ask: "think about the menu", told: "think about the menu"),
        ClaudeScene(name: "thinking, typed", ask: "think about the menu", typed: "also", told: "think about the menu"),
        ClaudeScene(name: "working, empty", ask: "work on the menu", told: "checking the menu spacing"),
        ClaudeScene(name: "working, typed", ask: "work on the menu", typed: "also", told: "checking the menu spacing"),
        ClaudeScene(name: "picture, empty", ask: "show the picture", told: "looks like this"),
        ClaudeScene(name: "picture, typed", ask: "show the picture", typed: "now", told: "looks like this"),
        ClaudeScene(name: "helpers, empty", ask: "start the helpers", settle: 5000),
        ClaudeScene(name: "helpers, typed", ask: "start the helpers", settle: 5000, typed: "meanwhile"),
        ClaudeScene(name: "long answer, empty", ask: "explain the menu", told: "in row 30"),
        ClaudeScene(name: "paragraphs", ask: "fix the menu", typed: (1...7).map { "point \($0) about the menu" }.joined(separator: "\n\n"), told: "32 points"),
        ClaudeScene(name: "paragraphs, helpers", ask: "start the helpers", settle: 5000, typed: (1...7).map { "point \($0) about the menu" }.joined(separator: "\n\n")),
        ClaudeScene(name: "long draft", ask: "fix the menu", typed: (1...24).map { "point \($0) about the menu" }.joined(separator: "\n"), told: "32 points"),
        ClaudeScene(name: "long draft, helpers", ask: "start the helpers", settle: 5000, typed: (1...12).map { "point \($0) about the menu" }.joined(separator: "\n")),
        ClaudeScene(name: "typing goes on", ask: "fix the menu", typed: "now", after: " wait", wants: .untouched),
        ClaudeScene(name: "another app comes to the front", ask: "fix the menu", typed: "now", wants: .untouched, leaves: true),
        ClaudeScene(name: "menu open", ask: "/model", wants: .notice),
        ClaudeScene(name: "ahead, Claude finished", ask: "fix the menu", ahead: true, again: true),
        ClaudeScene(name: "ahead, after a second turn", ask: "fix the footer", first: "fix the menu", ahead: true),
        ClaudeScene(name: "ahead, a key in between", ask: "fix the menu", settle: 700, ahead: true, nudge: true),
        ClaudeScene(name: "ahead, words of his in the box", ask: "fix the menu", settle: 5000, typed: "now", ahead: true),
        ClaudeScene(name: "ahead, words of his while Claude works", ask: "work on the menu", typed: "also", ahead: true),
        ClaudeScene(name: "ahead, back to it while Claude works", ask: "work on the menu", ahead: true, away: true),
        ClaudeScene(name: "ahead, a long answer", ask: "explain the menu", ahead: true),
        ClaudeScene(name: "ahead, with its own suggestion", ask: "fix the footer", settle: 7000, first: "fix the menu", ahead: true),
        ClaudeScene(name: "ahead, with its own suggestion, a key in between", ask: "fix the footer", settle: 7000, first: "fix the menu", ahead: true, nudge: true),
        ClaudeScene(name: "ahead, he scrolled up to read", ask: "explain the menu", ahead: true, meanwhile: .scrolls),
        ClaudeScene(name: "ahead, the turn ended in another tab", ask: "fix the footer", told: "fix the footer", first: "fix the menu", ahead: true, meanwhile: .otherTab),
        ClaudeScene(name: "ahead, a hint above the box came and went", ask: "fix the menu", settle: 700, ahead: true, meanwhile: .hint),
        ClaudeScene(name: "count, sent as it was", ask: "fix the menu", typed: "now", edit: ""),
        ClaudeScene(name: "count, sent as it was, wrapped", ask: "fix the menu", typed: (1...14).map { "point \($0) about the menu" }.joined(separator: " "), edit: ""),
        ClaudeScene(name: "count, sent changed", ask: "fix the menu", typed: "now", edit: " on both screens", fate: .changed),
        ClaudeScene(name: "count, thrown away", ask: "fix the menu", edit: "stop", clears: true, fate: .deleted),
    ]

    // The box as drawn, read from the whole screen without the app's parser: what stands between the last two rules.
    static func claudeBox(_ pid: pid_t) -> String? {
        let rows = (AX.value(focused(pid), kAXValueAttribute) as? String ?? "").split(separator: "\n", omittingEmptySubsequences: false)
        let rules = rows.indices.filter { rows[$0].hasPrefix("────") }
        guard rules.count >= 2 else { return nil }
        let box = rows[(rules[rules.count - 2] + 1)..<rules[rules.count - 1]].joined(separator: " ")
        guard let mark = box.firstIndex(of: "❯") else { return nil }
        return box[box.index(after: mark)...].split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // Two panes in one Ghostty window. No prompt is read here: that is what the scene is about.
    static func openPanes(_ layout: String) async throws -> pid_t {
        let running = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.mitchellh.ghostty").map(\.processIdentifier))
        try shell("\(guest) open ghostty '/Users/admin/term/panes.sh \(layout)'")
        for _ in 0..<80 {
            try await wait(250)
            guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.mitchellh.ghostty").map(\.processIdentifier).first(where: { !running.contains($0) }),
                  let text = AX.value(focused(pid), kAXValueAttribute) as? String,
                  text.components(separatedBy: "Claude Code v").count == (layout == "side" ? 3 : 2), text.contains("⏵⏵") else { continue }
            try await wait(2500)
            try await activate(pid)
            print("  panes", layout, "· title", windowTitle(pid))
            return pid
        }
        throw Failure("The panes never drew Claude Code")
    }
    static func press(_ keys: [Int], _ pid: pid_t) async throws {
        for key in keys { post(key, to: pid, hid: true); try await wait(500) }
    }
    // The Edit menu's Paste, pressed through Accessibility: text comes in and no key goes down.
    static func menuPaste(_ text: String, _ pid: pid_t) async throws {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        func kids(_ e: AXUIElement?) -> [AXUIElement] { AX.value(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
        let bar = AX.node(AXUIElementCreateApplication(pid), kAXMenuBarAttribute)
        guard let edit = kids(bar).first(where: { AX.string($0, kAXTitleAttribute) == "Edit" }),
              let item = kids(kids(edit).first).first(where: { AX.string($0, kAXTitleAttribute) == "Paste" }) else { throw Failure("No Edit > Paste") }
        let keys = InputActivity()
        try check(AXUIElementPerformAction(item, kAXPressAction as CFString) == .success && keys == InputActivity(), "Edit > Paste needed a key")
    }

    static func claudeDrafts(_ args: [String]) async throws {
        try shell("\(guest) setup")
        defer { _ = try? shell("\(guest) stop") }
        try check(try shell("\(guest) ready").contains("ready"), "Local model endpoint unavailable")
        try shell("\(guest) fullscreen")
        if args.first == "show" {
            if args.contains("inline") { try shell("\(guest) inline") }
            return try await showClaude(args.dropFirst().filter { $0 != "inline" })
        }
        let fm = FileManager.default
        let cli = fm.temporaryDirectory.appendingPathComponent("fake-" + UUID().uuidString), calls = cli.appendingPathExtension("calls")
        defer { for file in [cli, calls, cli.appendingPathExtension("parent")] { try? fm.removeItem(at: file) } }
        try draftWriter(at: cli)
        let session = ClaudeSession(cli: { cli }, timeout: 4, settle: .zero, arguments: ReplyWriter.arguments, rests: false)
        defer { session.close() }
        var p = prefs
        p.assist = false
        // `claude-drafts ahead` runs those scenes with the setting on. Every other run has it off, as for a new user.
        p.replies_ahead = args.contains("ahead")
        let (model, _) = try harness(p)
        try check(model.draftProvider == .claude, "Requires the isolated guest writer")
        let early = fm.temporaryDirectory.appendingPathComponent("fake-" + UUID().uuidString), earlyCalls = early.appendingPathExtension("calls")
        defer { for file in [early, earlyCalls, early.appendingPathExtension("parent")] { try? fm.removeItem(at: file) } }
        try draftWriter(at: early)
        let aheadSession = ClaudeSession(cli: { early }, timeout: 15, settle: .zero, arguments: ReplyWriter.arguments, rests: false, second: 4)
        defer { aheadSession.close() }
        func prepared() -> Int { ((try? String(contentsOf: earlyCalls, encoding: .utf8)) ?? "").split(separator: "\n").count }
        let replies = Replies(model, session: session, aheadSession: aheadSession)
        replies.configure(p)
        defer { p.replies = false; replies.configure(p) }
        func requests() -> [String] { ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        var failures = 0
        for scene in claudeScenes where args.allSatisfy(scene.name.contains) && scene.ahead == p.replies_ahead {
            if !scene.panes.isEmpty, !fm.isExecutableFile(atPath: "/Users/admin/tools/tmux/tmux") { print("SKIP Claude Code ·", scene.name, "· no tmux"); continue }
            try shell("\(guest) \(scene.inline == nil ? "fullscreen" : "inline")")
            let asked = prepared()
            let pid = try await scene.panes.isEmpty ? open("ghostty", "claude", "recall-app") : openPanes(scene.panes)
            defer {
                NSRunningApplication(processIdentifier: pid)?.terminate()
                if !scene.panes.isEmpty { _ = try? shell("DYLD_LIBRARY_PATH=/Users/admin/tools/tmux /Users/admin/tools/tmux/tmux -L recall-lab kill-server") }
            }
            for (n, ask) in [scene.first, scene.ask].enumerated() where !ask.isEmpty {
                try await type(ask, to: pid, hid: true)
                try await wait(300)
                post(kVK_Return, to: pid, hid: true)
                if n == 1, scene.meanwhile == .otherTab {
                    // Away before Claude answers, back when it is long done.
                    let here = focused(pid)
                    try await wait(150)
                    post(kVK_ANSI_T, .maskCommand, to: pid, hid: true)
                    try await wait(5000)
                    try check(focused(pid).map { new in here.map { !CFEqual($0, new) } ?? false } == true, "No other tab opened")
                    post(kVK_ANSI_1, .maskCommand, to: pid, hid: true)
                    try await wait(700)
                    try check(focused(pid).map { new in here.map { CFEqual($0, new) } ?? false } == true, "The first tab did not come back")
                } else { try await wait(n == 0 ? 2500 : scene.settle) }
            }
            if let inline = scene.inline, inline != .running {
                for _ in 0..<3 { post(kVK_ANSI_C, .maskControl, to: pid, hid: true); try await wait(300) }
                try await wait(1500)
                if inline == .restarted {
                    try await type("/Users/admin/term/run.sh claude", to: pid, hid: true)
                    post(kVK_Return, to: pid, hid: true)
                    try await wait(6000)
                }
            }
            if scene.typed.isEmpty, !scene.keys.isEmpty { try await press(scene.keys, pid); try await wait(8000) }
            if !scene.pasted.isEmpty { try await scene.dictated ? dictate(scene.pasted, to: pid) : menuPaste(scene.pasted, pid); try await wait(900) }
            for (n, line) in scene.typed.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if n > 0 { post(kVK_ANSI_J, .maskControl, to: pid, hid: true); try await wait(40) }
                try await type(String(line), to: pid, hid: true)
            }
            if !scene.typed.isEmpty { try await wait(scene.typed.contains("@") || scene.typed.hasPrefix("/") ? 1800 : 700) }
            if !scene.typed.isEmpty, !scene.keys.isEmpty { try await wait(1200); try await press(scene.keys, pid); try await wait(900) }
            // The turn is over and its look has begun: only a new one after the keys can prepare it.
            for _ in 0..<100 where (scene.nudge || scene.meanwhile == .hint) && Replies.busy(windowTitle(pid)) != false { try await wait(100) }
            func hinted() -> Bool { (AX.value(focused(pid), kAXValueAttribute) as? String)?.contains("ctrl+y to paste") == true }
            if scene.meanwhile == .hint { try await type("not this", to: pid, hid: true); post(kVK_ANSI_U, .maskControl, to: pid, hid: true) }
            if scene.nudge { for _ in 0..<3 { try await type("x", to: pid, hid: true); post(kVK_Delete, to: pid, hid: true); try await wait(250) } }
            var early = 0
            if scene.away {
                // The empty box under the prompt he just sent.
                try await wait(2000); early = prepared() - asked
                guard let finder = app("com.apple.finder") else { throw Failure("Finder is not running") }
                try await activate(finder.processIdentifier); try await wait(800); try await activate(pid)
            }
            // Nothing he does here: the finished turn, or the pause after his words, alone starts it.
            var mine: ReplyAhead.Draft? { replies.ahead.drafts.last { draft in draft.screen.text == scene.typed && focused(pid).map { CFEqual(draft.screen.field, $0) } == true } }
            for _ in 0..<80 where scene.ahead && mine?.outcome?.result == nil { try await wait(100) }
            let ready = mine?.outcome?.result != nil, silent = !replies.drafting && replies.notice == nil
            // nil: it moved as the scene says. Otherwise the scene proves nothing, and fails.
            var still: String?
            switch scene.meanwhile {
            case .scrolls:
                guard let view = focused(pid) else { throw Failure("No terminal to scroll") }
                let old = AX.value(view, kAXValueAttribute) as? String
                try await wheel(12, over: AX.frame(view), pid: pid)
                try await wait(900)
                if old == AX.value(focused(pid), kAXValueAttribute) as? String { still = "the wheel moved nothing" }
            case .hint:
                if !hinted() { still = "no hint while the reply was prepared" }
                for _ in 0..<100 where hinted() { try await wait(100) }
                if hinted() { still = "the hint stayed" }
                try await wait(600)
            case .otherTab, nil: break
            }
            let screenBefore = AX.value(focused(pid), kAXValueAttribute) as? String
            let before = claudeBox(pid), sent = requests().count, began = Date().ms
            var cue: Int64?
            replies.changed = { [weak replies] in if replies?.drafting == true, cue == nil { cue = Date().ms - began } }
            let placed = replies.placed?.at
            var notice: String?
            try await draftKey(pid)
            if !scene.after.isEmpty { try await wait(250); try await type(scene.after, to: pid, hid: true) }
            if scene.leaves {
                guard let finder = app("com.apple.finder") else { throw Failure("Finder is not running") }
                try await wait(250)
                try await activate(finder.processIdentifier)
                for _ in 0..<60 where replies.pending || replies.writing { notice = replies.notice ?? notice; try await wait(50) }
                notice = replies.notice ?? notice
                try await activate(pid)
            }
            for _ in 0..<120 {
                notice = replies.notice ?? notice
                if !replies.pending, !replies.writing, notice != nil || replies.placed?.at != placed || !scene.after.isEmpty || scene.leaves { break }
                try await wait(50)
            }
            let ms = Date().ms - began
            try await wait(700)
            let after = claudeBox(pid), new = requests().dropFirst(sent)
            let suggested = scene.typed.isEmpty && scene.shows != nil
            let typed = suggested ? "" : scene.shows ?? (scene.typed + scene.pasted).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            var ok: Bool
            switch scene.wants {
            case .draft: ok = after == [typed, scene.draft ?? "fix the menu spacing"].filter { !$0.isEmpty }.joined(separator: " ") && new.count == (scene.draft == nil ? 1 : 0)
                && replies.placed?.verified == true && (new.first?.contains(scene.told) == true || scene.told.isEmpty)
                && (scene.shows == nil || before == scene.shows) && (!suggested || new.first?.contains("already typed") == false)
                && (scene.untold.isEmpty || new.first?.contains(scene.untold) == false)
            case .untouched: ok = after == typed + scene.after
            case .notice: ok = after == before && new.isEmpty && notice != nil
                && (scene.panes.isEmpty && scene.inline == nil || screenBefore == AX.value(focused(pid), kAXValueAttribute) as? String)
            }
            if scene.ahead {
                let works = scene.ask.hasPrefix("work"), asks = prepared() - asked
                ok = after == [typed, "fix the menu spacing"].filter { !$0.isEmpty }.joined(separator: " ") && new.isEmpty && ready && silent && replies.placed?.verified == true
                    && early == 0 && (works ? (1...2).contains(asks) : asks == (scene.first.isEmpty && scene.typed.isEmpty ? 1 : 2)) && ms < 1500
                // Written for this turn, not for the one before it.
                let request = ((try? String(contentsOf: earlyCalls, encoding: .utf8)) ?? "").split(separator: "\n").last ?? ""
                ok = ok && still == nil && (scene.told.isEmpty || request.contains(scene.told))
                notice = "ready before the tap \(ready), nothing shown \(silent), asked before \(prepared() - asked), at the tap \(new.count)" + (still.map { ", " + $0 } ?? "")
            }
            // A second tap on an unsent draft adds nothing and asks nobody, and that draft gets none of its own.
            let once = prepared()
            if ok, scene.wants == .draft {
                if scene.ahead { try await wait(1500) }
                try await draftKey(pid)
                try await wait(900)
                ok = claudeBox(pid) == after && requests().count == sent + new.count && replies.notice == "Clear the prompt for another reply"
                if scene.ahead { ok = ok && prepared() == once }
                if !ok { notice = "second tap: \(replies.notice ?? "no message") · asked since \(prepared() - once)" }
            }
            if ok, scene.again {
                let last = replies.placed?.at
                post(kVK_ANSI_U, .maskControl, to: pid, hid: true)
                for _ in 0..<60 where mine?.outcome?.result == nil { try await wait(100) }
                let ready = mine?.outcome?.result != nil, soon = last.map { Date().timeIntervalSince($0) < Replies.redoWindow } == true
                try await draftKey(pid)
                for _ in 0..<60 where replies.placed?.at == last { try await wait(50) }
                try await wait(700)
                ok = ready && soon && claudeBox(pid) == after && requests().count == sent
                if !ok { notice = "another one: ready \(ready), within ten seconds \(soon), asked at the tap \(requests().count - sent), “\(claudeBox(pid) ?? "no box")”" }
            }
            if ok, let edit = scene.edit {
                var want = replies.book.fates?["Claude Code"] ?? [0, 0, 0]
                want[scene.fate.rawValue] += 1
                if scene.clears { post(kVK_ANSI_U, .maskControl, to: pid, hid: true); try await wait(300) }
                try await type(edit, to: pid, hid: true)
                try await wait(500)
                post(kVK_Return, to: pid, hid: true)
                try await wait(700)
                ok = replies.book.fates?["Claude Code"] == want
                notice = "counted \(replies.book.fates?["Claude Code"] ?? []), expected \(want)"
            }
            if !ok { failures += 1 }
            print(ok ? "PASS" : "FAIL", "Claude Code ·", scene.name, "· \(ms) ms · cue \(cue ?? -1) ms · requests \(new.count) · \(notice ?? "no message")",
                  ok ? "" : "· before “\(before ?? "no box")” · after “\(after ?? "no box")”")
            if !ok, let body = new.first { print("  told:", body.replacingOccurrences(of: "\\n", with: "\n  ").suffix(1500)) }
            // The rest of the redo window must not reach the next scene.
            replies.changed = nil
        }
        try check(failures == 0, "\(failures) Claude Code scenes failed")
    }

    static func showClaude(_ steps: [String]) async throws {
        let pid = try await open("ghostty", "claude", "recall-app")
        defer { NSRunningApplication(processIdentifier: pid)?.terminate() }
        func dump(_ label: String) {
            let field = focused(pid), value = AX.value(field, kAXValueAttribute) as? String ?? "", read = tail(pid)
            print("== \(label) · range \(AX.range(field, kAXVisibleCharacterRangeAttribute)?.length ?? -1) utf16 \(value.utf16.count) · title", windowTitle(pid))
            for row in value.split(separator: "\n") where !row.contains("\u{10EEEE}") { print("|" + row) }
            print("-- tail \(read.utf16.count) · line \(AX.agentLine(in: read, requested: true) ?? "nil") · empty \(AX.agentLine(in: read, voiceStart: true, requested: true) ?? "nil")")
        }
        for step in steps {
            let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
            switch parts[0] {
            case "type": try await type(parts[1], to: pid, hid: true)
            case "return": post(kVK_Return, to: pid, hid: true)
            case "newline": post(kVK_ANSI_J, .maskControl, to: pid, hid: true)
            case "wait": try await wait(Int(parts[1]) ?? 500)
            case "shot": try shell("screencapture -x /tmp/claude.png")
            default: dump(step)
            }
        }
    }
}
