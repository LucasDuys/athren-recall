import AppKit
import Carbon

// "Prepare replies before I tap" (off unless he turns it on): when a chat in front of him has someone else's message
// last (in WhatsApp also his own), or Claude Code has finished, the reply is written then, and again at every pause while
// he types in that box. A tap only has to put it in.
// This file decides what may be prepared and which tap may use it. Replies does the reading, the asking and the inserting,
// by the same rules as without it.

// What a request takes from the screen, and where that stood.
struct ReplyScreen {
    // The chat as far as its app names it.
    struct Place: Hashable { var app = "", url = "", title = "", chat: String? }
    var place: Place
    var window: AXUIElement, field: AXUIElement
    var platform: ReplyPlatform
    // The box's whole text and where the reply goes in it.
    var text = "", caret = 0
    var thread: [ThreadLine], below = [String]()
    // Something in this chat was left out for what it says.
    var withheld = false
    // The box writes to someone, not under a post.
    var message = false
    // An agent still at work, with its window: its answer grows while the question stays the same.
    var working: AgentWindow?

    // Sites count on while he reads: "(4 minutes ago)" beside a mail, "@name · 3m" above a post, "(2)" before a title.
    static func steady(_ text: String) -> String {
        text.replacingOccurrences(of: #"\((?:\d+|an?|een|één) \p{L}+ (?:ago|geleden)\)|(?<=@\w{1,15}) ?·? ?\d{1,2} ?[smh]\b"#, with: "",
                                  options: .regularExpression)
    }
    static func steadyTitle(_ title: String) -> String {
        title.replacingOccurrences(of: #"^\(\d+\+?\) *"#, with: "", options: .regularExpression)
    }

    // The same chat or prompt, whatever it shows now. Terminal tabs differ by their field, WhatsApp's chats by their name.
    func sameSpot(_ other: ReplyScreen) -> Bool { place == other.place && field == other.field }
    // Every line both show, from the newest up: older ones come and go when he scrolls a little. The WhatsApp app draws them
    // in and out by itself, and there, in a chat with a name, four are the question. Elsewhere four can be a signature that ends every mail, and one line
    // says too little.
    private func sameThread(_ other: ReplyScreen) -> Bool {
        let a = thread, b = other.thread, shown = min(a.count, b.count)
        guard shown > 0, place.chat != nil || shown > 1 || a.count == b.count else { return a.isEmpty && b.isEmpty }
        let n = place.chat != nil ? min(4, shown) : shown
        return a.suffix(n) == b.suffix(n)
    }
    // A finished answer in a terminal, `now` as it stands at the tap. When something below the box grows its top rows leave the
    // screen (and a ready reply was thrown away), and he scrolls up to read it. All that shows
    // now was then there too, or it is the beginning of that with older rows above. A new turn puts something else at the end.
    // Without spaces and marks: a request whose first row is gone is no longer one line, and an older one keeps its "❯".
    private static func sameAnswer(_ before: [ThreadLine], _ now: [ThreadLine]) -> Bool {
        let least = min(2, before.count, now.count)
        if least > 0, before.suffix(least) == now.suffix(least), least == 2 || before.count == now.count { return true }
        func flat(_ lines: [ThreadLine]) -> [Unicode.Scalar] { lines.flatMap { $0.text.unicodeScalars.filter { !$0.properties.isWhitespace && $0 != "❯" } } }
        let a = flat(before), b = flat(now), shown = min(a.count, b.count)
        guard shown >= 80 else { return false }
        // ponytail: every overlap is tried, at most about 5,000 characters. The first mismatch ends each try.
        // One sentence that ends the new screen and began the old one is no overlap yet.
        return (max(80, min(160, shown))...shown).contains { n in b[(b.count - n)...].elementsEqual(a[..<n]) }
            || b.count <= a.count && (0...(a.count - b.count)).contains { a[$0..<($0 + b.count)].elementsEqual(b) }
    }
    // The question without the box: the same one while he types, wherever the caret is.
    var question: Int {
        var h = Hasher()
        h.combine(place)
        for line in platform == .email ? thread[...] : thread.suffix(2) { h.combine(line.mine); h.combine(line.text) }
        return h.finalize()
    }
    // nil: the same question. Otherwise what changed, for the log.
    func change(to now: ReplyScreen) -> String? {
        if place != now.place || window != now.window || platform != now.platform { return "another conversation" }
        if field != now.field { return "another box" }
        if !text.utf16.elementsEqual(now.text.utf16) || caret != now.caret { return "he typed" }
        guard (working == nil) == (now.working == nil) else { return working == nil ? "Claude went on" : "Claude finished" }
        if let working { return working.continuesDraft(in: now.working, idle: true) ? nil : "the conversation changed" }
        let same = platform == .agent ? Self.sameAnswer(thread, now.thread) : sameThread(now)
        return same && below.prefix(3) == now.below.prefix(3) && withheld == now.withheld && message == now.message ? nil : "the conversation changed"
    }

    // Words of his in the box. Claude Code's own suggestion is none.
    var typed: Bool { !text.allSatisfy(\.isWhitespace) }
    var wanted: Bool { unwanted == nil }
    // Why its reply may not be prepared. nil: someone else wrote last, in a chat, mail or post, or `followsUp`, and nothing
    // in it is sensitive.
    var unwanted: String? {
        guard !thread.isEmpty else { return "nothing read" }
        // What an agent's exchange may share is settled where it is read.
        if platform == .agent {
            // His request can have scrolled away above a long answer, which then says nothing about who wrote it.
            if withheld || AgentText.secret(text) { return "something private in it" }
            if working != nil { return nil }
            return thread.last?.mine != true ? nil : "the agent has not answered"
        }
        guard !withheld, ([place.title, text] + thread.map(\.text) + below).allSatisfy({ $0.allSatisfy(\.isWhitespace) || StyleBook.usable($0) })
        else { return "something private in it" }
        let texts = thread.map(\.text) + [text]
        guard !texts.indices.contains(where: { ReplyContext.answersSecret(texts, $0) }) else { return "something private in it" }
        return theirs || followsUp ? nil : thread.last?.mine == true ? "his message is last" : "not clear who wrote last"
    }
    // His own message is last in the WhatsApp app, which names the chat and who wrote each message: a tap there writes what
    // comes after it.
    var followsUp: Bool { platform == .whatsapp && place.chat != nil && thread.last?.mine == true }
    private var theirs: Bool {
        guard let last = thread.last else { return false }
        switch platform {
        case .whatsapp: return last.mine == false
        // Slack and Discord draw his messages on the same side as everyone's. Only a chat that shows one of his tells.
        case .chat: return last.mine == false && thread.contains { $0.mine == true }
        // A post says nothing about who wrote it. In a chat, a message that does not say so can be his own.
        case .linkedin: return last.mine == false || !message && thread.allSatisfy { $0.mine == nil }
        case .x: return !message
        // A mail app shows no page to tell a new mail from an answer. Gmail names who the last mail went to: "to me", or someone else when it was his own. "compose": a new mail.
        case .email:
            guard !place.url.contains("compose=") else { return false }
            let to = thread.flatMap { $0.text.split(separator: "\n") }.last { $0.count <= 80 && $0.range(of: #"^(to|aan|an) \S"#, options: .regularExpression) != nil }
            return to.map { $0.range(of: #"\b(me|mij|mich)\b"#, options: .regularExpression) != nil } ?? !place.url.isEmpty
        case .agent, .other: return false
        }
    }
}

// Conversation states already read, as fingerprints without text: what stands above their end is old.
struct RepliesSeen {
    private var states = [(place: Int, lines: [Int])]()

    // Older lines (he scrolled back) are not his to answer now. The end of the last state is, and so are lines after it.
    // Neither in view: news of more than a screen, or he scrolled far. `scrolled` settles that for the careful side.
    func isNew(_ s: ReplyScreen, scrolled: Bool) -> Bool {
        let lines = Self.lines(s), place = s.place.hashValue, known = states.filter { $0.place == place }.map(\.lines)
        if known.contains(where: { state in Self.end(of: lines, in: state).map { $0 + min(2, lines.count) < state.count } == true }) { return false }
        return known.isEmpty || !scrolled || known.contains { Self.end(of: $0, in: lines) != nil }
    }
    mutating func add(_ s: ReplyScreen) {
        guard !s.thread.isEmpty else { return }
        states = (states + [(s.place.hashValue, Self.lines(s))]).suffix(200)
    }
    private static func lines(_ s: ReplyScreen) -> [Int] {
        s.thread.map { line in
            var h = Hasher()
            h.combine(line.mine); h.combine(line.text)
            return h.finalize()
        }
    }
    // Where the last two lines of `a` stand in `b`.
    private static func end(of a: [Int], in b: [Int]) -> Int? {
        let tail = Array(a.suffix(2))
        guard !tail.isEmpty, b.count >= tail.count else { return nil }
        return (0...b.count - tail.count).last { Array(b[$0..<$0 + tail.count]) == tail }
    }
}

@MainActor final class ReplyAhead {
    // An unused draft: long enough to be there when he comes back to a chat, short enough that the chat's reply does not
    // stay in memory. 10 minutes was too short: drafts expired unused, and the chat then had none.
    nonisolated static let life: TimeInterval = 1800
    // The same for one written while the agent still worked: by then it has done something else.
    nonisolated static let working: TimeInterval = 60
    // One for each chat or prompt he goes back and forth between.
    nonisolated static let most = 10
    // One for each time Claude finishes in front of him, for each new message and for each pause. This only stops a runaway.
    nonisolated static let hourly = 240
    // Of those, not for a pause in his typing: a prompt can have many, a new message or a finished turn has one.
    nonisolated static let kept = 60
    // Its own process, so a tap elsewhere finds the other one free. It holds about 150 MB, so it goes after three minutes
    // without a draft: starting it again costs the next one 0.1 s.
    nonisolated static let claude = ClaudeSession(timeout: ReplyWriter.timeout, idle: 180, settle: .zero, arguments: ReplyWriter.arguments, rests: false, second: ReplyWriter.second)

    // `reason`: why the writer gave nothing, as a tap would say it. `moved`: it was at its limit or signed out, `until` then if it
    // said so. `unusable`: Claude answered, and nothing of it may go in.
    struct Outcome: Sendable { var result: ReplyWriter.Result?; var reason: String?; var moved: Bool; var until: Date?; var unusable = false }

    // The pages a finished prompt names, and what he had looked at when they were searched for.
    struct Sources {
        let prompt: String, trail: [Target], at: Int64, refs: [Reference]
        static let life: Int64 = 60_000
    }

    @MainActor final class Draft {
        let screen: ReplyScreen, prefs: Preferences, writer: DraftProvider
        // When it was asked for. Until then, when it came up.
        fileprivate(set) var at: Date
        fileprivate(set) var asked = false
        fileprivate(set) var outcome: Outcome?
        fileprivate let write: @MainActor () async -> Outcome
        // When Claude last answered anything: a second try after a bad answer is no silence.
        fileprivate var heard: @MainActor () -> Date = { .distantPast }
        fileprivate var search: (@MainActor (String) async -> Sources?)?
        fileprivate var work: Task<Void, Never>?, expiry: Task<Void, Never>?, searching: Task<Void, Never>?
        fileprivate var found: Sources?
        fileprivate init(_ screen: ReplyScreen, prefs: Preferences, writer: DraftProvider, at: Date, write: @escaping @MainActor () async -> Outcome) {
            self.screen = screen; self.prefs = prefs; self.writer = writer; self.at = at; self.write = write
        }
        // At once when it is ready. nil: Claude is slow with it, the second time too, or he took the tap back, and the
        // request is given up.
        func value() async -> Outcome? {
            while outcome == nil {
                guard Date().timeIntervalSince(at) < 2 * ReplyWriter.second, (try? await Task.sleep(for: .milliseconds(10))) != nil
                else { work?.cancel(); return nil }
            }
            return outcome
        }
        // Searching took 0.15 s of a tap in Claude Code. nil: search now, he has seen something since.
        func sources(for prompt: String, trail: [Target], now: Int64) async -> [Reference]? {
            await searching?.value
            guard let found, found.prompt == prompt, now - found.at < Sources.life, ReplyAhead.pages(found.trail) == ReplyAhead.pages(trail) else { return nil }
            return found.refs
        }
    }
    static func sources(_ target: InputTarget, reply: String, window: AgentWindow, model: Workspace, prefs: Preferences) async -> Sources? {
        guard prefs.assist else { return nil }
        let now = Date().ms, prompt = target.prompt + ReplyText.after(target.prompt, AgentLog.oneLine(reply))
        let trail = await model.watcher.recent(through: now).filter { !target.owns($0) }
        return await sources(target, prompt: prompt, window: window, model: model, prefs: prefs, trail: trail, now: now, early: nil)
            .map { Sources(prompt: prompt, trail: trail, at: now, refs: $0) }
    }
    static func sources(_ target: InputTarget, prompt: String, window: AgentWindow?, model: Workspace, prefs: Preferences, trail: [Target], now: Int64,
                        early: Draft?) async -> [Reference]? {
        if let ready = await early?.sources(for: prompt, trail: trail, now: now) { return ready }
        return try? await Resolve.gather(memory: model.memory, prefs: prefs, prompt: prompt, project: target.project, trail: trail,
                                         words: [], start: now, now: now, window: window)
    }
    // His own terminals are never a page he means (Resolve.gather), so another tab of his is nothing new.
    private static func pages(_ trail: [Target]) -> [Target] { trail.filter { !($0.entry.source == "screen" && Foreground.terminal(named: $0.entry.app)) } }

    // The newest last.
    private(set) var drafts = [Draft]()
    var draft: Draft? { drafts.last }
    // The writer is at its limit or signed out: nothing more until he taps, or until that limit is over.
    var paused: Bool { clock() < pausedUntil }
    private var pausedUntil = Date.distantPast
    private var seen = RepliesSeen()
    // The last search for a finished prompt, where that prompt stands and under which exchange: the same words can mean another
    // page after a new answer.
    private var searched: (place: ReplyScreen.Place, field: AXUIElement, thread: [ThreadLine], found: Sources)?
    // Questions whose draft a tap used.
    private var used = Set<Int>()
    var starts = [Date]()
    // What Claude gave no draft for: not asked again while it shows the same, for 30 s when Claude was silent and longer each time,
    // for `longest` when it answered and nothing of that may go in. A new message, a new turn or words of his end it at once.
    // `again`: one more look when that is over. Only for the second silence in a row, so a Claude that stays silent gets no third.
    private var failed = [(screen: ReplyScreen, until: Date, again: Bool)]()
    nonisolated static let longest: TimeInterval = 300
    // Requests in a row without an answer. From the second on, nothing at all is asked for 15 s, 30 s, up to `rest`.
    private var silent = 0
    private var quiet = Date.distantPast
    nonisolated static let rest: TimeInterval = 60
    // What comes up while nothing may be asked gets one look when that is over: of several ends the last one counts.
    private var looksAt: Date?
    func lookOnce(at end: Date) { looksAt = max(looksAt ?? end, end) }
    // True once from then on.
    func lookDue(_ now: Date? = nil) -> Bool {
        guard let looksAt, now ?? clock() >= looksAt else { return false }
        self.looksAt = nil
        return true
    }
    var clock: @MainActor () -> Date = { Date() }

    // Why this screen gets no request, or nil. One draft at a time for a chat: a new one only when it has none, since the
    // last was used, expired or dropped at a lock.
    func had(_ screen: ReplyScreen, scrolled: Bool, now: Date = Date()) -> String? {
        if drafts.contains(where: { $0.screen.sameSpot(screen) && fresh($0, now) && ($0.screen.change(to: screen) == nil || rest(of: $0, after: screen) != nil) }) { return "has its draft" }
        failed.removeAll { now >= $0.until }
        if let block = failed.first(where: { $0.screen.sameSpot(screen) && $0.screen.change(to: screen) == nil }) {
            if block.again { lookOnce(at: block.until) }
            return "Claude gave no draft for it"
        }
        // Only a chat with a name is surely the same one after scrolling: two posts of a feed share their page.
        let scrolled = scrolled && screen.place.chat != nil
        // Used, perhaps sent, and not every app shows Recall that he answered: scrolled up, it can end where it did then.
        // Under a post it never shows, and mail and web chats show it late. Words of his ask again.
        if !screen.typed, used.contains(screen.question), scrolled || screen.platform != .agent && screen.place.chat == nil { return "answered" }
        return seen.isNew(screen, scrolled: scrolled) ? nil : "older messages"
    }
    private func fresh(_ draft: Draft, _ now: Date) -> Bool { now.timeIntervalSince(draft.at) < (draft.screen.working == nil ? Self.life : Self.working) }
    // The empty prompt in this terminal has its draft.
    func holds(_ field: AXUIElement) -> Bool { drafts.contains { $0.screen.platform == .agent && !$0.screen.typed && CFEqual($0.screen.field, field) } }

    // A request is 5 to 20 kB of text, so a hotspot can be his choice. Low Data Mode is one already.
    nonisolated static func metered(expensive: Bool, low: Bool, _ prefs: Preferences) -> Bool { low || expensive && !prefs.replies_hotspot }
    static func metered(_ prefs: Preferences) async -> Bool {
        let network = await ModelStore.network()
        return metered(expensive: network.expensive, low: network.low, prefs)
    }

    // Why nothing may be prepared now, or nil.
    // `claude`: Claude is the current writer. Only Claude prepares: Codex writes when he taps. `typed`: for words of his.
    func blocked(now: Date = Date(), claude: Bool = true, typed: Bool = false, lowPower: Bool, metered: Bool) -> String? {
        if !claude { return "only Claude prepares" }
        if now < pausedUntil { return "waits for a tap" }
        if lowPower { return "battery saver" }
        if metered { return "metered network" }
        if now < quiet { return "Claude is silent" }
        return starts.filter { now.timeIntervalSince($0) < 3600 }.count >= Self.hourly - (typed ? Self.kept : 0) ? "hourly cap" : nil
    }

    // Only the current writer is asked, once more when it is stuck: a handover waits for a tap. `sources` looks for the pages
    // the finished prompt names.
    func start(_ screen: ReplyScreen, _ context: ReplyContext, book: StyleBook, prefs: Preferences, provider: DraftProvider,
               claude: ClaudeSession = ReplyAhead.claude, codex: ReplyWriter.Codex? = nil, now: Date = Date(),
               sources: (@MainActor (String) async -> Sources?)? = nil) {
        let route = codex ?? .shared, current = route.preferred
        add(screen, prefs: prefs, writer: provider == .automatic ? current : provider, now: now, heard: { claude.answeredAt }, sources: sources) {
            var reason: String?
            let result = await ReplyWriter.write(context, book: book, claude: claude, provider: provider, codex: route, prepared: true, unchanged: { false },
                                                 unavailable: { reason = $0 })
            // A limit or a login needs him.
            return Outcome(result: result, reason: reason, moved: provider == .automatic && route.preferred != current || claude.quotaReached || claude.signedOut,
                           until: claude.limitEnds, unusable: reason == ReplyWriter.unusable)
        }
    }

    // A new one takes the place of what the same chat had. A box he has begun to fill and the same box empty each keep
    // their own: he can take his words back. `write` asks for it.
    func add(_ screen: ReplyScreen, prefs: Preferences, writer: DraftProvider, now: Date = Date(), heard: @escaping @MainActor () -> Date = { .distantPast },
             sources: (@MainActor (String) async -> Sources?)? = nil, write: @escaping @MainActor () async -> Outcome) {
        // Not asked yet, and he is elsewhere now. When he comes back it is looked at again.
        for old in drafts where !old.asked { remove(old, "he went on before its turn") }
        for old in drafts where old.screen.sameSpot(screen) && old.screen.typed == screen.typed { remove(old, old.screen.change(to: screen) ?? "asked again") }
        // Never the one this prompt keeps for its empty box.
        if drafts.count >= Self.most, let old = drafts.first(where: { !$0.screen.sameSpot(screen) }) { remove(old, "more recent ones") }
        seen.add(screen)
        failed.removeAll { $0.screen.sameSpot(screen) }
        let draft = Draft(screen, prefs: prefs, writer: writer, at: now, write: write)
        draft.search = sources; draft.heard = heard
        drafts.append(draft)
        advance(now)
        guard !draft.asked else { return }
        Task { [weak self, weak draft] in
            while let self, let draft, !draft.asked, self.drafts.contains(where: { $0 === draft }) {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                self.advance()
            }
        }
    }

    // One at a time: a request behind a stuck one had only what was left of its own time.
    // This one's time starts here, and one that has been silent for four seconds makes room for it.
    func advance(_ now: Date? = nil) {
        let now = now ?? clock()
        guard let next = drafts.last(where: { !$0.asked }) else { return }
        if let busy = drafts.first(where: { $0.asked && $0.outcome == nil }) {
            guard now.timeIntervalSince(max(busy.at, busy.heard())) >= ReplyWriter.second else { return }
            gaveNothing(busy.screen, unusable: false, now)
            return remove(busy, "Claude is silent, and another one waits")
        }
        next.asked = true
        next.at = now
        starts = starts.filter { now.timeIntervalSince($0) < 3600 } + [now]
        let life = next.screen.working == nil ? Self.life : Self.working
        next.expiry = Task { [weak self, weak next] in
            do { try await Task.sleep(for: .seconds(life)) } catch { return }
            if let next { self?.remove(next, "expired") }
        }
        next.work = Task { [weak self] in
            let outcome = await next.write()
            if !Task.isCancelled { self?.written(next, outcome) }
        }
        draftLog.notice("ahead: asked · \(Self.kind(next.screen), privacy: .public)")
    }
    private static func kind(_ s: ReplyScreen) -> String { "\(s.platform.rawValue) · at work \(s.working != nil) · his words \(s.typed)" }

    private func written(_ draft: Draft, _ outcome: Outcome) {
        let now = clock()
        draft.outcome = outcome
        if outcome.moved { pausedUntil = outcome.until ?? .distantFuture }
        if outcome.moved, let end = outcome.until { lookOnce(at: end) }
        draftLog.notice("ahead: \(outcome.result == nil ? "no draft" : "prepared", privacy: .public) after \(now.ms - draft.at.ms) ms")
        if let reply = outcome.result?.reply {
            silent = 0
            findPages(draft, reply, now)
        } else {
            if !outcome.moved { gaveNothing(draft.screen, unusable: outcome.unusable, now) }
            forget(draft)
        }
        advance()
    }
    // Not while the agent works: that draft lives a minute, and most go unused. A prompt that ends in the same
    // words as the last one here has its pages already.
    private func findPages(_ draft: Draft, _ reply: String, _ now: Date) {
        let s = draft.screen
        guard let search = draft.search, s.working == nil, drafts.contains(where: { $0 === draft }) else { return }
        if let last = searched, last.place == s.place, CFEqual(last.field, s.field), last.thread == s.thread, now.ms - last.found.at < Sources.life,
           last.found.prompt == s.text + ReplyText.after(s.text, AgentLog.oneLine(reply)) { return draft.found = last.found }
        draft.searching = Task { [weak self] in
            draft.found = await search(reply)
            if let self, let found = draft.found, self.drafts.contains(where: { $0 === draft }) { self.searched = (s.place, s.field, s.thread, found) }
        }
    }
    private func gaveNothing(_ screen: ReplyScreen, unusable: Bool, _ now: Date) {
        if !unusable {
            silent += 1
            if silent > 1 { quiet = now.addingTimeInterval(min(Self.rest, 15 * pow(2, Double(silent - 2)))); lookOnce(at: quiet) }
        }
        failed = failed.suffix(Self.most) + [(screen, now.addingTimeInterval(unusable ? Self.longest : min(Self.longest, 30 * pow(2, Double(silent - 1)))), !unusable && silent == 2)]
    }
    func expire(_ now: Date) { for old in drafts where !fresh(old, now) { remove(old, "expired") } }

    // Every tap, in any app, and Claude back from its limit: preparing goes on.
    func tapped() { pausedUntil = .distantPast; silent = 0; quiet = .distantPast }

    // A key in the box a reply is being written for: that reply is for other words. Its process goes now, and the next one is up
    // before his keys rest (half a second later when it started only then).
    func typed(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard drafts.contains(where: { $0.outcome == nil }), !Replies.writesNothing(event.keyCode, flags),
              !flags.contains(.command) || [kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_Z].contains(Int(event.keyCode)),
              let app = Foreground.current, let field = AX.node(app.element, kAXFocusedUIElementAttribute) else { return }
        typed(in: field)
    }
    func typed(in field: AXUIElement) {
        for old in drafts.reversed() where old.outcome == nil && CFEqual(old.screen.field, field) { remove(old, "he typed on") }
    }

    // The rest of a written draft when his words since are its beginning, letter for letter, up to the end of a word.
    private func rest(of draft: Draft, after screen: ReplyScreen) -> String? {
        let before = draft.screen.text, text = screen.text
        guard let reply = draft.outcome?.result?.reply, text.utf16.count > before.utf16.count, text.hasPrefix(before),
              screen.platform == .agent || screen.caret == (text as NSString).length, text.dropFirst(before.count).filter(\.isLetter).count >= 4 else { return nil }
        let whole = before + ReplyText.after(before, screen.platform == .agent ? AgentLog.oneLine(reply) : reply)
        guard whole.hasPrefix(text) else { return nil }
        let rest = whole.dropFirst(text.count).trimmingCharacters(in: .whitespaces)
        var then = draft.screen
        then.text = text; then.caret = screen.caret
        return !rest.isEmpty && text + ReplyText.after(text, rest) == whole && then.change(to: screen) == nil ? rest : nil
    }

    // A tap: what was prepared for exactly this, ready or still being written. An older one for the same chat goes, and
    // the tap asks as it would have. Its state counts as done either way.
    func take(_ screen: ReplyScreen, prefs: Preferences, writer: DraftProvider, now: Date = Date()) -> Draft? {
        seen.add(screen)
        let here = drafts.filter { $0.screen.sameSpot(screen) }, exact = here.last { $0.screen.change(to: screen) == nil }
        if exact?.outcome == nil, let old = here.last(where: { rest(of: $0, after: screen) != nil }), let rest = rest(of: old, after: screen),
           old.prefs == prefs, old.writer == writer, fresh(old, now) {
            draftLog.notice("ahead: used \(now.ms - old.at.ms) ms after its start · his next words were its own")
            for draft in [old, exact].compactMap({ $0 }) { remove(draft, "used") }
            let draft = Draft(screen, prefs: prefs, writer: writer, at: old.at, write: old.write)
            draft.asked = true; draft.found = old.found; draft.searching = old.searching
            draft.outcome = Outcome(result: old.outcome?.result.map { ReplyWriter.Result(reply: rest, ms: $0.ms, writer: $0.writer) }, reason: nil, moved: false)
            used.insert(screen.question)
            return draft
        }
        guard let draft = exact ?? here.last(where: { $0.screen.typed == screen.typed }) else {
            draftLog.notice("ahead: nothing prepared for this tap · \(Self.kind(screen), privacy: .public)")
            return nil
        }
        // One that waits behind another chat's: this tap has a Claude of its own.
        let why = draft.prefs != prefs ? "settings changed" : draft.writer != writer ? "the writer changed"
            : !fresh(draft, now) ? "expired" : !draft.asked ? "not asked yet" : draft.screen.change(to: screen)
        if let why {
            // Counts only: which part of the conversation moved while nobody wrote.
            let a = draft.screen.thread, b = screen.thread
            draftLog.notice("ahead: not used · lines \(a.count) to \(b.count) · last \(a.last?.text.count ?? 0) to \(b.last?.text.count ?? 0) characters · request same \(a.dropLast().last == b.dropLast().last) · withheld \(draft.screen.withheld) to \(screen.withheld)")
            remove(draft, why)
            return nil
        }
        draftLog.notice("ahead: \(draft.outcome == nil ? "waited" : "used", privacy: .public) \(now.ms - draft.at.ms) ms after its start · \(Self.kind(screen), privacy: .public)")
        forget(draft)
        used.insert(screen.question)
        return draft
    }
    // The agent in this terminal works again: what was written for its last turn goes, not what was written since.
    func resumed(_ field: AXUIElement) {
        for old in drafts where old.screen.platform == .agent && old.screen.working == nil && CFEqual(old.screen.field, field) { remove(old, "Claude went on") }
    }

    // Its turn is over: what was written in the middle of it does not know the end.
    func finished(_ field: AXUIElement) {
        for old in drafts where old.screen.working != nil && CFEqual(old.screen.field, field) { remove(old, "Claude finished") }
    }

    // He answered this chat himself: what was written before that goes, and scrolling back up does not make it new.
    func answered(_ screen: ReplyScreen) {
        seen.add(screen)
        for old in drafts where old.screen.sameSpot(screen) && old.screen.question != screen.question { remove(old, "he answered") }
    }

    func drop(_ why: String) {
        // What waits first, or it would be asked for in the place of the others.
        for draft in drafts.reversed() { remove(draft, why) }
        failed = []; searched = nil
    }
    // It keeps no clock any more. A tap that took it still gets its answer.
    private func forget(_ draft: Draft) {
        draft.expiry?.cancel()
        drafts.removeAll { $0 === draft }
    }
    private func remove(_ draft: Draft, _ why: String) {
        guard drafts.contains(where: { $0 === draft }) else { return }
        draft.work?.cancel()
        forget(draft)
        draftLog.notice("ahead: dropped · \(why, privacy: .public) · written \(draft.outcome != nil)")
        if draft.asked, draft.outcome == nil { advance() }
    }
}
