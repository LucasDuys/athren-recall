import ApplicationServices
import Carbon
import Foundation

// Ephemeral evidence from the focused prompt. Never use a title to identify a
// conversation or look up a transcript. It can only exclude possible matches.
struct AgentWindow: Sendable {
    var title: String
    var visible = ""
    var client = ""
    var project = ""
    var captured: Int64 = 0
    var folder = ""
    var streaming = false

    // Recheck the focused field after asynchronous matching. A changing
    // scrollback prefix is immaterial, but a different exchange is not.
    func stillShowsTurn(_ current: @autoclosure () -> AgentWindow?) -> Bool {
        guard captured > 0 else { return true }
        let prior = VisibleTurn(self)
        guard let fresh = current(), fresh.captured >= captured, fresh.client == client, fresh.title == title,
            fresh.project == project, fresh.folder == folder
        else { return false }
        if prior.user.isEmpty { return visible.suffix(4000).utf16.elementsEqual(fresh.visible.suffix(4000).utf16) }
        let turn = VisibleTurn(fresh)
        return turn.user.utf16.elementsEqual(prior.user.utf16) && turn.reply.utf16.elementsEqual(prior.reply.utf16)
            && turn.supplied == prior.supplied && turn.labels == prior.labels
    }

    // Codex can replace the last progress row with an elapsed-time footer.
    // Neither row is an answer. Keep the original screen for reference checks.
    var draftLines: [String] { draftScreen.lines }
    var working: Bool { draftScreen.working }
    private var draftScreen: (lines: [String], working: Bool) {
        let rows = visible.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard client == "Codex CLI" else { return (rows, false) }
        // A background-terminal status wraps in a narrow pane. Only a complete trailing status counts.
        for start in rows.indices.suffix(4).reversed() where rows[start].localizedCaseInsensitiveContains("work") {
            let line = rows[start...].joined(separator: " ")
            let busy = Self.working(line)
            if busy || line.range(of: #"^Worked for <?[0-9hms ]+ [·•] \d{1,2}:\d{2}$"#, options: .regularExpression) != nil {
                return (Array(rows[..<start]), busy)
            }
        }
        return (rows, false)
    }

    private static func working(_ line: String) -> Bool {
        line.range(of: #"^(?:[•◦] )?Working \([0-9hms ]+ [·•] esc to interrupt\)(?: [·•] \d+ background terminals? running(?: [·•] /ps to view)?(?: [·•] /stop to close)?)?$"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    // Keep prompt and answer boundaries, but fold terminal line wraps the
    // same way when reading a draft and when checking it before insertion.
    static func draftBlocks(_ rows: ArraySlice<String>) -> [String]? {
        guard let prompt = rows.first, prompt.hasPrefix("› "), prompt.count > 2 else { return nil }
        var blocks = [prompt]
        for line in rows.dropFirst() {
            if line.hasPrefix("• "), line.count > 2 {
                blocks.append(line)
            } else {
                guard let first = line.first, !"›❯•◦⎿⏺⎯└├\u{60}".contains(first) else { return nil }
                blocks[blocks.count - 1] += " " + line
            }
        }
        return blocks
    }

    // Only for a draft requested by the user. References still require an
    // unchanged completed turn. The caller verifies the exact input and pane.
    func continuesDraft(in fresh: AgentWindow?, idle: Bool) -> Bool {
        guard captured > 0, let fresh, fresh.captured >= captured, fresh.client == client, fresh.title == title,
              fresh.project == project, fresh.folder == folder else { return false }
        if client == "Claude Code" { return claudeContinues(in: fresh, idle: idle) }
        guard client == "Codex CLI" else { return stillShowsTurn(fresh) }
        let before = draftLines, after = fresh.draftLines
        let a = before.lastIndex { $0.hasPrefix("›") }
        let b = after.lastIndex { $0.hasPrefix("›") }
        // A newly queued copy of the exact task is still a different turn.
        if let a, let b, after[..<b].filter({ $0 == before[a] }).count > before[..<a].filter({ $0 == before[a] }).count {
            return false
        }
        if stillShowsTurn(fresh) { return true }
        guard idle, !before.isEmpty, !after.isEmpty else { return false }
        if let a, let b {
            // The identical marked prompt and all text already read must
            // remain visible. Only a response that was streaming can grow.
            let original = before[a...].joined(separator: "\n"), updated = after[b...].joined(separator: "\n")
            if original.utf16.elementsEqual(updated.utf16) { return true }
            guard streaming, !Draft.suspicious(updated),
                  let prior = Self.draftBlocks(before[a...]), let next = Self.draftBlocks(after[b...]),
                  next.count >= 2, !Draft.suspicious(next.joined(separator: " ")),
                  !next.dropFirst().contains(where: { $0.localizedCaseInsensitiveContains("interrupted") })
            else { return false }
            if prior.count == 1 {
                return working && next.count == 2 && next[0].utf16.elementsEqual(prior[0].utf16)
            }
            guard prior.dropLast().elementsEqual(next.dropLast(), by: { $0.utf16.elementsEqual($1.utf16) }),
                  let last = prior.last, let expanded = next.last else { return false }
            return expanded.utf16.starts(with: last.utf16)
        }
        // A clipped history can gain or lose earlier lines when the adjacent
        // pane wraps. Only identical, substantive trailing lines prove a redraw.
        guard a == nil, b == nil else { return false }
        let shared = min(before.count, after.count)
        return shared >= 2 && before.suffix(shared).joined().count >= 48 &&
            before.suffix(shared).elementsEqual(after.suffix(shared), by: { $0.utf16.elementsEqual($1.utf16) })
    }
}

// Claude Code's full screen. It keeps drawing while it works, so a draft for it is checked against the exchange, not the frame.
extension AgentWindow {
    // The transcript without what is drawn around it: the welcome banner (its mascot moves), the spinner with its seconds and tip, the
    // effort label, the rating question, and pictures (cells of one private character). The rows at the right just above the
    // box are hints that come and go ("ctrl+y to paste deleted text", "talk with Claude out loud"), never the answer.
    static func claudeText(_ screen: String) -> String {
        var rows = [String](), recap = false, lines = screen.split(whereSeparator: \.isNewline)
        while let row = lines.last, row.allSatisfy(\.isWhitespace) || row.prefix(while: \.isWhitespace).count >= 20 { lines.removeLast() }
        for raw in lines {
            let row = raw.replacingOccurrences(of: #"\s{3,}"#, with: "  ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            // Only a chevron at the left edge is a request. One inside an answer is text.
            guard let first = row.first, !row.unicodeScalars.contains("\u{10EEEE}"), !row.allSatisfy({ "─━┌┐└┘├┤│▔▁ ".contains($0) }),
                  !"✻✳✢✶✽".contains(first), !row.unicodeScalars.prefix(1).contains(where: { (0x2580...0x259F).contains($0.value) }), !("·*".contains(first) && row.contains("…")),
                  !("◐◑◒◓○●◉".contains(first) && row.hasSuffix("/effort")), !row.hasPrefix("⎿  Tip:"),
                  !row.contains("How is Claude doing this session?"), !row.hasPrefix("1: Bad") else { continue }
            // "※ recap: …" comes under the answer when he has been away, and wraps.
            if first == "※" { recap = true } else if "❯⏺⎿".contains(first) { recap = false }
            if recap { continue }
            rows.append(first == "❯" && raw.first != "❯" ? "> " + row.dropFirst().trimmingCharacters(in: .whitespaces) : row)
        }
        // A new session can still show a notice or two. With neither a request nor an answer that is no exchange.
        if rows.count <= 3, !rows.contains(where: { "❯⏺⎿".contains($0.first ?? " ") }) { return "" }
        return rows.joined(separator: "\n")
    }
    private var claudeRows: [String] { visible.split(whereSeparator: \.isNewline).map(String.init) }

    // The same conversation after more output: its last request is still the last one, or that has scrolled away and the
    // text he saw at the tap is still there under whatever request shows now. Never after a key or click of his.
    fileprivate func claudeContinues(in fresh: AgentWindow, idle: Bool) -> Bool {
        if visible.utf16.elementsEqual(fresh.visible.utf16) { return true }
        guard idle else { return false }
        let before = claudeRows, after = fresh.claudeRows
        let asked = before.last { $0.hasPrefix("❯") }, now = after.lastIndex { $0.hasPrefix("❯") }
        if let asked, let now {
            return after[now] == asked && after.filter { $0 == asked }.count <= before.filter { $0 == asked }.count
        }
        let seen = Set(before.filter { $0.filter(\.isLetter).count >= 16 })
        return after[(now.map { $0 + 1 } ?? 0)...].contains(where: seen.contains)
    }

    // His last request and what came of it, with the text above for context. A queued request has not been read yet.
    // Empty when a secret's value leaves nothing of that exchange to share: an older one is not what he would answer.
    var claudeExchange: [ThreadLine] {
        let blocks = Self.blocks(claudeRows)
        func text(_ part: ArraySlice<[String]>) -> String { part.map(AgentText.shared).filter { !$0.isEmpty }.joined(separator: "\n") }
        guard let start = blocks.lastIndex(where: { block in
            block[0].hasPrefix("❯ ") && !block.dropFirst().contains { $0.hasPrefix("⎿  Queued") }
        }) else {
            let seen = text(blocks[...])
            return seen.isEmpty ? [] : [ThreadLine(mine: nil, text: String(seen.suffix(4000)))]
        }
        // Output under the request itself ("⎿") is not part of his words.
        let own = AgentText.shared(blocks[start]).split(separator: "\n").map(String.init), cut = own.firstIndex { $0.hasPrefix("⎿") } ?? own.endIndex
        let asked = AgentLog.clean(own[..<cut].joined(separator: " ").dropFirst().trimmingCharacters(in: .whitespaces))
        let said = (own[cut...] + [text(blocks[(start + 1)...])]).filter { !$0.isEmpty }.joined(separator: "\n")
        guard !asked.isEmpty || !said.isEmpty else { return [] }
        return [ThreadLine(mine: nil, text: String(text(blocks[..<start]).suffix(1500))), ThreadLine(mine: true, text: asked),
                ThreadLine(mine: false, text: String(said.suffix(4000)))].filter { !$0.text.isEmpty }
    }
    // A piece of it stays on this Mac for a secret's value.
    var hidesSecret: Bool {
        Self.blocks(claudeRows).contains { block in block.contains { $0.contains(where: \.isLetter) } && AgentText.shared(block).isEmpty }
            || claudeExchange.contains { $0.text.contains(AgentText.hidden) }
    }
    // The transcript in its own pieces: each request, and each thing Claude said or ran with what came out of it.
    private static func blocks(_ rows: [String]) -> [[String]] {
        rows.reduce(into: []) { blocks, row in
            if blocks.isEmpty || row.hasPrefix("❯") || row.hasPrefix("⏺") { blocks.append([row]) } else { blocks[blocks.count - 1].append(row) }
        }
    }
}

// Other agent tabs, his own earlier prompts and Wispr Flow calls: things he refers
// to that were never on screen. Core/sessions.rs reads them from local files.
enum Sessions {
    // A visible Codex hint and an empty prompt are distinct initial states. Neither permits a change.
    static func matches(_ tail: String, prompt: String, terminalStart: String?, requested: Bool = false, untouched: Bool = false) -> Bool {
        guard let line = AX.agentLine(in: tail, voiceStart: terminalStart != nil, requested: requested, untouched: untouched) else { return false }
        return line.utf16.elementsEqual((terminalStart ?? prompt).utf16)
    }

    private struct Found: Decodable {
        let quiet: Bool
        let hits: [Match]
        let query: String?
        let confirmed: Bool?
    }

    static func lookup(memory: Memory, prompt: String, window: AgentWindow) async throws -> Conversation {
        let turn = VisibleTurn(window)
        let found: Found = try await memory.read(
            "sessions",
            [
                "query": prompt, "home": Memory.home.path, "title": window.title, "visible": turn.reply, "previous": turn.user,
                "client": window.client, "project": window.folder.isEmpty ? window.project : window.folder, "captured": window.captured,
            ])
        let refs = found.hits.map { hit -> Reference in
            var ref = Reference(hit: hit)
            ref.id = hit.event.kind + "-" + (hit.event.url.isEmpty ? hit.event.title + String(hit.event.at) : hit.event.url)
            ref.uncertain = !hit.selected
            ref.confident = hit.selected && hit.event.kind == "session"
            return ref
        }
        return Conversation(quiet: found.quiet, query: found.query, refs: refs, turn: found.confirmed == true ? turn : nil)
    }

    // The agent's text above the prompt box on a terminal screen, without his draft.
    static func reply(_ screen: String) -> String {
        let lines = screen.split(whereSeparator: \.isNewline).map(String.init)
        guard
            let prompt = lines.lastIndex(where: { row in
                let line = row.trimmingCharacters(in: .whitespaces)
                return line.hasPrefix("›") || line.hasPrefix("❯")
            })
        else { return "" }
        return lines[..<prompt].filter { !$0.allSatisfy({ "─━╭╮╰╯│ ".contains($0) }) }.joined(separator: "\n")
    }
}

extension InputTarget {
    func agentWindow(prefs: Preferences) -> AgentWindow? {
        guard agent || app.terminal, !prefs.paused, app.allowed(prefs) else { return nil }
        var snapshot = AgentWindow(title: windowTitle, project: project, folder: folder)
        let excluded = Set(prefs.excluded_apps.map { $0.lowercased() })
        let names = [client.lowercased(), client == "Codex CLI" ? "codex" : "claude"]
        // Do not infer identity from cached OCR, another pane, or an earlier
        // draft. Unsupported clients retain ordinary foreground matching.
        guard app.terminal, prefs.agents, prefs.visible_text, !client.isEmpty, app.isFront,
            excluded.isDisjoint(with: names),
            !Session.locked, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
            let field, let active = AX.node(app.element, kAXFocusedUIElementAttribute), CFEqual(active, field), !AX.secure(active),
            let window = AX.node(app.element, kAXFocusedWindowAttribute),
            app.activityTitle(AX.string(window, kAXTitleAttribute)) == windowTitle,
            (URL(string: AX.string(window, kAXDocumentAttribute))?.lastPathComponent ?? AX.workspaceFolder(window, title: windowTitle) ?? "") == folder,
            let tail = terminalText(AX.accessibleTail(active)),
            Sessions.matches(tail, prompt: prompt, terminalStart: terminalStart, requested: requestedDraft, untouched: untouched)
        else { return snapshot }
        snapshot.visible = client == "Claude Code" ? String(AgentWindow.claudeText(Sessions.reply(tail)).suffix(8000)) : String(Sessions.reply(tail).suffix(2400))
        snapshot.client = client
        snapshot.streaming = snapshot.working || client == "Codex CLI" && tail.split(whereSeparator: \.isNewline).suffix(2).contains {
            TerminalView.queueHint($0.trimmingCharacters(in: .whitespaces).lowercased())
        }
        snapshot.captured = Date().ms
        return snapshot
    }
}

extension Reference {
    // A web chat cannot open a path on this Mac: it gets the excerpt without the path.
    var withoutLocalPath: Reference {
        guard entry.url.hasPrefix("/") else { return self }
        var copy = self
        copy.entry.url = ""
        return copy
    }
}

// Keep the window with this resolution, never in a global destination cache.
// A later visit to the same URL or an identical button in another tab cannot
// supply pixels for a previous click.
extension Reference {
    var imageSource: Entry? {
        guard !entry.personal, !entry.rejected else { return nil }
        if ["click", "selection"].contains(entry.kind) { return imageWindow }
        return entry.id > 0 ? entry : nil
    }

    mutating func matchWindow(in trail: [Target]) {
        imageWindow = nil
        guard ["click", "selection"].contains(entry.kind), !entry.personal,
            let page = trail.last(where: { $0.type == .glance && $0.start <= entry.at }),
            !page.agent, page.entry.id > 0, !page.entry.personal, !page.entry.rejected,
            page.entry.app == entry.app, page.entry.url == entry.url,
            !entry.title.isEmpty || !entry.url.isEmpty, page.entry.title == entry.title,
            entry.at - page.end <= 2500 else { return }
        if let element = trail.last(where: { $0.type != .glance && $0.entry == entry }) {
            guard element.pid == page.pid, element.tabID == nil || element.tabID == page.tabID else { return }
        }
        imageWindow = page.entry
    }
}
