import Foundation

// His recurring phrases ("we are high up on the concert budget, note what is left"), learned on this Mac from his
// own Claude Code and Codex prompts. Once he has typed the start of one, the rest is offered; it goes in only when he
// accepts it. An offer needs the phrase at least `minCount` times, and at least `minShare` of everything he ever
// wrote after the same start to be this phrase: the history itself says how often the offer would be wrong.
struct PhraseOffer: Equatable, Sendable {
    var phrase: String  // as he last wrote it
    var rest: String  // what accepting adds after the caret
    var count: Int
    var share: Double
}

struct PhraseBook: Sendable {
    // minShare 0.9: chosen on synthetic histories 1 and 2 (0.6 offered wrongly on 7% of other prompts, 0.9 on 1%,
    // missing 3 of 76 phrase prompts); history 3 held out. Tests/RepliesTests.swift, PHRASE_SWEEP=1 prints the sweep.
    static let minCount = 3, minShare = 0.9, minTyped = 10, minWords = 2, minRestWords = 2

    private struct Phrase { var text: String; var words: [String]; var count: Int }
    private var phrases = [Phrase]()
    // Every line and sentence he wrote, by its words, with how many prompts held it.
    private var segments = [[String]: Int]()
    private var minShare = PhraseBook.minShare
    // In how many prompts he wrote each word: one he also uses elsewhere is no slip for another.
    private var known = [String: Int]()
    var count: Int { phrases.count }
    var learnedWords: [[String]] { phrases.map(\.words) }

    // Prompts oldest first, so a phrase shows as he wrote it last.
    init(prompts: [String], minShare: Double = PhraseBook.minShare) {
        self.minShare = minShare
        var display = [[String]: String]()
        for prompt in prompts {
            var seen = Set<[String]>()
            for word in Set(Self.segments(prompt).flatMap(Self.words)) { known[word, default: 0] += 1 }
            for segment in Self.segments(prompt) {
                let words = Self.words(segment)
                guard !words.isEmpty, seen.insert(words).inserted else { continue }
                segments[words, default: 0] += 1
                display[words] = segment
            }
        }
        // He types fast: the same line with one letter off in a word is the same phrase.
        var groups = [Int: [[(words: [String], count: Int)]]]()
        for (words, n) in segments.sorted(by: { ($0.value, $1.key.joined(separator: " ")) > ($1.value, $0.key.joined(separator: " ")) })
        where words.count >= Self.minWords + Self.minRestWords && (display[words]?.count ?? 0) <= 240 {
            var same = groups[words.count] ?? []
            if let i = same.firstIndex(where: { alike($0[0].words, words) }) { same[i].append((words, n)) } else { same.append([(words, n)]) }
            groups[words.count] = same
        }
        phrases = groups.values.joined().compactMap { group in
            let n = group.reduce(0) { $0 + $1.count }
            guard n >= Self.minCount, let text = Self.spelled(group.compactMap { g in display[g.words].map { ($0, g.count) } }) else { return nil }
            return Phrase(text: text, words: Self.words(text), count: n)
        }.sorted { ($0.count, $1.text) > ($1.count, $0.text) }
    }

    // One of the two is a slip for the other: he hardly ever writes it.
    private func alike(_ a: String, _ b: String) -> Bool {
        guard a != b else { return true }
        let x = known[a] ?? 0, y = known[b] ?? 0
        return (min(x, y) <= 1 || min(x, y) * 20 <= max(x, y)) && Self.alike(a, b)
    }
    private func alike(_ a: [String], _ b: [String]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { alike($0, $1) } }

    // One letter missing, extra or swapped in a word, or a wrong one inside a long word. Short words and numbers say too much
    // for that: "run" is no "ran", "light" no "right", "v3" no "v4"; in three letters only two swapped ones ("teh").
    static func alike(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard min(a.utf8.count, b.utf8.count) >= 3, abs(a.utf8.count - b.utf8.count) <= 1, !a.contains(where: \.isNumber), !b.contains(where: \.isNumber) else { return false }
        let x = Array(a.unicodeScalars), y = Array(b.unicodeScalars)
        var i = 0
        while i < min(x.count, y.count), x[i] == y[i] { i += 1 }
        if x.count == y.count, i + 1 < x.count, x[i] == y[i + 1], x[i + 1] == y[i], x[(i + 2)...].elementsEqual(y[(i + 2)...]) { return true }
        guard min(x.count, y.count) >= 4, i > 0 else { return false }
        return x.count == y.count ? x.count >= 7 && x[(i + 1)...].elementsEqual(y[(i + 1)...])
            : x.count > y.count ? x[(i + 1)...].elementsEqual(y[i...]) : x[i...].elementsEqual(y[(i + 1)...])
    }
    // Each word as he mostly spells it, in the line he wrote most.
    private static func spelled(_ lines: [(text: String, count: Int)]) -> String? {
        guard let first = lines.first else { return nil }
        let rows = lines.map { ($0.text.split(separator: " ").map(String.init), $0.count) }
        guard rows.count > 1, rows.allSatisfy({ $0.0.count == rows[0].0.count }) else { return first.text }
        return rows[0].0.indices.map { i in
            var votes = [String: Int]()
            for (row, n) in rows { votes[words(row[i]).first ?? "", default: 0] += n }
            let most = votes.values.max() ?? 0, own = words(rows[0].0[i]).first ?? ""
            if votes[own] == most { return rows[0].0[i] }
            return rows.first { votes[words($0.0[i]).first ?? ""] == most }?.0[i] ?? rows[0].0[i]
        }.joined(separator: " ")
    }

    // Lines, and sentences within them, without a Recall reference block.
    static func segments(_ prompt: String) -> [String] {
        let text = AgentLog.clean(prompt)
        var out = [String]()
        for line in text.split(whereSeparator: \.isNewline) {
            let row = line.trimmingCharacters(in: .whitespaces)
            guard !row.isEmpty else { continue }
            out.append(row)
            var sentence = ""
            let chars = Array(row)
            for (i, c) in chars.enumerated() {
                sentence.append(c)
                if ".?!".contains(c), i + 1 == chars.count || chars[i + 1] == " " {
                    let s = sentence.trimmingCharacters(in: .whitespaces)
                    if !s.isEmpty && s != row { out.append(s) }
                    sentence = ""
                }
            }
            let s = sentence.trimmingCharacters(in: .whitespaces)
            if !s.isEmpty && s != row { out.append(s) }
        }
        return out
    }

    // Lowercase words without punctuation: "Note what, is left." and "note what is left" are one phrase.
    static func words(_ s: String) -> [String] {
        s.lowercased().split(whereSeparator: { $0.isWhitespace }).map { $0.filter { $0.isLetter || $0.isNumber || $0 == "'" } }.filter { !$0.isEmpty }
    }

    // What he is typing now: the current line, or its last sentence.
    static func typing(_ draft: String) -> [String] {
        let line = String(draft.split(separator: "\n", omittingEmptySubsequences: false).last ?? "")
        var out = [line]
        if let end = line.lastIndex(where: { ".?!".contains($0) }), line.index(after: end) < line.endIndex,
           line[line.index(after: end)] == " " {
            out.append(String(line[line.index(after: end)...]).trimmingCharacters(in: .whitespaces))
        }
        return out
    }

    func offer(_ draft: String) -> PhraseOffer? {
        guard !draft.isEmpty, !draft.hasSuffix("\n") else { return nil }
        for typed in Self.typing(draft) { if let found = offer(typed: typed) { return found } }
        return nil
    }

    private func offer(typed: String) -> PhraseOffer? {
        let open = !(typed.last?.isWhitespace ?? true)  // the last word may still be growing
        let t = Self.words(typed)
        guard typed.trimmingCharacters(in: .whitespaces).count >= Self.minTyped, t.count >= Self.minWords else { return nil }
        // `any`: also with a slip in a word he uses elsewhere. It counts against the offer, never for it.
        func starts(_ words: [String], any: Bool = false) -> Bool {
            guard words.count > t.count || (words.count == t.count && open) else { return false }
            let whole = open ? t.count - 1 : t.count
            for i in 0..<whole where !(any ? Self.alike(words[i], t[i]) : alike(words[i], t[i])) { return false }
            return !open || words[t.count - 1].hasPrefix(t[t.count - 1])
        }
        let total = segments.reduce(0) { $0 + (starts($1.key, any: true) ? $1.value : 0) }
        guard total > 0, let best = phrases.first(where: { starts($0.words) }) else { return nil }
        let share = Double(best.count) / Double(total)
        guard best.count >= Self.minCount, share >= minShare, let rest = Self.rest(of: best.text, after: typed, open: open),
              Style.wordCount(rest) >= Self.minRestWords
        else { return nil }
        return PhraseOffer(phrase: best.text, rest: rest, count: best.count, share: share)
    }

    // The phrase as he wrote it, after the words already typed. A half-typed word is finished, not repeated.
    static func rest(of phrase: String, after typed: String, open: Bool) -> String? {
        let typedWords = words(typed).count
        var tokens = phrase.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        // Words made only of punctuation ("—") do not count toward what was typed.
        var consumed = 0, index = 0
        while index < tokens.count, consumed < typedWords {
            if !words(tokens[index]).isEmpty { consumed += 1 }
            index += 1
        }
        guard consumed == typedWords else { return nil }
        if open {
            guard index > 0 else { return nil }
            let last = tokens[index - 1], partial = words(typed).last ?? ""
            var tail = ""
            var matched = 0
            for c in last {
                if matched < partial.count, c.lowercased() == String(Array(partial)[matched]) { matched += 1; continue }
                if matched >= partial.count { tail.append(c) }
            }
            tokens = Array(tokens[index...])
            let rest = tokens.joined(separator: " ")
            return tail + (rest.isEmpty ? "" : " " + rest)
        }
        return tokens[index...].joined(separator: " ")
    }
}
