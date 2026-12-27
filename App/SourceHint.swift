import Foundation
import UniformTypeIdentifiers

// A type and a time can identify a source without a topic. Only apply this to
// a complete interval and an unqualified request like “the sheet I just opened”.
// “The hiring sheet” and “the sheet for hiring” need a match on the subject.
enum SourceHint {
    case file([UTType]), code(String), document, folder
    case page(Noun, qualifiers: [String])
    case prompt(String)

    // The draft's words with "¶" where a clause ends, so "the talk from yesterday, use its pacing" ends at the comma.
    static func words(_ draft: String) -> [String] {
        draft.replacingOccurrences(of: #"[,.;:!?)](?=\s|$)|\n|\s[-–—]\s"#, with: "¶", options: .regularExpression)
            .split(separator: "¶", omittingEmptySubsequences: true).map { Pointing.tokens(String($0)) }
            .filter { !$0.isEmpty }.joined(separator: ["¶"]).map { $0 }
    }

    // What a word for a page names. `sure` settles which page it is when only one fits. A page of a known sort outside
    // `loose` is not what he means, however well its title reads; one of no known sort may be.
    struct Noun {
        var sure: Set<PageKind>
        var loose: Set<PageKind>
        var x = false  // only a post on X
        var weak = false  // a word for much else too: only with a score behind it
        var file: [String]?  // a file by its type: "the deck", "the PDF"
        init(_ sure: Set<PageKind>, or more: Set<PageKind> = [], x: Bool = false, weak: Bool = false) {
            self.sure = sure; loose = sure.union(more); self.x = x; self.weak = weak
        }
        func fits(_ e: Entry) -> Bool {
            e.kind == "focus" ? sure == [.design] && e.app == "Figma"
                : (!PageKind.sorts(e).isDisjoint(with: sure) || sure.contains(.product) && PageKind.front(e))
                    && (!x || Pointing.Description.status(e))
        }
        init(file phrase: String) { sure = []; loose = []; file = [phrase] }
        func excludes(_ e: Entry) -> Bool {
            let sorts = PageKind.sorts(e)
            // A sheet, a deck or a PDF can also be open in the browser: Google Docs, Canva, a paper.
            if let file { return e.kind == "focus" ? SourceHint.kind(file)?.matches(e) == false : !sorts.isEmpty && sorts.isDisjoint(with: [.docs, .design, .paper]) }
            guard ["page", "post"].contains(e.kind) else { return false }
            return !sorts.isEmpty && sorts.isDisjoint(with: loose) || x && !sorts.isEmpty && !Pointing.Description.status(e)
        }
    }
    static func noun(_ phrase: String) -> Noun? {
        switch phrase {
        case "tweet", "twitter post", "x post", "post on x", "post on twitter": return Noun([.post], x: true)
        case "post": return Noun([.post, .blog], or: [.article, .video])
        case "thread": return Noun([.post], or: [.issue])
        case "blog post", "blogpost", "blog": return Noun([.blog], or: [.article, .docs, .release])
        case "article", "story", "piece", "magazine piece", "essay", "artikel", "stuk":
            return Noun([.article, .blog], or: [.paper, .post, .docs, .release], weak: phrase == "stuk")
        case "news article", "news story", "news", "nieuwsartikel", "nieuwsbericht": return Noun([.article], or: [.blog, .post])
        case "video", "talk", "clip", "filmpje": return Noun([.video], or: [.post, .podcast, .course])
        case "podcast", "podcast episode", "episode", "aflevering": return Noun([.podcast], or: [.video])
        case "paper", "research paper", "study": return Noun([.paper], or: [.article, .blog])
        case "issue", "bug", "bug report", "ticket", "question":
            return Noun([.issue], or: [.pull, .post], weak: ["bug", "question"].contains(phrase))
        case "pr", "pull request", "merge request": return Noun([.pull])
        case "repo", "repository": return Noun([.repo], or: [.docs, .pull, .release])
        case "docs", "documentation", "docs page", "documentatie", "guide", "tutorial", "reference":
            return Noun([.docs], or: [.spec, .release, .repo, .article, .blog, .course, .license, .tool, .product])
        case "release notes", "changelog": return Noun([.release], or: [.docs, .article, .blog, .repo])
        case "listing", "ad", "advertentie": return Noun([.listing], or: [.product])
        case "product page", "package", "webshop":
            return Noun([.product], or: [.listing, .repo, .docs, .tool, .dashboard], weak: phrase == "package")
        case "recipe", "recept": return Noun([.recipe], or: [.article, .blog])
        case "map", "maps page", "kaart": return Noun([.map])
        case "dashboard": return Noun([.dashboard])
        case "course", "course page", "cursus": return Noun([.course], or: [.docs, .video])
        case "calculator", "converter": return Noun([.tool], or: [.product])
        case "rfc", "spec": return Noun([.spec], or: [.docs])
        case "license", "license text", "licentie": return Noun([.license], or: [.docs, .article])
        case "design", "mockup", "figma", "figma file": return Noun([.design], or: [.post, .product])
        case "spreadsheet", "sheet", "slides", "deck", "presentation", "pdf", "folder": return Noun(file: phrase)
        default: return nil
        }
    }
    private static let determiners: Set<String> = ["the", "that", "my", "die", "dat", "de", "het"]
    // "The timing of the video" names the video, not a timing video.
    // "That looks like a bug" and "de export is stuk" say something about a thing he does not name.
    private static let joins = determiners.union(["of", "i", "ik", "and", "en", "from", "van", "to", "for", "in", "on", "with",
                                                  "is", "are", "was", "a", "an", "een", "like", "looks", "seems", "lijkt"])

    // Every page the draft refers to by its sort: "the synthesizer article", "die tweet over agents". Not a place to put
    // something ("link it in the PR"), nor a noun that belongs to another ("the article table", "the issue list").
    struct Mention { let noun: Noun, qualifiers: [String], start: Int, end: Int }
    static func mentions(_ words: [String]) -> [Mention] {
        var found = [Mention]()
        for start in words.indices where determiners.contains(words[start]) {
            // "Gebruik niet de post van Rob", "without the video": one he does not want.
            let lead = words[..<start].suffix(4).split(separator: "¶", omittingEmptySubsequences: false).last ?? []
            if !Set(lead).isDisjoint(with: refusals), Set(lead).isDisjoint(with: ["forget", "vergeet"]) { continue }
            for end in stride(from: min(start + 6, words.count), to: start + 1, by: -1) {
                let inside = words[(start + 1)..<end]
                guard let last = inside.last, Pointing.sorts.contains(last), !inside.contains("¶"),
                      Set(inside).isDisjoint(with: joins) else { continue }
                guard let (n, size) = (1...3).reversed().lazy.compactMap({ k in
                    inside.count >= k ? noun(inside.suffix(k).joined(separator: " ")).map { ($0, k) } : nil }).first else { continue }
                let next = words.indices.contains(end) ? words[end] : "¶"
                guard after.contains(next) else { break }
                let before = start > 0 ? words[start - 1] : "¶"
                if ["to", "in", "into", "for", "onto", "on", "as", "naar", "voor", "op", "aan", "als"].contains(before), !["i", "ik"].contains(next) { break }
                found.append(Mention(noun: n, qualifiers: Array(inside.dropLast(size)), start: start, end: end))
                break
            }
        }
        return found
    }
    private static let refusals: Set<String> = [
        "not", "don", "dont", "never", "without", "except", "skip", "avoid", "instead", "niet", "geen", "nooit", "zonder", "behalve",
    ]
    private static let after: Set<String> = [
        "¶", "i", "ik", "about", "on", "over", "from", "van", "by", "say", "says", "said", "in", "to", "for", "as", "als", "and", "en", "that", "which",
        "with", "met", "does", "is", "last", "yesterday", "this", "earlier", "just", "has", "zei", "zegt", "voor", "naar", "into",
    ]
    // He says he saw it, or names a thing and when: not only a date in the work ("orders created last week").
    static func recalls(_ query: String) -> Bool {
        let w = Pointing.tokens(query)
        return Judge.describes(w) && (Judge.saw(w) || Judge.immediate(w) || !mentions(words(query)).isEmpty)
    }
    // One page he refers to is of this very sort.
    static func fits(_ mentions: [Mention], _ e: Entry) -> Bool { mentions.contains { $0.noun.fits(e) } }
    // Every word he names a page by is on it. One that is not ("the Verge piece on what caused the outage" beside its
    // follow-up) can mean a sibling he saw another time: that page waits for his Tab.
    // `pointed`: he also points at it, so "that post for the launch" says what it is for.
    static func covers(_ words: [String], _ e: Entry, pointed: Bool = false) -> Bool {
        let own = Set(Pointing.tokens(e.title + " " + e.site + " " + (URL(string: e.url)?.path ?? "") + " " + e.text))
        return mentions(words).allSatisfy { m in
            var phrase = m.qualifiers
            let rest = words[m.end...].prefix { $0 != "¶" }
            // "The post on hooks", and "that post i saw about hooks". "About an hour ago" is a time.
            if let at = rest.first.map({ (pointed ? ["about", "over"] : ["about", "on", "over", "for"]).contains($0) }) == true ? rest.startIndex
                : rest.firstIndex(where: { ["about", "over"].contains($0) }) {
                phrase += rest[(at + 1)...].prefix { !["i", "from", "van"].contains($0) }
            }
            return phrase.allSatisfy { w in
                w.count < 3 || Pointing.common(w) || ["hour", "hours", "minute", "minutes", "day", "days", "weeks", "couple"].contains(w) || e.site.contains(w) || own.contains { Pointing.close(w, $0) || Pointing.akin(w, $0) }
            }
        }
    }
    // A page of another sort than every page he refers to.
    static func excludes(_ mentions: [Mention], _ e: Entry) -> Bool {
        !mentions.isEmpty && mentions.allSatisfy { $0.noun.excludes(e) }
    }
    // Names the page by its sort and its subject without saying he saw it: "link the synthesizer article in the pitch".
    // Work on a thing of his own ("update the react docs") is no reference.
    // `making`: the verb is about something else he wants made from it ("make that article into a tweet").
    static func refers(_ words: [String], to e: Entry, making: Bool = false) -> Bool {
        mentions(words).contains { m in
            let verb = m.start > 0 ? words[m.start - 1] : "¶"
            return m.noun.fits(e) && (making && ["make", "maak"].contains(verb) || !["update", "write", "rewrite", "improve", "edit", "add", "create", "make", "build", "delete", "remove", "rename",
                                       "publish", "deploy", "design", "schrijf", "maak", "verbeter", "post", "ship"].contains(verb))
        }
    }

    static func unique(_ words: [String], among candidates: [Entry]) -> Int? {
        let found = matching(words, among: candidates)
        return found.count == 1 ? found[0] : nil
    }
    static func matching(_ words: [String], among candidates: [Entry]) -> [Int] {
        guard !candidates.isEmpty, Set(words).isDisjoint(with: [
            "not", "never", "without", "except", "avoid", "skip", "instead", "both", "either",
            "regarding", "called", "named", "containing", "featuring",
        ]), !words.indices.contains(where: { words[$0] == "other" && !words.dropFirst($0).starts(with: ["other", "day"]) })
        else { return [] }
        let matches: [Int]
        if let hint = request(words) {
            matches = candidates.indices.filter { hint.matches(candidates[$0]) }
        } else {
            // “Open in Numbers” can distinguish two sheets. A named app has
            // to match the actual foreground observation, not the file title.
            guard let index = words.lastIndex(of: "in"), index > 0, words[index - 1] == "open" else { return [] }
            matches = candidates.indices.filter {
                let app = Pointing.tokens(candidates[$0].app)
                guard candidates[$0].kind == "focus", !app.isEmpty, words[(index + 1)...].starts(with: app) else { return false }
                let phrase = Array(words[..<index]) + words.dropFirst(index + 1 + app.count)
                return request(phrase)?.matches(candidates[$0]) == true
            }
        }
        // One he may not have still counts against the others being the only one.
        return matches.allSatisfy { Draft.permitsImage(candidates[$0]) } ? matches : []
    }

    static let actions: Set<String> = [
        "use", "apply", "add", "cite", "link", "put", "summarize", "show", "check", "list",
        "tell", "pull", "turn", "rewrite", "fix", "compare", "update", "follow", "change", "make", "build",
        "copy", "take", "match", "implement", "set", "do", "explain", "maak", "doe", "zet", "bouw", "gebruik",
    ]

    private static func request(_ words: [String]) -> SourceHint? {
        func at(_ i: Int, _ choices: Set<String>) -> Bool { words.indices.contains(i) && choices.contains(words[i]) }
        // The store determines the interval. Require the time phrase right
        // here, so “asked Codex to change billing yesterday” is not topicless.
        func timeEnd(_ i: Int) -> Int? {
            guard words.indices.contains(i) else { return nil }
            if at(i, ["last", "this"]), at(i + 1, Judge.times(words[i])) { return i + 2 }
            if at(i, ["earlier", "yesterday"]), at(i + 1, ["today", "morning", "afternoon", "evening", "night"]) { return i + 2 }
            if at(i, ["today"]) || words[i] != "ago" && Judge.dated([words[i]]) { return i + 1 }
            let prefix = words.dropFirst(i).prefix(6)
            if prefix.starts(with: ["the", "other", "day"]) || prefix.starts(with: ["day", "before", "yesterday"]) { return i + 3 }
            guard let end = prefix.firstIndex(of: "ago"), end > i,
                  at(end - 1, ["second", "seconds", "minute", "minutes", "moment", "moments", "hour", "hours",
                               "day", "days", "week", "weeks", "month", "months"]),
                  (i..<(end - 1)).allSatisfy({ at($0, ["a", "an", "about", "around", "few", "couple", "of", "half",
                                                           "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"])
                    || words[$0].allSatisfy(\.isNumber) }) else { return nil }
            return end + 1
        }
        func ends(_ i: Int, repeatPrompt: Bool = false) -> Bool {
            if i == words.count || at(i, ["¶", "as", "als", "say", "says", "said"]) || at(i, ["please", "thanks", "here"]) && i + 1 == words.count { return true }
            if repeatPrompt, words.contains(where: { ["repeat", "redo", "same"].contains($0) }),
               at(i, ["for"]) || words.dropFirst(i).starts(with: ["but", "for"]) || words.dropFirst(i).starts(with: ["this", "time", "for"]) {
                return true
            }
            if at(i, ["to", "in"]) && at(i + 1, ["the", "our", "this"]) || at(i, ["for"]) && at(i + 1, ["this", "that", "it"]) {
                return true
            }
            if at(i, ["before", "when", "while"]), at(i + 1, ["we", "you", "i"]) { return true }
            let action = at(i, ["and", "to"]) ? i + 1 : i
            return at(action, actions)
        }
        func viewed(_ i: Int) -> Bool {
            guard at(i, ["i"]) else { return false }
            var j = i + 1
            while j <= i + 2 && at(j, ["just", "was", "had", "have"]) { j += 1 }
            guard at(j, Judge.seeing) || at(j, ["on"]) && at(j - 1, ["had", "was"]) else { return false }
            j += 1
            if at(j - 1, ["looking", "looked"]) && at(j, ["at", "up"]) || at(j - 1, ["listened"]) && at(j, ["to"]) { j += 1 }
            return ends(timeEnd(j) ?? j)
        }
        // “About a week ago” modifies the time. “About the release” names a topic.
        for i in words.indices where words[i] == "about" {
            guard words.dropFirst(i + 1).prefix(4).contains("ago") else { return nil }
        }
        for i in words.indices {
            if at(i, ["i"]), at(i + 1, ["asked", "told"]), at(i + 2, ["codex", "claude"]),
               (at(i - 1, ["what"]) || at(i - 1, ["thing"]) && at(i - 2, ["same"])) {
                let end = i + (at(i + 3, ["code"]) ? 4 : 3)
                if end == words.count || timeEnd(end).map({ ends($0, repeatPrompt: true) }) == true { return .prompt(words[i + 2]) }
            }
            if at(i, ["my"]), at(i + 1, ["codex", "claude"]) {
                let end = i + (at(i + 2, ["code"]) ? 3 : 2)
                if at(end, ["request", "prompt"]), at(end + 1, ["from"]),
                   let stop = timeEnd(end + 2), ends(stop, repeatPrompt: true) { return .prompt(words[i + 1]) }
            }
            guard determiners.contains(words[i]), i + 2 <= words.count else { continue }
            for end in (i + 2)...min(i + 6, words.count) {
                guard let hint = kind(Array(words[(i + 1)..<end])) else { continue }
                let earlier = at(end, ["from", "van"]) && timeEnd(end + 1).map { ends($0) } == true
                // “Yesterday I had open the docs page”. The place to put it, “use it in the docs”, is no source.
                let seen = i > 0 && (Judge.seeing.contains(words[i - 1]) || i > 1 && at(i - 1, ["at", "up", "to"]) && Judge.seeing.contains(words[i - 2]))
                let afterTime = seen && ends(end) && Judge.describes(Array(words.prefix(i)))
                if viewed(end) || earlier || afterTime { return hint }
            }
        }
        return nil
    }

    private static func kind(_ words: [String]) -> SourceHint? {
        let phrase = words.joined(separator: " ")
        switch phrase {
        case "spreadsheet", "sheet": return .file([.spreadsheet, .commaSeparatedText, .tabSeparatedText])
        case "slides", "presentation", "deck": return .file([.presentation, .pdf])
        case "document", "doc": return .document
        case "image", "picture", "photo": return .file([.image])
        case "pdf": return .file([.pdf])
        case "folder": return .folder
        default:
            // "The bug report on github": the site after the noun qualifies it too.
            var words = words, after = [String]()
            if words.count > 2, words[words.count - 2] == "on" { after = [words.last!]; words.removeLast(2) }
            guard Set(words).isDisjoint(with: joins) else { return nil }
            for k in (1...3).reversed() where words.count >= k {
                guard let n = noun(words.suffix(k).joined(separator: " ")), n.file == nil else { continue }
                return .page(n, qualifiers: words.dropLast(k) + after)
            }
            if words.count == 2, words[1] == "file" { return .code(words[0]) }
            return nil
        }
    }

    private func matches(_ entry: Entry) -> Bool {
        switch self {
        case .prompt(let agent):
            return entry.isPrompt && Pointing.tokens(entry.app).first == agent
        case .folder:
            return entry.kind == "focus" && entry.app == "Finder"
        case .page(let noun, let qualifiers):
            guard noun.fits(entry) else { return false }
            // "The stack overflow question", "the lego podcast": what else he calls it is in its address or its title.
            let site = entry.site.replacingOccurrences(of: ".", with: " "), title = Pointing.tokens(entry.title)
            return qualifiers.allSatisfy { q in
                q.count > 1 && site.contains(q) || q == "x" && Pointing.Description.status(entry) || title.contains { Pointing.close(q, $0) }
            }
        default:
            guard entry.kind == "focus" else { return false }
            // Read only the title. No access to a file or its contents.
            for part in entry.title.lowercased().split(whereSeparator: { $0.isWhitespace || "—–|".contains($0) }) {
                guard let dot = part.lastIndex(of: ".") else { continue }
                let ext = String(part[part.index(after: dot)...])
                guard !ext.isEmpty, ext.count <= 12, let type = UTType(filenameExtension: ext) else { continue }
                switch self {
                case .file(let types): if types.contains(where: type.conforms(to:)) { return true }
                case .document:
                    if (type.conforms(to: .text) || type.conforms(to: .compositeContent)),
                       ![UTType.sourceCode, .spreadsheet, .presentation].contains(where: type.conforms(to:)) { return true }
                case .code(let language):
                    if language == "typescript" && ["ts", "tsx"].contains(ext)
                        || type.conforms(to: .sourceCode) && (language == ext || Pointing.tokens(type.identifier).contains(language)) { return true }
                default: break
                }
            }
            return false
        }
    }
}

// Time words, "I saw" and the nouns above decide where to look, so a slip in one of them, or Dutch, hid the page.
// Only these words change; the subject, links and code stay as he typed them.
enum Cues {
    private static let dutch: [String: String] = [
        "gisteren": "yesterday", "gisteravond": "last night", "gisterenavond": "last night", "gisterochtend": "yesterday morning",
        "gistermorgen": "yesterday morning", "gistermiddag": "yesterday afternoon", "eergisteren": "two days ago", "vanochtend": "this morning",
        "vanmorgen": "this morning", "vanmiddag": "this afternoon", "vandaag": "today", "zojuist": "just", "zonet": "just", "daarnet": "just",
        "laatst": "the other day", "vannacht": "last night", "vanavond": "this evening",
    ]
    // Dutch words that are also English, or too short to stand alone: only beside clear Dutch.
    private static let among: [String: String] = [
        "net": "just", "maandag": "monday", "dinsdag": "tuesday", "woensdag": "wednesday", "donderdag": "thursday", "vrijdag": "friday",
        "zaterdag": "saturday", "zondag": "sunday",
    ]
    private static let clear: Set<String> = Set(dutch.keys).union(["eerder", "ik", "een", "het", "niet", "naar", "voor", "deze", "zoals", "gebruik", "maak", "die", "dat"])
    private static let spelled = [
        "yesterday", "earlier", "morning", "afternoon", "tweet", "twitter", "video", "article", "podcast", "episode", "recipe", "dashboard", "listing",
        "changelog", "release", "issue", "paper", "request", "question", "document", "documentation", "reference", "tutorial", "spreadsheet",
        "presentation", "repository", "calculator", "gisteren", "vanochtend", "gisteravond",
    ]
    private static let real: Set<String> = ["tissue", "particle", "mourning", "papier", "caper", "taper", "vide", "tweed", "sweet", "bequest", "linting", "preference",
                                            "preferences"]

    static func english(_ draft: String) -> String {
        let plain = Set(Pointing.tokens(draft)), isDutch = plain.intersection(clear).count >= 2 || !plain.isDisjoint(with: dutch.keys)
            || !plain.isDisjoint(with: ["geleden", "vorige", "afgelopen"])
        var before = ""
        func cue(_ word: String) -> String {
            let low = word.lowercased()
            defer { before = low }
            if low == "laatst", before == "het" { return word }  // "voor het laatst": for the last time
            if let w = dutch[low] ?? (isDutch ? among[low] : nil) { return w }
            guard low.count >= 5, !spelled.contains(low), !real.contains(low), let w = spelled.first(where: { Pointing.close(low, $0) }),
                  low.dropLast() != w else { return word }  // "tweets", "released": another form, not a slip
            return dutch[w] ?? w
        }
        // A word in a link, a path or code ("video.swift", "/article/") is never a cue.
        var out = draft.split(separator: " ", omittingEmptySubsequences: false).map { piece -> String in
            let core = piece.drop { !$0.isLetter }.prefix { $0.isLetter }
            guard !core.isEmpty, !piece[..<core.startIndex].contains(where: { $0.isNumber || "/@#`".contains($0) }),
                  piece[core.endIndex...].allSatisfy({ ",.;:!?)\"”'’\n".contains($0) }) else { return String(piece) }
            return piece[..<core.startIndex] + cue(String(core)) + piece[core.endIndex...]
        }.joined(separator: " ")
        guard isDutch else { return out }
        // "die ik gisteren zag", "ik las net", "ik open had": the verb of seeing goes where English has it.
        for (pattern, with) in [
            // "Die ik eerder zag", "die van eerder". On its own it is "sooner": "de zending moet eerder weg".
            (#"(?i)\beerder (?=(?:zag|las|keek|bekeek|had|heb|gezien|gelezen|open)\b)"#, "earlier "), (#"(?i)\bvan eerder\b"#, "van earlier"),
            (#"(?i)\b(?:vorige|afgelopen) week\b"#, "last week"), (#"(?i)\b(?:vorige|afgelopen) maand\b"#, "last month"),
            (#"(?i)\b(?:een )?kwartier(?:tje)? geleden\b"#, "15 minutes ago"), (#"(?i)\b(?:een )?half ?uur(?:tje)? geleden\b"#, "30 minutes ago"),
            (#"(?i)\b(een|twee|drie|vier|vijf|zes|zeven|acht|\d+|paar) (minuut|minuten|uur|dag|dagen|week|weken|maand|maanden) geleden\b"#, "$1 $2 ago"),
            (#"(?i)\bik ((?:(?:yesterday|today|earlier|just|last night|this|morning|afternoon|two days ago|the other day|\w+ \w+ ago|van|al|nog) )*)(?:zag|las|keek|bekeek|zat te lezen|zat te kijken|had gezien|heb gezien|gezien had|gezien heb|gelezen heb|gelezen had|heb gelezen|open had|had open|had openstaan|open had staan|luisterde|hoorde)\b"#, "i saw $1"),
            (#"(?i)\bik (?:zag|las|keek|bekeek|had) ((?:yesterday|earlier|just|last night|this morning) )"#, "i saw $1"),
        ] { out = out.replacingOccurrences(of: pattern, with: with, options: .regularExpression) }
        for (a, b) in [("een", "one"), ("twee", "two"), ("drie", "three"), ("vier", "four"), ("vijf", "five"), ("zes", "six"), ("zeven", "seven"), ("acht", "eight"), ("paar", "few"),
                       ("minuut", "minute"), ("minuten", "minutes"), ("uur", "hours"), ("dag", "day"), ("dagen", "days"), ("weken", "weeks"), ("maand", "month"), ("maanden", "months")] {
            out = out.replacingOccurrences(of: "(?i)\\b\(a)\\b(?=(?: \\w+)? ago\\b)", with: b, options: .regularExpression)
        }
        return out
    }
}
