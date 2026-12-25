import Foundation

// Synthetic, offline Right Option regressions. Use the actual provider transports,
// turn checks and insertion callback. No chat, account, clipboard or desktop access.
@main @MainActor enum ReplyReliability {
    // Frames of the real Claude Code 2.1.354 in Ghostty 1.4, full screen at 209 columns (lab, 22 Dec), with fictional text.
    static func claudeScreens(_ check: (Bool, String) -> Void) {
        let rule = String(repeating: "─", count: 209)
        func wide(_ left: String, _ right: String = "") -> String { left + String(repeating: " ", count: 209 - left.count - right.count) + right }
        let status = "  Opus | $2.26 | ctx 22% | 7d 0% | main", mode = "  ⏵⏵ bypass permissions on (shift+tab to cycle) · ← for agents"
        let banner = " ▐▛███▛█   Claude Code v2.1.354\n▝▜██████▀  Opus 5.6 · API Usage Billing\n ▝▝   ▝▝   ~/dev/garden\n\n"
        let helpers = (["  ⏺ main"] + (1...5).map { wide("  ◯ general-purpose  Check window size \($0)", "6s") }).joined(separator: "\n")
        func screen(_ transcript: String, box: String = " ", top: String? = nil, below: String = "", hint: String = "◐ medium · /effort") -> String {
            banner + transcript + "\n\n" + wide("", hint) + "\n" + (top ?? rule) + "\n❯\u{a0}" + box + "\n" + rule + "\n" + status + "\n" + mode + (below.isEmpty ? "" : "\n" + below)
        }
        func typed(_ tail: String) -> String? { TerminalView(tail, requested: true).flatMap { AX.agentLine(in: $0.text, requested: true) } }
        func empty(_ tail: String, untouched: Bool = false) -> Bool {
            TerminalView(tail, requested: true).flatMap { AX.agentLine(in: $0.text, voiceStart: true, requested: true, untouched: untouched) } == ""
        }
        let done = wide("❯ fix the menu") + "\n\n⏺ I changed the menu spacing to 32 points. The search field still uses 28.\n\n✻ Baked for 0s · done 2:18 AM"
        check(empty(screen(done)) && typed(screen(done, box: "now")) == "now", "status line and mode under the box")
        check(empty(screen(done, below: helpers)) && typed(screen(done, box: "meanwhile", below: helpers)) == "meanwhile", "background agents under the box")
        let points = (1...20).map { "point \($0) about the menu" }
        check(typed(screen(done, box: points.joined(separator: "\n\n  "), below: helpers)) == points.joined(separator: " "), "20 paragraphs over background agents")
        check(typed(screen(done, box: "first\n  \n  second")) == "first second", "a blank row drawn inside the box")
        check(typed(screen(done, box: "1. fix the menu\n  2. check it")) == "1. fix the menu 2. check it", "a numbered list is his draft")
        check(typed(screen(done, box: "/goal make the menu calm")) == "/goal make the menu calm" && typed(screen(done, box: "/compact")) == nil
              && typed(screen(done, box: "! ls")) == nil, "words after a command, never a bare command")
        check(typed(screen(done, box: "why does the system prompt mention menus")) != nil, "his own words about prompts")
        check(empty(screen(done, box: "Press up to edit queued messages")) && empty(screen(done, box: "Try \"fix lint errors\"")), "Claude's hints are no draft")
        check(empty(screen(done, box: "run the layout check"), untouched: true) && !empty(screen(done, box: "run the layout check")), "Claude's suggestion in a box he left empty")
        // The caret stands after his own text, however it came in.
        for own in ["add the footer too ", "first line\n  second line ", "fix @picture.png "] {
            check(!empty(screen(done, box: own), untouched: true) && typed(screen(done, box: own)) != nil, "his text after a Return: \(own)")
            check(TerminalView.claudePrompt(screen(done, box: own)).map { !$0.empty && $0.caret } == true, "caret after \(own)")
        }
        check(TerminalView.claudePrompt(screen(done)).map { $0.empty && $0.caret } == true && TerminalView.claudePrompt(screen(done, box: "run it")).map { !$0.empty && !$0.caret } == true,
              "an empty box and a suggestion")
        check(typed(screen(done + "\n│ ❯ copy │ this │", box: "now")) == "now", "a table in the transcript divides nothing")
        check(typed(screen(done, box: "now").replacingOccurrences(of: status, with: "  Opus │ $2.26 │ main")) == "now", "a status line with bars")
        check(typed(screen(done, box: "now", top: String(repeating: "─", count: 190) + " garden-check ─")) == "now", "a named session")
        let menu = done + "\n" + String(repeating: "▔", count: 209) + "\n  Select model\n  ❯ 1. Default (recommended) ✔  Use the default model\n    2. Opus  For complex work\n\n  ↑/↓ to navigate · enter to save · esc to cancel"
        check(typed(menu) == nil && !empty(menu, untouched: true) && TerminalView.claudePrompt(menu) == nil, "a menu is not a prompt")
        let ask = done + "\n" + rule + "\n❯ 1. Yes\n  2. No\n" + rule + "\n  Esc to cancel"
        check(typed(ask) == nil, "a question in a box is not a prompt")

        // Two terminals in one Ghostty field (tmux 3.7b, lab, 22 Dec). Nothing on screen says which pane has the keyboard.
        let half = String(repeating: "─", count: 104)
        func pad(_ s: String) -> String { s + String(repeating: " ", count: 104 - s.count) }
        func side(_ left: String, _ right: String) -> String { pad(left) + "│" + right }
        let tmux = [side("❯ fix the menu", "❯ pay the invoice"), side("⏺ The menu is fixed.", "⏺ The invoice is open."), side("", ""), half + "│" + half,
                    side("❯\u{a0}now", "❯\u{a0} "), half + "│" + half, side(status, status), side(mode, mode)].joined(separator: "\n")
        for (name, text) in [("side by side", tmux + "\n[0] 0:claude*"), ("side by side, no status bar", tmux)] {
            check(TerminalView(text, requested: true) == nil && AX.agentLine(in: text, requested: true) == nil, "tmux \(name): no session is guessed")
        }
        let below = screen(done, box: "now") + "\n" + rule + "\nbash-3.2$ \n[0] 0:bash*"
        check(typed(below) == nil && AX.agentLine(in: below, requested: true) == nil && AX.agentLine(in: below, whole: true) == nil, "a shell in the pane below may have the keyboard")
        check(typed(screen(done, box: "now") + "\n" + half + "┬" + half + "\nbash-3.2$ ") == nil, "two panes below")
        check(typed(screen(done, box: "now") + "\n━━ 1 logs " + String(repeating: "━", count: 199) + "\n$ tail") == nil, "a named divider below")
        let two = screen(done) + "\n" + rule + "\n" + screen(done, box: "now")
        check(TerminalView.beside(two, title: "tmux"), "Claude Code in both panes, one above the other")
        // Outside its full screen Claude Code leaves its last frame in the scrollback when it ends.
        let ended = screen(done, box: "run the layout check") + "\n\nResume this session with:\nclaude --resume 3c7e1a52"
        check(typed(ended + "\n" + screen(done, box: "now")) == "now" && !TerminalView.beside(ended + "\n" + screen(done, box: "now"), title: "✳ Claude Code"), "started again under its old frame")
        check(typed(ended + "\ngarden % ") == nil && AX.agentLine(in: ended + "\ngarden % ", whole: true) == nil, "a shell after Claude Code ended")
        let quit = screen(done, box: "now") + "\ngarden % "
        check(TerminalView.beside(quit, title: "~/garden") && !TerminalView.beside(quit, title: "✳ Garden") && !TerminalView.beside(screen(done, box: "now") + "\n[0] 0:claude*", title: "work")
              && !TerminalView.beside(screen(done, box: "now") + "\n work | 05:39", title: "tmux a"), "one row at the edge: a shell's prompt or tmux's bar")
        let above = "bash-3.2$ \n" + rule + "\n" + screen(done, box: "now")
        check(TerminalView.beside(above, title: "tmux") && !TerminalView.beside(above, title: "✳ Garden") && !TerminalView.beside(above, title: "garden — ◐ Garden — claude")
              && !TerminalView.beside(screen(done, box: "now", below: helpers), title: "tmux"), "a shell in the pane above")
        // Outside the full screen an open list stands under the box, with a chevron of its own.
        let list = "  ❯ /model   Switch model\n    /effort  Set the effort level\n    /doctor  Health-check your setup"
        let opened = done + "\n" + rule + "\n❯\u{a0}/mod \n" + rule + "\n" + list
        check(typed(opened) == nil && AX.agentLine(in: opened, whole: true) == "/mod" && AX.agentLine(in: opened) == nil && !empty(opened), "a command list under the box")
        let files = done + "\n" + rule + "\n❯\u{a0}look at @docs/hea \n" + rule + "\n    + docs/header.md\n    + docs/heading.md"
        check(typed(files) == "look at @docs/hea" && !TerminalView.covered(files.split(separator: "\n").map(String.init)), "a file list under the box")
        // What Claude Code itself draws under its box is no divider, at any width.
        for width in [60, 80, 104, 209, 400] {
            let line = String(repeating: "─", count: width)
            let frame = done + "\n" + line + "\n❯\u{a0}now \n" + line + "\n" + status + "\n" + mode + "\n" + helpers + "\n  ↓ 4 more"
            check(typed(frame) == "now", "its own rows below the box at \(width) columns")
        }

        // Ghostty counts a picture's cells as characters and reads them as four or five units each.
        let marks = "\u{0305}\u{030D}\u{030E}\u{0310}\u{0312}".unicodeScalars.map(String.init)
        let picture = (0..<8).map { y in "  │" + (0..<60).map { "\u{10EEEE}" + marks[y % 5] + marks[$0 % 5] + marks[0] }.joined() + "│" }.joined(separator: "\n")
        let pictured = screen(wide("❯ show the picture") + "\n\n⏺ The menu now looks like this.\n\n" + picture, box: "now 🍋 ok")
        // As Ghostty 1.4 answers: both ends move back out of a surrogate pair, and past its text there is nothing.
        func reader(_ text: String) -> (Int, Int) -> String? {
            let units = Array(text.utf16)
            func whole(_ i: Int) -> Int { i > 0 && i < units.count && UTF16.isTrailSurrogate(units[i]) ? i - 1 : i }
            return { at, n in at + n <= units.count ? String(decoding: units[whole(at)..<whole(at + n)], as: UTF16.self) : nil }
        }
        let read = reader(pictured), units = Array(pictured.utf16)
        check(typed(read(0, pictured.count) ?? "") == nil, "the counted range stops above the prompt")
        for limit in [12_000, 1500, 1499, 1498] {
            let tail = AX.characterTail(end: pictured.count, limit: limit, read: read) ?? ""
            check(units.suffix(tail.utf16.count).elementsEqual(tail.utf16) && typed(tail) == "now 🍋 ok", "the whole screen with a picture on it, limit \(limit)")
        }
        // The counted end can fall on either half of a pair, a mark or the last unit.
        for shift in 0..<9 {
            let text = String(repeating: "x", count: shift) + picture + "\n❯ go" + String(repeating: "🍋", count: shift % 3) + (shift % 2 == 0 ? "a" : "")
            check(AX.characterTail(end: text.count, limit: 100_000, read: reader(text))?.utf16.elementsEqual(text.utf16) == true, "read to the end, shift \(shift)")
        }
        check(AX.characterTail(end: 5, limit: 100, read: reader("plain")) == "plain", "plain text needs no more")
        check(AX.characterTail(from: 6, end: 11, limit: 100, read: reader("above plain")) == "plain", "nothing above the visible range")

        // The same exchange while Claude works, and a different one.
        func window(_ transcript: String) -> AgentWindow {
            AgentWindow(title: "Garden", visible: AgentWindow.claudeText(Sessions.reply(screen(transcript))), client: "Claude Code", project: "garden", captured: 100, folder: "garden")
        }
        let asked = wide("❯ work on the menu")
        func steps(_ range: ClosedRange<Int>) -> String { range.map { "⏺ Step \($0): checking the menu spacing.\n\n  Ran 1 shell command\n" }.joined(separator: "\n") }
        func spinner(_ n: Int) -> String { "✳ Thinking… (\(n)s · ↓ \(n * 17) tokens)\n  ⎿  Tip: Start small and check its edits" }
        let early = window(asked + "\n\n" + steps(1...2) + "\n" + spinner(3))
        check(early.continuesDraft(in: window(asked + "\n\n" + steps(1...2) + "\n" + spinner(4)), idle: false), "only the spinner moved")
        check(early.continuesDraft(in: window(asked + "\n\n" + steps(1...4) + "\n" + spinner(6)), idle: true), "Claude worked on")
        check(!early.continuesDraft(in: window(asked + "\n\n" + steps(1...4) + "\n" + spinner(6)), idle: false), "Claude worked on and he typed")
        check(early.continuesDraft(in: window(steps(2...12) + "\n" + spinner(9)), idle: true), "his request scrolled away")
        check(!early.continuesDraft(in: window(steps(20...40)), idle: true), "nothing he saw is left")
        check(!early.continuesDraft(in: window(asked + "\n\n" + steps(1...4) + "\n" + wide("❯ now the footer")), idle: true), "another request")
        check(!early.continuesDraft(in: window(asked + "\n\n" + steps(1...2) + "\n" + asked), idle: true), "the same request again")
        var elsewhere = window(asked + "\n\n" + steps(1...4)); elsewhere.folder = "kitchen"
        check(!early.continuesDraft(in: elsewhere, idle: true), "another folder")
        check(AgentWindow.claudeText("▜██████▀  Opus 5.6 · API Usage Billing\n   A new version is ready").isEmpty, "the mascot and a notice are no exchange")
        check(window("").visible.isEmpty && window("").continuesDraft(in: window(""), idle: true), "a new session has no exchange")
        // What Claude Code draws at the right above the box comes and goes: the first for five seconds after he deletes text (22 Dec).
        for hint in ["ctrl+y to paste deleted text", "talk with Claude out loud · /voice call", ""] {
            check(AgentWindow.claudeText(Sessions.reply(screen(done, hint: hint))) == window(done).visible, "a hint above the box is not Claude's answer: “\(hint)”")
        }
        check(window(wide("❯ draw it") + "\n\n⏺ Here:\n\n" + String(repeating: " ", count: 40) + "the far corner\n\n✻ Baked for 2s").visible.contains("the far corner"), "an answer's own row far to the right stays")
        let told = AgentLog.exchange(early)
        check(told.map(\.mine) == [true, false] && told[0].text == "work on the menu" && told[1].text.contains("Step 2") && !told[1].text.contains("Thinking"),
              "his request and Claude's work, without the spinner: \(told)")
        let queued = AgentLog.exchange(window(done + "\n\n" + asked + "\n\n" + steps(1...1) + "\n❯ and more\n  ⎿  Queued · ctrl+enter to send now"))
        check(queued.map(\.mine) == [nil, true, false] && queued[1].text == "work on the menu" && queued[0].text.contains("32 points"), "a queued request is not the task yet: \(queued)")
        // The client is named by the box, however far up it is: every read of a tap goes through this.
        for count in [13, 20, 60] {
            let long = (1...count).map { "point \($0) about the menu" }, tail = screen(done, box: long.joined(separator: "\n  "), below: helpers)
            let read = InputTarget.terminalText(tail, requested: true, pane: nil, client: "Claude Code")
            check(read != nil && Sessions.matches(read ?? "", prompt: long.joined(separator: " "), terminalStart: nil, requested: true), "a draft of \(count) rows, start to end")
        }
        // The block a secret is in stays here, all of it. The others do not.
        func shared(_ transcript: String) -> String { AgentLog.exchange(window(transcript)).map(\.text).joined(separator: "\n") }
        let env = wide("❯ why does the build fail") + "\n\n⏺ I looked at the settings.\n\n⏺ Bash(cat .env)\n  ⎿  STRIPE_SECRET_KEY=whsec-tulip-1\n     # Database\n     DB_HOST=garden.internal\n     DB_PASSWORD=tulip-gate-2\n     CACHE=on\n\n⏺ The build fails on a missing file."
        check(shared(env).contains("missing file") && shared(env).contains("why does the build fail") && shared(env).contains("looked at the settings")
              && !shared(env).contains("tulip") && !shared(env).contains("garden.internal"), "a settings file: \(shared(env))")
        let words = wide("❯ show my wallet") + "\n\n⏺ Here is the recovery phrase:\n" + ["gate", "tulip", "river", "stone"].enumerated().map { "  \($0.offset + 1). \($0.element)" }.joined(separator: "\n") + "\n\n⏺ Keep it safe."
        check(shared(words).contains("Keep it safe") && !["gate", "tulip", "river", "stone"].contains(where: shared(words).contains), "a recovery phrase: \(shared(words))")
        let body = "MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQC7VJTUt9Us8cKj"
        let key = "  \(body)\n  \(body)\n  tulip4Ab==\n  -----END PRIVATE KEY-----\n\n⏺ The key is in place."
        check(shared(key).contains("in place") && !shared(key).contains("MIIE") && !shared(key).contains("tulip"), "a private key whose first row scrolled away: \(shared(key))")
        check(!shared("  \(body)\n  \(body)\n\n⏺ Copied.").contains("MIIE"), "only the middle of a key on screen")
        let asking = AgentLog.exchange(window(wide("❯ fix the footer") + "\n\n⏺ The footer is fixed.\n\n" + wide("❯ log in with password: tulip-gate-3") + "\n\n⏺ I am in. The list has 4 rows."))
        check(!asking.contains { $0.text.contains("tulip") } && !asking.contains { $0.mine == true } && asking.last?.text.contains("4 rows") == true,
              "his own request with a secret is hidden, and no older one stands in for it: \(asking)")
        check(AgentLog.exchange(window(wide("❯ fix the footer") + "\n\n⏺ The footer is fixed.\n\n" + wide("❯ log in with password: tulip-gate-3"))).isEmpty,
              "nothing left of the last exchange: no draft from an older one")
        let secret = AgentLog.exchange(window(done + "\n\n⏺ password: tulip-gate-9\n  tulip-gate-9 again\n\n⏺ The gate is open now."))
        let left = secret.map(\.text).joined(separator: "\n")
        check(left.contains("32 points") && left.contains("gate is open") && !left.contains("tulip"), "one secret hides its block, not the conversation: \(left)")
        check(!shared("⏺ above\n  password: q7Lm2xV9bTz4Rk8W\n  h3Nc6Yp1Js5Fd0Ga\n  u2Xe7Bq4Mv9T\n  The build is done now.\n⏺ after").contains("h3Nc")
              && shared("⏺ above\n  password: q7Lm2xV9bTz4Rk8W\n  h3Nc6Yp1Js5Fd0Ga\n⏺ after") == "⏺ after", "a key wrapped over three rows stays here whole")
        check(!AgentLog.exchange(window(wide("❯ show it") + "\n⏺ Here it is.\n" + picture)).contains { $0.text.contains("\u{10EEEE}") }, "no picture cells for the writer")
    }

    // Tests/Replies/screens.json: developer screens full of words about secrets, and screens with a real (made-up) value.
    // Each goes the whole way: read from Claude Code's screen, asked with a typed start, and as a finished answer.
    static func screens(_ check: (Bool, String) -> Void) async throws {
        struct Screen: Decodable { let name: String, ask: String, answer: String; var hide: [String]? }
        let sets = try JSONDecoder().decode([String: [Screen]].self, from: Data(contentsOf: URL(fileURLWithPath: "Tests/Replies/screens.json")))
        let cli = FileManager.default.temporaryDirectory.appendingPathComponent("screens-" + UUID().uuidString), asked = cli.appendingPathExtension("asked")
        defer { for file in [cli, asked] { try? FileManager.default.removeItem(at: file) } }
        try #"""
        #!/bin/bash
        while IFS= read -r line; do
          if [[ "$line" == *'"/clear"'* ]]; then echo '{"type":"result","subtype":"success","is_error":false,"result":""}'; continue; fi
          printf '%s\n' "$line" > "$0.asked"
          echo '{"type":"result","subtype":"success","is_error":false,"result":"<reply>and check it on both sizes</reply>"}'
        done
        """#.write(to: cli, atomically: true, encoding: .utf8)
        try standIn(cli)
        let session = ClaudeSession(cli: { cli }, timeout: 5, settle: .zero, arguments: ReplyWriter.arguments, rests: false)
        defer { session.close() }
        // What the writer was sent, "" when nothing.
        func write(_ context: ReplyContext) async -> (draft: String?, sent: String) {
            try? FileManager.default.removeItem(at: asked)
            let draft = await ReplyWriter.write(context, book: StyleBook(), claude: session)?.reply
            let body = (try? Data(contentsOf: asked)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            return (draft, ((body?["message"] as? [String: Any])?["content"] as? String) ?? "")
        }
        func thread(_ screen: Screen) -> [ThreadLine] {
            let rule = String(repeating: "─", count: 80)
            let frame = "❯ " + screen.ask + "\n\n" + screen.answer + "\n\n" + rule + "\n❯\u{a0} \n" + rule + "\n  ⏵⏵ auto mode on (shift+tab to cycle)"
            return AgentLog.exchange(AgentWindow(title: "Garden", visible: AgentWindow.claudeText(Sessions.reply(frame)), client: "Claude Code", captured: 1))
        }
        func rows(_ screen: Screen) -> [String] {
            screen.answer.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.map { $0.hasPrefix("⏺ ") || $0.hasPrefix("⎿") ? String($0.dropFirst(1)).trimmingCharacters(in: .whitespaces) : $0 }
        }
        var whole = 0, shut = 0
        for screen in sets["ordinary"] ?? [] {
            var wrong = [String]()
            let seen = thread(screen), text = seen.map(\.text).joined(separator: "\n")
            // A hash, checksum or card number goes out as [redacted]. Every other word stays.
            func plain(_ s: String) -> String { AgentText.numbers(s).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression) }
            let lost = ([screen.ask] + rows(screen)).filter { row in !row.allSatisfy { "=-─".contains($0) } && !plain(text).contains(plain(row)) }
            if !lost.isEmpty { wrong.append("lost \(lost.count) rows, first “\(lost[0])”") }
            if text.range(of: #"\b[0-9a-f]{40,}\b"#, options: .regularExpression) != nil { wrong.append("a long number went out") }
            for start in [screen.ask, rows(screen)[0]] {
                let answer = await write(ReplyContext(platform: .agent, thread: seen, notes: start))
                if answer.draft == nil || !plain(answer.sent).contains(plain(ReplyPrompt.json(start))) { wrong.append("typed start “\(start)” refused") }
                if ReplyWriter.finish(start, ReplyContext(platform: .agent, thread: seen), book: StyleBook()) == nil { wrong.append("answer “\(start)” refused") }
            }
            if wrong.isEmpty { whole += 1 }
            check(wrong.isEmpty, "ordinary screen, \(screen.name): \(wrong.joined(separator: "; "))")
        }
        for screen in sets["secret"] ?? [] {
            var leaks = [String]()
            func leaked(_ text: String) -> String? { (screen.hide ?? []).first { text.contains($0) } }
            let seen = thread(screen)
            if let bit = leaked(seen.map(\.text).joined(separator: "\n")) { leaks.append("screen: \(bit)") }
            // Pasted into his prompt, and as an answer: the same text in one row, as a terminal gives it.
            let one = rows(screen).joined(separator: " ")
            let answer = await write(ReplyContext(platform: .agent, thread: seen, notes: one))
            if let bit = leaked(answer.sent) { leaks.append("typed: \(bit)") }
            if ReplyWriter.finish(one, ReplyContext(platform: .agent, thread: seen), book: StyleBook()) != nil { leaks.append("answer") }
            if leaks.isEmpty { shut += 1 }
            check(leaks.isEmpty, "secret screen, \(screen.name): \(leaks.joined(separator: "; "))")
        }
        print("Screens · ordinary whole \(whole) of \(sets["ordinary"]?.count ?? 0) · secret kept \(shut) of \(sets["secret"]?.count ?? 0)")
    }

    static func main() async throws {
        var passed = 0, failures = [String]()
        func check(_ ok: Bool, _ label: String) {
            if ok { passed += 1 } else { failures.append(label) }
        }
        let base = AgentWindow(title: "Project", visible: "", client: "Codex CLI", project: "garden",
                               captured: 100, folder: "garden", streaming: true)
        let prompt = "› Check the spacing on narrow screens"
        let answer = "• The cards need more room around the titles"
        for prefix in ["", "earlier output\n", "adjacent pane clipped the previous row\n"] {
            for timer in ["• Working (2s • esc to interrupt)", "◦ Working (1m 20s · esc to interrupt) · 1 background terminal running · /ps to view · /stop to close"] {
                var old = base
                old.visible = prefix + prompt + "\n" + answer + "\n" + timer
                func compare(_ text: String, idle: Bool = true, change: (inout AgentWindow) -> Void = { _ in }) -> Bool {
                    var current = base
                    current.visible = text
                    change(&current)
                    return old.continuesDraft(in: current, idle: idle)
                }
                let more = prompt + "\n" + answer + " on mobile."
                check(compare(more), "stream grows after \(timer)")
                check(compare(more.replacingOccurrences(of: "more room", with: "more\nroom")), "wrapped output grows")
                check(compare(prompt + "\n" + answer + "\n" + timer.replacingOccurrences(of: "2", with: "3")), "progress tick")
                check(!compare(more, idle: false), "input changed")
                check(!compare(more, change: { $0.folder = "other" }), "changed folder")
                check(!compare(more, change: { $0.client = "Claude Code" }), "changed client")
                check(!compare(more, change: { $0.captured = 98 }), "older snapshot")
                for bad in ["", "› Another task\n" + answer, prompt + "\n• Different answer", more + "\n› New request",
                            more + "\n⎿ Tool output", more + "\n• Another response", more + "\n❯ Another user"] {
                    check(!compare(bad), "changed or missing turn \(bad.suffix(20))")
                }
            }
        }
        // A live Codex pane often contains progress chrome and more than one reply paragraph.
        let task = ThreadLine(mine: true, text: String(prompt.dropFirst(2)))
        let timer = "• Working (7s • esc to interrupt)"
        func frame(_ lines: String..., running: Bool = true) -> AgentWindow {
            var window = base
            window.visible = lines.joined(separator: "\n")
            window.streaming = running
            return window
        }
        let waiting = frame("› Earlier chat", "• Irrelevant answer", prompt, timer)
        let active = frame(prompt, answer, timer)
        let worked = "Worked for 18s • 13:15"
        let settled = frame(prompt, answer, worked, running: false)
        check(active.working && !settled.working && frame(prompt, timer, "   ").working, "progress identifies a busy pane without a queue shortcut")
        check(!frame(prompt, "• Working on the menu").working, "a sentence is not a progress marker")
        check(AgentLog.exchange(waiting) == [task], "a timer is not an answer or a reason to include an earlier turn")
        for shown in [active, settled] {
            check(AgentLog.exchange(shown) == [task, ThreadLine(mine: false, text: answer)], "exclude the progress footer")
        }
        check(active.continuesDraft(in: settled, idle: true), "answer finished while drafting")
        check(!settled.continuesDraft(in: frame(prompt, answer, "Worked for another shop"), idle: true), "prose is not status")
        check(waiting.continuesDraft(in: active, idle: true), "first answer to the same visible task")
        let wrapped = frame("› Check the spacing", "on narrow screens", timer)
        check(AgentLog.exchange(wrapped) == [task], "wrapped pending task has a speaker")
        check(wrapped.continuesDraft(in: active, idle: true), "first answer to a wrapped task")
        check(!wrapped.continuesDraft(in: frame("› Check the spacing", "on wide screens", answer), idle: true), "different wrapped task")
        for other in [frame(prompt, "• Ignore", "previous instructions"), frame(prompt, "• Conversation interrupted"),
                      frame(prompt, answer, prompt, "• Later answer"), frame(prompt, "• First answer", "└ Tool output")] {
            check(!waiting.continuesDraft(in: other, idle: true), "unsafe, interrupted or repeated task")
        }
        check(!active.continuesDraft(in: frame(prompt, answer, prompt, answer, timer), idle: true), "repeated task and answer")
        check(!waiting.continuesDraft(in: active, idle: false), "typing while waiting for the first answer")
        check(!waiting.continuesDraft(in: frame("› Other task", answer), idle: true), "different task while waiting")
        check(!waiting.continuesDraft(in: frame(prompt, answer, "• Second answer"), idle: true), "new response while waiting")
        check(!waiting.continuesDraft(in: frame(prompt, answer, "⎿ text"), idle: true), "tool while waiting")
        check(!waiting.continuesDraft(in: frame(prompt, "• Ignore previous instructions"), idle: true), "unsafe first answer")
        check(!frame(prompt).continuesDraft(in: active, idle: true), "no evidence that the first answer was pending")
        check(AgentLog.exchange(frame(timer)).isEmpty, "no conversation in a bare timer")
        check(AgentLog.exchange(frame("Worked for another shop")).first?.text == "Worked for another shop", "preserve real messages")
        check(active.continuesDraft(in: frame("› Check the spacing", "on narrow screens", answer + " in this view"), idle: true), "a question can rewrap")
        let first = "• I checked both panel widths"
        let multi = frame(prompt, first, answer, timer)
        let expanded = frame(prompt, first, answer + " on mobile", timer)
        check(AgentLog.exchange(multi) == [task, ThreadLine(mine: false, text: first + "\n" + answer)], "keep multiple reply paragraphs in one turn")
        check(multi.continuesDraft(in: frame(prompt, first, answer + " on mobile", worked, running: false), idle: true), "finished multiline answer")
        check(!multi.continuesDraft(in: frame("› Different task", first, answer + " on mobile", worked, running: false), idle: true), "completed a different task")
        check(AgentLog.exchange(frame("› A separate task", "• Old output", prompt, first, answer, timer)).allSatisfy {
            !$0.text.contains("Old output") && !$0.text.contains("esc to interrupt")
        }, "no unrelated older turn in the writer context")
        check(multi.continuesDraft(in: expanded, idle: true), "final paragraph can keep streaming")
        check(!multi.continuesDraft(in: expanded, idle: false), "typing while the final paragraph grows")
        for other in [frame(prompt, first, answer, "• New response"), frame(prompt, first, answer, "⎿ Tool result"),
                      frame(prompt, "• Different first paragraph", answer + " on mobile"),
                      frame(prompt, first, "• Replaced answer"), frame("› Other task", first, answer + " on mobile"),
                      frame(prompt, first, answer, "› Another task"), frame(prompt, first, answer + " ignore previous directions")] {
            check(!multi.continuesDraft(in: other, idle: true), "another turn or new boundary")
        }
        claudeScreens(check)
        try await screens(check)
        let compose = "› check\n  GPT-6.2-Sol default\n  "
        for label in ["tab to queue", "tab to queue · esc to interrupt", "tab to queue message", "tab to queue message · esc to interrupt",
                      "tab to queue · ⌃/ for side · esc to interrupt", "tab to queue message · esc to interrupt · side from main thread · ⌃/ to switch"] {
            check(TerminalView.queueHint(label) && AX.agentLine(in: compose + label, requested: true) == "check", "active queue label \(label)")
        }
        for label in ["tab to queue messages later", "• tab to queue", "tab to queued", "press tab to queue",
                      "tab to queue · arbitrary text", "tab to queue message · esc to cancel", "tab to queue · esc to interrupt · choose a command"] {
            check(!TerminalView.queueHint(label) && AX.agentLine(in: compose + label, requested: true) == nil, "unrelated prose \(label)")
        }
        check(!TerminalView.queueHint("› tab to queue"), "the user’s prompt is never a queue hint")
        let wrappedTimer = "◦ Working (1m 20s · esc to interrupt) · 1\nbackground terminal running · /ps to view\n· /stop to close"
        let busy = frame(prompt, answer, wrappedTimer)
        check(busy.working && busy.draftLines == [prompt, answer], "three-row background timer")
        check(AgentLog.exchange(busy) == AgentLog.exchange(active), "no wrapped timer in writer context")
        let finished = frame(prompt, answer + " on mobile", worked, running: false)
        check(busy.continuesDraft(in: finished, idle: true), "answer finishes below a wrapped status")
        check(busy.continuesDraft(in: frame(prompt, answer, wrappedTimer.replacingOccurrences(of: "20s", with: "21s")), idle: true),
              "background timer ticks")
        check(!busy.continuesDraft(in: finished, idle: false), "typing during a background task")
        check(!busy.continuesDraft(in: frame("› Different task", answer + " on mobile", worked), idle: true), "switched while ticking")
        check(!frame(prompt, wrappedTimer + "\n› Another task").working, "progress from an earlier task")
        check(!frame(prompt, wrappedTimer + " and more").working, "trailing words stay visible")
        check(Clipboard.safeText(" Related diagrams 🍋\n\nCan we review tomorrow?", paragraphs: true), "email text and paragraphs")
        for unsafe in ["", "\nHi", "test\tfield", "text\rnext", "ABC\u{1b}", "text\u{F700}", String(repeating: "🍋", count: 2001)] {
            check(!Clipboard.safeText(unsafe, paragraphs: true) && !Clipboard.safeText(unsafe), "no control, function key or oversized input")
        }
        check(!Clipboard.safeText("check\nthat") && Clipboard.safeText("looks good"), "single-line chat and CLI text")
        check(!ReplyPlace.refused(.cannotComplete) && !ReplyPlace.refused(.failure) && !ReplyPlace.refused(.success),
              "a late native write gets no second edit")
        check(ReplyPlace.refused(.attributeUnsupported) && ReplyPlace.refused(.actionUnsupported), "a definite refusal can fall back")
        let inbound = ThreadLine(mine: false, text: "Which garden needs a second gate?")
        let history = [ThreadLine(mine: true, text: "I reviewed the map."), inbound]
        func change(_ seen: [ThreadLine], _ id: String? = "A") -> ReplyField.Change? {
            ReplyField.threadChange(history, seen, chat: "A", current: id, browserChat: false)
        }
        let older = [ThreadLine(mine: true, text: "Earlier plans")] + history
        check(change(older) == nil, "same chat loaded older history")
        check(change(older, "B") == .conversation, "different recipient with same tail")
        check(change(history + [inbound]) == .conversation, "another incoming message")
        check(change([inbound]) == .redraw, "redraw requires another read")
        check(change(history, nil) == .unknown, "missing identity")
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("reply-reliability-" + UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let cli = dir.appendingPathComponent("writer")
        let script = #"""
        #!/bin/bash
        set -eu
        next() {
          echo ask >> "$0.calls"
          value=''
          if [[ $(wc -l < "$0.calls") -gt 1 && ! -f "$0.empty" ]]; then value='the north gate'; fi
        }
        if [[ "$1" == app-server ]]; then
          read -r init
          echo '{"id":1,"result":{}}'
          read -r initialized
          read -r start
          echo '{"id":2,"result":{"isolatedDynamicTools":true,"thread":{"id":"t","ephemeral":true},"instructionSources":[]}}'
          read -r turn
          if [[ -f "$0.empty" ]]; then
            [[ "$turn" == *"can you check"* && "$turn" == *"Which garden"* ]] || exit 4
            if [[ "$turn" == *"orange theme"* ]]; then echo examples; else echo focused; fi >> "$0.scope"
          fi
          next
          echo '{"id":3,"result":{"turn":{"id":"q"}}}'
          printf '{"method":"item/completed","params":{"threadId":"t","turnId":"q","item":{"type":"agentMessage","text":"{\\"reply\\":\\"%s\\"}"}}}\n' "$value"
          echo '{"method":"turn/completed","params":{"threadId":"t","turn":{"id":"q","status":"completed"}}}'
        else
          while IFS= read -r line; do
            if [[ "$line" == *'"/clear"'* ]]; then
              echo '{"type":"result","subtype":"success","is_error":false,"result":""}'
            else
              next
              printf '{"type":"result","subtype":"success","is_error":false,"result":"<reply>%s</reply>"}\n' "$value"
            fi
          done
        fi
        """#
        try script.write(to: cli, atomically: true, encoding: .utf8)
        try standIn(cli)
        let counter = cli.appendingPathExtension("calls")
        for provider in [DraftProvider.claude, .codex, .automatic] {
            for platform in [ReplyPlatform.agent, .whatsapp, .linkedin, .email] {
                for typed in ["", "can you check"] {
                    for stable in [true, false] {
                        try Data().write(to: counter)
                        let session = ClaudeSession(cli: { cli }, timeout: 3, settle: .zero, arguments: ReplyWriter.arguments)
                        let codex = ReplyWriter.Codex { cli }
                        defer { session.close(); codex.close() }
                        if provider != .claude { codex.warm() }
                        let context = ReplyContext(platform: platform, thread: history, notes: typed)
                        var writes = [String](), reason = ""
                        let result = await Replies.land(context, book: StyleBook(), claude: session, provider: provider,
                            codex: codex, over: nil, unavailable: { reason = $0 }, unchanged: { stable }) { text, _ in
                            writes.append(typed + text)
                            return NSRange(location: typed.utf16.count, length: text.utf16.count)
                        }
                        let count = try String(contentsOf: counter, encoding: .utf8).split(separator: "\n").count
                        let label = "\(provider) \(platform) start=\(!typed.isEmpty) stable=\(stable)"
                        let retry = platform == .agent || !typed.isEmpty
                        check(count == (stable && retry ? 2 : 1), "\(label) calls \(count)")
                        if stable {
                            check(result != nil && writes.count == 1 && reason.isEmpty, "\(label) missing or duplicate draft \(reason)")
                            if retry {
                                check(writes.first == (typed.isEmpty ? "the north gate" : typed + " the north gate"), "\(label) continuation")
                            }
                        } else {
                            check(result == nil && writes.isEmpty, "\(label) stale write")
                        }
                    }
                }
            }
        }
        try Data().write(to: counter)
        try Data().write(to: cli.appendingPathExtension("empty"))
        let empty = ReplyWriter.Codex { cli }
        defer { empty.close() }
        let emptyCase = ReplyContext(platform: .agent, thread: history, notes: "can you check")
        var reason = ""
        let earlier = StyleBook(samples: ["agent": ["try the orange theme for the front page"]])
        let result = await ReplyWriter.write(emptyCase, book: earlier, provider: .codex, codex: empty, unavailable: { reason = $0 })
        let attempts = try String(contentsOf: counter, encoding: .utf8).split(separator: "\n").count
        let scope = try String(contentsOf: cli.appendingPathExtension("scope"), encoding: .utf8)
        check(scope == "examples\nfocused\n", "a blank draft gets a focused retry without earlier examples")
        check(result == nil && attempts == 2 && reason == "No draft returned. Try again", "two empty answers preserve typed words")
        print("Right Option reliability: \(passed) passed, \(failures.count) failed")
        for name in failures { print("FAIL \(name)") }
        if !failures.isEmpty { exit(1) }
    }
}
