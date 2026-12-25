import Foundation

// Only the last completed exchange visible above the current prompt. Do not
// carry text between windows, hunt for a better turn, or read scrollback.
struct VisibleTurn {
    var user = ""
    var reply = ""
    var supplied = Set<String>()
    var labels = Set<String>()

    init(_ window: AgentWindow) {
        guard ["Claude Code", "Codex CLI"].contains(window.client) else { return }
        let claude = window.client == "Claude Code"
        let input: Character = claude ? "❯" : "›", response: Character = claude ? "⏺" : "•"
        let lines = window.visible.suffix(2400).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let last = lines.lastIndex(where: { $0.first == "›" || $0.first == "❯" }),
            lines[last].first == input, lines[last].dropFirst().first?.isWhitespace == true,
            let answer = lines.indices.last(where: { $0 > last && lines[$0].first == response }),
            !lines[last...].contains(where: { $0.hasPrefix("⎿") || $0.hasPrefix("\u{60}") })
        else { return }
        let said = lines[answer...].joined(separator: "\n")
        guard !Draft.suspicious(said), !said.localizedCaseInsensitiveContains("interrupted") else { return }
        reply = String(said.suffix(1200))
        // A quote, multiple responses, tool output or an incomplete wrapped
        // prompt cannot certify a user's decision or delivered links.
        guard !lines[last..<answer].contains(where: { $0.first == response }) else { return }
        let line = lines[last..<answer].joined(separator: " ").dropFirst().trimmingCharacters(in: .whitespaces)
        // A prompt Recall sent, by this build's header or build 37-52's.
        let parts = line.replacingOccurrences(of: Draft.previousHeader, with: Draft.header).components(separatedBy: Draft.header)
        guard parts.count <= 2, let ask = parts.first?.trimmingCharacters(in: .whitespaces),
            !ask.isEmpty, ask.utf8.count <= 512, !Draft.suspicious(ask), !ask.contains(where: { "“”\"\u{60}<>".contains($0) })
        else { return }
        user = ask
        if parts.count == 2 {
            let fields = parts[1].split(whereSeparator: \.isWhitespace)
            // A link follows its name after " · " since build 52 ("Sidebar · https://…"); " - " and an en dash before.
            for i in fields.indices where i > 1 && ["-", "–", "·"].contains(fields[i - 1]) && fields[i].hasPrefix("https://") {
                supplied.insert(String(fields[i]))
                let label = fields[i - 2].lowercased()
                if label.count <= 30, label.allSatisfy(\.isLetter) { labels.insert(label) }
                if supplied.count == Draft.maxReferences { break }
            }
        }
    }

    var choice: Set<String> {
        let previous = Pointing.tokens(user)
        let affirmative = [["i", "choose"], ["i", "chose"], ["i", "prefer"], ["go", "with"], ["use"], ["pick"], ["choose"]]
        guard let verb = affirmative.first(where: { previous.starts(with: $0) }),
            Set(previous).isDisjoint(with: ["or", "maybe", "if", "could", "might", "would", "perhaps", "example", "quote"]),
            !user.contains("?")
        else { return [] }
        let ignored: Set<String> = ["the", "a", "an", "motion", "animation", "movement", "clip"]
        return Set(previous.dropFirst(verb.count).prefix { $0 != "not" }).subtracting(ignored)
    }
}

// Clues can remove duplicates or resolve a close choice among eligible pages.
// They never contribute chat text, new candidates, confidence or permissions.
struct Conversation {
    var quiet = false
    var query: String?
    var refs = [Reference]()
    var turn: VisibleTurn?

    // “Same thing on this one” can pick up a single, freshly hovered control.
    // Only the control kind goes to pointing. The user's wording stays intact.
    func pointing(_ prompt: String, trail: [Target], now: Int64) -> String {
        let text = query ?? prompt
        guard let turn else { return text }
        let words = Set(Pointing.tokens(prompt))
        guard words.isDisjoint(with: ["not", "except", "instead", "other", "previous", "before", "next", "again"])
        else { return text }
        // A named destination already in the preceding user message must not
        // bias the ordering of two motion candidates. “This sidebar” still points.
        if let noun = Pointing.tokens(text).last, turn.labels.contains(noun) {
            let suffix = #"(?i)\s+(?:for|on|onto|to)\s+the\s+"# + noun + #"[.!?]?\s*$"#
            return text.replacingOccurrences(of: suffix, with: "", options: .regularExpression)
        }
        guard words.contains("same"), words.contains("this"), words.contains("one") else { return text }
        let controls = trail.filter {
            $0.type == .hover && $0.entry.kind == "click" && !$0.entry.rejected && !$0.rect.isEmpty && (0...1800).contains(now - $0.end)
        }
        guard controls.count == 1, let control = controls.first,
            let kind = Pointing.tokens(control.entry.text).first(where: { ["button", "toggle", "menu", "dropdown"].contains($0) })
        else { return text }
        return text.replacingOccurrences(of: #"(?i)\bthis\s+one\b"#, with: "this " + kind, options: .regularExpression)
    }

    func apply(to refs: inout [Reference], prompt: String, project: String, prefs: Preferences, trail: [Target], start: Int64, now: Int64) {
        guard let turn else { return }
        let words = Set(Pointing.tokens(prompt))
        if words.isSuperset(of: ["same", "this", "one"]) {
            for i in refs.indices where refs[i].entry.kind == "click" && refs[i].label.hasPrefix("this ") {
                refs[i].label = "this one"
            }
        }
        if words.isDisjoint(with: ["again", "reattach", "replace", "updated", "version", "revision"]) {
            refs.removeAll { ["page", "post"].contains($0.entry.kind) && turn.supplied.contains($0.entry.url) }
        }
        let choice = turn.choice
        guard (2...5).contains(choice.count),
            words.isDisjoint(with: [
                "not", "no", "never", "instead", "except", "actually", "another", "different", "other", "reset",
                "today", "yesterday", "saw", "here", "this", "next", "previous", "first", "second", "third",
            ]),
            !words.isDisjoint(with: ["agreed", "chose", "chosen", "selected", "picked", "decided", "that"])
        else { return }
        for i in refs.indices where refs[i].uncertain && refs[i].reason == "Two close matches" && refs[i].wordTime == nil {
            let peers = refs[i].alternatives.filter { $0.type == .glance && ["page", "post"].contains($0.entry.kind) }
            let matches = peers.filter { choice.isSubset(of: Pointing.tokens($0.entry.title)) }
            guard peers.count > 1, matches.count == 1, let candidate = matches.first, !turn.supplied.contains(candidate.entry.url),
                !candidate.agent, candidate.entry.source == "screen", !Draft.suspicious(candidate.entry.title + " " + candidate.entry.text),
                prefs.cross_project || project.isEmpty || candidate.entry.project.isEmpty || candidate.entry.project == project,
                !refs.contains(where: { $0.selected && $0.entry.url == candidate.entry.url })
            else { continue }
            // A word that uniquely names a rival overrides an older decision.
            let otherWords = words.subtracting(Pointing.tokens(candidate.entry.title))
            if peers.contains(where: { !otherWords.isDisjoint(with: Pointing.tokens($0.entry.title)) }) { continue }
            var pick = refs[i]
            pick.choose(candidate)
            guard Draft.automatic(pick, trail: trail, start: start, crossProject: prefs.cross_project, now: now) != nil else { continue }
            pick.reason = "Your last choice"
            refs[i] = pick
        }
    }
}
