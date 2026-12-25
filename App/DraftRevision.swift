import Foundation

// An edit to the user's words just before a block we wrote. A pasted marker
// alone is never authority to replace anything in a prompt.
struct DraftRevision {
    let words: String
    let addition: String
    let observed: String

    init?(previous: String, delivered: String, current: String, caret: CFRange) {
        let old = previous.utf16.count, size = delivered.utf16.count
        guard old > 0, !Draft.hasReferences(previous), size > old,
              delivered.utf16.starts(with: (previous + "\n\n" + Draft.header + "\n").utf16),
              current.utf16.starts(with: previous.utf16),
              caret.length == 0, caret.location > old, caret.location < 5000,
              current.utf16.count - caret.location == size - old,
              current.utf16.dropFirst(caret.location).elementsEqual(delivered.utf16.dropFirst(old)),
              let prefix = Range(NSRange(location: 0, length: caret.location), in: current),
              let delta = Range(NSRange(location: old, length: caret.location - old), in: current)
        else { return nil }
        words = String(current[prefix])
        addition = current[delta].trimmingCharacters(in: .whitespacesAndNewlines)
        observed = current
        guard !Draft.hasReferences(words), !Draft.suspicious(addition), (7...1600).contains(addition.count) else { return nil }
    }

    // “Also use what I just saw” in a continued draft refers to the fresh
    // detour. A named correction can still point back before the insert.
    func evidence(_ trail: [Target], since written: Int64) -> [Target] {
        let tokens = Set(Pointing.tokens(addition))
        guard tokens.contains("just"), !tokens.isDisjoint(with: ["saw", "viewed", "watched", "opened", "visited"]),
              !tokens.isDisjoint(with: ["also", "and", "too", "include", "add"]),
              tokens.isDisjoint(with: ["actually", "instead", "replace", "rather", "earlier", "before", "yesterday"]) else { return trail }
        return trail.filter { $0.start >= written }
    }

    private enum Role { case motion, interface }
    private static func role(_ entry: Entry) -> Role? {
        guard entry.id > 0, !entry.rejected, !entry.personal, entry.source == "screen", ["page", "post"].contains(entry.kind),
              !entry.url.isEmpty, entry.validLocation else { return nil }
        let title = Set(Pointing.tokens(entry.title))
        if !title.isDisjoint(with: ["animation", "movement", "motion", "animated", "transition", "easing"]) { return .motion }
        if !title.isDisjoint(with: ["sidebar", "dashboard", "layout", "header", "navigation", "menu", "panel", "toolbar"]) { return .interface }
        return nil
    }

    // Only one independently identified change per revision. Keep the order
    // of untouched sources. Do not remove text pointing at an existing image
    // when the destination owns its tray and we cannot remove that image.
    func plan(keeping prior: [Reference], found: [Reference], attempted: Set<Int64>) -> [Reference]? {
        let tokens = Set(Pointing.tokens(addition))
        let replace = !tokens.isDisjoint(with: ["actually", "instead", "replace", "rather"])
        guard !prior.isEmpty, replace || !tokens.isDisjoint(with: ["also", "and", "too", "include", "add"]),
              replace || Pointing.pointsAtScreen(addition),
              tokens.isDisjoint(with: ["never", "not", "except", "without", "ignore", "skip", "remove"]),
              prior.allSatisfy({ $0.selected && !$0.uncertain && Self.role($0.entry) != nil }) else { return nil }
        let different = found.filter { candidate in !prior.contains(where: { $0.destination == candidate.destination }) }
        guard different.count == 1, var candidate = different.first, !candidate.label.isEmpty,
              let role = Self.role(candidate.entry), candidate.reason != "Different project",
              candidate.reason != "Check content", candidate.reason != "Check spelling" else { return nil }
        let matches = prior.indices.filter { Self.role(prior[$0].entry) == role }
        // An implicit reference can be a Tab offer. It is never upgraded to an
        // automatic insertion just because an earlier choice was approved.
        guard candidate.selected && !candidate.uncertain
                || candidate.modelOnly && candidate.uncertain && candidate.alternatives.count == 1 && !replace else { return nil }
        if prior.contains(where: { $0.id == candidate.id }) { candidate.id = "revision-" + String(candidate.entry.id) }
        var result = prior
        if replace {
            guard matches.count == 1, let index = matches.first, !attempted.contains(prior[index].entry.id) else { return nil }
            result[index] = candidate
        } else {
            guard matches.isEmpty, result.count < Draft.maxReferences else { return nil }
            result.append(candidate)
        }
        return result
    }
}
