import AppKit
import ApplicationServices

// The words of the page on screen, content before navigation. The walk sees the page only through PageTree, so the
// tests run the same code on made-up pages.
struct PageNode {
    var role = "", subrole = "", label = "", rect = CGRect.zero
    // Hidden, editable or protected: never read, nor anything inside.
    var closed = false
    // The address of a web area. nil: it did not say.
    var url: String?
}

protocol PageTree {
    associatedtype Element
    var expired: Bool { get }
    func node(_ e: Element) -> PageNode?
    // The first `limit` children, or the last ones of a list that is read from its end.
    func children(_ e: Element, _ limit: Int, last: Bool) -> [Element]
    func parent(_ e: Element) -> Element?
    // The topmost element there, if it is in this window.
    func at(_ p: CGPoint) -> Element?
    func secure(_ e: Element) -> Bool
    func key(_ e: Element) -> Int
    // Whether a page shown inside the page may be read, by its own address. nil: it did not say.
    func allows(_ url: String?) -> Bool
}

enum PageText {
    private static let skipped: Set<String> = [
        "AXTextField", "AXTextArea", "AXComboBox", "AXMenu", "AXToolbar", "AXTabGroup",
        "AXListBox", "AXSearchField", "AXPasswordField", "AXSheet", "AXSecureTextField", "AXMenuBar",
    ]
    // Parts of a page that are about the site, not about what is open.
    private static let around: Set<String> = [
        "AXLandmarkNavigation", "AXLandmarkBanner", "AXLandmarkComplementary", "AXLandmarkContentInfo", "AXLandmarkSearch",
    ]
    // Sites whose content is what people wrote: their buttons (Reply, Archive, 12 likes) are not part of it.
    static func written(_ url: String) -> Bool {
        guard let host = URL(string: url)?.host?.lowercased() else { return false }
        return ["mail.google.com", "outlook.office.com", "outlook.live.com", "outlook.office365.com", "mail.proton.me", "mail.yahoo.com",
                "x.com", "twitter.com", "linkedin.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    // What one item can hold (Core/store.rs), and what a page without a main part, or what is around one, may add.
    private static let most = 7800, brief = 1550

    static func read<T: PageTree>(_ tree: T, root: T.Element, viewport: CGRect, url: String = "") -> String {
        open(tree, root: root, viewport: viewport, url: url).text
    }
    // `foreign`: the words of a page inside the page are left out, so no picture may show it either.
    static func open<T: PageTree>(_ tree: T, root: T.Element, viewport: CGRect, url: String = "") -> (text: String, foreign: Bool) {
        let written = written(url), found = main(tree, root, viewport, embedded: !url.isEmpty), main = found.main
        var foreign = found.foreign
        // The page's own main part, found from the middle of the screen outwards, then what is around it. On a site that
        // is still loading an empty main part stays empty: the next read has the mail or the post.
        var (labels, cut) = main.map { walk(tree, from: $0, page: root, viewport: viewport, content: true, buttons: !written, foreign: &foreign) } ?? ([], false)
        if main == nil || !written {
            let rest = walk(tree, from: root, page: root, viewport: viewport, content: false, buttons: true, after: labels, foreign: &foreign)
            labels = rest.labels; cut = cut || main == nil && rest.cut
        }
        // A trailing "…" is how a stored text says that there was more (agentFetch in Core/collection.rs).
        return (SignInCode.text(SignInCode.without(labels, title: "").labels) + (cut && !labels.isEmpty ? " …" : ""), foreign)
    }

    // MARK: Two reads of one page

    enum Together: Equatable { case same, one(String), apart }
    // A read that ran out of time ends somewhere else each time: where one is the start of the other, the longer stands.
    // `join`: a mail read in views, as he scrolls, is one text where the views share their lines in order.
    static func together(_ old: String, _ new: String, join: Bool) -> Together {
        func whole(_ s: String) -> String { s.hasSuffix(" …") ? String(s.dropLast(2)) : s }
        let a = whole(old), b = whole(new)
        guard !a.isEmpty, !b.isEmpty else { return .apart }
        if a.hasPrefix(b) { return .same }
        if b.hasPrefix(a) { return .one(new) }
        guard join else { return .apart }
        let first = SignInCode.labels(a), next = SignInCode.labels(b)
        var best: (at: Int, size: Int)?
        for at in (1 - next.count)..<first.count {
            let from = max(0, at), to = min(first.count, at + next.count)
            guard to - from > (best?.size ?? 0), (from..<to).allSatisfy({ first[$0] == next[$0 - at] }),
                to - from > 1 || first[from].count >= 24 else { continue }
            best = (at, to - from)
        }
        guard let at = best?.at else { return .apart }
        let all = Array(next.prefix(max(0, -at))) + first + Array(next.dropFirst(max(0, first.count - at)))
        if all == first { return .same }
        let text = SignInCode.text(all)
        guard text.count <= most else { return .apart }
        return .one(text + ((at + next.count >= first.count ? new : old).hasSuffix(" …") ? " …" : ""))
    }

    // A page inside the page that he excluded, or that does not say what it is: neither read nor pictured.
    private static func foreign<T: PageTree>(_ tree: T, _ e: T.Element, _ n: PageNode, _ root: T.Element) -> Bool {
        n.role == "AXWebArea" && tree.key(e) != tree.key(root) && !tree.allows(n.url)
    }
    // Whether such a page is in the middle of the view, where one that fills half of it always is, or around the cursor, of
    // any size. nil: not seen in time, or nothing of the page is there.
    static func showsForeign<T: PageTree>(_ tree: T, root: T.Element, viewport: CGRect, cursor: T.Element? = nil) -> Bool? {
        let found = main(tree, root, viewport, embedded: true, all: true, cursor: cursor)
        return found.foreign ? true : found.unsure ? nil : false
    }

    // `embedded`: in a browser a page inside the page can be what is open. `all`: every point is looked at.
    private static func main<T: PageTree>(_ tree: T, _ root: T.Element, _ viewport: CGRect, embedded frames: Bool, all: Bool = false, cursor: T.Element? = nil)
        -> (main: T.Element?, foreign: Bool, unsure: Bool) {
        // A page inside the page (a shared document, an embedded editor) is what is open when it fills half of the view.
        // What a point is in counts only once the way up from it reached the page itself: a page in between can be excluded.
        var first: T.Element?, embedded: T.Element?, foreign = false, unsure = false, seen = 0
        // Where an earlier way up came by and found nothing wrong: the rest of it is known.
        var clear = Set<Int>()
        for point in [nil, (0.5, 0.45), (0.5, 0.7), (0.38, 0.45)] as [(x: Double, y: Double)?] {
            if point == nil, cursor == nil { continue }
            var e = point.map { tree.at(CGPoint(x: viewport.minX + viewport.width * $0.x, y: viewport.minY + viewport.height * $0.y)) } ?? cursor
            var main: T.Element?, inner: T.Element?, whole = e == nil, way = [Int](), strange = false
            if !whole, point != nil { seen += 1 }
            for _ in 0..<100 {
                guard let here = e, !tree.expired else { break }
                if clear.contains(tree.key(here)) {
                    if embedded == nil { embedded = inner }
                    whole = true
                    break
                }
                guard let n = tree.node(here) else { break }
                way.append(tree.key(here))
                let other = self.foreign(tree, here, n, root)
                if other { foreign = true; strange = true; main = nil; inner = nil }
                if main == nil, n.subrole == "AXLandmarkMain" { main = here }
                if tree.key(here) == tree.key(root) {
                    if first == nil { first = main }
                    if embedded == nil { embedded = inner }
                    whole = true
                    break
                }
                if frames, n.role == "AXWebArea", inner == nil, !other {
                    let part = n.rect.intersection(viewport)
                    if !part.isNull, part.width * part.height * 2 >= viewport.width * viewport.height { inner = here }
                }
                e = tree.parent(here)
            }
            // The cursor can be in the address bar: then the way up never comes to the page.
            if point == nil, !whole, !tree.expired { continue }
            if !whole { unsure = true } else if !strange { clear.formUnion(way) }
            if first != nil, !all { break }
        }
        return (first ?? embedded, foreign, unsure || seen == 0)
    }

    // Content is read in the order of the page and leaves out what has scrolled away. The rest is read from the outside
    // in, as far as the budget goes: a page without a main part has its title and headings near the top of its tree.
    private static func walk<T: PageTree>(_ tree: T, from root: T.Element, page: T.Element, viewport: CGRect, content: Bool, buttons: Bool,
                                          after: [String] = [], foreign: inout Bool) -> (labels: [String], cut: Bool) {
        var nodes = [(root, viewport)], i = 0, visited = 0, labels = after, length = after.reduce(0) { $0 + $1.count + 3 }
        let most = content ? most : brief
        while content ? !nodes.isEmpty : i < nodes.count {
            guard visited < (content ? 1500 : 135), length < most, !tree.expired else { return (labels, true) }
            let (element, clip) = content ? nodes.removeLast() : nodes[i]
            i += 1; visited += 1
            guard let n = tree.node(element), !n.role.isEmpty, !n.closed, !skipped.contains(n.role) else { continue }
            if self.foreign(tree, element, n, page) {
                // Many sites keep small hidden ones.
                let part = n.rect.intersection(clip)
                if !part.isNull, part.width >= 40, part.height >= 40 { foreign = true }
                continue
            }
            if content, around.contains(n.subrole) || !n.rect.isEmpty && !n.rect.intersects(clip) { continue }
            if ["AXStaticText", "AXHeading", "AXButton", "AXLink"].contains(n.role) {
                if n.role == "AXButton", !buttons { continue }
                // Text in a page has no name of its own that could mark it as a secret field.
                guard shown(tree, n.rect, clip), content && n.role == "AXStaticText" || !tree.secure(element) else { continue }
                let label = String(n.label.prefix(content ? most - length : 360))
                // The start of a long paragraph that the main part already gave is no new label.
                let known = labels.contains { $0 == label || label.count == 360 && $0.hasPrefix(label) }
                if label.count >= 2 && !known { labels.append(label); length += label.count + 3 }
                if !n.label.isEmpty { continue }
            }
            var next = clip
            if ["AXScrollArea", "AXWebArea", "AXWindow", "AXTable", "AXList"].contains(n.role), !n.rect.isEmpty {
                next = clip.intersection(n.rect)
                if next.isEmpty { continue }
            }
            let children = tree.children(element, content ? 400 : 28, last: false)
            if content { nodes.append(contentsOf: children.reversed().map { ($0, next) }) }
            else { nodes.append(contentsOf: children.prefix(max(0, 320 - nodes.count)).map { ($0, next) }) }
        }
        return (labels, false)
    }

    // Screen position, rather than tree membership, decides whether a label
    // is visible. AX trees also contain scrolled-off rows and other tabs.
    private static func shown<T: PageTree>(_ tree: T, _ rect: CGRect, _ clip: CGRect) -> Bool {
        rect.width >= 2 && rect.height >= 2 && clip.insetBy(dx: -1, dy: -1).contains(rect) && tree.at(CGPoint(x: rect.midX, y: rect.midY)) != nil
    }

    // MARK: LinkedIn

    // LinkedIn's messages. Its columns are centred, so the open conversation is in the middle of the page and the inbox
    // to its left; each message is an item of the tall list under the middle, the person's name a heading above it.
    // A row is "Eden Reed 21 December 2026 at 13:15: words", with the full date, so it reads the same on a later visit.
    static func thread<T: PageTree>(_ tree: T, viewport: CGRect, now: Date = Date()) -> (chat: String?, rows: [String], handles: [Int], partial: Bool)? {
        var list: (T.Element, CGRect)?
        for y in [0.4, 0.55, 0.25] where list == nil {
            var e = tree.at(CGPoint(x: viewport.midX, y: viewport.minY + viewport.height * y))
            for _ in 0..<40 {
                guard let here = e, !tree.expired, let n = tree.node(here), n.role != "AXWebArea", n.subrole != "AXLandmarkMain" else { break }
                // A list inside one message is shorter than the conversation: keep the outermost of this column.
                if n.role == "AXList", n.rect.width >= 240, n.rect.width <= viewport.width * 0.7 { list = (here, n.rect) }
                e = tree.parent(here)
            }
        }
        guard let (root, box) = list else { return nil }
        // The name first: it says whose conversation this is, and is read before the time can run out.
        let chat = heading(tree, above: root, box)
        let clip = box.intersection(viewport)
        var found = [(name: String?, time: String?, day: String?, body: String, handle: Int)](), partial = false, above = 0
        // Messages from here on may take their name and day from the one above. One the browser did not answer for in
        // between could have had its own: those below it wait for the next read.
        var open = 0
        // From the newest up: a walk that runs out of time misses the oldest. A message in a group has no name of its
        // own, and the day stands above the first message of that day, also when those have scrolled away.
        for item in tree.children(root, 400, last: true).reversed() {
            guard !tree.expired, let n = tree.node(item) else { partial = true; open = found.count; if tree.expired { break }; continue }
            if n.closed || !n.rect.isEmpty && n.rect.maxY > clip.maxY + 0.5 { continue }
            let whole = n.rect.isEmpty || clip.insetBy(dx: -0.5, dy: -0.5).contains(n.rect)
            if !whole {
                above += 1
                if found[open...].allSatisfy({ $0.name != nil && $0.day != nil }) || above > 40 { break }
            } else if found.count == 32 { partial = true; break }
            var missed = false
            let read = texts(tree, item, whole ? clip : nil, missed: &missed)
            // Half a message is no message.
            if tree.expired { partial = true; break }
            if missed { partial = true; open = found.count; continue }
            let part = message(read, now)
            if whole { found.append((nil, nil, nil, part.body, tree.key(item))) }
            guard let name = part.name else { continue }
            for i in open..<found.count {
                if found[i].name == nil { found[i].name = name; found[i].time = part.time }
                if found[i].day == nil { found[i].day = part.day }
            }
        }
        // Without its name or day a message would be another one on the next visit: the next read has it.
        let said = found.reversed().filter { !$0.body.isEmpty }
        let rows = said.compactMap { r in
            r.name.flatMap { name in r.day.flatMap { day in r.time.map { time in
                (text: "\(name) \(day) at \(time): " + (ChatBubble.secret(r.body) ? "[not saved]" : r.body), handle: r.handle) } } }
        }
        guard !rows.isEmpty else { return nil }
        return (chat, rows.map(\.text), rows.map(\.handle), partial || rows.count < said.count)
    }

    // One item's texts: the day, if one starts here, who and when, and the words. LinkedIn marks who sent a message: the
    // name links to a profile right before the time, or stands with it in the item's first text ("Eden Reed • 13:15"),
    // and a line for screen readers says it in full. A price or a time in the words is none of these.
    private static func message(_ texts: [Said], _ now: Date) -> (day: String?, name: String?, time: String?, body: String) {
        func time(_ s: String) -> Bool { s.range(of: #"^\d{1,2}:\d{2}(\s?[AaPp]\.?[Mm]\.?)?$"#, options: .regularExpression) != nil }
        let spoken = texts.lazy.compactMap { t in
            t.text.range(of: #"^.{1,100} sent the following messages? at \d{1,2}:\d{2}.{0,5}$"#, options: .regularExpression).map { _ in
                t.text.components(separatedBy: " sent the following message")[0] }
        }.first
        let seen = texts.filter(\.seen), day = seen.first.flatMap { self.day($0.text, now) }, rest = Array(day == nil ? seen[...] : seen.dropFirst())
        // Pronouns, a connection degree and the dot between are not the name.
        func aside(_ s: String) -> Bool { s.range(of: #"^([•·]|\(.*\)|[•·]?\s*[123](st|nd|rd)\+?)$"#, options: .regularExpression) != nil }
        if let first = rest.first {
            if let dot = first.text.range(of: #"\s*[•·]\s*(?=[^•·]*$)"#, options: .regularExpression), dot.lowerBound > first.text.startIndex,
                time(String(first.text[dot.upperBound...])) {
                return (day, String(first.text[..<dot.lowerBound]), String(first.text[dot.upperBound...]), rest.dropFirst().map(\.text).joined(separator: " "))
            }
            let next = rest.dropFirst().drop { aside($0.text) }
            if first.linked || first.text == spoken, first.text.count <= 100, let at = next.first, time(at.text) {
                return (day, first.text, at.text, next.dropFirst().map(\.text).joined(separator: " "))
            }
        }
        // A day alone is a message that says "Monday".
        return (nil, nil, nil, seen.map(\.text).joined(separator: " "))
    }

    // "TODAY", "Monday", "DEC 18", "18 dec. 2025" as "18 December 2025".
    private static func day(_ text: String, _ now: Date) -> String? {
        let calendar = Calendar.current, word = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        func ago(_ days: Int) -> Date? { calendar.date(byAdding: .day, value: -days, to: now) }
        let weekdays = [["sunday", "zondag", "sonntag"], ["monday", "maandag", "montag"], ["tuesday", "dinsdag", "dienstag"], ["wednesday", "woensdag", "mittwoch"],
                        ["thursday", "donderdag", "donnerstag"], ["friday", "vrijdag", "freitag"], ["saturday", "zaterdag", "samstag"]]
        var date: Date?
        if ["today", "vandaag", "heute"].contains(word) { date = now }
        else if ["yesterday", "gisteren", "gestern"].contains(word) { date = ago(1) }
        else if let on = weekdays.firstIndex(where: { $0.contains(word) }) { date = ago((calendar.component(.weekday, from: now) - 1 - on + 6) % 7 + 1) }
        else {
            let months = ["jan", "feb", "mar maa mär", "apr", "may mei mai", "jun", "jul", "aug", "sep", "oct okt", "nov", "dec dez"]
            let words = word.components(separatedBy: CharacterSet(charactersIn: " ,.")).filter { !$0.isEmpty }
            guard (2...3).contains(words.count), let month = words.lazy.compactMap({ w in w.first?.isLetter == true ? months.firstIndex { $0.split(separator: " ").contains { $0 == w.prefix(3) } } : nil }).first,
                  let on = words.compactMap(Int.init).first(where: { (1...31).contains($0) }) else { return nil }
            let year = words.compactMap(Int.init).first { $0 > 1999 }, this = calendar.component(.year, from: now)
            func at(_ year: Int) -> Date? { calendar.date(from: DateComponents(year: year, month: month + 1, day: on)) }
            date = year.flatMap(at) ?? at(this).flatMap { $0 <= now ? $0 : at(this - 1) }
        }
        return date.map(dates.string)
    }
    private static let dates: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "d MMMM yyyy"
        return f
    }()

    // The nearest heading above the messages in their own column.
    private static func heading<T: PageTree>(_ tree: T, above list: T.Element, _ box: CGRect) -> String? {
        var below = list
        for _ in 0..<8 {
            guard let up = tree.parent(below), !tree.expired, tree.node(up)?.role != "AXWebArea" else { return nil }
            var stack = Array(tree.children(up, 28, last: false).reversed()), visited = 0
            while let e = stack.popLast(), visited < 60, !tree.expired {
                visited += 1
                guard tree.key(e) != tree.key(below), let n = tree.node(e), !n.closed, n.rect.isEmpty || n.rect.minY < box.minY else { continue }
                if n.role == "AXHeading" {
                    var missed = false
                    let name = n.label.isEmpty ? texts(tree, e, nil, missed: &missed).map(\.text).joined(separator: " ") : n.label
                    if !name.isEmpty, n.rect.maxY <= box.minY + 4, (box.minX...box.maxX).contains(n.rect.midX) { return String(name.prefix(80)) }
                    continue
                }
                stack.append(contentsOf: tree.children(e, 28, last: false).reversed())
            }
            below = up
        }
        return nil
    }
    // One text of a message: inside a link, and on screen or only for a screen reader (that has no size).
    private struct Said { var text: String, linked: Bool, seen: Bool }
    // `clip` nil: a message that has scrolled away, read only for the name, time and day it gives to those below it.
    // `missed`: the browser did not answer for a part of it.
    private static func texts<T: PageTree>(_ tree: T, _ item: T.Element, _ clip: CGRect?, missed: inout Bool) -> [Said] {
        var stack = [(item, false)], visited = 0, out = [Said]()
        while let (e, linked) = stack.popLast(), visited < 60, !tree.expired {
            visited += 1
            guard let n = tree.node(e) else { missed = true; continue }
            guard !n.closed, !skipped.contains(n.role), !["AXButton", "AXImage"].contains(n.role) else { continue }
            if n.role == "AXStaticText" {
                let text = n.label.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
                let sized = n.rect.height >= 6
                if !text.isEmpty, !out.contains(where: { $0.text == text }), !sized || clip.map({ shown(tree, n.rect, $0) }) != false {
                    out.append(Said(text: text, linked: linked, seen: sized))
                }
                continue
            }
            stack.append(contentsOf: tree.children(e, 28, last: false).reversed().map { ($0, linked || n.role == "AXLink") })
        }
        return out
    }
}

struct LivePage: PageTree {
    let window: AXUIElement, pid: pid_t, deadline: TimeInterval
    private let system: AXUIElement
    private let allowed: (String?) -> Bool
    // The children of the element read last, which came with it: a walk asks for them next.
    private final class Last { var element: AXUIElement?, children = [AXUIElement]() }
    private let last = Last()

    init(window: AXUIElement, pid: pid_t, seconds: TimeInterval, allowed: @escaping (String?) -> Bool = { _ in true }) {
        self.window = window; self.pid = pid; self.allowed = allowed
        deadline = ProcessInfo.processInfo.systemUptime + seconds
        system = AXUIElementCreateSystemWide()
    }
    var expired: Bool { ProcessInfo.processInfo.systemUptime >= deadline }

    private static let keys = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXValueAttribute, kAXPositionAttribute, kAXSizeAttribute,
        "AXHidden", "AXEditable", "AXProtectedContent", "AXVisibleChildren", kAXChildrenAttribute,
    ]
    func node(_ e: AXUIElement) -> PageNode? {
        // This element's own limit, not the app's (AX.patience): a walk asks hundreds, and skips what a busy page does not answer for.
        AXUIElementSetMessagingTimeout(e, 0.045)
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(e, Self.keys as CFArray, [], &values) == .success,
            let a = values as? [AnyObject], a.count == Self.keys.count, let role = a[0] as? String else { return nil }
        var n = PageNode(role: role, subrole: a[1] as? String ?? "")
        let title = a[2] as? String ?? ""
        n.label = title.isEmpty && role == "AXStaticText" ? a[3] as? String ?? "" : title
        var point = CGPoint.zero, size = CGSize.zero
        if CFGetTypeID(a[4]) == AXValueGetTypeID(), CFGetTypeID(a[5]) == AXValueGetTypeID(),
            AXValueGetValue(a[4] as! AXValue, .cgPoint, &point), AXValueGetValue(a[5] as! AXValue, .cgSize, &size),
            [point.x, point.y, size.width, size.height].allSatisfy(\.isFinite) {
            n.rect = CGRect(origin: point, size: size)
        }
        n.closed = (6...8).contains { a[$0] as? Bool == true }
        if role == "AXWebArea" { n.url = AX.value(e, "AXURL").map { ($0 as? URL)?.absoluteString ?? $0 as? String ?? "" } }
        last.element = e
        last.children = (a[9] as? [AXUIElement]) ?? (a[10] as? [AXUIElement]) ?? []
        return n
    }
    func children(_ e: AXUIElement, _ limit: Int, last newest: Bool) -> [AXUIElement] {
        let all = last.element.map { CFEqual($0, e) } == true ? last.children
            : (AX.value(e, "AXVisibleChildren") ?? AX.value(e, kAXChildrenAttribute)) as? [AXUIElement] ?? []
        return Array(newest ? all.suffix(limit) : all.prefix(limit))
    }
    func parent(_ e: AXUIElement) -> AXUIElement? { AX.node(e, kAXParentAttribute) }
    func at(_ p: CGPoint) -> AXUIElement? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &hit) == .success, let hit,
            let top = AX.node(hit, kAXWindowAttribute), CFEqual(top, window) else { return nil }
        var owner: pid_t = 0
        return AXUIElementGetPid(hit, &owner) == .success && owner == pid ? hit : nil
    }
    func secure(_ e: AXUIElement) -> Bool { AX.secure(e) }
    func key(_ e: AXUIElement) -> Int { Int(bitPattern: CFHash(e)) }
    func allows(_ url: String?) -> Bool { allowed(url) }
}
