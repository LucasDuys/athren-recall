import AppKit

extension Preferences {
    var canRoute: Bool { destinations && activity && agents && assist && !paused }
}

// A remembered destination is an in-memory handle to a previously focused
// empty editor. Only the safe title participates in the choice.
struct DraftDestination: Identifiable, Equatable, Sendable {
    let id: UUID
    let app: String
    let title: String
    let project: String
    let at: Int64
    static let lifetime: Int64 = 10 * 60_000
    static func supported(_ bundle: String) -> Bool {
        #if RECALL_DESKTOP_TEST
            if bundle == "nl.athren.recall.test.field" { return true }
        #endif
        return ["com.openai.codex", "com.openai.chat", "com.anthropic.claudefordesktop", "com.anysphere.sand", "com.todesktop.230313mzl4w4u92"]
            .contains(bundle)
    }
    var label: String {
        if title.caseInsensitiveCompare(app) == .orderedSame { return app }
        return "\(app) · \(title)"
    }
}

struct DestinationPlan {
    let choices: [DraftDestination]
    let automatic: UUID?
    private static let agents: Set<String> = ["claude", "codex", "chatgpt", "cursor", "grok"]
    private static let ignored: Set<String> = [
        "this", "that", "and", "like", "the", "add", "new", "chat", "conversation", "thread", "prompt", "your", "about", "app",
        "use", "for", "from", "with", "you", "can", "please", "make", "into", "agent", "window", "work", "fix", "build", "code",
        "draft", "untitled", "desktop", "project", "change", "review", "open", "ask", "send", "actually", "put", "update",
    ]
    static func topics(_ tokens: [String]) -> Set<String> {
        Set(tokens.filter { $0.count > 2 && !ignored.contains($0) && !agents.contains($0) })
    }

    static func match(
        _ prompt: String, candidates: [DraftDestination], recentProject: String, now: Int64
    ) -> DestinationPlan {
        let all = Pointing.tokens(prompt)
        let words = all.lastIndex(of: "actually").map { Array(all.dropFirst($0 + 1)) } ?? all
        let client = agents.intersection(words)
        let terms = topics(words)
        let prior = topics(Pointing.tokens(recentProject))
        let direct = words.count >= 2 && ["in", "to", "ask", "for"].contains(words[0])
            && agents.contains(words[1]) && client.count == 1
            && Set(words).isDisjoint(with: ["not", "no", "never", "cancel", "don", "dont", "except", "instead"])
        let scored = candidates.compactMap { draft -> (draft: DraftDestination, matches: Int, score: Int)? in
            let age = now - draft.at
            guard (0...DraftDestination.lifetime).contains(age) else { return nil }
            let agent = Set(Pointing.tokens(draft.app))
            if !client.isEmpty && client.isDisjoint(with: agent) { return nil }
            let title = topics(Pointing.tokens(draft.title))
            let overlap = title.intersection(terms).count
            let project = topics(Pointing.tokens(draft.project))
            let score = overlap * 10 + (terms.isDisjoint(with: project) ? 0 : 4)
                + (prior.isDisjoint(with: project) ? 0 : 2) + (age < 60_000 ? 1 : 0)
            return (draft, overlap, score)
        }.sorted { lhs, rhs in
            lhs.score == rhs.score ? lhs.draft.at > rhs.draft.at : lhs.score > rhs.score
        }
        let choices = scored.map(\.draft)
        // Recency and the project may order a picker. Neither is sufficient
        // to redirect a dictation. A tie always needs a deliberate choice.
        guard let best = scored.first, direct, best.matches >= 2, best.score >= 20,
            now - best.draft.at <= 180_000, scored.dropFirst().allSatisfy({ $0.matches < best.matches && best.score - $0.score >= 8 })
        else { return .init(choices: choices, automatic: nil) }
        return .init(choices: choices, automatic: best.draft.id)
    }
}

@MainActor final class DraftDestinations {
    private var recent = [(draft: DraftDestination, target: InputTarget)]()
    private var expiry: Task<Void, Never>?
    func clear() { recent.removeAll(); expiry?.cancel(); expiry = nil }
    func remove(_ field: AXUIElement) {
        recent.removeAll { $0.target.field.map { CFEqual(field, $0) } ?? true }
    }
    func remember(_ target: InputTarget, title: String) {
        guard target.routeTitle == title, let field = target.field else { return }
        remove(field)
        // A terminal session is named by its CLI, so "In Claude" or "In Codex" can choose it.
        let item = DraftDestination(
            id: UUID(), app: target.client.isEmpty ? target.app.name : target.client, title: title, project: target.project, at: Date().ms)
        recent.insert((item, target), at: 0)
        if recent.count > 6 { recent.removeLast() }
        expire()
    }
    private func expire() {
        expiry?.cancel()
        guard let oldest = recent.last?.draft.at else { return }
        let ms = max(1, DraftDestination.lifetime - (Date().ms - oldest) + 1)
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(ms)) } catch { return }
            guard let self else { return }
            let now = Date().ms
            recent.removeAll { !(0...DraftDestination.lifetime).contains(now - $0.draft.at) }
            expire()
        }
    }
    func options(prefs: Preferences) -> [DraftDestination] {
        guard prefs.canRoute else { clear(); return [] }
        let now = Date().ms
        recent.removeAll {
            !(0...DraftDestination.lifetime).contains(now - $0.draft.at)
                || !$0.target.app.allowed(prefs)
                || NSRunningApplication(processIdentifier: $0.target.app.pid)?.bundleIdentifier != $0.target.app.bundle
        }
        return recent.map(\.draft)
    }
    func target(_ id: UUID, prefs: Preferences) -> InputTarget? {
        guard options(prefs: prefs).contains(where: { $0.id == id }) else { return nil }
        return recent.first(where: { $0.draft.id == id })?.target
    }
}
