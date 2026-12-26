import AppKit
import Carbon

// The draft key (a right Option tap by default) in any text field: read the conversation on screen, write one reply in
// the user's own style for that platform, and type it in at the caret as soon as it is complete. What he typed stays;
// sending stays his. A second tap on the untouched field puts another reply in place of that one. With no
// text field focused, or no Claude Code or Codex to write with, the dock says so. Every tap ends in a draft or in one
// short message, and in a log line that says why (never any text of his or from the screen).
// With "Prepare replies before I tap" on, a chat, mail or post in front of him that waits for his answer has it written
// ahead, and so has Claude Code's prompt when Claude has finished and at every pause while he types it (ReplyAhead).
// In an agent's prompt (Claude Code or Codex in a terminal, the Codex, Claude and ChatGPT apps or web chats) the
// reply is his next prompt, continuing what he typed, written from his earlier prompts in that project and the agent's
// reply on screen. Only references eligible for automatic insertion can follow it.
// `drafting` is what the dock shows while it is written; `changed` tells the dock it moved.
@MainActor @Observable final class Replies {
    private(set) var drafting = false
    @ObservationIgnored var changed: (() -> Void)?
    // A reply or phrase went into the field: Doug's happy beat.
    @ObservationIgnored var landed: (() -> Void)?
    // The rest of one of his recurring phrases, offered while he types an agent prompt. In only when accepted (Tab Tab).
    private(set) var phrase: PhraseOffer?
    // The first Tab of the phrase's Tab Tab is down.
    private(set) var phraseArmed = false
    @ObservationIgnored var phraseChanged: ((PhraseOffer?) -> Void)?
    // The field the reply goes into (screen points, y up), so the dock opens away from it.
    private(set) var fieldFrame: CGRect?

    // The last reply put in, for a redo: a tap on the same field within `redoLife`, while it still holds exactly
    // what it held after the reply went in, puts another in its place. `range` is nil when Recall could not confirm the
    // field holds his text with the reply there (a terminal, an unreadable or rewriting editor): a tap then does nothing
    // rather than add a second reply.
    struct Placed {
        let field: AXUIElement?
        let pid: pid_t
        let at: Date
        let range: NSRange?
        let after: String
        let context: ReplyContext
        let reply: String
        var verified = true
        var chatID: String?
        var pane: TerminalView.Pane?
    }
    // How long a paste nobody could confirm holds back the next tap, and how long a draft he left as it is can be replaced.
    nonisolated static let redoWindow: TimeInterval = 10, redoLife: TimeInterval = 600
    // A draft in a terminal's prompt that he left as it is stays the only one: Recall does not take its own words out there.
    nonisolated static func holdsDraft(verified: Bool, after: String, prompt: String, since: TimeInterval) -> Bool {
        since >= 0 && since <= redoLife && waitForPaste(verified: verified || since > redoWindow, after: after, prompt: prompt)
    }
    // What helps then. For the first seconds a paste nobody saw land can still come, whatever he does to the prompt.
    nonisolated static func heldNotice(verified: Bool, since: TimeInterval) -> String {
        verified || since > redoWindow ? "Clear the prompt for another reply" : "Check the last draft"
    }
    nonisolated static func waitForPaste(verified: Bool, after: String, prompt: String) -> Bool {
        !verified || TerminalReceipt.flat(after) == TerminalReceipt.flat(prompt)
    }
    // What a tap on a field does after an earlier reply there.
    enum Again: Equatable { case fresh, redo, wait }
    // An unverified reply (no range) always makes the next tap within `redoWindow` in that field wait, whatever the box
    // holds now: Recall cannot tell what of it is his.
    nonisolated static func again(sameField: Bool, value: String?, after: String, since: TimeInterval, range: NSRange?,
                                  previousChat: String? = nil, currentChat: String? = nil) -> Again {
        guard sameField, previousChat == currentChat, since >= 0 else { return .fresh }
        guard range != nil else { return since <= redoWindow ? .wait : .fresh }
        guard since <= redoLife, value == after else { return .fresh }
        return value?.utf16.elementsEqual(after.utf16) == true ? .redo : .wait
    }
    // A key or click while a reply is being written means he moved on: the draft is dropped. Never once it is going in.
    nonisolated static func cancels(_ type: NSEvent.EventType, pending: Bool, writing: Bool) -> Bool {
        pending && !writing && [.keyDown, .leftMouseDown, .rightMouseDown].contains(type)
    }
    // Slow editor reads get a fallback cue. A confirmed model request shows it immediately.
    static let showAfter: Duration = .milliseconds(200)

    @ObservationIgnored private let model: Workspace
    @ObservationIgnored private let session: ClaudeSession
    @ObservationIgnored private let aheadSession: ClaudeSession
    @ObservationIgnored let ahead = ReplyAhead()
    @ObservationIgnored private var look: Task<Void, Never>?
    @ObservationIgnored private var looking = false
    // A key or click ended a look, or changed what one saw: the next one starts when he rests.
    @ObservationIgnored private var restless = false
    @ObservationIgnored private var pulse: Timer?
    @ObservationIgnored private var came: (any NSObjectProtocol)?
    // The terminal prompt in front and whether its agent was working, a moment ago.
    @ObservationIgnored private var front: (field: AXUIElement, busy: Bool?)?
    // Terminal prompts whose last finished turn had its request, until their agent works again.
    @ObservationIgnored private var turns = [AXUIElement]()
    // A new message that came while he typed, and WhatsApp's last line as last read for want of an event.
    @ObservationIgnored private var owed = false
    @ObservationIgnored private var line: ThreadLine?
    @ObservationIgnored private var lineAt = Date.distantPast
    // A draft is being written (before it goes in), and a reply is going into the field right now: taps and keys
    // never interrupt that, so nothing is half put in and the clipboard is restored only after the paste landed.
    @ObservationIgnored private(set) var pending = false
    @ObservationIgnored private(set) var writing = false
    @ObservationIgnored private var reveal: Task<Void, Never>?
    @ObservationIgnored private(set) var monitor: Any?
    // Whether Recall had Accessibility when it began to listen.
    @ObservationIgnored private var hadAccess: Bool?
    @ObservationIgnored private var gesture = ModifierTap()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private(set) var placed: Placed?
    // Each tap has its own number: a draft that finishes after a newer tap, or after he typed, never goes in.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var pressed: InputActivity?
    @ObservationIgnored private var tappedAt: Int64 = 0
    // How often this tap may still read again.
    @ObservationIgnored private var rereads = 0
    // This tap gave WhatsApp's message box the keyboard. Once is enough.
    @ObservationIgnored private var given = false
    @ObservationIgnored private(set) var book = StyleBook()
    @ObservationIgnored private var historyVersion = 0
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var phrases = PhraseBook(prompts: [])
    @ObservationIgnored private var phrasesAt = Date.distantPast
    @ObservationIgnored private var phraseTarget: InputTarget?
    @ObservationIgnored private var phraseKeysFor: PhraseOffer?
    @ObservationIgnored private var phraseExpiry: Task<Void, Never>?
    @ObservationIgnored let phraseKeys = GhostKeys()
    @ObservationIgnored private var phraseTap: CFMachPort?

    @ObservationIgnored private let focusedReply: @MainActor (Preferences) -> ReplyField?

    init(_ model: Workspace, session: ClaudeSession = ReplyWriter.claude, aheadSession: ClaudeSession = ReplyAhead.claude,
         focusedReply: @escaping @MainActor (Preferences) -> ReplyField? = { ReplyField(prefs: $0) }) {
        self.model = model
        self.session = session
        self.aheadSession = aheadSession
        self.focusedReply = focusedReply
        model.forgetReplies = { [weak self] in self?.forget("locked, cleared or another writer") }
        phraseKeys.act = { [weak self] action, version in
            Task { @MainActor in
                guard let self, self.phraseKeys.current(version) else { return }
                if action == .accept { await self.acceptPhrase() } else { self.showPhrase(nil, in: nil) }
            }
        }
        phraseKeys.armed = { [weak self] on in
            Task { @MainActor in
                guard let self, self.phraseArmed != on else { return }
                self.phraseArmed = on
                self.phraseChanged?(self.phrase)
            }
        }
        // Typing goes on past the offer: the next pause offers again.
        phraseKeys.changed = { [weak self] version in
            Task { @MainActor in if let self, self.phraseKeys.current(version) { self.showPhrase(nil, in: nil) } }
        }
    }

    static let keys = ReplyKey.all

    private func show(_ on: Bool) {
        reveal?.cancel(); reveal = nil
        guard drafting != on else { return }
        drafting = on
        changed?()
    }
    // Arm the fallback while the editor is still being checked.
    private func begin(frame: CGRect?) {
        task?.cancel(); watch?.cancel(); notice = nil
        generation += 1
        fieldFrame = frame
        pending = true
        let card = generation
        reveal?.cancel()
        reveal = Task { [weak self] in
            do { try await Task.sleep(for: Self.showAfter) } catch { return }
            guard let self, self.generation == card, self.pending || self.writing else { return }
            self.drafting = true
            self.changed?()
        }
    }
    // Nothing to reply to: no draft; the dock shows a short quiet state.
    private(set) var notice: String?
    private func quiet(_ message: String = "Nothing to reply to") {
        draftLog.notice("replies: no draft · \(message, privacy: .public) · \(Date().ms - self.tappedAt) ms after the tap")
        finish(generation)
        notice = message
        let card = generation
        changed?()
        let hold = Self.holds(message) ? 8 : 2
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(hold))
            guard let self, self.generation == card, self.notice != nil else { return }
            self.notice = nil
            self.changed?()
        }
    }
    // What only he can solve stays long enough to press its button (Panels.remedy).
    static let deaf = "Recall needs Accessibility", unseen = "This terminal needs Screen Recording"
    static func holds(_ notice: String) -> Bool {
        [deaf, unseen].contains(notice) || WriterGate.of(notice: notice, writer: .claude, tools: DraftTools(codex: true, claude: true)) != nil || notice.hasPrefix("Needs ")
    }
    private func finish(_ card: Int) {
        guard generation == card else { return }
        pending = false; writing = false
        show(false)
        prepare()
    }

    // Listens for the key only while replies are on, and keeps Claude Code started so a tap pays only for the model.
    // Global key events need Accessibility, which Recall has.
    private var provider = DraftProvider.claude
    // Discard both the draft and reads of pre-clear data that have not yet returned.
    private func forget(_ why: String) {
        historyVersion += 1
        ahead.drop(why)
        aheadSession.close()
        ReplyWriter.Codex.shared.close()
        cancel()
        watch?.cancel(); watch = nil
        waiting = []
        placed = nil; handle = nil
        book = StyleBook(); loaded = false
        phrases = PhraseBook(prompts: []); phrasesAt = .distantPast
        showPhrase(nil, in: nil)
    }

    private var warmClaude: Bool {
        provider == .claude || (provider == .automatic && ReplyWriter.Codex.shared.preferred == .claude)
    }

    private var claudeWrites: Bool { warmClaude && aheadSession.found }

    // Keeps the current writer started, and only that one. A lock, pause, history clear or provider change discards
    // even an unused process; the next key or click starts it again. Only the menu app may prepare Codex.
    private func prepare() {
        guard !pending, active, !Session.locked else { return }
        if warmClaude { return session.warm() }
        let route = ReplyWriter.Codex.shared, due = provider == .automatic && route.due && session.found
        guard route.needsWarm || due, Bundle.main.bundleIdentifier == "nl.athren.recall",
              AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { return }
        route.warm()
        if due { Task { [weak self, session] in if await route.askClaude(session) { self?.ahead.tapped(); self?.ahead.lookOnce(at: Date()) } } }
    }

    func configure(_ prefs: Preferences, trusted: Bool = AXIsProcessTrusted()) {
        if ahead.drafts.contains(where: { $0.prefs != prefs }) { ahead.drop("settings changed") }
        if !prefs.replies_ahead { aheadSession.close() }
        watchFront(prefs.replies_ahead && prefs.replies && !prefs.paused)
        if provider != model.draftProvider {
            forget("another writer")
            session.close()
            provider = model.draftProvider
        }
        let on = prefs.replies && !prefs.paused
        if !on {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            forget("off or paused")
            session.close()
            return
        }
        if !warmClaude { prepare() } else if ReplyWriter.installed() { session.warm() }
        if !loaded {
            loaded = true
            let version = historyVersion
            Task { [weak self] in
                guard let self, var saved = (try? await self.model.memory.read("replyStyle", as: StyleBook?.self)) ?? nil,
                    version == self.historyVersion else { return }
                // Anything learned while the saved book was loading joins it.
                for (key, texts) in self.book.samples { saved.learn(texts, on: ReplyPlatform(rawValue: key) ?? .other) }
                saved.keepPrints(self.book.written ?? [])
                for (app, row) in self.book.fates ?? [:] {
                    for fate in StyleBook.Fate.allCases where row.indices.contains(fate.rawValue) { saved.count(fate, in: app, by: row[fate.rawValue]) }
                }
                self.book = saved
            }
        }
        learnPhrases()
        // macOS gives keys only to a listener that began while Recall had Accessibility. In setup, and after an update that
        // lost it, the permission comes later.
        if let monitor, hadAccess != trusted { NSEvent.removeMonitor(monitor); self.monitor = nil }
        hadAccess = trusted
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                if event.type == .scrollWheel {
                    // A wheel with notches counts lines, a trackpad points.
                    self.climbed = max(0, self.climbed + event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 10))
                    if event.scrollingDeltaY != 0 { self.newer = event.scrollingDeltaY < 0 && self.climbed < 40 }
                    return
                }
                // Typing or clicking while it is written: he moved on, the draft is dropped.
                if Self.cancels(event.type, pending: self.pending, writing: self.writing) {
                    self.cancel()
                    self.quiet(event.type == .keyDown ? "Stopped, you kept typing" : "Stopped, you clicked")
                }
                self.follow(event)
                if event.type == .leftMouseDown || event.type == .keyDown { self.prepare() }
                // Typing right after the click: he writes this one himself.
                if event.type != .flagsChanged { self.climbed = 0 }
                if event.type == .leftMouseDown { self.asked = nil; self.lookAhead() } else if event.type == .keyDown { self.typing(event) }
                let key = ReplyKey.named(self.model.prefs.reply_key)
                let flagsChanged = event.type == .flagsChanged
                // The first press starts Claude Code if it is not running.
                if flagsChanged, key.codes.contains(event.keyCode), event.modifierFlags.rawValue & key.device != 0 {
                    self.prepare()
                    self.pressed = InputActivity()
                }
                // A key another app took as its hotkey never reaches this monitor; the session's key count still moves.
                if key.feed(&self.gesture, flagsChanged: flagsChanged, code: flagsChanged ? event.keyCode : 0, flags: event.modifierFlags,
                            raw: event.modifierFlags.rawValue, at: Int64(event.timestamp * 1000)) {
                    if self.pressed?.keys == InputActivity().keys { self.trigger() }
                    else { draftLog.notice("replies: tap ignored, another key was pressed with it") }
                } else if let held = self.gesture.held {
                    // No message: he and other apps hold modifiers for other reasons.
                    draftLog.notice("replies: no tap, the key was held \(held) ms")
                }
            }
        }
    }

    // Claude Code draws its own suggestion in an empty prompt, in words that read like his. Text counts as Claude's only
    // when two things agree: Return was the last key he pressed in that box, and no caret stands after the text
    // (TerminalView.caretAfter). Dictation, a pasted, dropped or completed text leaves the caret there, with or without a
    // key. `sent`: fields whose box showed that caret when he pressed Return. Everything else is his.
    @ObservationIgnored private var sent = [AXUIElement]()
    @ObservationIgnored private var lastKey = Int64(0)
    // Claude's suggestion as it stood when he began to type over it. It comes back in the same words when he takes his away.
    @ObservationIgnored private var hinted: (field: AXUIElement, text: String)?
    private func suggested(in field: AXUIElement) -> Bool {
        guard let hinted, CFEqual(hinted.field, field), let box = AX.accessibleTail(field).flatMap(TerminalView.claudePrompt) else { return false }
        return !box.caret && box.text == hinted.text
    }
    // The last draft in each terminal prompt, until he sends that prompt.
    @ObservationIgnored private var waiting = [(field: AXUIElement, draft: String, typed: String, app: String)]()
    private func follow(_ event: NSEvent) {
        guard event.type != .flagsChanged, let app = Foreground.current, app.terminal else { return }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift]), now = Date().ms, key = event.type == .keyDown
        let returns = key && [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)) && flags.isEmpty
        if returns, !waiting.isEmpty { settle(app) }
        // Shortcuts that only move between tabs write nothing. Paste, undo and Control keys can.
        let moves = key && (flags.contains(.command) && ![kVK_ANSI_V, kVK_ANSI_Z].contains(Int(event.keyCode))
            || flags.contains(.control) && Int(event.keyCode) == kVK_Tab)
        // Keys that write nothing go by the click's rule: they can only move the caret off the end of his text.
        let still = key && Self.writesNothing(event.keyCode, flags)
        let recent = now - lastKey <= 400 && !still
        // After a click or a shortcut the next key can be for another tab.
        lastKey = key && !returns && !moves && !still ? now : 0
        guard !moves, returns || (!sent.isEmpty || hinted != nil) && !recent, let field = AX.node(app.element, kAXFocusedUIElementAttribute),
              // No box on screen: this answers a menu or a question, and what was in the box comes back after it.
              let box = AX.accessibleTail(field).flatMap(TerminalView.claudePrompt) else { return }
        // He took the suggestion with Tab: the caret stands after it, and the words are his from here on.
        if let own = hinted, CFEqual(own.field, field), box.caret, box.text == own.text { hinted = nil }
        // Neither writes into an empty box, or turns Claude's suggestion into his text.
        if !key || still, box.empty || !box.caret { return }
        // Ghostty still shows the box as it was before this key.
        if returns { hinted = nil } else if !box.empty, !box.caret, Int(event.keyCode) != kVK_Tab, sent.contains(where: { CFEqual($0, field) }) { hinted = (field, box.text) }
        sent.removeAll { CFEqual($0, field) }
        if returns, box.caret { sent = sent.suffix(40) + [field] }
    }

    // The prompt as it stands in the box, "" when that holds no words of his, nil without a box.
    nonisolated static func sending(_ tail: String) -> String? {
        AX.agentLine(in: tail, voiceStart: true, requested: true).map { _ in "" } ?? AX.agentLine(in: tail, whole: true, requested: true)
    }
    // Return in a prompt that holds a draft: what stands in the box now is what he sends.
    private func settle(_ app: Foreground) {
        guard let field = AX.node(app.element, kAXFocusedUIElementAttribute), let i = waiting.firstIndex(where: { CFEqual($0.field, field) }),
              // A menu or a screen without a box: nothing was sent. "\\" before Return is a new line.
              let box = AX.accessibleTail(field).flatMap(Self.sending), !box.hasSuffix("\\") else { return }
        let w = waiting.remove(at: i)
        // Sent before Recall could read it, or cleared earlier. A guess would spoil the count.
        guard !box.allSatisfy(\.isWhitespace) else { return draftLog.notice("replies: draft not counted, the prompt was empty at Return") }
        count(StyleBook.fate(w.draft, sent: box, typed: w.typed), in: w.app)
    }

    // Escape, Shift+Tab, paging, arrows, function keys, and Control with a letter that neither pastes, yanks, breaks the
    // line nor opens an editor. An arrow that brings an earlier prompt back leaves the caret after it, which makes it his.
    nonisolated static func writesNothing(_ code: UInt16, _ flags: NSEvent.ModifierFlags) -> Bool {
        let code = Int(code)
        if [kVK_Escape, kVK_PageUp, kVK_PageDown, kVK_Home, kVK_End, kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12].contains(code) { return true }
        if code == kVK_Tab { return flags.contains(.shift) }
        return flags.contains(.control) && ![kVK_ANSI_V, kVK_ANSI_Y, kVK_ANSI_J, kVK_ANSI_M, kVK_ANSI_G, kVK_ANSI_Z, kVK_ANSI_Minus].contains(code)
    }

    // Stops a draft still being written. Nothing goes in. A reply already going in is never interrupted.
    func cancel() {
        guard !writing else { return }
        look?.cancel(); look = nil; looking = false
        task?.cancel(); task = nil
        generation += 1
        pending = false
        if notice != nil { notice = nil; changed?() }
        show(false)
    }

    private var active: Bool { model.prefs.replies && !model.prefs.paused && !model.suspended && !model.clearing }

    // The one place a reply box becomes a request, for a tap and for a draft prepared before one.
    static func context(_ reply: ReplyRead, redo: Placed? = nil) -> ReplyContext {
        let behind = reply.platform == .email ? Self.behind(reply.initialText, redo?.range.map(NSMaxRange) ?? reply.caret) : ""
        // A signature under the caret is still a new mail, the mail he answers is not.
        let end = !behind.isEmpty ? !OwnWriting.quotes(behind) : reply.notes == reply.typed.trimmingCharacters(in: .whitespacesAndNewlines)
            && (reply.initialText as NSString).length == reply.caret && reply.caret <= 8000
        return ReplyContext(platform: reply.platform, thread: reply.thread, notes: redo?.context.notes ?? reply.typed, app: reply.appName,
                            title: reply.title, below: reply.below, behind: behind, avoid: redo?.reply ?? "", canStart: reply.canStart && (redo != nil || end))
    }
    // What a mail's box holds after the reply's place, "" when that says nothing.
    nonisolated static func behind(_ text: String, _ at: Int) -> String {
        let all = text as NSString
        guard at >= 0, at < all.length else { return "" }
        let rest = String(all.substring(from: at).prefix(4000))
        return rest.contains(where: { $0.isLetter || $0.isNumber }) ? rest : ""
    }
    // The box after a reply went in. A mail editor can fold its lines: then what it shows is what a later tap finds.
    nonisolated static func landed(_ expected: String, shown: String?) -> String {
        shown.flatMap { TerminalReceipt.flat($0) == TerminalReceipt.flat(expected) ? $0 : nil } ?? expected
    }

    // What makes a look besides a click: WhatsApp or a browser coming to the front, a new message
    // in WhatsApp, Claude Code finishing in the terminal in front of him, and anywhere his keys coming to rest.
    private var whatsapp: Bool { Foreground.current.map { !$0.browser && ReplyPlatform.detect($0, url: "") == .whatsapp } == true }
    private func watchFront(_ on: Bool) {
        guard on != (pulse != nil) else { return }
        pulse?.invalidate(); pulse = nil
        if let came { NSWorkspace.shared.notificationCenter.removeObserver(came) }
        came = nil; front = nil
        guard on else { return }
        came = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.front = nil; self?.climbed = 0; self?.line = nil; self?.owed = false; if self?.whatsapp == true || Foreground.current?.browser == true { self?.lookAhead() } }
        }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkFront() } }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        pulse = timer
    }
    private func checkFront() {
        // A dictation bar in front for a moment is not him leaving.
        if Session.locked || NSRunningApplication.current.isActive { asked = nil }
        guard !Session.locked, let app = Foreground.current else { return front = nil }
        guard active, !pending, !writing else { return front = nil }
        // As after his last key: at once, or as soon as his keys rest.
        if ahead.lookDue() { restless = true }
        guard app.terminal, let field = AX.node(app.element, kAXFocusedUIElementAttribute) else {
            front = nil
            // One failed read of a terminal that redraws is not him leaving it.
            if !app.terminal { asked = nil }
            if whatsapp { checkChat() } else if !app.terminal, app.browser || ReplyPlatform.detect(app, url: "") != .other, rested { lookAhead(settled: true) }
            return
        }
        let busy = Self.busy(AX.string(AX.node(app.element, kAXFocusedWindowAttribute), kAXTitleAttribute))
        if busy == true { turns.removeAll { CFEqual($0, field) }; ahead.resumed(field) } else if busy == false { ahead.finished(field) }
        // Claude can also begin by itself, when a background task of it ends. That is no return of his.
        let here = front.map { CFEqual($0.field, field) } == true, same = here && front?.busy == busy
        front = (field, busy)
        guard let works = busy else { return }
        if let asked, !CFEqual(asked, field) { self.asked = nil }
        // Back at a terminal: a turn can have come and gone meanwhile, and what was ready is looked at again.
        if !here, !works { turns.removeAll { CFEqual($0, field) } }
        if works ? !here && asked == nil : !same && !answered(field) { lookAhead() } else if rested { lookAhead(settled: same || works) }
    }
    // A key ends the look before it. The next one starts as soon as his keys rest: he can tap right after his last word.
    private func typing(_ event: NSEvent) {
        look?.cancel(); look = nil; looking = false
        restless = true
        ahead.typed(event)
        sentPrompt(event)
        guard pulse != nil else { return }
        look = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Self.rest + 0.02)) } catch { return }
            self?.checkFront()
        }
    }
    // Longer than between two keys. Until then an empty box can be one he is about to fill, and a word can be half there.
    private static let rest: TimeInterval = 0.6
    // How far he is above where he began to scroll, and whether his last scroll brought him back there or further down. The
    // stops on the way are older messages, and a request for each would cost the reply for the newest one.
    @ObservationIgnored private var climbed = CGFloat(0)
    @ObservationIgnored private var newer = false
    // True once after his last key, and in WhatsApp after a scroll down.
    private var rested: Bool {
        guard restless, !looking, Self.since(.keyDown) > Self.rest else { return false }
        restless = false
        return true
    }
    // Return in a terminal begins a new turn. A short one ends between two looks at the title, so it is looked at again
    // after this as if the prompt had just come to the front.
    private func sentPrompt(_ event: NSEvent) {
        guard [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)), let app = Foreground.current, app.terminal,
              let field = front?.field ?? AX.node(app.element, kAXFocusedUIElementAttribute) else { return }
        turns.removeAll { CFEqual($0, field) }
        // He can be in another tab before the next look at this one's title.
        if event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty { ahead.resumed(field) }
        front = nil
        asked = field
    }
    // The terminal where he just sent a prompt. The empty box under it gets no reply until he comes back to it.
    @ObservationIgnored private var asked: AXUIElement?
    // This finished turn has its draft, also when he scrolled away from what it was written for.
    private func answered(_ field: AXUIElement) -> Bool { turns.contains { CFEqual($0, field) } && ahead.holds(field) }
    // Claude Code keeps a mark in its window title: ◐ or Braille dots turn while it works, ✳ is at rest. nil without one:
    // whether it has finished is then unknown, and nothing is prepared.
    nonisolated static func busy(_ title: String) -> Bool? {
        for mark in title.unicodeScalars {
            if "◐◑◒◓".unicodeScalars.contains(mark) || (0x2801...0x28FF).contains(mark.value) { return true }
            if "✳✻".unicodeScalars.contains(mark) { return false }
        }
        return nil
    }
    private static func since(_ type: CGEventType) -> TimeInterval { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: type) }
    // The chat on screen has a new line. While he scrolls or types it waits until he stops: WhatsApp can also jump to the
    // newest message right after he opens a chat. What only scrolling brought up is known as older (ReplyAhead.had).
    func heard() {
        guard whatsapp else { return }
        guard min(Self.since(.scrollWheel), Self.since(.keyDown)) > Self.rest else { return owed = true }
        owed = false
        lookAhead(again: false)
    }
    // The watcher stops reading when he has touched nothing for 12 s, which is when he waits for an answer. ponytail: one
    // read of the chat (about 60 ms) every 3 s for at most ten minutes. An event from WhatsApp would be better, if it posts one.
    private func checkChat() {
        // Where he stops on his way to newer messages is what he answers. On his way up he reads.
        if newer, Self.since(.scrollWheel) <= Self.rest { restless = true; return }
        if owed { return heard() }
        if rested { return lookAhead(settled: true) }
        let idle = min(Self.since(.keyDown), Self.since(.mouseMoved), Self.since(.leftMouseDown), Self.since(.scrollWheel))
        guard idle > 10, idle < 600, !looking, Date().timeIntervalSince(lineAt) >= 3 else { return }
        lineAt = Date()
        guard let reply = focusedReply(model.prefs) else { return }
        reply.read()
        guard let now = reply.thread.last else { return }
        defer { line = now }
        if let line, line != now { lookAhead(again: false) }
    }

    private func promptScreen(_ target: InputTarget, _ exchange: [ThreadLine], _ start: String, withheld: Bool, working: AgentWindow?) -> ReplyScreen? {
        guard let field = target.field, let window = AX.node(target.app.element, kAXFocusedWindowAttribute) else { return nil }
        return ReplyScreen(place: .init(app: target.app.bundle, url: "", title: target.folder, chat: target.pane.map { String(describing: $0) }), window: window,
                           field: field, platform: .agent, text: start, thread: exchange, withheld: withheld, working: working)
    }
    // Claude Code's prompt: once two reads in a row show the same finished exchange. `settled`: it had finished before he
    // typed, so one read of his words is enough, as while it still works. A tap compares both again.
    private func lookAtPrompt(_ prefs: Preferences, settled: Bool) async {
        func no(_ why: String) { draftLog.notice("ahead: not prepared · \(why, privacy: .public)") }
        let saver = ProcessInfo.processInfo.isLowPowerModeEnabled
        var last: ReplyScreen?
        // Ghostty keeps showing Accessibility the text of half a second ago.
        for delay in [50, 600, 600, 800, 1000] {
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return last == nil ? () : no("a key, a tap or the next click came first") }
            guard active, model.prefs == prefs, !pending, !writing, let app = Foreground.current, app.terminal else { return }
            guard let busy = Self.busy(AX.string(AX.node(app.element, kAXFocusedWindowAttribute), kAXTitleAttribute)) else { return }
            // One read can fail while the terminal draws.
            guard let target = agentTarget(prefs), target.app == app, target.client == "Claude Code", let window = target.agentWindow(prefs: prefs), window.captured > 0
            else { continue }
            let exchange = AgentLog.exchange(window)
            guard let screen = promptScreen(target, exchange, target.prompt, withheld: window.hidesSecret || exchange.isEmpty && !window.visible.isEmpty, working: busy ? window : nil) else { return }
            if busy, !screen.typed, let asked, CFEqual(asked, screen.field) { return }
            guard busy || settled && screen.typed || last != nil && last?.change(to: screen) == nil else {
                if last == nil, screen.wanted, ahead.blocked(claude: claudeWrites, typed: screen.typed, lowPower: saver, metered: false) == nil { aheadSession.warm() }
                last = screen
                continue
            }
            if let why = screen.unwanted { return no(why) }
            if !screen.typed, answered(screen.field) { return no("has its draft") }
            // The paste of a draft counts as keys too. What stands there then is that draft, not a start of his.
            let unsent = waiting.filter { CFEqual($0.field, screen.field) }.map(\.draft) + (placed?.field.map { CFEqual($0, screen.field) } == true ? [placed?.after ?? ""] : [])
            if screen.typed, unsent.contains(where: { TerminalReceipt.flat($0) == TerminalReceipt.flat(target.prompt) }) { return no("his last draft") }
            if let why = ahead.had(screen, scrolled: false) {
                if !screen.typed, !busy, ahead.holds(screen.field) { turns = turns.suffix(40) + [screen.field] }
                return no(why)
            }
            let metered = await ReplyAhead.metered(prefs)
            let (context, book) = await promptRequest(exchange, start: Draft.own(target.prompt), folder: target.folder.isEmpty ? target.project : target.folder, prefs, now: Date().ms)
            guard !Task.isCancelled, active, model.prefs == prefs, ReplyWriter.missing(provider: provider) == nil else { return }
            if let why = ahead.blocked(claude: claudeWrites, typed: screen.typed, lowPower: saver, metered: metered) { return no(why) }
            if !screen.typed, !busy { turns = turns.suffix(40) + [screen.field] }
            return ahead.start(screen, context, book: book, prefs: prefs, provider: provider, claude: aheadSession) { [model] in
                await ReplyAhead.sources(target, reply: $0, window: window, model: model, prefs: prefs)
            }
        }
        if last != nil { no("the screen kept changing") }
    }
    // What the writer gets for an agent's prompt. Earlier prompts in this folder are style examples only.
    private func promptRequest(_ exchange: [ThreadLine], start: String, folder: String, _ prefs: Preferences, now: Int64) async -> (ReplyContext, StyleBook) {
        let prior: [Entry] = folder.isEmpty || !prefs.agents ? [] : (try? await model.memory.read(
            "list", ["filter": "prompts", "project": folder, "limit": 40], as: [Entry].self)) ?? []
        var book = StyleBook()
        book.learn(AgentLog.samples(prior, folder: folder, now: now), on: .agent)
        return (ReplyContext(platform: .agent, thread: exchange, notes: start), book)
    }

    // After a click, or one of the moments above: once two reads in a row show the same chat (an app or page still opening it shows less, or the last
    // one), its reply is written if ReplyAhead allows. Nothing shows. A key, a tap or the next click ends the look.
    // `again`: start over when a look is already going on. `settled`: he was here before his keys came to rest, so nothing
    // is still opening and one read is enough. WhatsApp can miss a row in one read.
    private func lookAhead(again: Bool = true, settled: Bool = false) {
        guard again || !looking else { return }
        look?.cancel(); look = nil; looking = false
        let prefs = model.prefs
        guard prefs.replies_ahead, active, !pending, !writing else { return }
        looking = true
        look = Task { [weak self] in
            defer { if !Task.isCancelled { self?.looking = false } }
            // The app he clicked is not in front yet.
            if !settled { do { try await Task.sleep(for: .milliseconds(150)) } catch { return } }
            if Foreground.current?.terminal == true { await self?.lookAtPrompt(prefs, settled: settled); return }
            let saver = ProcessInfo.processInfo.isLowPowerModeEnabled
            var last: ReplyScreen?
            // Why nothing was prepared, for the log. Nothing of what is on screen.
            func no(_ why: String) { draftLog.notice("ahead: not prepared · \(why, privacy: .public)") }
            for delay in [100, 200, 300, 500, 700, 900] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return last == nil ? () : no("a key, a tap or the next click came first") }
                guard let self, self.active, self.model.prefs == prefs, !self.pending, !self.writing else { return }
                guard let reply = self.focusedReply(prefs) else {
                    // Only a chat app or a page can still be opening its box.
                    guard !settled, let app = Foreground.current, app.browser || ReplyPlatform.detect(app, url: "") != .other else { return }
                    last = nil
                    continue
                }
                guard ![.agent, .other].contains(reply.platform) else { return }
                guard !reply.aside else { return no("not a reply box") }
                // The paste of a draft counts as keys too. What stands there then is that draft, not a start of his. A mail
                // editor can fold its lines.
                if let placed = self.placed, let field = placed.field, CFEqual(field, reply.field), !reply.initialText.allSatisfy(\.isWhitespace),
                   TerminalReceipt.flat(reply.initialText) == TerminalReceipt.flat(placed.after.isEmpty ? placed.context.notes + placed.reply : placed.after) { return no("his last draft") }
                reply.read()
                let screen = reply.screen
                guard settled && screen.typed && reply.platform != .whatsapp || last != nil && last?.change(to: screen) == nil else {
                    if last == nil, screen.wanted, self.ahead.blocked(claude: self.claudeWrites, typed: screen.typed, lowPower: saver, metered: false) == nil { self.aheadSession.warm() }
                    last = screen
                    continue
                }
                let scrolled = Self.since(.scrollWheel) < 60 && !self.newer
                if let why = screen.unwanted {
                    if screen.thread.last?.mine == true { self.ahead.answered(screen) }
                    return no(why)
                }
                if let why = self.ahead.had(screen, scrolled: scrolled) { return no(why) }
                if screen.followsUp { self.ahead.answered(screen) }
                guard ReplyWriter.missing(provider: self.provider) == nil else { return }
                let metered = await ReplyAhead.metered(prefs)
                guard !Task.isCancelled, self.active, self.model.prefs == prefs else { return }
                if let why = self.ahead.blocked(claude: self.claudeWrites, typed: screen.typed, lowPower: saver, metered: metered) {
                    return no(why)
                }
                var book = self.book
                book.learn(self.own(reply), on: reply.platform)
                return self.ahead.start(screen, Self.context(reply), book: book, prefs: prefs, provider: self.provider, claude: self.aheadSession)
            }
            if last != nil { no("the chat kept changing") }
        }
    }

    func trigger() {
        AX.askAgain()
        let prefs = model.prefs
        guard active, !Session.locked, !writing, AXIsProcessTrusted() else {
            draftLog.notice("replies: tap ignored · on \(prefs.replies) paused \(prefs.paused) suspended \(self.model.suspended) clearing \(self.model.clearing) locked \(Session.locked) inserting \(self.writing) trusted \(AXIsProcessTrusted())")
            if model.clearing { tappedAt = Date().ms; quiet("Clearing history. Tap again") }
            else if active, !Session.locked, !writing { tappedAt = Date().ms; quiet(Self.deaf) }
            return
        }
        // A repeat tap while waiting must not cancel and restart the same request.
        if pending {
            draftLog.notice("replies: tap ignored, still writing \(Date().ms - self.tappedAt) ms after the first")
            return show(true)
        }
        cancel()
        ahead.tapped()
        // WhatsApp can take most of a second to show a chat he just opened.
        rereads = whatsapp ? 3 : 1
        given = false
        tappedAt = Date().ms
        draftLog.notice("replies: tap in \(Foreground.current?.name ?? "no app", privacy: .public) · writer \(self.model.currentWriter.toolName, privacy: .public)")
        startDraft(prefs, retry: true)
    }

    private func startDraft(_ prefs: Preferences, retry: Bool) {
        if let target = agentTarget(prefs) {
            if let missing = ReplyWriter.missing(provider: provider) { return quiet(missing) }
            let now = Date()
            var redo: Placed?
            if !target.app.terminal, let p = placed, p.pid == target.app.pid {
                switch Self.again(sameField: p.field.flatMap { f in target.field.map { CFEqual(f, $0) } } ?? false, value: target.prompt,
                                  after: p.after, since: now.timeIntervalSince(p.at), range: p.range) {
                case .wait: return quiet("Check the last draft")
                case .redo: redo = p
                case .fresh: break
                }
            }
            begin(frame: target.frame)
            let card = generation
            task = Task { [weak self] in await self?.draftPrompt(target, redo: redo, card: card) }
            return
        }
        if let app = Foreground.current, app.terminal {
            if retry, retryRead(prefs) { return }
            return quiet(terminalNotice(app, prefs))
        }
        startReply(prefs, retry: retry)
    }

    private static let panes = "Not sure Claude Code has the keyboard here"
    private func terminalNotice(_ app: Foreground, _ prefs: Preferences) -> String {
        guard app.allowed(prefs) else { return "Terminal excluded in Privacy" }
        guard app.isFront, !Session.locked, !IsSecureEventInputEnabled(),
              let field = AX.node(app.element, kAXFocusedUIElementAttribute), !AX.secure(field)
        else { return "Can’t read this terminal" }
        if let selection = AX.range(field, kAXSelectedTextRangeAttribute), selection.length > 0 {
            return "Clear the text selection first"
        }
        guard let tail = AX.accessibleTail(field) else {
            draftLog.notice("replies: no visible terminal range after retry")
            return ScreenText.needed(field) && !CGPreflightScreenCaptureAccess() ? Self.unseen : "Can’t read this terminal"
        }
        guard let view = TerminalView(tail, requested: true) else {
            draftLog.notice("replies: ambiguous terminal layout after retry")
            return tail.contains("❯") ? Self.panes : "Widen the active prompt pane"
        }
        if TerminalView.beside(view.text, title: AX.string(AX.node(app.element, kAXFocusedWindowAttribute), kAXTitleAttribute)) { return Self.panes }
        let marker = AX.agentClient(in: view.text) != nil
        let typed = AX.agentLine(in: view.text, whole: true, requested: true)
        draftLog.notice("replies: prompt unavailable after retry · divided \(view.pane != nil) · prompt marker \(marker) · box \(typed != nil)")
        guard marker else { return "Click inside the agent prompt" }
        guard let typed else { return "Answer or close the open menu first" }
        return Draft.hasReferences(typed) ? "Send the prompt with its references first" : "Commands stay as you typed them"
    }

    // Chrome and the Mac WhatsApp app can publish the editor before its text or conversation.
    // Re-read once, on this same focus only. A retry never asks the writer twice.
    private func startReply(_ prefs: Preferences, retry: Bool) {
        let activity = InputActivity()
        guard let reply = focusedReply(prefs) else {
            if retry, retryRead(prefs) { return }
            if giveKeyboard(prefs) { return }
            return quiet("Focus a reply box")
        }
        let now = Date()
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        begin(frame: CGRect(x: reply.frame.minX, y: top - reply.frame.maxY, width: reply.frame.width, height: reply.frame.height))
        reply.read()
        guard activity == InputActivity() else { return quiet("Input changed") }
        guard reply.stillFocused else { return quiet("Reply box changed") }
        var redo: Placed?
        if let p = placed {
            switch Self.again(sameField: p.field.map { CFEqual($0, reply.field) } ?? false, value: reply.initialText, after: p.after,
                              since: now.timeIntervalSince(p.at), range: p.range, previousChat: p.chatID, currentChat: reply.chatID) {
            case .wait: return quiet("Check the last draft")
            case .redo: redo = p
            case .fresh: break
            }
        }
        let context = Self.context(reply, redo: redo)
        if retry, context.thread.isEmpty, context.below.isEmpty, !OwnWriting.quotes(context.behind), retryRead(prefs, reply: reply) { return }
        if retry, ReplyField.readsAgain(unsure: reply.unsure, newest: reply.newest, left: rereads), retryRead(prefs, reply: reply) { return }
        if let newest = reply.newest { return quiet(newest.rawValue) }
        guard Self.readable(context) else {
            return quiet(reply.platform == .linkedin ? "Couldn’t read this post or chat" :
                         reply.platform == .whatsapp ? "Couldn’t read this chat" : "Nothing to reply to")
        }
        if !context.localOpening, let missing = ReplyWriter.missing(provider: provider) { return quiet(missing) }
        // Another one in its place is asked for: what was prepared since continues the last.
        let early = redo == nil ? ahead.take(reply.screen, prefs: prefs, writer: model.currentWriter) : nil
        if early == nil { draftLog.notice("ahead: tap without one · redo \(redo != nil) · typed \(!reply.notes.isEmpty) · his message last \(reply.thread.last?.mine == true)") }
        // A draft that is ready goes in before there is anything to show.
        if !context.localOpening, early?.outcome == nil { show(true) }
        let own = self.own(reply)
        if !own.isEmpty, book.learn(own, on: reply.platform) { save() }
        // Counts only: how many of his own messages the style for this platform comes from.
        draftLog.notice("replies: \(reply.platform.rawValue, privacy: .public) style from \(self.book.messages(reply.platform).count) own messages")
        let book = book, provider = provider, card = generation, session = session, version = historyVersion
        let range = redo?.range ?? NSRange(location: reply.caret, length: 0)
        let ready = Date().ms
        task = Task { [weak self] in
            var change: ReplyField.Change?, reason: String?, generated = ready
            let landed = await Self.land(context, book: book, claude: session, provider: provider, early: early, over: range,
                                         unavailable: { reason = $0 }, unchanged: {
                generated = Date().ms
                guard change == nil, self?.generation == card, self?.active == true, self?.model.prefs == prefs,
                      activity == InputActivity() else { return false }
                // A reply that was ready comes right after the read, with no key or click since. LinkedIn needs 0.4 s for one,
                // which would only be a wait. WhatsApp can still be drawing the chat he just chose, and needs 0.06 s.
                if early?.outcome != nil, reply.platform == .linkedin, generated - ready < 100 { return true }
                change = reply.change(prefs)
                return change == nil && activity == InputActivity()
            }, retryRead: {
                guard retry, change == .redraw, activity == InputActivity() else { return false }
                change = nil
                return true
            }) { text, range in
                self?.writing = true
                return try await reply.write(text, over: range)
            }
            guard let self, self.generation == card else { return }
            let attempted = self.writing
            if attempted {
                draftLog.notice("replies: read \(ready - self.tappedAt) ms, write \(generated - ready) ms, verify and paste \(Date().ms - generated) ms")
            }
            self.finish(card)
            guard version == self.historyVersion, self.active else { return }
            guard let landed else {
                if let change { return self.quiet(change.rawValue) }
                if activity != InputActivity(), !attempted { return self.quiet("Input changed") }
                return self.quiet(reason ?? (attempted ? "Couldn’t insert draft" :
                    ReplyWriter.problem(session, provider: provider) ?? "No draft for this conversation"))
            }
            if landed.range != nil { Sounds.play(.inserted); self.landed?() }
            else { self.quiet("Check the last draft") }
            // Match the exact edit we verified, never a later keystroke at a different offset.
            let after = landed.range == nil ? "" : Self.landed((reply.initialText as NSString).replacingCharacters(in: range, with: landed.text), shown: reply.value)
            Authored.add(landed.text)
            // A mail's box can go on with a signature or the mail he answers.
            if reply.platform != .other {
                self.book.wrote([.email, .x].contains(reply.platform) ? context.notes + landed.text : after.isEmpty ? landed.text : after)
                self.save()
            }
            // He tapped for another one in its place.
            if redo != nil, reply.chatID != nil { self.count(.deleted, in: reply.app.name) }
            self.placed = Placed(field: reply.field, pid: reply.app.pid, at: Date(), range: landed.range, after: after, context: context,
                                 reply: landed.text, chatID: reply.chatID)
            if landed.range != nil {
                let draft = after.trimmingCharacters(in: .whitespacesAndNewlines)
                if [.email, .x].contains(reply.platform) { self.learnFromPage(reply, draft: draft, page: SentPage(reply)) } else { self.learnWhatIsSent(reply, draft: draft) }
            }
        }
    }

    // After a click on a message or in the chat list nothing he can type in has the keyboard. The box of the chat he sees gets it, and
    // from there this is any tap: the same reads, and the same checks before anything goes in.
    private func giveKeyboard(_ prefs: Preferences) -> Bool {
        let activity = InputActivity()
        guard !given, whatsapp, let app = Foreground.current, app.allowed(prefs), !IsSecureEventInputEnabled(),
              let window = AX.node(app.element, kAXFocusedWindowAttribute), let box = WhatsAppBox.find(app, in: window), !AX.secure(box),
              app.isFront, activity == InputActivity() else { return false }
        // A busy WhatsApp can take it without saying so in time. Whether it did is looked at below.
        guard [.success, .cannotComplete].contains(AXUIElementSetAttributeValue(box, kAXFocusedAttribute as CFString, kCFBooleanTrue)) else { return false }
        // From here on it is a new tap in that box, with a tap's own second reads.
        given = true; rereads = 3
        func there() -> Bool {
            AX.askAgain()
            return app.isFront && AX.node(app.element, kAXFocusedUIElementAttribute).map { CFEqual($0, box) } == true
                && AX.node(app.element, kAXFocusedWindowAttribute).map { CFEqual($0, window) } == true
        }
        begin(frame: nil)
        let card = generation
        task = Task { [weak self] in
            for delay in [10, 30, 60, 100, 150] where !there() {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            }
            guard let self, self.generation == card else { return }
            // As in retryRead: the read below must not see this task as its own cancelled one.
            self.task = nil
            self.finish(card)
            let took = there()
            draftLog.notice("replies: gave WhatsApp's message box the keyboard · took it \(took)")
            guard took, self.active, self.model.prefs == prefs, !Session.locked, activity == InputActivity() else { return self.quiet("Focus a reply box") }
            self.startReply(prefs, retry: self.rereads > 0)
        }
        return true
    }

    private func retryRead(_ prefs: Preferences, reply: ReplyField? = nil) -> Bool {
        AX.askAgain()
        guard let app = Foreground.current, app.allowed(prefs),
              reply?.platform == .whatsapp || Self.looksAgain(app),
              let field = AX.node(app.element, kAXFocusedUIElementAttribute), !AX.secure(field),
              let window = AX.node(app.element, kAXFocusedWindowAttribute), reply?.stillFocused != false else { return false }
        let activity = InputActivity()
        let title = AX.string(window, kAXTitleAttribute)
        rereads -= 1
        if !pending { begin(frame: nil) }
        let card = generation
        task = Task { [weak self] in
            let delay = max(150, TerminalCadence.draftDelay(bundle: app.bundle))
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard let self, self.generation == card else { return }
            AX.askAgain()
            // begin() cancels the previous task. Clear this finished wait
            // first, or the chat traversal sees its own retry as cancelled.
            self.task = nil
            self.finish(card)
            let now = AX.node(app.element, kAXFocusedUIElementAttribute)
            guard self.active, self.model.prefs == prefs, app.isFront, !Session.locked, activity == InputActivity(),
                  // WhatsApp puts the caret in the box of a chat he just chose by itself: nothing was read before that.
                  now.map({ CFEqual(field, $0) }) == true || reply == nil && self.whatsapp,
                  let current = AX.node(app.element, kAXFocusedWindowAttribute), CFEqual(window, current), reply?.stillFocused != false,
                  // "(2) Messaging" counts on while he waits.
                  app.terminal || ReplyScreen.steadyTitle(AX.string(current, kAXTitleAttribute)) == ReplyScreen.steadyTitle(title)
            else { return self.quiet("Focus moved. Tap again") }
            if app.terminal { self.startDraft(prefs, retry: false) }
            else { self.startReply(prefs, retry: self.rereads > 0) }
        }
        return true
    }
    // Any app he replies in can be busy for a moment. Then it has no box, or a chat that looks empty and would get an opening line.
    nonisolated static func looksAgain(_ app: Foreground) -> Bool { app.browser || app.terminal || ReplyPlatform.detect(app, url: "") != .other }

    // One draft into one field: written, checked against the field as it is now, then put in at the caret after what
    // he typed, or over `range` (our last reply, for a redo). `unchanged`: the field still holds what it held at the tap.
    // Returns the text put in and where it is, or nil when nothing went in.
    nonisolated static func readable(_ c: ReplyContext) -> Bool {
        c.newMessage || c.thread.contains { StyleBook.usable($0.text) } || !c.lower.isEmpty
            || OwnWriting.quotes(c.behind) && StyleBook.usable(c.behind)
    }

    // Returns nil when nothing went in; otherwise the text, and where it is when the field holds exactly his text with
    // it there (nil range: no redo).
    static func land(_ context: ReplyContext, book: StyleBook, claude: ClaudeSession? = nil, provider: DraftProvider = .claude, codex: ReplyWriter.Codex? = nil,
                     early: ReplyAhead.Draft? = nil, over range: NSRange?, unavailable: (String) -> Void = { _ in }, unchanged: () -> Bool,
                     retryRead: () -> Bool = { false }, write: (String, NSRange?) async throws -> NSRange?) async -> (text: String, range: NSRange?)? {
        // A confirmed new message can start locally. A filtered thread is never treated as empty.
        guard Self.readable(context) else { return nil }
        var written: ReplyWriter.Result?
        if let early {
            let outcome = await early.value()
            guard !Task.isCancelled else { return nil }
            written = outcome?.result
            if let reason = outcome?.reason, written == nil, ![ReplyWriter.unusable, ReplyWriter.broken].contains(reason) { unavailable(reason); return nil }
            // Slow, empty, or it met the limit and the next writer has this tap: from here on as any tap.
            if written == nil { guard unchanged() else { return nil } }
        }
        if written == nil {
            written = await ReplyWriter.write(context, book: book, claude: claude, provider: provider, codex: codex, unchanged: unchanged, unavailable: unavailable)
        }
        guard let draft = written, !Task.isCancelled else { return nil }
        let text = ReplyText.after(context.notes, draft.reply)
        if !unchanged() {
            guard retryRead() else { return nil }
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return nil }
            guard !Task.isCancelled, unchanged() else { return nil }
        }
        do { return (text, try await write(text, range)) } catch {
            if let error = error as? Clipboard.Unavailable { unavailable(error.localizedDescription) }
            draftLog.notice("replies: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // An agent prompt goes in without bringing its app back to the front: he may have moved on. `sent`: something may
    // have reached the prompt (verified, or a paste whose result could not be read): the next tap must not add a second.
    static func putPrompt(_ text: String, into box: PromptBox, current: () -> Bool = { true },
                          unavailable: (String) -> Void = { _ in }) async -> (sent: Bool, verified: Bool) {
        do {
            let verified = try await box.insert(text, allowPaste: true, activate: false, current: current)
            return (true, verified)
        } catch {
            if let error = error as? Clipboard.Unavailable { unavailable(error.localizedDescription) }
            draftLog.notice("replies: \(error.localizedDescription, privacy: .public)")
            return (false, false)
        }
    }

    private func count(_ fate: StyleBook.Fate, in app: String) {
        book.count(fate, in: app)
        draftLog.notice("replies: draft \(String(describing: fate), privacy: .public) in \(app, privacy: .public)")
        save()
    }

    private func save() {
        guard let style = try? book.object() else { return }
        let version = historyVersion
        Task { [weak self] in
            guard let self, self.active, self.historyVersion == version else { return }
            _ = try? await self.model.memory.read("saveReplyStyle", ["style": style], as: Bool.self)
        }
    }

    // His messages below what stood there at the tap. When that has scrolled away: the ones that were not in it.
    nonisolated static func sent(_ now: [ThreadLine], since before: [ThreadLine]) -> [String] {
        let tail = Array(before.suffix(2))
        let end = now.count < tail.count ? nil : (0...now.count - tail.count).last { Array(now[$0..<$0 + tail.count]) == tail }
        let new = end.map { Array(now[($0 + tail.count)...]) } ?? now.filter { !before.contains($0) }
        return new.filter { $0.mine == true }.map(\.text)
    }
    nonisolated static func samples(_ thread: [ThreadLine], on platform: ReplyPlatform) -> [String] {
        guard platform.sided || platform == .linkedin else { return [] }
        let texts = thread.map(\.text)
        return thread.enumerated().compactMap { i, line in
            // His answer to "what is the password?" is no example either.
            guard line.mine == true, !line.text.contains("[shared "), !ReplyContext.answersSecret(texts, i) else { return nil }
            var text = line.text
            if platform == .linkedin, let name = text.range(of: ": ") { text = String(text[name.upperBound...]) }
            guard !text.hasPrefix("["), !Authored.inside(text) else { return nil }
            return text
        }
    }

    // What on this screen is certainly his: his side of a chat, a mail under his address, a post under his handle.
    func own(_ reply: ReplyRead) -> [String] {
        switch reply.platform {
        case .email: OwnWriting.mails(reply.thread, from: OwnWriting.addresses(url: reply.url, title: reply.title, about: Profile.text)).filter { !Authored.inside($0) }
        case .x: handle.map { OwnWriting.posts(reply.seen, field: reply.frame, handle: $0) }?.filter { !Authored.inside($0) } ?? []
        default: Self.samples(reply.thread, on: reply.platform)
        }
    }
    // His handle on X, once a page has shown it.
    @ObservationIgnored var handle: String?

    // A mail or post he sent stands on the page a moment after the box is gone or empty. Only one like what the box held
    // counts: he can be somewhere else by then.
    func learnFromPage(_ reply: ReplyRead, draft: String, page: SentPage, every pause: Duration = .seconds(1)) {
        watch?.cancel()
        let addresses = OwnWriting.addresses(url: reply.url, title: reply.title, about: Profile.text), platform = reply.platform, frame = reply.frame
        watch = Task { [weak self] in
            if platform == .x, let found = page.handle() { self?.handle = found }
            // Nothing on this page could be told to be his.
            guard platform == .email ? !addresses.isEmpty : self?.handle != nil else { return }
            let column = CGRect(x: frame.minX, y: 100_000, width: frame.width, height: 1)
            var last = draft, looks = 0
            for _ in 0..<600 {
                do { try await Task.sleep(for: pause) } catch { return }
                guard let self, self.active, looks < 4 else { return }
                guard page.front() else { continue }
                if let now = page.box(), !now.allSatisfy(\.isWhitespace) { last = now; looks = 0; continue }
                looks += 1
                // What he sent takes the place of the box: from the nearest part of the page that is still there.
                var sent: String?
                page.parts { seen in
                    let own = platform == .email ? OwnWriting.mails(ThreadLayout.lines(seen, field: column, sided: false, limit: 200), from: addresses)
                        : self.handle.map { OwnWriting.posts(seen, field: frame, handle: $0) } ?? []
                    sent = OwnWriting.sent(last, among: own)
                    return sent != nil
                }
                guard let sent else { continue }
                // Never the mail he answered, which the box can hold as well.
                let changed = self.book.corrected(OwnWriting.unquoted(draft), to: sent, on: platform)
                if self.book.learn([sent], on: platform) || changed { self.save() }
                return
            }
        }
    }

    // A closed, unreadable or cleared composer is not a send. Look for an actual new outgoing message.
    private func learnWhatIsSent(_ reply: ReplyField, draft: String) {
        watch?.cancel()
        guard reply.platform.sided || reply.platform == .linkedin else { return }
        watch = Task { [weak self] in
            var last = draft, empty = 0
            let before = reply.thread, chat = reply.chatID
            for _ in 0..<600 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.active else { return }
                // Looking something up in another app: his draft waits for him.
                guard reply.app.isFront else { continue }
                guard reply.stillFocused, let now = reply.value else { return }
                if !now.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { last = now; empty = 0; continue }
                let sent = last.trimmingCharacters(in: .whitespacesAndNewlines)
                reply.read()
                guard reply.chatID == chat else { return }
                empty += 1
                let new = Self.sent(reply.thread, since: before)
                // The message can show a moment after the box empties. After that there was none.
                if new.isEmpty, empty < 4 { continue }
                // Counted only where the app itself names the chat and who wrote each message: WhatsApp on the Mac.
                if chat != nil, !reply.thread.isEmpty { self.count(StyleBook.fate(draft, among: new, typed: reply.notes), in: reply.app.name) }
                guard sent != draft, sent != reply.notes, StyleBook.usable(sent), reply.thread.last.map({ Self.samples([$0], on: reply.platform) }) == [sent],
                      Self.samples(reply.thread.suffix(3), on: reply.platform).last == sent
                else { return }
                let changed = self.book.corrected(draft, to: sent, on: reply.platform)
                if self.book.learn([sent], on: reply.platform) || changed { self.save() }
                return
            }
        }
    }

    // MARK: Recurring phrases

    // His last 1,500 prompts, read again at most once an hour. Nothing leaves the Mac.
    private func learnPhrases() {
        guard Date().timeIntervalSince(phrasesAt) > 3600 else { return }
        phrasesAt = Date()
        let version = historyVersion
        Task { [weak self, model] in
            var prompts = [Entry](), before: (Int64, Int64) = (0, 0)
            while prompts.count < 1500 {
                let page: [Entry] = (try? await model.memory.read(
                    "list", ["filter": "prompts", "limit": 300, "before": before.0, "beforeId": before.1], as: [Entry].self)) ?? []
                guard self?.historyVersion == version else { return }
                prompts += page
                guard page.count == 300, let last = page.last else { break }
                before = (last.at, last.id)
            }
            // Every line against the others: not on the main thread.
            let texts = prompts.reversed().map(\.text), book = await Task.detached(priority: .utility) { PhraseBook(prompts: texts) }.value
            guard self?.historyVersion == version else { return }
            self?.phrases = book
        }
    }

    private func showPhrase(_ offer: PhraseOffer?, in target: InputTarget?) {
        phraseTarget = offer == nil ? nil : target
        guard offer != phrase else { return }
        phrase = offer
        if offer == nil { phraseShown(false) }
        phraseChanged?(offer)
    }

    // The dock says whether the phrase is what it shows: only then do Tab Tab and Esc go to it, never while the
    // dock shows another offer that Tab Tab adds. It goes after GhostRules.stale, as that offer does.
    func phraseShown(_ shown: Bool) {
        guard shown, let offer = phrase, let target = phraseTarget else {
            if phraseKeysFor != nil { phraseKeysFor = nil; phraseExpiry?.cancel(); phraseKeys.set(nil) }
            return
        }
        guard phraseKeysFor != offer else { return }
        if phraseTap.map(CFMachPortIsValid) != true { phraseTap = Ghost.install(phraseKeys) }
        phraseKeysFor = offer
        phraseKeys.set(GhostOffer(pid: target.app.pid, at: Date().ms, codex: target.app.terminal && target.client == "Codex CLI"))
        phraseExpiry?.cancel()
        phraseExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(GhostRules.stale)) } catch { return }
            if let self, self.phrase == offer { self.showPhrase(nil, in: nil) }
        }
    }

    // Each pause in an agent draft (the watcher's propose).
    func typed(_ field: InputTarget) {
        guard active, field.pane == nil else { return showPhrase(nil, in: nil) }
        learnPhrases()
        showPhrase(field.canAutoInsert || field.app.terminal ? phrases.offer(field.prompt) : nil, in: field)
    }

    // The dock's accept: the rest goes after what he typed, checked against the same field and draft.
    func acceptPhrase() async {
        guard let offer = phrase, let target = phraseTarget else { return }
        showPhrase(nil, in: nil)
        if (try? await target.insert(target.app.terminal ? offer.rest : target.prompt + offer.rest, allowPaste: true)) == true { Sounds.play(.inserted); landed?() }
    }

    // MARK: Agent prompts

    private func agentTarget(_ prefs: Preferences) -> InputTarget? {
        guard let app = Foreground.current, app.terminal || app.agent || app.browser else { return nil }
        let named = model.watcher.namedCodex
        if app.terminal, !sent.isEmpty || hinted != nil, let field = AX.node(app.element, kAXFocusedUIElementAttribute),
           sent.contains(where: { CFEqual($0, field) }) || suggested(in: field),
           let target = InputTarget(prefs: prefs, enhance: false, automatic: true, dictation: true, named: named, requestedDraft: true, untouched: true),
           target.app == app, target.untouched { return target }
        let target = InputTarget(prefs: prefs, enhance: true, named: named, requestedDraft: true)
            ?? InputTarget(prefs: prefs, enhance: false, automatic: true, dictation: true, named: named, requestedDraft: true)
        guard let target, target.app == app, target.agent || target.app.terminal else { return nil }
        return target
    }

    // What of an agent's page may go along, without the marks for what stays here: to an agent they would read as words.
    // `withheld`: an exchange is there and all of it stays here, for a secret's value or as only marks are left. His typed start
    // goes on alone then, and an empty box gets a local question. The writer is not told.
    nonisolated static func agentPage(_ thread: [ThreadLine], client: String = "", behind: Bool = false) -> (lines: [ThreadLine], withheld: Bool) {
        var lines = thread.filter { $0.text != ThreadLayout.mark }
        // Claude Code's screen is already in shareable pieces.
        if client != "Claude Code" {
            lines = lines.compactMap { line in
                let text = AgentText.shared(line.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
                return text.allSatisfy(\.isWhitespace) ? nil : ThreadLine(mine: line.mine, text: text)
            }
        }
        return (lines, lines.isEmpty && (!thread.isEmpty || behind))
    }

    // The visible exchange sets the task. Earlier prompts in this folder are style examples only.
    // A terminal gets only the continuation. An app gets the observed text plus the continuation.
    private func draftPrompt(_ target: InputTarget, redo: Placed?, card: Int) async {
        let prefs = model.prefs, now = Date().ms, version = historyVersion
        defer { finish(card) }
        guard !Task.isCancelled, generation == card, active else { return }
        guard target.sameField() else { return quiet("Focus moved. Tap again") }
        let activity = InputActivity()
        var target = target
        var window = target.agentWindow(prefs: prefs)
        let last = placed.flatMap { previous -> Placed? in
            guard target.app.terminal, previous.pid == target.app.pid, target.pane == previous.pane,
                  let field = previous.field, let current = target.field, CFEqual(field, current),
                  Date().timeIntervalSince(previous.at) <= Self.redoLife else { return nil }
            return previous
        }
        let recent = last.flatMap { Date().timeIntervalSince($0.at) <= Self.redoWindow ? $0 : nil }
        // A fast tap can expose a cached prefix even with a complete turn above it.
        let delay = TerminalCadence.draftDelay(bundle: target.app.bundle)
        let unread = target.client == "Claude Code" ? window?.captured ?? 0 == 0 : window.map({ VisibleTurn($0).user.isEmpty }) != false
        let placeholder = target.app.terminal && target.terminalStart != nil && (recent != nil || unread)
        if delay > 0 || placeholder {
            do { try await Task.sleep(for: .milliseconds(max(delay, placeholder ? 150 : 0))) } catch { return }
            guard generation == card, active, model.prefs == prefs else { return }
            guard target.sameField(), let fresh = agentTarget(prefs), activity == InputActivity() else { return quiet("The prompt changed. Tap again") }
            let updated = fresh.agentWindow(prefs: prefs)
            // Wrapped Codex labels can resize the rail. Only accept that before writing, on the same turn.
            let rail = delay > 0 && (window?.captured ?? 0) > 0 && window?.visible.isEmpty == false
                && window?.stillShowsTurn(updated) == true
            guard target.sameEditor(as: fresh, settlingRail: rail) else { return quiet("Conversation changed") }
            if let window, window.captured > 0, !window.visible.isEmpty,
               !window.continuesDraft(in: updated, idle: activity == InputActivity()) {
                draftLog.notice("replies: prompt stopped during initial redraw")
                return quiet("Conversation changed")
            }
            target = fresh
            window = updated
        }
        // Check the final read, including a placeholder that just caught up.
        // Only a new prompt after a verified paste can start another request.
        if let last, Self.holdsDraft(verified: last.verified, after: last.after, prompt: target.prompt, since: Date().timeIntervalSince(last.at)) {
            return quiet(Self.heldNotice(verified: last.verified, since: Date().timeIntervalSince(last.at)))
        }
        let folder = target.folder.isEmpty ? target.project : target.folder
        let start = redo?.context.notes ?? (target.blankDraftEditor ? "" : target.prompt)
        var editor: ReplyField?
        var thread = [ThreadLine]()
        if target.app.terminal {
            if let window { thread = AgentLog.exchange(window) }
        } else if let reply = ReplyField(prefs: prefs), reply.app.pid == target.app.pid, target.field.map({ CFEqual($0, reply.field) }) == true {
            // Only the agent's own box: never another app's or another chat's screen.
            reply.read()
            editor = reply
            thread = reply.thread
        }
        let (screen, withheld) = Self.agentPage(thread, client: target.client, behind: (window?.captured ?? 0) > 0 && window?.visible.isEmpty == false)
        // Nothing above an empty prompt is a new session: it gets a first request. Text that could not be read is not.
        if start.allSatisfy(\.isWhitespace), screen.isEmpty, target.app.terminal, window?.captured ?? 0 == 0 {
            return quiet(!prefs.agents || !prefs.visible_text ? "Turn on visible text and prompt history" : "Couldn’t read this conversation")
        }
        // In a terminal the references he added with Tab Tab stay as they are: the writer goes on from his own words.
        var (context, book) = await promptRequest(screen, start: target.app.terminal ? Draft.own(start) : start, folder: folder, prefs, now: now)
        context.withheld = withheld
        if let redo { context.avoid = redo.reply }
        var verified = window
        enum Check { case ready, unavailable, switched, cancelled }
        func check() -> Check {
            guard !Task.isCancelled, generation == card, active, model.prefs == prefs, target.sameField() else { return .cancelled }
            if let window, window.captured > 0 {
                guard let fresh = target.agentWindow(prefs: prefs), fresh.captured > 0 else { return .unavailable }
                guard window.continuesDraft(in: fresh, idle: activity == InputActivity()) else { return .switched }
                verified = fresh
            } else if target.app.terminal, !target.matchesTerminalDraft { return .unavailable }
            return .ready
        }
        func confirm(_ stage: String) async -> Bool {
            var status = check()
            // A redraw can land while the writer or matcher is running. Read
            // the same target once more. Never retry a changed turn or a paste.
            if status == .unavailable, target.app.terminal, activity == InputActivity() {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
                guard activity == InputActivity() else {
                    if generation == card { quiet("Input changed") }
                    return false
                }
                status = check()
            }
            guard status != .ready else { return true }
            guard status != .cancelled else {
                if generation == card, !Task.isCancelled { quiet("Focus moved. Tap again") }
                return false
            }
            let changed = status == .switched
            draftLog.notice("replies: prompt stopped at \(stage, privacy: .public) · turn changed \(changed) · elapsed \(Date().ms - now) ms")
            quiet(changed ? "Conversation changed" : "Couldn’t verify this prompt")
            return false
        }
        guard await confirm("read") else { return }
        let working = Self.busy(AX.string(AX.node(target.app.element, kAXFocusedWindowAttribute), kAXTitleAttribute)) == true
        let early = redo != nil || target.client != "Claude Code" ? nil
            : promptScreen(target, screen, start, withheld: withheld, working: working ? window : nil).flatMap { ahead.take($0, prefs: prefs, writer: model.currentWriter) }
        if early == nil, target.client == "Claude Code" { draftLog.notice("ahead: tap without one · typed \(!start.allSatisfy(\.isWhitespace)) · just used \(recent != nil)") }
        if early?.outcome == nil { show(true) }
        // The helper exits after 45 idle seconds. Warm it with a fixed sample
        // while the writer works, then rank only the finished prompt.
        if prefs.assist, Bundle.main.bundleIdentifier == "nl.athren.recall" { Judge.warm() }
        let ready = Date().ms
        var reason: String?
        var written = await early?.value()?.result
        if written == nil {
            guard !Task.isCancelled, generation == card else { return }
            written = await ReplyWriter.write(context, book: book, claude: session, provider: provider,
                                              unchanged: { check() == .ready && editor?.stillCurrent(prefs) != false }, unavailable: { reason = $0 })
        }
        guard let draft = written else {
            if await confirm("writer") {
                quiet(reason ?? ReplyWriter.problem(session, provider: provider) ?? "No draft for this conversation")
            }
            return
        }
        guard await confirm("writer") else { return }
        let generated = Date().ms
        let rest = ReplyText.after(start, target.app.terminal ? AgentLog.oneLine(draft.reply) : draft.reply)
        var full = start + rest
        var links = [Reference]()
        if prefs.assist {
            let trail = await model.watcher.recent(through: now).filter { !target.owns($0) }
            if let found = await ReplyAhead.sources(target, prompt: full, window: verified, model: model, prefs: prefs, trail: trail, now: now, early: early) {
                links = await AgentLog.automatic(found, memory: model.memory, prefs: prefs, trail: trail, start: now)
            }
        }
        guard await confirm("match") else { return }
        guard editor?.stillCurrent(prefs) != false else { return quiet("Conversation changed") }
        let pictures = prefs.referenceImages && target.app.localFiles && !target.app.terminal
        if pictures { Shots.keep(links.compactMap(\.imageSource)) }
        Draft.wrote(links)
        full = Draft.compose(full, links, terminal: target.app.terminal, files: target.app.localFiles, screenshots: pictures)
        let text = target.app.terminal ? (full.hasPrefix(start) ? String(full.dropFirst(start.count)) : rest) : full
        writing = true
        // Set the send veto before the editor can report this insertion to the watcher.
        Authored.add(rest)
        let checked = Date().ms
        let put = await Self.putPrompt(text, into: target, current: { check() == .ready }) { reason = $0 }
        draftLog.notice("replies: read \(ready - self.tappedAt) ms, write \(generated - ready) ms, match \(checked - generated) ms, paste \(Date().ms - checked) ms")
        guard version == historyVersion, active else { return }
        // Whatever went in is no longer Claude's suggestion.
        if let field = target.field { sent.removeAll { CFEqual($0, field) } }
        guard put.sent else { return quiet(reason ?? "Couldn’t insert draft") }
        if put.verified && !links.isEmpty { model.watcher.delivered(through: now) }
        if put.verified { Sounds.play(.inserted); landed?() }
        else { quiet("Check the last draft") }
        if put.verified {
            // Panes and windows of tmux share one field, so a prompt there cannot be told from another. Its bar shows it.
            if let field = target.field, target.app.terminal, target.pane == nil,
               AX.accessibleTail(field)?.split(whereSeparator: \.isNewline).last?.hasPrefix("[") == false {
                // Another draft in the same prompt takes the place of the last.
                if let i = waiting.firstIndex(where: { CFEqual($0.field, field) }) { waiting.remove(at: i) }
                waiting = waiting.suffix(40) + [(field, full, start, target.client)]
            }
        }
        // App prompt boxes: a redo replaces the whole box with his text plus a new rest, through the same rule.
        placed = Placed(field: target.field, pid: target.app.pid, at: Date(),
                        range: target.app.terminal || !put.verified ? nil : NSRange(location: 0, length: (full as NSString).length),
                        after: full, context: context, reply: rest, verified: put.verified, pane: target.pane)
    }
}

// A project can contain several open sessions. Only the screen establishes the current exchange.
enum AgentLog {
    // Review suggestions can include weak matches and excerpts. Never select one on the user's behalf.
    static func automatic(_ refs: [Reference], memory: Memory, prefs: Preferences, trail: [Target], start: Int64) async -> [Reference] {
        guard prefs.assist, !prefs.paused else { return [] }
        let safe = Array(refs.compactMap {
            Draft.automatic($0, trail: trail, start: start, crossProject: prefs.cross_project, now: start)
        }.prefix(Draft.maxReferences))
        do {
            try await memory.checkSources(safe.map(\.entry) + safe.compactMap(\.imageWindow))
            return safe
        } catch { return [] }
    }

    static func clean(_ prompt: String) -> String {
        var text = prompt
        for marker in Draft.markers {
            if let cut = text.range(of: marker) { text = String(text[..<cut.lowerBound]) }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func samples(_ prompts: [Entry], folder: String, now: Int64) -> [String] {
        guard !folder.isEmpty else { return [] }
        return prompts.reversed().filter {
            $0.at <= now && $0.at >= now - 12 * 3_600_000 && $0.kind == "prompt" && !$0.rejected && !$0.privateWindow &&
                $0.project.caseInsensitiveCompare(folder) == .orderedSame
        }.map { clean($0.text) }.filter { $0.count <= 1200 && StyleBook.usable($0) }
    }
    static func oneLine(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
    static func exchange(_ captured: AgentWindow) -> [ThreadLine] {
        if captured.client == "Claude Code" { return captured.claudeExchange }
        var window = captured
        if window.client == "Codex CLI" {
            let rows = window.draftLines
            let start = rows.lastIndex { $0.hasPrefix("› ") } ?? rows.startIndex
            let latest = rows[start...]
            if let blocks = AgentWindow.draftBlocks(latest) {
                let question = clean(String(blocks[0].dropFirst(2)))
                if AgentText.usable(question), !AgentText.aimed(question) {
                    let user = ThreadLine(mine: true, text: question)
                    guard blocks.count > 1 else { return [user] }
                    return [user, ThreadLine(mine: false, text: blocks.dropFirst().joined(separator: "\n"))]
                }
            }
            window.visible = latest.joined(separator: "\n")
        }
        guard !window.visible.isEmpty else { return [] }
        let turn = VisibleTurn(window)
        guard !turn.user.isEmpty, !turn.reply.isEmpty else {
            return [ThreadLine(mine: nil, text: String(window.visible.suffix(4000)))]
        }
        return [ThreadLine(mine: true, text: turn.user), ThreadLine(mine: false, text: turn.reply)]
    }
}

// Where an agent prompt goes: InputTarget, or a test's fake.
@MainActor protocol PromptBox: AnyObject {
    func insert(_ text: String, allowPaste: Bool, activate: Bool, current: () -> Bool) async throws -> Bool
}
extension InputTarget: PromptBox {}

// What a request and the learning take from a reply box and the page around it: ReplyField, or a test's made-up one.
@MainActor protocol ReplyRead {
    var platform: ReplyPlatform { get }
    var appName: String { get }
    var url: String { get }
    var title: String { get }
    var frame: CGRect { get }
    var initialText: String { get }
    var notes: String { get }
    var typed: String { get }
    var caret: Int { get }
    var canStart: Bool { get }
    var thread: [ThreadLine] { get }
    var below: [String] { get }
    var seen: [ThreadLayout.Piece] { get }
}
extension ReplyField: ReplyRead { var appName: String { app.name } }

// The page after a mail or post went out. `parts`: the words of its parts from where the box stood outwards, until told to stop.
@MainActor struct SentPage {
    var box: () -> String?, front: () -> Bool, handle: () -> String?
    var parts: ((_ found: ([ThreadLayout.Piece]) -> Bool) -> Void)
}
extension SentPage {
    init(_ reply: ReplyField) {
        var up = [AXUIElement]()
        while up.count < 40, let next = AX.node(up.last ?? reply.field, kAXParentAttribute), AX.string(next, kAXRoleAttribute) != "AXWebArea" { up.append(next) }
        let above = up
        self.init(box: { reply.value }, front: { reply.app.isFront && !Session.locked },
                  handle: { AX.webArea(nil, focus: reply.field).flatMap { OwnWriting.handle(on: $0) } }) { found in
            let deadline = ProcessInfo.processInfo.systemUptime + 0.25
            for root in above where ProcessInfo.processInfo.systemUptime < deadline && !AX.string(root, kAXRoleAttribute).isEmpty {
                if found(OwnWriting.pieces(under: root, until: deadline)) { return }
            }
        }
    }
}
