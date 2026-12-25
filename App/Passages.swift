import AppKit
import ApplicationServices
import Carbon

extension AX {
    // Limit chat reads to an identifiable message pane. Never fall back to
    // flattening the window: a sidebar and an unsent reply are different data.
    static func messages(_ root: AXUIElement, window: AXUIElement, app: Foreground, tab: String?) -> MessageViewport? {
        guard Session.available, !IsSecureEventInputEnabled(), AXIsProcessTrusted(), app.isFront else { return nil }
        let viewport = frame(root).intersection(frame(window))
        guard viewport.width > 145, viewport.height > 100 else { return nil }
        let reader = PassageReader(window: window, app: app, bounds: viewport)
        if let view = reader.read(root, tab: tab) { return view }
        // LinkedIn's conversation has no name that says so: it is the list in the middle column.
        guard app.browser, let host = URL(string: string(root, "AXURL"))?.host, host == "linkedin.com" || host.hasSuffix(".linkedin.com"),
            let found = PageText.thread(LivePage(window: window, pid: app.pid, seconds: 0.15), viewport: viewport),
            app.isFront, !IsSecureEventInputEnabled(), Session.available else { return nil }
        var identity = Hasher()
        identity.combine(app.pid); identity.combine(CFHash(window)); identity.combine(tab); identity.combine(string(root, "AXURL"))
        return MessageViewport(identity: identity.finalize(), rows: found.rows, partial: found.partial, handles: found.handles, chat: found.chat ?? "")
    }
}

// One chat bubble read from its accessibility label. WhatsApp's Mac app
// labels a bubble (fields after U+200E, probed on a real Mac):
//   "Message, sounds great, 14:50, Received from sam"
//   "Your message, on my way, 15:00, Sent to sam, Read"
//   "Message from Ann, hi, 14:50, Received in Book Club"   (a group)
//   "Photo, 14:52, Received from sam" · "Forwarded video, …" · "Sticker Name: …, @pack sticker …, …"
//   "Replying to you.\nMessage, ok, 15:02, Received from sam.\nQuoted message.\non my way"
// Shared by Activity (one item per chat) and reply threads.
struct ChatBubble: Equatable, Sendable {
    var kind = "message"
    var text = ""
    var time = ""
    var sender = ""
    var mine = false
    var chat = ""
    var edited = false, forwarded = false
    var replyTo = "", quote = ""
    // The label's first field: the kind, with whose it is ("View once photo").
    private(set) var head = ""

    // "sam 14:50: sounds great", "Me 15:00: on my way", "sam 14:51: [sticker]"
    var line: String { stamp + ": " + body }
    private var stamp: String {
        let who = mine ? "Me" : sender.isEmpty ? "Someone" : sender
        return time.isEmpty ? who : who + " " + time
    }

    // Words that name a part of a chat window. In a message they are just words ("send me the draft").
    private static let parts = [
        "sidebar", "chat list", "chat-list", "inbox", "contacts", "search results", "composer", "draft", "attachment", "voice note",
    ]
    private static let fleeting = [
        "view once", "view-once", "disappearing", "expiring message", "eenmalig", "verdwijnende", "protected message", "self-destruct",
        "zur einmaligen ansicht", "zum einmaligen anhören", "à vue unique", "à lecture unique", "de visualización única", "de reproducción única",
        "visualizzabile una volta", "de visualização única", "de reprodução única",
    ]
    private static let secrets = ["password", "passcode", "one-time code", "verification code"]
    // For a pane's role, name and identifier.
    static func protected(_ hint: String) -> Bool { (parts + fleeting + secrets).contains(where: hint.contains) }
    // For the words of a row without a bubble's label: the row can be the window's own ("Draft: …", "Search results").
    static func withheld(_ text: String) -> Bool {
        let low = text.lowercased()
        return fleeting.contains(where: low.contains) || secret(text) || parts.contains(where: low.hasPrefix)
    }
    // What this says is not stored at all. A value in another language is taken out of the line later (`scrub`), or held back
    // when something reads it.
    static func secret(_ words: String) -> Bool {
        secrets.contains(where: words.lowercased().contains)
            || words.contains(where: \.isNumber) && SignInCode.without([words], title: "").found
    }
    // A labelled bubble whose words are not stored: a secret, or a message that is meant to vanish.
    private var unsaved: Bool {
        let kind = head.lowercased()
        return Self.secret(text + " " + quote) || Self.fleeting.contains(where: kind.contains)
    }

    // A group title isn't the author. Match the clocked label we saved at
    // the start of a bubble, never a quote, a body mention or a guessed alias.
    static func names(_ speaker: [String], in entry: Entry) -> Bool {
        guard !speaker.isEmpty, entry.kind == "message", entry.source == "screen" else { return false }
        if Pointing.tokens(entry.title).starts(with: speaker) { return true }
        guard entry.app.lowercased() == "whatsapp" else { return false }
        return entry.text.split(separator: "\n").contains { row in
            let prefix = String(row.prefix(100))
            guard Pointing.tokens(prefix).starts(with: speaker) else { return false }
            return prefix.range(of: #"^[\p{L}\p{M}'’.-]+(?: [\p{L}\p{M}'’.-]+){0,4} (?:[01]?[0-9]|2[0-3]):[0-5][0-9](?: [AP]M)?: \S"#,
                                options: [.regularExpression, .caseInsensitive]) != nil
        }
    }
    // "sounds great", "[sticker]", "[forwarded] [photo] look (edited)": the bubble without who and when.
    var body: String {
        var body = kind == "message" ? text : "[\(kind)]" + (text.isEmpty ? "" : " " + text)
        if Self.deletedTexts.contains(text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))) { body = "[deleted]" }
        if forwarded { body = "[forwarded] " + body }
        if edited { body += " (edited)" }
        if !replyTo.isEmpty { body += " (replying to \(replyTo)" + (quote.isEmpty ? ")" : ": \(quote))") }
        return body.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // The words of WhatsApp's labels: English, Dutch, German, French, Spanish, Italian and Portuguese. Another language reads as no bubble at all.
    private static let kinds: [String: String] = Dictionary(uniqueKeysWithValues: [
        "message": ["message", "bericht", "nachricht", "mensaje", "messaggio", "mensagem", "link", "lien", "enlace"],
        "photo": ["photo", "foto", "image", "afbeelding", "bild", "imagen", "immagine", "imagem"],
        "video": ["video", "vidéo", "vídeo"], "sticker": ["sticker", "figurinha"], "GIF": ["gif"],
        "voice message": ["voice message", "spraakbericht", "sprachnachricht", "message vocal", "mensaje de voz", "messaggio vocale", "mensagem de voz"],
        "audio": ["audio", "áudio"], "document": ["document", "dokument", "documento"],
        "location": ["location", "locatie", "live location", "livelocatie", "standort", "live-standort", "localisation", "localisation en direct",
                     "ubicación", "ubicación en tiempo real", "posizione", "posizione in tempo reale", "localização", "localização em tempo real"],
        "contact": ["contact", "kontakt", "contacto", "contatto", "contato"], "poll": ["poll", "peiling"],
    ].flatMap { kind, words in words.map { ($0, kind) } })
    // "Voice message from Ann": the longest kind first, or "mensaje de voz de Ann" is a message from "voz de Ann".
    private static let senders = kinds.keys.sorted { $0.count > $1.count }.flatMap { kind in [" from ", " van ", " von ", " de ", " da "].map { (kind, kind + $0) } }
    private static let own = ["your ", "jouw ", "je ", "deine ", "dein ", "votre ", "mi ", "tu ", "il tuo ", "la tua ", "a sua ", "o seu ", "sua ", "seu "]
    private static let deletedTexts: Set<String> = [
        "this message was deleted", "you deleted this message", "dit bericht is verwijderd", "je hebt dit bericht verwijderd",
        "diese nachricht wurde gelöscht", "du hast diese nachricht gelöscht", "ce message a été supprimé", "vous avez supprimé ce message",
        "eliminaste este mensaje", "hai eliminato questo messaggio", "mensagem apagada", "eliminou esta mensagem",
    ]
    private static let marks = CharacterSet(charactersIn: "\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}\u{FEFF}")
    private static let received = ["received from", "ontvangen van", "empfangen von", "erhalten von", "envoyé par", "recibido de", "ricevuto da",
                                   "recebida de", "recebido de", "recebida na conversa com"]
    private static let group = ["received in", "ontvangen in", "empfangen in", "reçu dans", "recibido en", "ricevuto in", "recebida em", "recebida no grupo"]
    private static let sent = ["sent to", "verzonden naar", "verzonden aan", "verstuurd naar", "gesendet an", "envoyé à", "enviado a", "inviato a",
                               "enviada para", "enviado para", "enviada a", "enviada ao grupo"]
    private static let ends = received + group + sent
    private static let edits: Set<String> = ["edited", "bewerkt", "bearbeitet", "modifié", "editado", "modificato", "editada"]
    // Before the kind, after it, or as a field of its own.
    private static let forwards = ["forwarded", "doorgestuurde", "doorgestuurd", "vaak doorgestuurd", "weitergeleitetes", "weitergeleiteter", "weitergeleitete", "weitergeleitet",
                                   "häufig weitergeleitet", "transféré", "reenviado", "inoltrato", "encaminhada", "reencaminhada"]
    private static let quotes = ["quoted", "geciteerd bericht", "zitierte nachricht", "message cité", "mensaje citado", "messaggio citato", "mensagem citada"]

    private static func after(_ field: String, _ prefixes: [String]) -> String? {
        let low = field.lowercased()
        guard let p = prefixes.first(where: { low.hasPrefix($0 + " ") }) else { return nil }
        let rest = field.dropFirst(p.count).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? nil : rest
    }

    private static func plain(_ label: String) -> String {
        String(String.UnicodeScalarView(label.unicodeScalars.filter { !marks.contains($0) }))
            .replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
    }
    static func parse(_ label: String) -> ChatBubble? {
        let clean = plain(label)
        func fields(_ segment: String) -> [String] { segment.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
        // A reply is three parts on separate lines: whom it answers, the bubble, the quoted words.
        // A message's own line breaks stay inside its text.
        var segments = clean.components(separatedBy: .newlines)[...]
        var b = ChatBubble()
        if segments.count > 1, let first = segments.first {
            if let to = after(first.trimmingCharacters(in: CharacterSet(charactersIn: ". ")), ["replying to", "reageert op"]) {
                b.replyTo = ["you", "jou", "je"].contains(to.lowercased()) ? "Me" : to
                segments = segments.dropFirst()
            } else if first.hasSuffix("."), !first.contains(","), kinds[lead(fields(segments[segments.startIndex + 1])[0]).head] != nil {
                // The same line in a language whose words for it are not known here.
                b.replyTo = "an earlier message"
                segments = segments.dropFirst()
            }
        }
        // The label ends with its clock and "Received from". The same words in a message ("sent to Jan") have no clock before them.
        guard let m = segments.firstIndex(where: { seg in
            let f = fields(seg)
            return f.indices.dropFirst().contains { after(f[$0], ends) != nil && clock(f[$0 - 1]) != nil }
        }) ?? segments.firstIndex(where: { seg in fields(seg).contains { after($0, ends) != nil } })
        else { return segments.first.flatMap { voice(fields($0)) } }
        var main = segments[...m].joined(separator: "\n")
        let rest = segments[(m + 1)...]
        if !rest.isEmpty, main.hasSuffix(".") { main.removeLast() }
        if !b.replyTo.isEmpty {
            b.quote = (rest.first.map { $0.lowercased() }.map { row in quotes.contains(where: row.hasPrefix) } == true ? rest.dropFirst() : rest)
                .joined(separator: " ").trimmingCharacters(in: .whitespaces)
        }
        let fields = fields(main)
        b.head = fields[0]
        // Who it came from and which chat: the last such field. Status and flags follow it.
        guard let d = fields.indices.last(where: { after(fields[$0], ends) != nil }), d >= 1 else { return nil }
        if let from = after(fields[d], received) {
            b.sender = from; b.chat = from
        } else if let name = after(fields[d], group) {
            b.chat = name
        } else if let to = after(fields[d], sent) {
            b.chat = to; b.mine = true
        }
        for flag in fields[d...].map({ $0.lowercased() }) {
            if edits.contains(flag) { b.edited = true }
            if forwards.contains(where: flag.hasPrefix) { b.forwarded = true }
        }
        var end = d
        if let time = clock(fields[d - 1]) { end = d - 1; b.time = time }
        // The kind leads: "Message", "Your photo", "Forwarded video", "Message transféré", "Photo from Ann", "Sticker Name: …".
        var start = 0
        let (head, own, forwarded) = lead(fields[0])
        if own { b.mine = true }
        if forwarded { b.forwarded = true }
        if let kind = kinds[head] {
            b.kind = kind; start = 1
        } else if !fleeting.contains(where: head.contains), let (word, from) = senders.first(where: { head.hasPrefix($0.1) }), let kind = kinds[word] {
            b.kind = kind; start = 1
            let name = fields[0].suffix(head.count - from.count).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, !b.mine { b.sender = name }
        } else if head.hasPrefix("sticker ") || head.hasPrefix("sticker:") {
            // A sticker's label names it and its pack: noise in a chat.
            b.kind = "sticker"; start = end
        }
        if b.mine { b.sender = "" }
        guard start <= end else { return nil }
        b.text = fields[start..<end].joined(separator: ", ")
        if b.kind == "message" && b.text.isEmpty { return nil }
        return b
    }

    // A label's first field without whose it is and whether it was forwarded: "your photo", "forwarded message", "message transféré".
    private static func lead(_ field: String) -> (head: String, mine: Bool, forwarded: Bool) {
        var head = field.lowercased(), mine = false, forwarded = false
        func names(_ rest: Substring) -> Bool { kinds.keys.contains(where: rest.hasPrefix) }
        if let word = forwards.first(where: { head.hasPrefix($0 + " ") && names(head.dropFirst($0.count + 1)) }) { head.removeFirst(word.count + 1); forwarded = true }
        else if let word = forwards.first(where: { head.hasSuffix(" " + $0) && names(head[...]) }) { head.removeLast(word.count + 1); forwarded = true }
        if let word = own.first(where: { head.hasPrefix($0) && names(head.dropFirst($0.count)) }) { head.removeFirst(word.count); mine = true }
        return (head, mine, forwarded)
    }
    private static func clock(_ field: String) -> String? {
        guard field.range(of: #"\b\d{1,2}[:.]\d{2}(\s?[AaPp]\.?\s?[Mm]\.?)?$"#, options: .regularExpression) != nil else { return nil }
        return field.replacingOccurrences(of: #"^(on|op|at|om|um|à|a las|alle|às)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
    }
    // A call or a voice chat, whatever came of it, is no message: "Voice call", "Gemist groepsgesprek", "Ann started a call". The words
    // are the ones WhatsApp shows in seven languages. A name can be one too, so not after a kind of message: "Message from Nina Appel".
    private static let calls = #"\bcall(er)?\b|voice chat|oproep|gesprek|spraakchat|beller|anruf|sprachchat|\bappel\b|discussion vocale|numéro inconnu|llamada|chat de voz|chiamata|chat vocale|ligação|chamada|conversa (por|de) voz"#
    private static func call(_ first: String) -> Bool {
        let head = lead(plain(first).trimmingCharacters(in: .whitespaces)).head
        return head.range(of: calls, options: .regularExpression) != nil && !head.contains(where: \.isNewline) && !head.hasPrefix("sticker")
            && !fleeting.contains(where: head.contains) && !senders.contains { head.hasPrefix($0.1) }
    }
    var isCall: Bool { Self.call(head) }
    // A message has its time in a field of its own. "Ann added Pat" has none.
    static func timed(_ label: String) -> Bool {
        !call(String(label.prefix { $0 != "," }))
            && label.components(separatedBy: ",").dropFirst().contains { clock($0.trimmingCharacters(in: .whitespacesAndNewlines)) != nil }
    }
    // A voice message names neither sender nor chat: "Your voice message, Length: 0 minutes, 9 seconds, 15:05, Played".
    private static func voice(_ fields: [String]) -> ChatBubble? {
        var b = ChatBubble()
        b.head = fields[0]
        let (head, mine, _) = lead(fields[0])
        guard kinds[head] == "voice message", let t = fields.indices.dropFirst().last(where: { clock(fields[$0]) != nil }) else { return nil }
        b.kind = "voice message"; b.mine = mine; b.time = clock(fields[t])!
        b.text = fields[1..<t].joined(separator: ", ")
        return b
    }
    // A message still on its way has its progress for a label. The next read has the message.
    static func moving(_ row: String) -> Bool {
        row.range(of: #"\b\d{1,3}\s?(%|percent|procent|prozent|pour cent|por ciento|per ?cento|por ?cento)|^\W*(up|down)load(ing)?\b.*(completed|voltooid)"#, options: [.regularExpression, .caseInsensitive]) != nil
            && row.count < 80
    }

    // The chat most visible bubbles belong to, and its lines in view order.
    // Rows that are no bubble (a notice) stay as they are.
    static func conversation(_ rows: [String]) -> (chat: String, lines: [String])? {
        let parsed = rows.map { ($0, parse($0)) }
        let chats = parsed.compactMap { $0.1?.chat }.filter { !$0.isEmpty }
        guard let chat = chats.max(by: { a, b in chats.filter { $0 == a }.count < chats.filter { $0 == b }.count }) else { return nil }
        let direct = parsed.contains { $0.1?.sender == chat }
        return (chat, parsed.compactMap { row, bubble -> String? in
            guard var bubble else { return moving(row) ? nil : row }
            guard bubble.chat == chat || bubble.chat.isEmpty else { return nil }
            if bubble.chat.isEmpty, !bubble.mine, direct { bubble.sender = chat }
            return bubble.unsaved ? bubble.stamp + ": [not saved]" : bubble.line
        })
    }
}

private final class PassageReader {
    typealias Element = AXUIElement
    let window: Element, app: Foreground, bounds: CGRect
    private let system = AXUIElementCreateSystemWide()
    private let deadline = ProcessInfo.processInfo.systemUptime + 0.145
    private var partial = false
    private var touched = 0
    // The closing check of a walk that used up its time: what it did read still counts.
    private var closing = false

    init(window: Element, app: Foreground, bounds: CGRect) {
        self.window = window; self.app = app; self.bounds = bounds
    }

    private var canRead: Bool {
        touched < (closing ? 400 : 280) && ProcessInfo.processInfo.systemUptime < deadline + (closing ? 0.08 : 0) && !Task.isCancelled
    }
    private func attributes(_ element: Element, _ keys: [String]) -> [AnyObject]? {
        guard canRead else { return nil }
        // This element's own limit, not the app's (AX.patience).
        AXUIElementSetMessagingTimeout(element, 0.035)
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &values) == .success,
            let array = values as? [AnyObject], array.count == keys.count
        else { return nil }
        return array
    }
    private struct Node {
        let element: Element, role: String, rect: CGRect, hint: String
        let excluded: Bool
        let handle: Int
    }

    private func inspect(_ element: Element) -> Node? {
        touched += 1
        guard
            let a = attributes(
                element,
                [
                    kAXRoleAttribute, kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute,
                    "AXHidden", "AXEditable", "AXProtectedContent", "AXDOMIdentifier", kAXIdentifierAttribute, "AXARIARole",
                ]),
            let role = a[0] as? String
        else { return nil }
        var position = CGPoint.zero, size = CGSize.zero
        if CFGetTypeID(a[2]) == AXValueGetTypeID(), CFGetTypeID(a[3]) == AXValueGetTypeID() {
            _ = AXValueGetValue(a[2] as! AXValue, .cgPoint, &position)
            _ = AXValueGetValue(a[3] as! AXValue, .cgSize, &size)
        }
        let hint = [1, 7, 8, 9].compactMap { a[$0] as? String }.joined(separator: " ").lowercased()
        let excluded =
            (4...6).contains { a[$0] as? Bool == true }
            || Self.blockedRoles.contains(role) || Self.protected(hint)
        // Per-process overlap hints only. Never persist AX or DOM identifiers.
        var key = Hasher()
        key.combine(CFHash(element))
        key.combine(a[7] as? String)
        key.combine(a[8] as? String)
        return Node(element: element, role: role, rect: CGRect(origin: position, size: size), hint: hint, excluded: excluded,
                    handle: key.finalize())
    }

    private static let blockedRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXComboBox", "AXSheet", "AXPasswordField", "AXSecureTextField",
        "AXMenu", "AXMenuBar", "AXToolbar", "AXTabGroup", "AXScrollBar", "AXSearchField", "AXButton",
        "AXImage", "AXLink", "AXVideo", "AXAttachment", "AXDisclosureTriangle", "AXSlider", "AXPopover",
    ]
    private static let panes: Set<String> = ["AXList", "AXScrollArea", "AXTable", "AXOutline", "AXGroup", "AXGrid"]
    private static func protected(_ s: String) -> Bool { ChatBubble.protected(s) }
    private func hit(_ x: CGFloat, _ y: CGFloat) -> Element? {
        var result: Element?
        guard canRead, AXUIElementCopyElementAtPosition(system, Float(x), Float(y), &result) == .success, let result else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(result, &pid) == .success, pid == app.pid,
            let top = AX.node(result, kAXWindowAttribute), CFEqual(top, window)
        else { return nil }
        return result
    }
    private func channel(_ root: Element) -> Node? {
        // Start on the body, not the sidebar. Only a labelled message list,
        // an ARIA log or the main conversation region can be the source.
        for fraction in [0.62, 0.41, 0.76] {
            var child = hit(bounds.minX + 0.68 * bounds.width, bounds.minY + bounds.height * fraction)
            var found: Node?
            for _ in 0..<24 {
                guard let e = child else { break }
                if CFEqual(e, root) { if let found { return found }; break }
                guard let node = inspect(e) else { break }
                if Self.protected(node.hint) { break }
                if Self.panes.contains(node.role), !node.excluded, node.rect.width >= bounds.width * 0.36,
                    node.rect.height >= bounds.height * 0.23, node.rect.maxX > bounds.midX
                {
                    let labels = attributes(e, [kAXTitleAttribute, kAXDescriptionAttribute, kAXRoleDescriptionAttribute]) ?? []
                    let name = (labels.compactMap { $0 as? String } + [node.hint]).joined(separator: " ").lowercased()
                    if Self.protected(name) { break }
                    let messageList = [
                        "messages", "chat history", "message list", "conversation", "berichten", "chatgeschiedenis",
                        "applicationlog", "chat log", "message-list",
                    ].contains(where: name.contains)
                    let main = app.browser && node.hint.split(separator: " ").contains("main")
                    if found == nil, messageList || main && node.rect.minX > bounds.minX + bounds.width * 0.1 {
                        found = node
                    }
                }
                child = AX.node(e, kAXParentAttribute)
            }
        }
        return nil
    }

    private func visible(_ node: Node, clip: CGRect) -> Bool {
        // Chrome may return a stale hit from a neighboring line. An extra
        // point may corroborate this exact element, never a containing list.
        let y = node.rect.intersection(clip).midY
        for x in [node.rect.midX, node.rect.minX + min(8, node.rect.width / 4)] {
            guard var owner = hit(x, y) else { continue }
            if CFEqual(owner, node.element) { return true }
            if app.browser, let parent = AX.node(node.element, kAXParentAttribute), CFEqual(parent, owner),
                AX.string(owner, kAXRoleAttribute) == "AXGroup"
            {
                // Chromium can hit an anonymous wrapper around one line.
                // Accept only that exact fully visible single-child row.
                let area = AX.frame(owner)
                if clip.contains(area), area.contains(node.rect), area.height < clip.height / 2 {
                    var children: CFArray?
                    if AXUIElementCopyAttributeValues(owner, kAXChildrenAttribute as CFString, 0, 2, &children) == .success,
                        let list = children as? [Element], list.count == 1, CFEqual(list[0], node.element)
                    {
                        return true
                    }
                }
            }
            for _ in 0..<5 {
                if CFEqual(owner, node.element) { return true }
                guard let next = AX.node(owner, kAXParentAttribute) else { break }
                owner = next
            }
        }
        return false
    }

    private func children(_ e: Element, in clip: CGRect? = nil) -> [Element] {
        for key in ["AXVisibleRows", "AXVisibleChildren", kAXChildrenAttribute] {
            func slice(_ start: Int, _ length: Int) -> [Element]? {
                var list: CFArray?
                guard canRead, AXUIElementCopyAttributeValues(e, key as CFString, start, length, &list) == .success
                else { return nil }
                return list as? [Element]
            }
            guard let nodes = slice(0, 101), !nodes.isEmpty else { continue }
            guard nodes.count > 100 else { return nodes }
            // Some browsers expose the entire log via AXChildren. Locate
            // the visible band by geometry only, without reading labels.
            // A large or unsorted list is always partial. Every candidate
            // still needs its own visibility and window checks.
            partial = true
            var count = 0
            guard let clip, canRead, AXUIElementGetAttributeValueCount(e, key as CFString, &count) == .success,
                (101...1_000_000).contains(count) else { return [] }
            var low = 0, high = count
            while low < high {
                let i = low + (high - low) / 2
                guard let center = slice(i, 1)?.first else { return [] }
                let frame = AX.frame(center)
                guard !frame.isEmpty else { return [] }
                if frame.midY < clip.midY { low = i + 1 } else { high = i }
            }
            let start = max(0, low - 32)
            return slice(start, min(64, count - start)) ?? []
        }
        return []
    }

    // Reject the whole row on a protected label or attachment. Never try to
    // fill in a clipped sentence by concatenating text from separate frames.
    private typealias Anchor = (Node, String)
    private func row(_ element: Node, clip: CGRect) -> (text: String, first: Anchor, last: Anchor, covered: Bool)? {
        var stack = [element], parts = [(Node, String)](), covered = false
        while let n = stack.popLast() {
            guard canRead, parts.count < 24 else { partial = true; return nil }
            if n.excluded {
                if n.role == "AXButton" || n.role == "AXLink" { continue }
                partial = true; return nil
            }
            if n.role == "AXStaticText" {
                // A message taller than the pane is never on screen whole: what shows of it has to do.
                let tall = !app.browser && n.rect.height >= clip.height
                let shown = (tall || MessageViewport.visibleText(n.rect, in: clip)) && visible(n, clip: clip)
                // WhatsApp's Mac app (Catalyst) keeps a bubble's words only in its description (18 Dec).
                guard shown || !app.browser && CFEqual(n.element, element.element),
                    let fields = attributes(n.element, [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute])
                else { partial = true; return nil }
                let value = fields.compactMap { $0 as? String }.first(where: { !$0.isEmpty }) ?? ""
                let labelled = ChatBubble.parse(value)?.chat.isEmpty == false
                // Only a bubble's label says in one piece what is under a menu, the header or the composer.
                guard shown && !tall || labelled else { partial = true; return nil }
                covered = covered || !shown
                if !labelled, ChatBubble.withheld(value) { return nil }
                if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append((n, value)) }
                continue
            }
            guard !["AXWebArea", "AXApplication", "AXWindow", "AXDialog", "AXOutline"].contains(n.role) else { return nil }
            for child in children(n.element).reversed() {
                guard let a = inspect(child) else { partial = true; return nil }
                stack.append(a)
            }
        }
        guard let first = parts.first, let last = parts.last else { return nil }
        let text = parts.map(\.1).joined(separator: "\n")
        guard text.count <= 8192 else { partial = true; return nil }
        return (text, first, last, covered)
    }

    private func unchanged(_ anchor: Anchor) -> Bool {
        let (node, original) = anchor
        guard let current = inspect(node.element), !current.excluded, current.handle == node.handle,
            current.role == "AXStaticText", current.rect == node.rect,
            let values = attributes(node.element, [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute]) else { return false }
        return values.compactMap { $0 as? String }.first(where: { !$0.isEmpty }) == original
    }

    func read(_ root: Element, tab: String?) -> MessageViewport? {
        guard let pane = channel(root) else { return nil }
        let clip = pane.rect.intersection(bounds)
        let main = app.browser && pane.hint.split(separator: " ").contains("main")
        var stack = [(pane, clip, 0)]
        var messages = [(y: CGFloat, text: String, handle: Int, covered: Bool)]()
        var first: Anchor?, last: Anchor?
        while let (container, area, depth) = stack.popLast() {
            if !canRead || messages.count >= 32 { partial = true; break }
            let nodes = children(container.element, in: area)
            // Newest first: a walk that runs out of time misses the oldest rows, not the message that just came in.
            for element in nodes.reversed() {
                guard let next = inspect(element) else {
                    partial = true
                    if canRead { continue }
                    break
                }
                if next.excluded { continue }
                // Chromium reports hundreds of offscreen nodes as one or
                // two pixels at the clip boundary. Skip their entire trees.
                if !next.rect.isEmpty && next.rect.height <= 2 { continue }
                if !next.rect.isEmpty && !next.rect.intersects(area) { continue }
                if ["AXRow", "AXCell", "AXListItem"].contains(next.role) || !main && next.role == "AXStaticText"
                    || !main && next.role == "AXGroup" && (next.hint.contains("message") || next.hint.contains("listitem"))
                {
                    // A row cut by the pane's edge was not seen whole: the next view reads it. Not a gap.
                    if !next.rect.isEmpty, next.rect.height < area.height, !area.insetBy(dx: -0.5, dy: -0.5).contains(next.rect) { continue }
                    let tall = !app.browser && next.rect.height >= area.height
                    guard messages.count < 32, !next.rect.isEmpty, tall || area.insetBy(dx: -0.5, dy: -0.5).contains(next.rect),
                        let r = row(next, clip: area)
                    else { partial = true; continue }
                    if !r.covered {
                        if first == nil { first = r.first }
                        last = r.last
                    }
                    messages.append((next.rect.minY, r.text, next.handle, r.covered))
                } else if depth < 10, Self.panes.contains(next.role) {
                    let childClip = next.role == "AXGroup" || next.rect.isEmpty ? area : next.rect.intersection(area)
                    if !childClip.isEmpty { stack.append((next, childClip, depth + 1)) }
                }
            }
        }
        closing = true
        // A virtualized list can recycle an element during the AX walk.
        // Recheck both ends of the walk and the pane before accepting text.
        guard let first, let last, unchanged(first), unchanged(last),
            let check = channel(root), CFEqual(pane.element, check.element),
            check.rect == pane.rect, check.handle == pane.handle, app.isFront,
            !IsSecureEventInputEnabled(), AXIsProcessTrusted(), Session.available
        else { return nil }
        var identity = Hasher()
        identity.combine(app.pid); identity.combine(CFHash(window)); identity.combine(pane.handle); identity.combine(tab)
        messages.sort { $0.y < $1.y }
        let seen = messages[MessageViewport.seen(messages.map(\.covered))]
        return MessageViewport(identity: identity.finalize(), rows: seen.map(\.text), partial: partial, handles: seen.map(\.handle))
    }
}
