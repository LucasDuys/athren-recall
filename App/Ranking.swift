import Foundation

struct RankingStats: Decodable, Equatable {
    let references: Int
    let destinations: Int
    var total: Int { references + destinations }
}

// Only these integers leave the choice UI. A comparison cannot request a
// prediction, authorize an item, choose a client or change the outgoing text.
struct RankingExample: Equatable {
    let family: String
    let masks: [Int]
    let choice: Int

    private static func mask(_ original: Bool, _ flags: [Bool]) -> Int {
        flags.enumerated().reduce(original ? 3 : 1) { n, pair in
            n | (pair.element ? 1 << (pair.offset + 2) : 0)
        }
    }

    static func reference(
        from old: Reference?, to new: Reference?, prompt: String, project: String, now: Int64
    ) -> Self? {
        let options = [old, new].compactMap { $0 }
        guard !options.isEmpty, !options.contains(where: { $0.entry.personal || $0.entry.rejected }),
            old?.destination != new?.destination else { return nil }
        let terms = Set(Pointing.tokens(String(prompt.prefix(500))).filter { $0.count > 3 })
        let xs = options.enumerated().map { index, ref -> Int in
            let e = ref.entry, age = now - ref.entry.at
            return mask(index == 0 && old?.selected == true, [
                e.pinned, e.uses > 0, (0...120_000).contains(age), (0...86_400_000).contains(age),
                !project.isEmpty && project.caseInsensitiveCompare(e.project) == .orderedSame,
                e.kind == "page" || e.kind == "post", e.source == "library", e.isPrompt,
                !terms.isDisjoint(with: Pointing.tokens(String(e.title.prefix(240)))), ref.wordTime != nil,
            ])
        }
        return Self(family: "reference", masks: xs, choice: new == nil ? -1 : xs.count - 1)
    }

    static func destination(
        _ options: [DraftDestination], chosen: UUID?, prompt: String, now: Int64
    ) -> Self? {
        guard (1...6).contains(options.count), chosen == nil || options.contains(where: { $0.id == chosen }) else { return nil }
        let all = Pointing.tokens(String(prompt.prefix(500)))
        let words = all.lastIndex(of: "actually").map { Array(all.dropFirst($0 + 1)) } ?? all
        let terms = DestinationPlan.topics(words)
        let xs = options.map { option -> Int in
            let age = now - option.at
            let app = Set(Pointing.tokens(option.app))
            let n = DestinationPlan.topics(Pointing.tokens(option.title)).intersection(terms).count
            return mask(false, [
                (0..<60_000).contains(age), (0...180_000).contains(age),
                !terms.isDisjoint(with: Pointing.tokens(option.project)), n > 0, n > 1, n > 2,
                !app.isDisjoint(with: words), app.contains("codex"), app.contains("claude"),
                words.count > 1 && ["for", "in", "to", "ask"].contains(words[0]) && app.contains(words[1]),
            ])
        }
        return Self(family: "destination", masks: xs, choice: options.firstIndex { $0.id == chosen } ?? -1)
    }

    func record(in db: Memory) async throws -> Bool {
        try await db.read("rankingFeedback", ["family": family, "masks": masks, "choice": choice])
    }
}
