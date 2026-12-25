import AppKit
import ApplicationServices

// Mail and posts teach Recall how he writes only where the page itself says that he wrote them: a mail under his own
// address, a post under his own handle. A box that went empty says nothing. Any doubt about a line gives nothing.
enum OwnWriting {
    // MARK: Mail

    private static let address = #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#
    private static func first(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }
    private static func has(_ pattern: String, _ text: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }

    // The first row that is no longer the writer's own: what a mail program puts above the mail it quotes, in English, Dutch,
    // German, French, Spanish and Italian.
    static func quote(_ rows: [String]) -> Int? {
        rows.indices.first { i in
            let row = rows[i].trimmingCharacters(in: .whitespaces)
            if has(#"^(?:>|_{10,}$|-{2,} ?(?:forwarded|original|doorgestuurd|oorspronkelijk|weitergeleitet|ursprünglich|message)|(?:from|van|von|de|da|sent|verzonden|gesendet|envoyé|enviado|inviato) ?: \S|\d{4}-\d\d-\d\d .*>:$)"#, row)
                || has(#"^(?:begin (?:forwarded message|doorgestuurd bericht)|anfang der weitergeleiteten|début du message|inizio messaggio)"#, row) { return true }
            // "On Tue, 22 Dec 2026 at 09:14 Rowan <" can go on for some rows before "wrote:". Apple Mail: "Op 22 dec 2026, om
            // 09:14 heeft Rowan het volgende geschreven:".
            return has(#"^(?:on|op|am|le|el|il) .*\d"#, row)
                && has(#"\b(?:wrote|schreef|geschreven|schrieb|a écrit|escribió|ha scritto)\b.{0,80}:"#, rows[i..<min(rows.count, i + 4)].joined(separator: " "))
        }
    }
    // A mail without what it quotes.
    static func unquoted(_ text: String) -> String {
        let rows = text.components(separatedBy: .newlines)
        return rows[..<(quote(rows) ?? rows.count)].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func quotes(_ text: String) -> Bool { quote(text.components(separatedBy: .newlines)) != nil }

    // The account in Gmail's own window title ("Demo agenda - sam@moss.example - Gmail"; a company's is "- Moss Mail") and
    // the address About you starts with. A subject comes first in a title, so an address in it is never taken.
    static func addresses(url: String, title: String, about: String) -> Set<String> {
        guard URL(string: url)?.host?.lowercased() == "mail.google.com" else { return [] }
        let account = first("^.* - (" + address + #") - [^@]*\bg?mail\b[^@]*$"#, in: title)?[1]
        let known = about.split(whereSeparator: \.isNewline).compactMap { first("^\\s*email: *(" + address + #")\s*$"#, in: String($0))?[1] }
        return Set((known + [account].compactMap { $0 }).map { $0.lowercased() })
    }

    // The mails of an open thread that stand under one of his addresses, oldest first: name and address, the time, "to
    // Rowan", then the words up to the next such heading.
    static func mails(_ thread: [ThreadLine], from mine: Set<String>) -> [String] {
        // A password he gave in it stands alone in his answer. Then the thread is no place to learn from.
        guard !mine.isEmpty, shareable(thread.map(\.text)) else { return [] }
        // A row, and whether a paragraph starts there.
        let rows = thread.flatMap { line in
            line.text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.enumerated().map { (text: $0.element, opens: $0.offset == 0) }
        }
        let time = #"(?:\D{0,14}\d.{0,40})?"#
        var heads = [(start: Int, body: Int, from: String, to: String)]()
        for i in rows.indices.dropFirst() {
            guard rows[i].text.count <= 80, let to = first(#"^(?:to|aan|an) (\S.*)$"#, in: rows[i].text)?[1] else { continue }
            // The time can have a row of its own between the address and "to".
            for j in [i - 1, i - 2] where j >= 0 {
                if let m = first(#"^([\p{L} .'’-]{0,60}?) ?[<(]? ?("# + address + #") ?[>)]?"# + time + "$", in: rows[j].text), !has(#"\b(?:wrote|schreef|schrieb)\b"#, rows[j].text) {
                    heads.append((m[1].isEmpty ? max(0, j - 1) : j, i + 1, m[2].lowercased(), to))
                    break
                }
                guard has(#"^\D{0,14}\d.{0,40}$"#, rows[j].text), !rows[j].text.contains("@"), Style.wordCount(rows[j].text) <= 8 else { break }
            }
        }
        return heads.indices.compactMap { n in
            let head = heads[n], end = n + 1 < heads.count ? heads[n + 1].start : rows.count
            // "to me" under his own address can be anybody who uses it.
            guard mine.contains(head.from), !has(#"\b(?:me|mij|mich|mir)\b"#, head.to), head.body < end else { return nil }
            var body = Array(rows[head.body..<end])
            if let cut = quote(body.map(\.text)) { body = Array(body[..<cut]) }
            // A heading without its address, or a closed mail of someone else: its name, first words and time in one row.
            guard !body.contains(where: { has(#"^(?:to|aan|an) .{1,60}$"#, $0.text) }), !body.contains(where: { has(#"\((?:(?:\d+|an?|een|één) \p{L}+ (?:ago|geleden)|vor .{1,20})\)$|(?:\b\d{1,2} \p{L}{3,4}\.?|\b\p{L}{3,4}\.? \d{1,2})(?:,? \d{1,2}[:.]\d{2}(?: ?[ap]m)?)?$"#, $0.text) }) else { return nil }
            // Between the last mail and the box: the buttons, and who the answer goes to.
            let name = head.to.split(whereSeparator: { $0 == "," || $0 == " " }).first.map(String.init) ?? ""
            while let last = body.last?.text, has(#"^(?:reply|reply all|forward|(?:allen )?beantwoorden|doorsturen|(?:allen )?antworten|weiterleiten)$"#, last)
                || first(address, in: last).map({ !mine.contains($0[0].lowercased()) }) == true || !name.isEmpty && last.hasPrefix(name) && Style.wordCount(last) <= 4 { body.removeLast() }
            let text = body.enumerated().map { ($0.offset == 0 ? "" : $0.element.opens ? "\n\n" : "\n") + $0.element.text }.joined()
            return Style.wordCount(text) >= 2 ? text : nil
        }
    }

    private static func shareable(_ page: [String]) -> Bool {
        let all = page.joined(separator: "\n")
        return StyleBook.usable(all) && !AgentText.secret(all) && !all.split(whereSeparator: \.isNewline).contains { ReplyContext.asksSecret(String($0)) }
    }

    // The one of these that came out of the box: at most as different as an edit makes it.
    static func sent(_ box: String, among own: [String]) -> String? {
        let text = unquoted(box)
        func short(_ s: String) -> String { String(TerminalReceipt.flat(s).prefix(600)) }
        guard !short(text).isEmpty else { return nil }
        return own.last { ScreenText.similar(short($0), short(text)) >= 0.8 }
    }

    // The words under one element of a page, with their places. A box that is gone leaves the parts it stood in.
    @MainActor static func pieces(under root: AXUIElement, until deadline: TimeInterval) -> [ThreadLayout.Piece] {
        var queue = [root], i = 0, out = [ThreadLayout.Piece]()
        while i < min(queue.count, 600), ProcessInfo.processInfo.systemUptime < deadline {
            let e = queue[i], role = AX.string(e, kAXRoleAttribute); i += 1
            if ["AXTextField", "AXTextArea", "AXComboBox", "AXButton", "AXMenu", "AXToolbar"].contains(role) || AX.value(e, "AXHidden") as? Bool == true || AX.value(e, "AXEditable") as? Bool == true { continue }
            // Part of it is private: then none of it is an example.
            if AX.secure(e) { return [] }
            if role == "AXStaticText" {
                let box = AX.frame(e), text = AX.words(e)
                if !box.isEmpty, !text.isEmpty { out.append(.init(text: String(text.prefix(4000)), frame: box)) }
            } else { queue += AX.value(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
        }
        return ThreadLayout.unstacked(out)
    }

    // MARK: X

    // Replies and posts under his own handle in the column of the box: "Sam Moss  @sammoss  ·  3m", then the words in line
    // with the name. A quoted post stands further in, the next post has a heading of its own.
    static func posts(_ pieces: [ThreadLayout.Piece], field: CGRect, handle: String) -> [String] {
        let own = "@" + handle.lowercased()
        let column = pieces.filter { min($0.frame.maxX, field.maxX + 40) - max($0.frame.minX, field.minX - 40) >= $0.frame.width / 2 }
            .sorted { abs($0.frame.minY - $1.frame.minY) < 4 ? $0.frame.minX < $1.frame.minX : $0.frame.minY < $1.frame.minY }
        guard shareable(column.map(\.text)) else { return [] }
        var rows = [[ThreadLayout.Piece]]()
        for p in column {
            if let last = rows.last?.first, abs(last.frame.minY - p.frame.minY) < 4 { rows[rows.count - 1].append(p) } else { rows.append([p]) }
        }
        func words(_ row: [ThreadLayout.Piece]) -> [String] { row.map { $0.text.trimmingCharacters(in: CharacterSet(charactersIn: "·•").union(.whitespacesAndNewlines)) }.filter { !$0.isEmpty } }
        let age = #"^(?:\d{1,2} ?(?:s|m|h|min|u|std)|now|nu|jetzt|\p{L}{3,4}\.? \d{1,2}(?:, \d{4})?|\d{1,2}\.? \p{L}{3,4}\.?(?: \d{4})?)$"#
        // Who posted, when this row is the heading of a post.
        func author(_ row: [ThreadLayout.Piece]) -> String? {
            let w = words(row)
            guard let i = w.firstIndex(where: { has(#"^@\w{1,15}$"#, $0) }), i > 0, i + 1 < w.count, has(age, w[i + 1]) else { return nil }
            return w[i].lowercased()
        }
        return rows.indices.compactMap { n in
            guard author(rows[n]) == own else { return nil }
            var text = [String](), bottom = rows[n][0].frame.maxY
            for row in rows[(n + 1)...] {
                guard author(row) == nil, abs(row[0].frame.minX - rows[n][0].frame.minX) <= 4, row[0].frame.minY - bottom <= 24 else { break }
                bottom = row.map(\.frame.maxY).max() ?? bottom
                let line = words(row).joined(separator: " ")
                if text.isEmpty, has(#"^(?:replying to|antwoord aan|antwort an)\b"#, line) { continue }
                // Cut short by the site: not all of it is there.
                if has(#"^(?:show more|meer weergeven|mehr anzeigen)$"#, line) { return nil }
                if has(#"^(?:show translation|translated from|vertaling weergeven|vertaald uit|übersetzung anzeigen|übersetzt aus)"#, line) { break }
                text.append(line)
            }
            let said = text.joined(separator: "\n")
            return Style.wordCount(said) >= 2 ? said : nil
        }
    }

    // X's own menu holds a link to his profile. A post cannot put one there.
    static func handle(links: [(label: String, url: String)]) -> String? {
        let found = Set(links.filter { ["profile", "profiel", "profil"].contains($0.label.trimmingCharacters(in: .whitespaces).lowercased()) }.compactMap {
            first(#"^https://(?:www\.)?(?:x|twitter)\.com/(\w{1,15})/?$"#, in: $0.url)?[1]
        })
        return found.count == 1 ? found.first : nil
    }
    @MainActor static func handle(on page: AXUIElement) -> String? {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.1
        var queue = [(page, false)], i = 0, links = [(label: String, url: String)]()
        while i < min(queue.count, 500), ProcessInfo.processInfo.systemUptime < deadline {
            let (e, menu) = queue[i]; i += 1
            let inside = menu || AX.string(e, kAXSubroleAttribute) == "AXLandmarkNavigation"
            if inside, AX.string(e, kAXRoleAttribute) == "AXLink" {
                let title = AX.string(e, kAXDescriptionAttribute)
                links.append((title.isEmpty ? AX.string(e, kAXTitleAttribute) : title, AX.string(e, "AXURL")))
                continue
            }
            queue += (AX.value(e, kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(40).map { ($0, inside) }
        }
        return handle(links: links)
    }
}
