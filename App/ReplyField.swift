import AppKit
import ApplicationServices
import Carbon

// The conversation above a reply box, from what Accessibility shows on screen. Chat apps put the user's own
// messages on the right; that is how a line is known to be theirs. Everything else is "on screen".
enum ThreadLayout {
    // Screen coordinates, origin top left. `mine`: who wrote it when the app says so (WhatsApp's labels), else nil.
    struct Piece: Equatable {
        var text: String; var frame: CGRect; var mine: Bool? = nil
        var chat: String?
        // The message alone, without who and when.
        var words: String? = nil
    }

    // A WhatsApp bubble's label (ChatBubble) as a piece: the other side with who and when, his own words alone.
    static func bubble(_ label: String, frame: CGRect, identified: Bool = true) -> Piece? {
        guard label.utf8.count <= 32_768, let b = ChatBubble.parse(label), !b.isCall, !secret(label) else { return nil }
        // A voice message names neither chat nor sender. `transcript` gives it the chat of the others.
        if b.chat.isEmpty { return identified && b.kind == "voice message" ? Piece(text: "[voice message]", frame: frame, mine: b.mine) : nil }
        guard identified || !b.time.isEmpty else { return nil }
        // A forwarded message is on my side but isn't an example of my writing.
        let authored = b.kind == "message" && !b.forwarded && b.body != "[deleted]"
        let text = !b.mine ? b.line : authored ? b.text : b.body
        return Piece(text: ReplyText.excerpt(text, limit: 2000), frame: frame, mine: b.mine, chat: b.chat, words: b.text)
    }

    // A message that stays on this Mac: by its topic, by a secret's value in any language, or by the words AX.secure knows
    // and the topics do not. Its "one time" is left out: "we met one time". A one-time code is a topic.
    static func secret(_ label: String) -> Bool {
        !StyleBook.usable(label) || AgentText.secret(label)
            || ["wachtwoord", "passwort", "passphrase", "secret key", "access token", "api key", "two-factor"].contains(where: label.lowercased().contains)
    }

    // Stands in the thread where a private message was left out: "Tulip88Gate" under it is the answer to "what is the
    // password?" (ReplyContext.answersSecret). StyleBook.usable refuses it, so it is never sent, learned or taken for words.
    static let mark = "[not saved]"
    static func mark(_ frame: CGRect, _ label: String = "") -> Piece {
        let b = label.utf8.count <= 32_768 ? ChatBubble.parse(label) : nil
        return Piece(text: mark, frame: frame, mine: b?.mine, chat: b.flatMap { $0.chat.isEmpty ? nil : $0.chat })
    }

    // The Mac app reuses its window and composer. During a switch the tree can show two chats.
    static func chat(in pieces: [Piece]) -> String? {
        guard let chat = pieces.first?.chat, !chat.isEmpty, pieces.allSatisfy({ $0.chat == chat }) else { return nil }
        return chat
    }

    // Validate identity before discarding overlapping rows. A disappearing
    // transcript while switching chats is different from a new, empty chat.
    static func transcript(_ raw: [Piece]) -> [Piece]? {
        guard !raw.isEmpty else { return [] }
        guard let chat = chat(in: raw.filter { $0.chat != nil }) else { return nil }
        let all = raw.map { var p = $0; p.chat = chat; return p }, read = all.filter { $0.text != mark }, visible = unstacked(read)
        return visible.isEmpty && !read.isEmpty ? nil : visible + all.filter { $0.text == mark }
    }

    // Text scrolled out of a list keeps a frame clamped to the list's visible edge (Chrome, lab guest 19 Dec: 30 older
    // messages piled on one row above the visible ones). Text on one row never overlaps: pieces that start on the same
    // row and overlap there go. ponytail: O(n²) over at most 700 pieces.
    static func unstacked(_ pieces: [Piece]) -> [Piece] {
        let f = pieces.map(\.frame)
        return pieces.indices.filter { i in
            !f.indices.contains { j in j != i && abs(f[j].minY - f[i].minY) < 1 && f[j].minX < f[i].maxX && f[i].minX < f[j].maxX }
        }.map { pieces[$0] }
    }

    // Above the box, in its column. Screens above the main one have negative coordinates, so it starts far up, never at 0.
    static func above(_ field: CGRect) -> CGRect { CGRect(x: field.minX - 40, y: field.minY - 100_000, width: field.width + 80, height: 100_004) }
    private static func inside(_ r: CGRect, _ column: CGRect) -> Bool {
        r.maxY <= column.maxY && r.width > 0 && min(r.maxX, column.maxX) - max(r.minX, column.minX) >= r.width * 0.5
    }

    // The elements of a page, from the box upwards and then what is under it: when the time or the budget runs out the
    // oldest is missing, never the newest. A container out of view is skipped with all it holds, and what stands beside
    // the column comes last. `visit` gets what its containers show of an element and returns its children. False: it ended
    // before all in the column was seen.
    @discardableResult static func walk<E>(_ root: (E, CGRect), shows: CGRect, field: CGRect, limit: Int = 700, more: () -> Bool = { true },
                        visit: (E, CGRect, CGRect) -> [(E, CGRect)]) -> Bool {
        typealias Item = (e: E, box: CGRect, shows: CGRect)
        var above: [Item] = [(root.0, root.1, shows)], rest = [Item](), visits = 0
        while visits < limit, more(), let next = above.popLast() ?? rest.popLast() {
            visits += 1
            // A container too small to be a pane or list (a zero or misreported frame) clips nothing.
            func small(_ r: CGRect) -> Bool { r.width < 40 || r.height < 40 }
            let inner = small(next.box) ? next.shows : next.shows.intersection(next.box)
            var near = [Item](), under = [Item]()
            for (e, box) in visit(next.e, next.box, inner) where small(box) || inner.intersects(box) {
                if box.isEmpty { near.append((e, box, inner)) }
                else if box.maxX < field.minX - 40 || box.minX > field.maxX + 40 { rest.insert((e, box, inner), at: 0) }
                else if box.minY >= field.maxY - 4 { under.append((e, box, inner)) }
                else { near.append((e, box, inner)) }
            }
            func end(_ i: Item) -> CGFloat { i.box.isEmpty ? field.minY : i.box.maxY }
            above += near.sorted { end($0) < end($1) }
            rest += under.sorted { $0.box.minY > $1.box.minY }
        }
        return above.isEmpty && more()
    }

    // The newest message, when it is one that was left out: an answer to what stands above it is an answer to the wrong one.
    // `post`: the same under a public post. That is nobody's private message, and it still goes nowhere.
    enum Newest: String { case secret = "Newest message is private", unread = "Couldn’t read the newest message", post = "This post can’t be used" }
    static func newest(_ left: [(box: CGRect, secret: Bool)], after pieces: [Piece], field: CGRect) -> Newest? {
        let column = above(field)
        guard let last = left.filter({ inside($0.box, column) }).max(by: { $0.box.minY < $1.box.minY }),
              !pieces.contains(where: { inside($0.frame, column) && $0.frame.minY >= last.box.minY && $0.text != mark && ($0.mine != nil || !noise($0.text)) })
        else { return nil }
        return last.secret ? .secret : .unread
    }

    // He chose Reply on one message: WhatsApp shows it again between the last message and the box. Only the words of a
    // message in view count, so "typing…" or a list of names there says nothing.
    static func quoted(_ strip: [Piece], in pieces: [Piece]) -> Piece? {
        func flat(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let rows = pieces.sorted { $0.frame.minY < $1.frame.minY }
        for t in strip.map({ flat($0.text) }) {
            let cut = t.hasSuffix("…"), start = cut ? flat(String(t.dropLast())) : t
            guard start.count >= 2, let p = rows.last(where: { let w = flat($0.words ?? ""); return cut ? w.hasPrefix(start) : w == t }) else { continue }
            return p == rows.last ? nil : p
        }
        return nil
    }

    static func clock(_ t: String) -> Bool {
        t.range(of: #"^\d{1,2}[:.]\d{2}(\s?[ap]\.?m\.?)?$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
    // Page furniture by its words that can also be a whole message: "14:30", "250", "friday", one emoji.
    private static func short(_ t: String) -> Bool {
        t.count == 1 && t.first.map(Style.isEmoji) == true
            || t.range(of: #"^(\d[\d:.,]*|today|yesterday|(mon|tues|wednes|thurs|fri|satur|sun)day)$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
    // In a chat such a message has its own time to the right on its row, on one side. The day over the messages stands in
    // the middle. An emoji alone is drawn large, a reaction small.
    private static func answer(_ p: Piece, among all: [Piece], _ column: CGRect) -> Bool {
        let t = p.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard short(t) else { return false }
        if p.frame.height >= 24, t.first.map(Style.isEmoji) == true { return true }
        return all.contains { q in
            clock(q.text.trimmingCharacters(in: .whitespacesAndNewlines)) && (-1...60).contains(q.frame.minX - p.frame.maxX)
                && abs(q.frame.midY - p.frame.midY) < 10 && abs((p.frame.minX + q.frame.maxX) / 2 - column.midX) > column.width * 0.1
        }
    }

    static func noise(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count < 2 || t.allSatisfy({ $0.isNumber || $0.isPunctuation || $0.isWhitespace }) || clock(t) { return true }
        return ["today", "yesterday", "seen", "delivered", "read", "edited", "reply", "like", "repost", "share", "more", "send", "message",
                "type a message", "write a message…", "write a message...", "post your reply"].contains(t.lowercased())
    }

    // Pieces above the field and inside its column, oldest first, joined into lines. `sided`: who wrote each line,
    // from which side of the column it sits on. `pane`: the conversation, where the box stands between buttons and is narrower.
    static func lines(_ pieces: [Piece], field: CGRect, sided: Bool, pane: CGRect? = nil, limit: Int = 40) -> [ThreadLine] {
        var column = above(field)
        if let pane { column.origin.x = pane.minX; column.size.width = pane.width }
        let there = pieces.filter { inside($0.frame, column) }
        let kept = there.filter { $0.mine != nil || !noise($0.text) || sided && answer($0, among: there, column) }.sorted { abs($0.frame.minY - $1.frame.minY) < 3 ? $0.frame.minX < $1.frame.minX : $0.frame.minY < $1.frame.minY }
        func side(_ r: CGRect) -> Bool? {
            guard sided else { return nil }
            let w = column.width
            if r.minX > column.minX + w * 0.25 && r.midX > column.midX { return true }
            if r.minX < column.minX + w * 0.2 { return false }
            return nil
        }
        var out = [ThreadLine](), last: CGRect?
        for p in kept {
            let text = p.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let mine = p.mine ?? side(p.frame), alone = p.mine != nil || p.text == mark
            if !alone, let prev = last, let tail = out.last, tail.mine == mine, p.frame.minY - prev.maxY <= 8 {
                let sameRow = abs(p.frame.minY - prev.minY) < 3
                out[out.count - 1].text += (sameRow ? " " : "\n") + text
            } else {
                out.append(ThreadLine(mine: mine, text: text))
            }
            // Only join fragments. Separate bubbles can have different privacy and authorship.
            last = alone ? nil : p.frame
        }
        return Array(out.suffix(limit))
    }

    // LinkedIn messaging draws every message on the left under its sender's name and time; a shared post sits inside
    // the message as a card under its author's name and connection degree. The page and profile header above the first
    // message, day separators and the card's links are not messages. The person in the conversation header is Them;
    // another sender is the user. Without a sender header this is no LinkedIn chat: nil, the plain layout applies.
    static func linkedin(_ pieces: [Piece], field: CGRect) -> [ThreadLine]? {
        let column = above(field)
        // A browser may give the space or the bullet between name and time a piece of its own: those go.
        let kept = pieces.filter { column.intersection($0.frame).width >= $0.frame.width / 2 && $0.frame.maxY <= column.maxY
            && !$0.text.trimmingCharacters(in: CharacterSet(charactersIn: "•·").union(.whitespacesAndNewlines)).isEmpty }
            .sorted { abs($0.frame.minY - $1.frame.minY) < 4 ? $0.frame.minX < $1.frame.minX : $0.frame.minY < $1.frame.minY }
        func next(_ i: Int) -> String? {
            guard i + 1 < kept.count, abs(kept[i + 1].frame.midY - kept[i].frame.midY) < 6, kept[i + 1].frame.minX > kept[i].frame.minX else { return nil }
            return kept[i + 1].text.trimmingCharacters(in: CharacterSet(charactersIn: "•·").union(.whitespaces))
        }
        func time(_ s: String?) -> Bool { s?.range(of: #"^\d{1,2}[:.]\d{2}(\s?[AaPp]\.?[Mm]\.?)?$"#, options: .regularExpression) != nil }
        func degree(_ s: String?) -> Bool { s.map { ["1st", "2nd", "3rd", "3rd+"].contains($0) } ?? false }
        // Chrome may combine the sender and timestamp (or a shared post's author and degree)
        // into one accessible label. Only a bullet or a line break separates them inside a label.
        func heading(_ i: Int) -> (name: String, message: Bool, count: Int)? {
            let t = kept[i].text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let suffix = next(i), time(suffix) || degree(suffix) { return (t, time(suffix), 2) }
            guard let cut = t.rangeOfCharacter(from: CharacterSet(charactersIn: "•·\n"), options: .backwards) else { return nil }
            let name = t[..<cut.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            let suffix = t[cut.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 100, time(suffix) || degree(suffix) else { return nil }
            return (name, time(suffix), 1)
        }
        guard let first = kept.indices.first(where: { heading($0)?.message == true }) else { return nil }
        let header = Set(kept[..<first].map { $0.text.trimmingCharacters(in: .whitespaces) })
        let skip = #"^(visit my website|view profile|follow|connect|like|reply|see more|…more|\.\.\.more|\d+[smhdw]\s*[•·]?|monday|tuesday|wednesday|thursday|friday|saturday|sunday|today|yesterday)$"#
        var groups = [(sender: String, text: String)]()
        var sender = "", body = [String](), shared: (author: String, text: [String])?, edge = CGFloat(0)
        func flush() {
            guard !sender.isEmpty else { return }
            var text = body.joined(separator: " ")
            if let s = shared { text = (text.isEmpty ? "" : text + " ") + "[shared \(s.author)'s post: \(s.text.joined(separator: " "))]" }
            if !text.isEmpty { groups.append((sender, text)) }
            body = []; shared = nil
        }
        var i = first
        while i < kept.count {
            let t = kept[i].text.trimmingCharacters(in: .whitespacesAndNewlines)
            if t == mark { flush(); if !sender.isEmpty { groups.append((sender, mark)) }; i += 1; continue }
            if let h = heading(i) {
                if h.message { flush(); sender = h.name; edge = kept[i].frame.minX }
                else { shared = (h.name, []) }
                i += h.count
                continue
            }
            // "14:30" or "friday" under the sender's name is what they wrote. A day between messages stands in the middle.
            let said = shared == nil && short(t) && abs(kept[i].frame.minX - edge) <= 24
            if !said, t.range(of: skip, options: [.regularExpression, .caseInsensitive]) != nil || noise(t) || time(t) { i += 1; continue }
            if shared != nil { shared!.text.append(t) } else { body.append(t) }
            i += 1
        }
        flush()
        // A group can have several other speakers. A missing name is not proof of authorship.
        let senders = Set(groups.map(\.sender)), partners = senders.intersection(header)
        let direct = senders.count == 2 && partners.count == 1
        let out = groups.map { g in
            ThreadLine(mine: partners.contains(g.sender) ? false : direct ? true : nil, text: "\(g.sender): \(g.text)")
        }
        return out.isEmpty ? nil : Array(out.suffix(40))
    }

    // On a post, the focused reply may be nested below a comment. Keep the parent post and
    // comment in reading order. Never use the next card or a suggested reply as the question.
    static func linkedinPost(_ pieces: [Piece], field: CGRect) -> [ThreadLine] {
        let controls = #"^(?:connect|follow|following|view profile|visit my website|.*\b(?:commented on this|likes this)|add a comment|add a reply|comment|reposts?|most relevant|most recent|load more comments|show more replies|see more|…more|… more|\d+\s+(?:reactions?|replies|comments?|reposts?)|\d+\s*(?:s|m|h|d|w|mo|yr)\s*[•·]?|[•·]?\s*(?:1st|2nd|3rd\+?))[\s.…]*$"#
        return lines(pieces.filter {
            $0.text.trimmingCharacters(in: .whitespacesAndNewlines).range(of: controls, options: [.regularExpression, .caseInsensitive]) == nil
        }, field: field, sided: false)
    }

    // Text in the field's column below it, top to bottom.
    static func below(_ pieces: [Piece], field: CGRect, limit: Int = 12) -> [String] {
        pieces.filter { p in
            let overlap = min(p.frame.maxX, field.maxX + 40) - max(p.frame.minX, field.minX - 40)
            return p.frame.minY >= field.maxY - 4 && p.frame.width > 0 && overlap >= p.frame.width * 0.5 && !noise(p.text)
        }.sorted { $0.frame.minY < $1.frame.minY }.prefix(limit).map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
}

// WhatsApp's window as the reader asks for it: Accessibility, or a made-up chat in the tests.
@MainActor protocol ChatTree {
    associatedtype Element
    func isBox(_ e: Element) -> Bool
    // The values of ReplyField.chatKeys. `late`: no answer within `wait` seconds.
    func values(_ e: Element, wait: Float) -> (late: Bool, values: [AnyObject]?)
    func label(_ e: Element, text: Bool) -> String
    func secure(_ e: Element) -> Bool
    // The last ones, the newest at the end. nil: no answer.
    func children(_ e: Element, _ limit: Int) -> [Element]?
}

// The focused text field of any app, the conversation above it and where it is. Insertion only, never Return.
@MainActor final class ReplyField {
    let app: Foreground
    let field: AXUIElement
    let window: AXUIElement
    let url: String
    // Set only by the lab harness, whose LinkedIn fixture is served from 127.0.0.1.
    var platform: ReplyPlatform
    let frame: CGRect
    // What the field held when read, and the part before the caret: the reply continues that.
    let initialText: String
    private let initialSelection: NSRange?
    let notes: String
    let typed: String
    // Where the caret was (a selection's end): the reply goes there.
    let caret: Int
    private(set) var thread = [ThreadLine]()
    private(set) var below = [String]()
    // What read() saw, kept for the lab harness's failure detail.
    private(set) var seen = [ThreadLayout.Piece]()
    let title: String
    let composer: Bool, aside: Bool
    private var incompleteChat = false
    // The time was up, or the page too long, before all above the box was seen: no words there is then no empty chat.
    private var cut = false
    // A message was left out of the thread for what it says.
    private var withheld = false
    // Set when the newest message could not be read: nothing is written then.
    private(set) var newest: ThreadLayout.Newest?
    // WhatsApp was busy, or that message has no words yet: another read can say more.
    private(set) var unsure = false
    var chatID: String? {
        guard platform == .whatsapp, !app.browser else { return nil }
        return ThreadLayout.chat(in: seen) ?? (canStart ? title : nil)
    }
    var canStart: Bool {
        guard composer, !(cut && thread.isEmpty) else { return false }
        guard platform == .whatsapp, !app.browser else { return true }
        // A generic WhatsApp window cannot identify an empty chat. Neither a
        // filtered transcript nor two overlapping chats is a new conversation.
        return seen.isEmpty && !incompleteChat && !title.isEmpty && title.caseInsensitiveCompare("WhatsApp") != .orderedSame
    }

    // Slack and Discord put the chat's name in the label of their box: "Message #search-team".
    private nonisolated static func named(_ role: String, _ cue: String) -> Bool {
        role == "AXTextArea" && cue.trimmingCharacters(in: .whitespaces).range(of: "^message (#|@|to )", options: .regularExpression) != nil
    }
    // Never for a reply: a search or address field, a shell, a source file. `classes` are the page's own, the only thing
    // that tells VS Code's shell and editors from its chat, which is an editor too.
    nonisolated static func refused(role: String, cue: String, classes: [String] = []) -> Bool {
        if role == "AXSearchField" || classes.contains("xterm-helper-textarea") || InputTarget.codeBoxes.contains(where: cue.contains) { return true }
        if classes.contains(where: ["native-edit-context", "monaco-mouse-cursor-text"].contains), !cue.trimmingCharacters(in: .whitespaces).hasPrefix("chat input") { return true }
        let cue = cue.replacingOccurrences(of: "research", with: "")
        return !named(role, cue) && ["search", "url field", "find in", "filter"].contains(where: cue.contains)
    }
    // Whether the side of a message says who wrote it. Slack and Discord draw everyone on the left. X has his on the right.
    nonisolated static func sided(_ platform: ReplyPlatform, bundle: String, url: String) -> Bool {
        let link = URL(string: url), path = link?.path ?? "", host = link?.host?.lowercased() ?? "", bundle = bundle.lowercased()
        if platform == .x { return ["/messages", "/i/chat"].contains { path == $0 || path.hasPrefix($0 + "/") } }
        return platform.sided && !["app.slack.com", "discord.com", "discordapp.com"].contains(where: host.hasSuffix)
            && !["com.tinyspeck.slack", "com.hnc.discord"].contains(where: bundle.hasPrefix)
    }
    // A site counts its unread messages in front of its title: "(2) Messaging". In an app the title can be the chat itself.
    nonisolated static func sameTitle(_ a: String, _ b: String, browser: Bool) -> Bool {
        a == b || browser && ReplyScreen.steadyTitle(a) == ReplyScreen.steadyTitle(b)
    }

    // A blank thread is useful only in a message body. Search, subject, recipient
    // and public comment fields can all be editable on the same screen.
    nonisolated static func composer(_ platform: ReplyPlatform, role: String, cue: String) -> Bool {
        let cue = cue.lowercased()
        guard platform != .other, platform != .agent, !["AXSearchField", "AXComboBox"].contains(role),
              named(role, cue) || !["search", "subject", "recipient", "address", "comment", "caption", "new post", "onderwerp"].contains(where: cue.contains)
        else { return false }
        if ["message body", "write a message", "type a message", "send a message", "start a message", "start a new message", "bericht schrijven",
            "typ een bericht", "compose message"].contains(where: cue.contains) { return true }
        return role == "AXTextArea" && (platform.sided || platform == .email || platform == .linkedin && cue.contains("message"))
    }

    // An address, a subject, a form or a new post beside what is on screen. A tap still writes there, nothing is prepared.
    nonisolated static func aside(_ platform: ReplyPlatform, role: String, cue: String, url: String, title: String) -> Bool {
        guard [.email, .linkedin, .x].contains(platform) else { return false }
        let path = URL(string: url)?.path ?? ""
        return ["AXTextField", "AXComboBox"].contains(role)
            || ["subject", "recipient", "onderwerp", "betreff", "want to talk about", "start a post", "new post"].contains(where: cue.lowercased().contains)
            || platform == .linkedin && (path.hasPrefix("/jobs") || path.contains("/edit/")) || platform == .x && path == "/home"
            || platform == .email && ["new message", "nieuw bericht", "neue nachricht"].contains(where: title.lowercased().hasPrefix)
    }

    nonisolated static let textRoles = ["AXTextArea", "AXTextField", "AXComboBox"]
    // Something he can type in.
    static func editable(_ e: AXUIElement) -> Bool {
        var settable: DarwinBoolean = false
        AXUIElementIsAttributeSettable(e, kAXSelectedTextAttribute as CFString, &settable)
        return settable.boolValue || textRoles.contains(AX.string(e, kAXRoleAttribute)) || AX.value(e, "AXEditable") as? Bool == true
    }

    // Where a box says what it is for. In the WhatsApp app also its own name: its search boxes carry a label in his language only,
    // and "ChatListView_SearchBar_TextField" and "TokenizedSearchBar_TextView" say it in every one.
    nonisolated static func labels(whatsapp: Bool) -> [String] {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, "AXDOMIdentifier", kAXSubroleAttribute] + (whatsapp ? [kAXIdentifierAttribute] : [])
    }

    init?(prefs: Preferences) {
        guard !prefs.paused, !Session.locked, AXIsProcessTrusted(), !IsSecureEventInputEnabled(), let app = Foreground.current,
              app.allowed(prefs), !app.terminal
        else { return nil }
        guard let window = AX.node(app.element, kAXFocusedWindowAttribute), let input = AX.node(app.element, kAXFocusedUIElementAttribute),
              !AX.secure(input) else { return nil }
        let role = AX.string(input, kAXRoleAttribute)
        guard Self.editable(input) else { return nil }
        let cue = Self.labels(whatsapp: !app.browser && ReplyPlatform.detect(app, url: "") == .whatsapp)
            .map { AX.string(input, $0) }.joined(separator: " ").lowercased()
        guard !Self.refused(role: role, cue: cue, classes: AX.value(input, "AXDOMClassList") as? [String] ?? []) else { return nil }
        var url = ""
        if app.browser {
            guard let page = AX.webArea(nil, focus: input, until: ProcessInfo.processInfo.systemUptime + 0.25) else { return nil }
            url = AX.string(page, "AXURL")
            // Private windows, excluded domains and unsafe links stay unread.
            guard recall_private_window(app.name + "\n" + AX.string(window, kAXTitleAttribute)) == 0, AX.browserKind(url, prefs) != nil
            else { return nil }
        }
        let box = AX.frame(input)
        guard !box.isEmpty else { return nil }
        self.app = app; self.field = input; self.window = window; self.url = url; self.frame = box
        title = AX.string(window, kAXTitleAttribute)
        let detected = ReplyPlatform.detect(app, url: url)
        platform = detected
        composer = Self.composer(detected, role: role, cue: cue)
        aside = Self.aside(detected, role: role, cue: cue, url: url, title: title)
        // A box whose text cannot be read, or whose caret lies past the text read (a lagging count), is refused, never
        // clamped: the reply would land before his words.
        guard let value = AX.text(input) else { return nil }
        let selection = AX.range(input, kAXSelectedTextRangeAttribute)
        guard let caret = Self.caret(selection, length: (value as NSString).length) else { return nil }
        initialText = value
        initialSelection = selection.map { NSRange(location: $0.location, length: $0.length) }
        self.caret = caret
        notes = (value as NSString).length <= 8000 ? value.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        typed = Self.typed(value, caret: caret)
    }
    // His words before the caret, however long the box is: a mail can hold the whole quote under them.
    nonisolated static func typed(_ value: String, caret: Int) -> String { String((value as NSString).substring(to: caret).suffix(8000)) }
    // The caret (a selection's end) inside a text of `length` UTF-16 units; nil when it lies past the text.
    nonisolated static func caret(_ selection: CFRange?, length: Int) -> Int? {
        guard let s = selection else { return length }
        let end = s.location + s.length
        return s.location >= 0 && s.length >= 0 && end <= length ? end : nil
    }

    // Visible text above the field: up to 700 elements or 250 ms, from the conversation pane
    // around the box (a page's navigation and chat list would use the budget up first), else the window or page.
    func read() {
        withheld = false; newest = nil; unsure = false; cut = false
        let deadline = ProcessInfo.processInfo.systemUptime + (platform == .linkedin ? 0.45 : 0.25)
        let page = app.browser ? AX.webArea(window, focus: field, until: deadline) ?? window : window
        let screen = AX.frame(window)
        let (root, articles) = Self.pane(around: field, box: frame, width: screen.width, stop: page, linkedin: platform == .linkedin, until: deadline)
        if platform == .whatsapp, !app.browser {
            let view = screen.intersection(CGRect(x: frame.minX - 40, y: screen.minY, width: frame.width + 80, height: frame.minY - screen.minY + 4))
            let chat = Self.chat(LiveChat(field: field), root, in: view) { !Task.isCancelled && ProcessInfo.processInfo.systemUptime < deadline }
            let read = Self.settle(chat, field: frame)
            incompleteChat = chat.incomplete || read.seen == nil
            withheld = chat.withheld
            seen = read.seen ?? []; newest = read.newest; below = read.below; unsure = read.unsure
            thread = ThreadLayout.lines(seen, field: frame, sided: true)
            if newest == nil, Self.answers(thread) { newest = .secret }
            return
        }
        // Each element with the part of the screen its containers show: a list scrolled past its top keeps the scrolled-out
        // text's real frames above the list (Chrome, lab guest 19 Dec), outside what the list shows.
        var pieces = [ThreadLayout.Piece](), left = [(box: CGRect, secret: Bool)]()
        func hide(_ box: CGRect) { withheld = true; left.append((box, true)) }
        cut = !ThreadLayout.walk((root, AX.frame(root)), shows: screen, field: frame, more: { ProcessInfo.processInfo.systemUptime < deadline }) { e, box, shows in
            if CFEqual(e, field) || AX.value(e, "AXHidden") as? Bool == true { return [] }
            // A message that says "password" is skipped as a password field is: left out for what it says.
            if AX.secure(e) { hide(box); return [] }
            let role = AX.string(e, kAXRoleAttribute)
            if !articles.isEmpty && Self.article(e, role: role) && !articles.contains(where: { CFEqual($0, e) }) { return [] }
            if ["AXTextField", "AXTextArea", "AXSearchField", "AXMenu", "AXMenuBar", "AXToolbar", "AXButton"].contains(role)
                || (AX.value(e, "AXEditable") as? Bool == true && role != "AXWebArea") { return [] }
            if role == "AXStaticText" {
                guard !box.isEmpty, shows.intersection(box).height >= box.height / 2 else { return [] }
                // WhatsApp's bubbles keep a label ("Message, <words>, <time>, Received from <name>"): who wrote it comes from
                // the label, not the side. A label that does not parse is left out.
                if AX.string(e, kAXIdentifierAttribute).hasPrefix("WAMessageBubble") {
                    let label = AX.string(e, kAXDescriptionAttribute)
                    if let piece = ThreadLayout.bubble(label, frame: box) { pieces.append(piece) }
                    else if !label.isEmpty, !StyleBook.usable(label) { hide(box) }
                    return []
                }
                let text = AX.words(e)
                if !text.isEmpty {
                    if platform == .linkedin, text.count > 2000, !StyleBook.usable(text) { hide(box); return [] }
                    let body = platform == .linkedin ? ReplyText.excerpt(text, limit: 2000) : String(text.prefix(2000))
                    pieces.append(.init(text: body, frame: box))
                }
                return []
            }
            guard let children = (AX.value(e, "AXVisibleChildren") ?? AX.value(e, kAXChildrenAttribute)) as? [AXUIElement] else { return [] }
            let column = shows.intersection(CGRect(x: frame.minX - 40, y: screen.minY, width: frame.width + 80, height: screen.height))
            // A long list keeps its visible end, not its oldest entries, within the same deadline.
            var shown = [(AXUIElement, CGRect)]()
            for c in children.suffix(400).reversed() {
                if shown.count == 60 || ProcessInfo.processInfo.systemUptime >= deadline { break }
                let own = Self.box(c)
                if children.count > 60, !own.intersects(shows) { continue }
                // Skip the inbox, rail and off-screen feed cards before traversing their children.
                if platform == .linkedin, !own.isEmpty, !own.intersects(column) { continue }
                shown.append((c, own))
            }
            return shown.reversed()
        }
        pieces = ThreadLayout.unstacked(pieces)
        let marked = pieces + left.map { ThreadLayout.mark($0.box) }
        if platform == .linkedin {
            thread = ThreadLayout.linkedin(marked, field: frame) ?? ThreadLayout.linkedinPost(marked, field: frame)
            below = []
        } else {
            // Without a pane of its own nothing says how wide X's conversation is, and so not who wrote what.
            let pane = platform == .x && !CFEqual(root, page) ? AX.frame(root) : nil
            let sided = Self.sided(platform, bundle: app.bundle, url: url) && (platform != .x || pane != nil)
            thread = ThreadLayout.lines(marked, field: frame, sided: sided, pane: sided ? pane : nil)
            below = ThreadLayout.below(pieces, field: frame)
        }
        // A mail is more than its last line, and any other page has no newest message.
        if [.whatsapp, .chat, .linkedin, .x].contains(platform) {
            newest = Self.newest(left, after: pieces, thread, field: frame, post: !message && !platform.sided)
        }
        seen = pieces
    }

    static func newest(_ left: [(box: CGRect, secret: Bool)], after pieces: [ThreadLayout.Piece], _ thread: [ThreadLine], field: CGRect, post: Bool) -> ThreadLayout.Newest? {
        let found = ThreadLayout.newest(left, after: pieces, field: field) ?? (thread.last.map { StyleBook.usable($0.text) } == false || answers(thread) ? .secret : nil)
        return post && found == .secret ? .post : found
    }
    // The newest message is the answer to a private one.
    static func answers(_ thread: [ThreadLine]) -> Bool { !thread.isEmpty && ReplyContext.answersSecret(thread.map(\.text), thread.count - 1) }

    fileprivate static func box(_ point: AnyObject, _ size: AnyObject) -> CGRect {
        var p = CGPoint.zero, s = CGSize.zero
        guard CFGetTypeID(point) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
              AXValueGetValue(point as! AXValue, .cgPoint, &p), AXValueGetValue(size as! AXValue, .cgSize, &s),
              p.x.isFinite, p.y.isFinite, s.width.isFinite, s.height.isFinite else { return .zero }
        return CGRect(origin: p, size: s)
    }
    // One request where AX.frame makes two: this one is asked for every element of a page.
    private static func box(_ e: AXUIElement) -> CGRect {
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(e, [kAXPositionAttribute, kAXSizeAttribute] as CFArray, [], &raw) == .success,
              let a = raw as? [AnyObject], a.count == 2 else { return .zero }
        return box(a[0], a[1])
    }

    // Discard offscreen rows and controls before asking for any words. A visible
    // candidate still has to pass AX.secure, including its label and subrole.
    static let chatKeys = [kAXRoleAttribute, "AXHidden", "AXEditable", "AXProtectedContent", kAXIdentifierAttribute,
                                   kAXPositionAttribute, kAXSizeAttribute]
    static func chatNode(_ a: [AnyObject], in clip: CGRect, view: CGFloat? = nil) -> (box: CGRect, identified: Bool, label: Bool)? {
        guard a.count == chatKeys.count, let role = a[0] as? String,
              !(1...3).contains(where: { a[$0] as? Bool == true }),
              !["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField", "AXPasswordField",
                "AXMenu", "AXMenuBar", "AXToolbar", "AXButton"].contains(role)
        else { return nil }
        var box = box(a[5], a[6])
        let identified = (a[4] as? String)?.hasPrefix("WAMessageBubble") == true
        if identified || role == "AXStaticText" {
            let visible = clip.intersection(box)
            // Half of it, or half the height of the conversation (`view`) for a message that is taller than that.
            guard !box.isEmpty, visible.height >= min(box.height, view ?? clip.height) / 2, visible.width >= box.width / 2 else { return nil }
            // Scrolled up a little, the last message runs on behind the box: it ends where the box begins.
            if identified, box.maxY > clip.maxY { box.size.height = clip.maxY - box.minY }
        } else if box.width >= 40, box.height >= 40, !clip.intersects(box) { return nil }
        return (box, identified, role == "AXStaticText")
    }

    // What a walk through WhatsApp's window found. `strip`: words that are no message.
    struct Chat {
        var pieces = [ThreadLayout.Piece](), strip = [ThreadLayout.Piece]()
        // Messages left out and where they stand: for what they say, or because they could not be read.
        var left = [(box: CGRect, secret: Bool)]()
        // Where something gave no answer and a message can stand that is newer than all that was read.
        var late = [CGRect]()
        var incomplete = false
        var withheld: Bool { left.contains(where: \.secret) }
        // Its row is below every message, or there is room for one under the last. Then an answer is worth a wait.
        func room(_ row: CGRect) -> Bool {
            let end = pieces.map(\.frame.maxY).max() ?? -.infinity
            return !pieces.contains { $0.frame.minY >= row.minY } || row.maxY - end >= 32
        }
    }
    // Catalyst puts the transcript in bubble descriptions. Walk the visible end first,
    // ignoring the sidebar, contact header, status text and composer. lines restores screen order.
    static func chat<T: ChatTree>(_ tree: T, _ root: T.Element, in view: CGRect, more: () -> Bool) -> Chat {
        // `row`: the smallest thing it is known to stand in. A row of one line is too low to clip by, and still says where.
        var out = Chat(), stack = [(e: root, clip: view, row: view, again: false)], visits = 0, patient = true
        while visits < 700, more(), let (e, clip, row, again) = stack.popLast() {
            visits += 1
            guard !clip.isEmpty, !tree.isBox(e), !again || out.room(row) else { continue }
            // WhatsApp is busy for a moment now and then. What did not answer is asked once more when all else is read, and
            // only if it can be the newest message. One longer wait in all.
            let said = tree.values(e, wait: again && patient ? 0.1 : 0.025)
            if again { patient = false }
            func silent() { if again { out.late.append(row) } else { stack.insert((e, clip, row, true), at: 0) } }
            guard let values = said.values else {
                out.incomplete = true
                if said.late { silent() }
                continue
            }
            guard let node = chatNode(values, in: clip, view: view.height) else { continue }
            let box = node.box
            // A bubble is judged by its words, below.
            if !node.identified, tree.secure(e) { out.incomplete = true; out.left.append((box, true)); out.pieces.append(ThreadLayout.mark(box)); continue }
            if node.identified || node.label {
                guard box.maxY <= view.maxY else { continue }
                let label = tree.label(e, text: node.label)
                if let p = ThreadLayout.bubble(label, frame: box, identified: node.identified) {
                    out.pieces.append(p)
                    continue
                }
                let message = node.identified || label.utf8.count > 32_768 || ChatBubble.parse(label)?.chat.isEmpty == false
                if message { out.incomplete = true }
                let words = node.label || !label.isEmpty
                let secret = !label.isEmpty && ThreadLayout.secret(label)
                // A photo on its way says how far it is, and a call or "Ann added Pat" is no message: none of them stops a reply.
                if message, words { if secret || label.isEmpty || ChatBubble.timed(label) && !ChatBubble.moving(label) { out.left.append((box, secret)) } }
                if message, secret { out.pieces.append(ThreadLayout.mark(box, label)) }
                else if words, !secret { out.strip.append(.init(text: label, frame: box)) }
                if words { continue }
            }
            let inner = box.width < 40 || box.height < 40 ? clip : clip.intersection(box)
            // A list that does not say what is in it is not an empty one.
            guard more(), let children = tree.children(e, min(400, 700 - visits)) else { out.incomplete = true; silent(); continue }
            let here = clip.intersection(box), place = here.width < 40 || here.height < 12 ? row : here
            stack.append(contentsOf: children.map { ($0, inner, place, false) })
            if stack.count > 700 { stack.removeFirst(stack.count - 700) }
        }
        // Out of time: what is left was not read, and what was to be asked again gave no answer.
        if !stack.isEmpty { out.incomplete = true }
        out.late += stack.filter { $0.again && out.room($0.row) }.map(\.row)
        return out
    }
    // What the walk comes to: the messages (nil: they do not say which chat this is), the newest one when it was left out, the
    // one he chose Reply on, and whether another read can say more.
    static func settle(_ chat: Chat, field: CGRect) -> (seen: [ThreadLayout.Piece]?, newest: ThreadLayout.Newest?, below: [String], unsure: Bool) {
        let seen = ThreadLayout.transcript(chat.pieces), end = seen?.map(\.frame.maxY).max() ?? field.minY
        var newest = ThreadLayout.newest(chat.left + chat.late.map { ($0, false) }, after: seen ?? [], field: field)
        let empty = seen?.isEmpty != false
        // Nothing read at all is a chat that could not be read, not its newest message.
        if empty, newest == .unread { newest = nil }
        let quoted = ThreadLayout.quoted(chat.strip.filter { $0.frame.minY >= end - 2 }, in: seen ?? [])
        return (seen, newest, quoted.map { ["The user is answering this message: " + $0.text] } ?? [],
                newest == .unread || newest == nil && (empty ? chat.incomplete : !chat.late.isEmpty))
    }
    private struct LiveChat: ChatTree {
        let field: AXUIElement
        func isBox(_ e: AXUIElement) -> Bool { CFEqual(e, field) }
        func values(_ e: AXUIElement, wait: Float) -> (late: Bool, values: [AnyObject]?) {
            AXUIElementSetMessagingTimeout(e, wait)
            var raw: CFArray?
            let status = AXUIElementCopyMultipleAttributeValues(e, ReplyField.chatKeys as CFArray, [], &raw)
            return (status == .cannotComplete, status == .success ? raw as? [AnyObject] : nil)
        }
        func label(_ e: AXUIElement, text: Bool) -> String {
            let label = AX.string(e, kAXDescriptionAttribute)
            return label.isEmpty && text ? AX.words(e) : label
        }
        func secure(_ e: AXUIElement) -> Bool { AX.secure(e) }
        func children(_ e: AXUIElement, _ limit: Int) -> [AXUIElement]? {
            for key in ["AXVisibleChildren", kAXChildrenAttribute] {
                var count = 0, children: CFArray?
                let asked = AXUIElementGetAttributeValueCount(e, key as CFString, &count)
                if asked == .cannotComplete { return nil }
                guard asked == .success, count > 0, limit > 0 else { continue }
                let take = min(limit, count), given = AXUIElementCopyAttributeValues(e, key as CFString, count - take, take, &children)
                if given == .cannotComplete { return nil }
                guard given == .success, let nodes = children as? [AXUIElement] else { continue }
                return nodes
            }
            return []
        }
    }

    // The conversation pane: the nearest ancestor of the box that reaches well above it and is narrower than the window.
    private static func article(_ element: AXUIElement, role: String) -> Bool {
        role == "AXArticle" || (role == "AXGroup" && (["AXArticle", "AXDocumentArticle"].contains(AX.string(element, kAXSubroleAttribute))
            || AX.string(element, "AXARIARole") == "article"))
    }

    private static func pane(around field: AXUIElement, box: CGRect, width: CGFloat, stop: AXUIElement, linkedin: Bool, until deadline: TimeInterval) -> (AXUIElement, [AXUIElement]) {
        var e = field
        var pane: AXUIElement?
        var articles = [AXUIElement]()
        for _ in 0..<(linkedin ? 40 : 16) {
            guard ProcessInfo.processInfo.systemUptime < deadline, let up = AX.node(e, kAXParentAttribute), !CFEqual(up, stop) else { break }
            let f = AX.frame(up)
            if linkedin {
                // Both the post and each nested comment can be articles. Keep the chain
                // containing this editor so that sibling comments cannot become the question.
                if article(up, role: AX.string(up, kAXRoleAttribute)) { articles.append(up) }
                if AX.string(up, kAXSubroleAttribute) == "AXDialog" { pane = up; break }
            }
            if !f.isEmpty, f.minY <= box.minY - 120, f.width <= width * 0.85, f.contains(CGPoint(x: box.midX, y: box.midY)) {
                if !linkedin { return (up, []) }
                // A short comment container may omit the post it answers. Prefer a containing
                // article or conversation of the same column over the composer toolbar.
                if pane == nil || f.width <= box.width + 140 { pane = up }
            }
            e = up
        }
        return (articles.last ?? pane ?? stop, articles)
    }

    // What a request takes from this read, to tell a draft prepared for it from one for anything else.
    var screen: ReplyScreen {
        ReplyScreen(place: .init(app: app.bundle, url: url, title: ReplyScreen.steadyTitle(title), chat: chatID), window: window, field: field,
                    platform: platform, text: initialText, caret: caret,
                    thread: steady, below: below.map(ReplyScreen.steady),
                    withheld: withheld || newest != nil, message: message)
    }
    // The box writes to someone, not under a post.
    private var message: Bool { composer || ["/messag", "/i/chat"].contains { URL(string: url)?.path.hasPrefix($0) == true } }

    // A private message at the upper edge comes and goes as he scrolls, and says nothing about the question.
    private var steady: [ThreadLine] { thread.drop { $0.text == ThreadLayout.mark }.map { ThreadLine(mine: $0.mine, text: ReplyScreen.steady($0.text)) } }

    var stillFocused: Bool { AX.answered { focusedNow } }
    private var focusedNow: Bool {
        guard app.isFront, !Session.locked, !IsSecureEventInputEnabled(), let now = AX.node(app.element, kAXFocusedUIElementAttribute),
            CFEqual(now, field), !AX.secure(now), let active = AX.node(app.element, kAXFocusedWindowAttribute),
            CFEqual(window, active), Self.sameTitle(AX.string(active, kAXTitleAttribute), title, browser: app.browser)
        else { return false }
        if !app.browser { return true }
        guard let page = AX.webArea(nil, focus: now, until: ProcessInfo.processInfo.systemUptime + 0.25) else { return false }
        return AX.string(page, "AXURL") == url
    }
    enum Change: String {
        case focus = "Reply box changed"
        case text = "Draft text changed"
        case caret = "Insertion point moved"
        case unreadable = "Couldn’t read this reply box"
        case conversation = "Conversation changed"
        case unknown = "Couldn’t verify this chat"
        case redraw = "Couldn’t verify the latest messages"
    }

    nonisolated static func editorChange(_ text: String, _ selection: NSRange?, _ current: String?, _ range: NSRange?) -> Change? {
        guard let current else { return .unreadable }
        guard text.utf16.elementsEqual(current.utf16) else { return .text }
        guard selection == range else { return selection == nil || range == nil ? .unreadable : .caret }
        return nil
    }

    // Whether a tap reads the chat again first, with `left` of its three reads. Once when all may have been read. Twice when
    // the newest message was not: the last one stays for a redraw at the insert.
    nonisolated static func readsAgain(unsure: Bool, newest: ThreadLayout.Newest?, left: Int) -> Bool { unsure && left > (newest == nil ? 2 : 1) }

    // One came in since. When it could not be read WhatsApp may only have been busy: that is worth the one second read.
    nonisolated static func change(_ newest: ThreadLayout.Newest?) -> Change? { newest.map { $0 == .unread ? .redraw : .conversation } }

    // Only missing older rows can be a redraw. Even then the second read must
    // restore the original exchange before the one pending draft can go in.
    nonisolated static func threadChange(_ before: [ThreadLine], _ after: [ThreadLine], chat: String?, current: String?,
                                          browserChat: Bool) -> Change? {
        guard chat == current else { return current == nil ? .unknown : .conversation }
        // A fifth identical message still changes the exchange.
        if after.count > before.count, after.starts(with: before) { return .conversation }
        if sameExchange(before, after) { return nil }
        // Some chat views expose older rows only after layout settles. Require a
        // named chat and the entire original exchange at the end, in order.
        if after.count > before.count, let chat, !chat.isEmpty, before.count >= 2,
           before.contains(where: { $0.mine == false }), after.suffix(before.count).elementsEqual(before) { return nil }
        guard !after.isEmpty else { return .unknown }
        if after.count < before.count, before.suffix(after.count).elementsEqual(after) {
            let incoming = browserChat && after.contains { $0.mine != true }
            return chat != nil || incoming ? .redraw : .unknown
        }
        return .conversation
    }

    // The same element can be reused for another recipient. Check both the
    // composer and the conversation, including changes during the AX walk.
    func change(_ prefs: Preferences) -> Change? {
        AX.askAgain()
        guard let fresh = ReplyField(prefs: prefs) else { return stillFocused ? .unreadable : .focus }
        guard app == fresh.app, CFEqual(field, fresh.field), CFEqual(window, fresh.window),
              Self.sameTitle(title, fresh.title, browser: app.browser), url == fresh.url, composer == fresh.composer else { return .focus }
        if let change = Self.editorChange(initialText, initialSelection, fresh.initialText, fresh.initialSelection) { return change }
        fresh.platform = platform
        fresh.read()
        guard stillFocused else { return .focus }
        if let change = Self.editorChange(initialText, initialSelection, value, selection) { return change }
        if platform == .whatsapp, !app.browser, seen.isEmpty || fresh.seen.isEmpty {
            if seen.isEmpty && fresh.seen.isEmpty && canStart && fresh.canStart { return nil }
            return fresh.seen.isEmpty ? fresh.unsure ? .redraw : .unknown : .conversation
        }
        if let change = Self.change(fresh.newest) { return change }
        // It was a new conversation, and this time nobody could see that.
        if canStart, thread.isEmpty, !fresh.canStart { return .redraw }
        guard below.prefix(3).map(ReplyScreen.steady) == fresh.below.prefix(3).map(ReplyScreen.steady) else { return .conversation }
        return Self.threadChange(steady, fresh.steady, chat: chatID, current: fresh.chatID,
                                 browserChat: app.browser && !url.isEmpty && (platform.sided || platform == .linkedin))
    }
    func stillCurrent(_ prefs: Preferences) -> Bool { change(prefs) == nil }
    nonisolated static func sameExchange(_ before: [ThreadLine], _ after: [ThreadLine]) -> Bool {
        before.suffix(4) == after.suffix(4)
    }
    // The box's text through whatever it exposes (AX.text): AXValue, or a character count and AXStringForRange.
    var value: String? { AX.text(field) }

    // The reply goes at the caret, after what he typed (a selection of his is kept, the reply follows it), or over
    // `range`: a draft of ours he asked to redo. Returns where the reply now is, with the line breaks as the field shows them,
    // or nil when the field does not hold his text with the reply there (no redo then). Throws when nothing went in. Never Return.
    func write(_ text: String, over range: NSRange? = nil) async throws -> NSRange? {
        guard stillFocused, !AX.secure(field) else { throw Failure("The reply box changed. Nothing inserted.") }
        // Any key or click from here on (another conversation chosen while it was written) stops a paste.
        let activity = InputActivity()
        return try await ReplyPlace.put(text, at: range ?? NSRange(location: caret, length: 0), in: self,
                                        original: initialText) { InputActivity() != activity }
    }
}

// The message box of the chat that is open in the WhatsApp app, for a tap while nothing he can type in has the keyboard: after a click
// on a message, a picture or the chat list. It goes by the names WhatsApp gives Accessibility (27.1.19).
// Its search boxes are "ChatListView_SearchBar_TextField" and "TokenizedSearchBar_TextView", so being a text area says nothing.
@MainActor enum WhatsAppBox {
    nonisolated static let box = "ChatBar_ComposerTextView", messages = "ChatMessagesTableView", chats = "ChatListView_TableView"
    struct Part { var role: String, id = "", frame: CGRect }

    // Nothing he can type in has the keyboard, and WhatsApp said so to every question. One without an answer, or with an error, and
    // he may be typing in the search box: a WhatsApp that is busy for a moment looks the same as one where nothing is chosen.
    enum Question: CaseIterable { case focus, role, settable, editable }
    nonisolated static func idle(_ ask: (Question) -> (status: AXError, value: Any?)) -> Bool {
        let focus = ask(.focus)
        guard focus.status == .success else { return focus.status == .noValue }
        let role = ask(.role)
        guard role.status == .success, let name = role.value as? String, !name.isEmpty, !(ReplyField.textRoles + ["AXSearchField"]).contains(name) else { return false }
        return [Question.settable, .editable].allSatisfy {
            let said = ask($0)
            return [.noValue, .attributeUnsupported].contains(said.status) || said.status == .success && said.value as? Bool == false
        }
    }
    private static func idle(_ app: Foreground) -> Bool {
        var focused: CFTypeRef?
        return idle { question in
            var value: CFTypeRef?, settable: DarwinBoolean = false
            if question == .focus {
                let status = AXUIElementCopyAttributeValue(app.element, kAXFocusedUIElementAttribute as CFString, &focused)
                return (status, nil)
            }
            guard let held = focused, CFGetTypeID(held) == AXUIElementGetTypeID() else { return (.failure, nil) }
            let e = held as! AXUIElement
            if question == .settable { let status = AXUIElementIsAttributeSettable(e, kAXSelectedTextAttribute as CFString, &settable); return (status, settable.boolValue) }
            let status = AXUIElementCopyAttributeValue(e, (question == .role ? kAXRoleAttribute : "AXEditable") as CFString, &value)
            return (status, value)
        }
    }

    // nil: not surely the box of the chat he sees, and then the tap ends as it always did. `idle`: see above. `whole`: all of the
    // front window was read, so there is no second one.
    nonisolated static func choose(_ parts: [Part], in window: CGRect, idle: Bool, whole: Bool) -> Int? {
        let boxes = parts.indices.filter { parts[$0].id == box }, open = parts.filter { $0.id == messages }
        guard whole, idle, boxes.count == 1, open.count == 1, let i = boxes.first, parts[i].role == "AXTextArea" else { return nil }
        let field = parts[i].frame, chat = open[0].frame
        // Under the messages, in their column, and in view.
        guard !field.isEmpty, window.insetBy(dx: -2, dy: -2).contains(field), chat.minY < field.minY,
              min(chat.maxX, field.maxX) - max(chat.minX, field.minX) >= field.width / 2 else { return nil }
        return i
    }

    // In a list of answers "there is none" is one too. Any other error is not: a part of the window can be missing behind it.
    private static func unanswered(_ value: AnyObject) -> Bool {
        guard CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError else { return false }
        var error = AXError.failure
        AXValueGetValue(value as! AXValue, .axError, &error)
        return ![.noValue, .attributeUnsupported].contains(error)
    }

    // Asks for names and places only, never for words, and not inside the two lists.
    static func find(_ app: Foreground, in window: AXUIElement) -> AXUIElement? {
        let idle = idle(app)
        let keys = [kAXRoleAttribute, kAXIdentifierAttribute, kAXPositionAttribute, kAXSizeAttribute, "AXHidden", kAXChildrenAttribute]
        let deadline = ProcessInfo.processInfo.systemUptime + 0.2
        var elements = [AXUIElement](), parts = [Part](), queue = [window], i = 0, whole = true
        while idle, i < queue.count {
            let e = queue[i]
            i += 1
            AXUIElementSetMessagingTimeout(e, 0.05)
            var raw: CFArray?
            guard i <= 600, ProcessInfo.processInfo.systemUptime < deadline,
                  AXUIElementCopyMultipleAttributeValues(e, keys as CFArray, [], &raw) == .success, let a = raw as? [AnyObject], a.count == keys.count,
                  ![a[0], a[1], a[5]].contains(where: unanswered)
            else { whole = false; break }
            if a[4] as? Bool == true { continue }
            let part = Part(role: a[0] as? String ?? "", id: a[1] as? String ?? "", frame: ReplyField.box(a[2], a[3]))
            elements.append(e); parts.append(part)
            if ![messages, chats].contains(part.id), let inner = a[5] as? [AXUIElement] { queue += inner }
        }
        guard let first = parts.first, let n = choose(parts, in: first.frame, idle: idle, whole: whole) else {
            draftLog.notice("replies: no WhatsApp box for the keyboard · nothing to type in had it \(idle) · window read \(whole) · parts \(parts.count)")
            return nil
        }
        // A picture he opened, a sheet or a menu over it: what is drawn at its middle is something else then.
        let middle = CGPoint(x: parts[n].frame.midX, y: parts[n].frame.midY)
        var top: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app.element, Float(middle.x), Float(middle.y), &top) == .success else { return nil }
        for _ in 0..<4 {
            guard let e = top else { return nil }
            if CFEqual(e, elements[n]) {
                AXUIElementSetMessagingTimeout(e, 0.25)  // Taking the keyboard may take it longer than a name.
                return e
            }
            top = AX.node(e, kAXParentAttribute)
        }
        return nil
    }
}

extension ReplyField: ReplyEditor {
    // Chromium (browsers, Electron apps) accepts an accessibility write and may drop it or apply it much later: there
    // a paste is the only write, so nothing can land twice (lab guest, 19 Dec: Chrome dropped every write).
    var pasteOnly: Bool {
        app.browser || NSRunningApplication(processIdentifier: app.pid)?.bundleURL.map {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path)
        } == true
    }
    var selection: NSRange? { AX.range(field, kAXSelectedTextRangeAttribute).map { NSRange(location: $0.location, length: $0.length) } }
    func select(_ range: NSRange) -> Bool {
        var r = CFRange(location: range.location, length: range.length)
        guard let box = AXValueCreate(.cfRange, &r) else { return false }
        return AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, box) == .success
    }
    // A box that says its selection is not writable gets the paste, whatever a write would report.
    func writeSelected(_ text: String) -> Bool {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &settable) == .success, settable.boolValue else { return false }
        let status = AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString)
        return !ReplyPlace.refused(status)
    }
    func paste(_ text: String, validate: @escaping () throws -> Void, taken: @escaping () -> Bool) async throws {
        func check() throws {
            guard self.stillFocused else { throw Failure("The reply box changed. Nothing inserted.") }
            try validate()
        }
        do {
            try await Clipboard.paste(text, into: app, validate: check, consumed: taken, patient: true)
        } catch let reason as Clipboard.Unavailable {
            guard AX.string(field, kAXRoleAttribute) == "AXTextArea", platform == .email || platform.oneLine else { throw reason }
            try await Clipboard.enter(text, into: app, after: reason, paragraphs: platform == .email, validate: check)
            _ = await Clipboard.waitConsumed({ self.value != self.initialText }, delays: ReplyPlace.waits) { !self.stillFocused }
        }
    }
}

// What a reply needs from a text field. ReplyField is the real one; tests fake editors that apply a write late, refuse
// a selection move or rewrite spacing.
@MainActor protocol ReplyEditor: AnyObject {
    var value: String? { get }
    // Never an accessibility write, only a paste (Chromium).
    var pasteOnly: Bool { get }
    var selection: NSRange? { get }
    func select(_ range: NSRange) -> Bool
    // True if the edit was issued and might land, including after a timeout.
    func writeSelected(_ text: String) -> Bool
    // `taken`: the box holds the reply. The clipboard is only restored once it does.
    func paste(_ text: String, validate: @escaping () throws -> Void, taken: @escaping () -> Bool) async throws
}

@MainActor enum ReplyPlace {
    // A timeout can leave the edit in flight. Only an unsupported write can be retried another way.
    nonisolated static func refused(_ status: AXError) -> Bool {
        status == .attributeUnsupported || status == .actionUnsupported || status == .notImplemented
    }
    // How long an accepted write may take to show (a busy web renderer applies it late), about 1 s.
    static let waits = [10, 25, 50, 90, 150, 250, 400]

    // Puts `text` over `at` (a caret, or our earlier reply). Throws only when nothing went in. Only into the field as it
    // was, with the selection confirmed at `at` and no key or click since (`interrupted`): a refused or moved selection
    // puts nothing in, so his text is never replaced. An accepted write is never followed by a paste and never throws:
    // shown or not, it may land, so the result is then unverified (nil) and the next tap waits. Only a box that refuses
    // the write gets a paste. Returns where the reply is when the field holds his text with the reply there (`landed`).
    static func put(_ text: String, at: NSRange, in editor: ReplyEditor, original: String? = nil,
                    interrupted: @escaping () -> Bool = { false }) async throws -> NSRange? {
        guard let before = editor.value else { throw Failure("The reply box can't be read. Nothing inserted.") }
        guard original?.utf16.elementsEqual(before.utf16) != false, NSMaxRange(at) <= (before as NSString).length,
              !interrupted() else { throw Failure("The reply box changed. Nothing inserted.") }
        let expected = (before as NSString).replacingCharacters(in: at, with: text)
        func reply() -> NSRange? { landed(editor.value, text, at: at, in: before) }
        func untouched() throws {
            guard editor.value?.utf16.elementsEqual(before.utf16) == true, editor.selection == at, !interrupted()
            else { throw Failure("The reply box changed. Nothing inserted.") }
        }
        if editor.selection != at, interrupted() || !editor.select(at) { throw Failure("The reply box would not take the caret. Nothing inserted.") }
        try untouched()
        if !editor.pasteOnly, editor.writeSelected(text) {
            for delay in waits {
                await Clipboard.pause(delay)
                guard let now = editor.value else { return nil }
                if !now.utf16.elementsEqual(before.utf16) { return landed(now, text, at: at, in: before) }
            }
            return nil
        }
        try untouched()
        try await editor.paste(text, validate: untouched) { editor.value == expected || reply() != nil }
        return reply()
    }
    // Where `text` stands in the box now: his own words before and after it are as they were, and between them is the reply.
    // Only its line breaks may differ: Gmail gives a blank line back as one line break.
    static func landed(_ now: String?, _ text: String, at: NSRange, in before: String) -> NSRange? {
        guard let now = now as NSString? else { return nil }
        let head = (before as NSString).substring(to: at.location), tail = (before as NSString).substring(from: NSMaxRange(at))
        let end = now.length - (tail as NSString).length
        guard end >= at.location, now.substring(to: at.location).utf16.elementsEqual(head.utf16), now.substring(from: end).utf16.elementsEqual(tail.utf16) else { return nil }
        let range = NSRange(location: at.location, length: end - at.location), middle = now.substring(with: range)
        guard middle.first?.isNewline == text.first?.isNewline, middle.last?.isNewline == text.last?.isNewline,
              middle.filter({ !$0.isNewline }).utf16.elementsEqual(text.filter { !$0.isNewline }.utf16) else { return nil }
        return range
    }
}
