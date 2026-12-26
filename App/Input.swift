import AppKit
import CryptoKit
import ImageIO
import Carbon
import ApplicationServices

enum Command: UInt32, CaseIterable {
    case speak = 1, sources, enhance, history, clip
    var key: Int {
        switch self {
        case .speak: return kVK_Space;
        case .sources: return kVK_ANSI_K;
        case .enhance: return kVK_ANSI_E;
        case .history: return kVK_ANSI_L;
        case .clip: return kVK_ANSI_V
        }
    }
    var keys: String {
        switch self {
        case .speak: return "⌃⇧Space";
        case .sources: return "⌃⇧K";
        case .enhance: return "⌃⇧E";
        case .history: return "⌃⇧L";
        case .clip: return "⌃⇧V"
        }
    }
}
@MainActor final class Shortcuts {
    private var keys = [Command: EventHotKeyRef]()
    private var handler: EventHandlerRef?
    var onKey: ((Command, Bool) -> Void)?
    var conflicts = [String]()
    func install() {
        var events = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                guard let context, let event else { return OSStatus(eventNotHandledErr) }
                var hk = EventHotKeyID()
                guard
                    GetEventParameter(
                        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                        MemoryLayout<EventHotKeyID>.size, nil, &hk) == noErr, hk.signature == 0x53706F6C, let key = Command(rawValue: hk.id)
                else { return OSStatus(eventNotHandledErr) }
                let owner = Unmanaged<Shortcuts>.fromOpaque(context).takeUnretainedValue()
                let down = GetEventKind(event) == kEventHotKeyPressed
                MainActor.assumeIsolated { owner.onKey?(key, down) }
                return noErr
            }, 2, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
        if status != noErr { conflicts = ["Keyboard shortcuts"]; return }
        for c in Command.allCases where c != .clip { register(c) }
    }
    func enableClip(_ enabled: Bool) {
        if enabled { register(.clip) } else if let key = keys.removeValue(forKey: .clip) { UnregisterEventHotKey(key) }
    }
    private func register(_ command: Command) {
        if keys[command] != nil { return }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x53706F6C, id: command.rawValue)
        let status = RegisterEventHotKey(UInt32(command.key), UInt32(controlKey | shiftKey), id, GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref { keys[command] = ref } else { conflicts.append(command.keys) }
    }
    func stop() {
        for key in keys.values { UnregisterEventHotKey(key) }
        keys.removeAll()
        if let handler { RemoveEventHandler(handler); self.handler = nil }
    }
}

// Compare only aggregate interaction counts. A user's key or mouse press
// invalidates a multi-part delivery even while the terminal is caching old
// text. The paste events posted privately to the receiving PID don't count.
struct InputActivity: Equatable {
    let keys = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
    let left = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
    let right = CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseDown)
    let other = CGEventSource.counterForEventType(.combinedSessionState, eventType: .otherMouseDown)
}

@MainActor enum Clipboard {
    // Both failures happen before any clipboard change or paste event.
    enum Unavailable: LocalizedError {
        case concealed, unrestorable
        var errorDescription: String? {
            self == .concealed ? "Private clipboard · copy text first" : "Can’t restore clipboard · copy text first"
        }
    }

    // clearContents can race a copy from another process between the
    // preflight read and our own change of ownership. A fresh ticket alone
    // isn't enough. No intermediate owner may be counted as our restore.
    static func tookOwnership(_ board: NSPasteboard, from previous: Int, ticket: Int) -> Bool {
        ticket == previous &+ 1 && board.changeCount == ticket
    }

    // Keep the generation returned by *our* clear. Re-reading changeCount
    // after a suspension can mistake a user's new copy for the restoration.
    static func restore(_ board: NSPasteboard, token: Int, items: [NSPasteboardItem]) -> Int? {
        guard board.changeCount == token else { return nil }
        let restored = board.clearContents()
        guard tookOwnership(board, from: token, ticket: restored), items.isEmpty || board.writeObjects(items),
              board.changeCount == restored else { return nil }
        return restored
    }

    @discardableResult static func copy(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let board = NSPasteboard.general
        board.clearContents()
        return board.setString(text, forType: .string)
    }

    private static func moveToEnd(in app: Foreground, source: CGEventSource, validate: () throws -> Void) async throws {
        let key = key("e", else: kVK_ANSI_E)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        else { throw Failure("Couldn’t position the cursor.") }
        // Both CLIs move to the end of the draft, even when it wraps.
        down.flags = .maskControl; up.flags = .maskControl
        down.postToPid(app.pid); up.postToPid(app.pid)
        try await Task.sleep(for: .milliseconds(16))
        try validate()
    }

    nonisolated static func safeText(_ text: String, paragraphs: Bool = false) -> Bool {
        guard !text.isEmpty, text.utf16.count <= 4000, text.first?.isNewline == false else { return false }
        return text.unicodeScalars.allSatisfy {
            if $0 == "\n" { return paragraphs }
            return !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
                && !(0xF700...0xF8FF).contains($0.value)
        }
    }

    // Only a refused clipboard preflight can take this path. One text event, no paste or Return.
    static func enter(_ text: String, into app: Foreground, after refusal: Unavailable, paragraphs: Bool = false,
                      validate: () throws -> Void) async throws {
        let activity = InputActivity()
        guard safeText(text, paragraphs: paragraphs && !app.terminal),
              let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else { throw refusal }
        var units = Array(text.utf16)
        for event in [down, up] {
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            event.flags = []
        }
        func check() throws {
            try validate()
            try Task.checkCancellation()
            guard app.isFront, !Session.locked, !IsSecureEventInputEnabled(), activity == InputActivity() else {
                throw Failure("Input changed. Nothing inserted.")
            }
        }
        try check()
        if app.terminal { try await moveToEnd(in: app, source: source, validate: check) }
        down.postToPid(app.pid); up.postToPid(app.pid)
    }

    @discardableResult
    // `patient`: with `consumed`, wait up to about 2 s for the paste to land, and if it never does, leave the pasted
    // text on the clipboard: restoring his clipboard before a busy app handles Cmd+V would paste that instead.
    static func paste(_ value: String, image: PendingImage? = nil, into app: Foreground, validate: () throws -> Void,
                      issuing: (() -> Void)? = nil, consumed: (() -> Bool)? = nil, patient: Bool = false) async throws -> Int? {
        let board = NSPasteboard.general
        let activity = InputActivity()
        guard !Session.locked, app.isFront, !IsSecureEventInputEnabled() else { throw Failure("Focus a non-secure prompt field first.") }
        guard !app.terminal || Draft.canPasteIntoTerminal(value) else { throw Failure("Remove line breaks before inserting in a terminal.") }
        let picture = try image.map { pending -> NSImage in
            guard let data = pending.bytes(), let picture = NSImage(data: data) else { throw Failure("The screenshot is unavailable.") }
            return picture
        }
        let previous = board.changeCount
        var hold = [NSPasteboardItem](), size = 0
        let items = board.pasteboardItems ?? []
        // The string type may be listed before the protection marker.
        guard !items.contains(where: { $0.types.contains { $0.rawValue.contains("Concealed") } }) else {
            throw Unavailable.concealed
        }
        for item in items {
            let copy = NSPasteboardItem()
            for t in item.types {
                guard let data = item.data(forType: t), data.count + size <= 4_000_000, copy.setData(data, forType: t) else {
                    throw Unavailable.unrestorable
                }
                size += data.count
            }
            hold.append(copy)
        }
        try validate()
        try Task.checkCancellation()
        let control = app.terminal && picture != nil, v = key("v", else: kVK_ANSI_V, modifiers: control ? 0 : cmdKey)
        guard previous == board.changeCount, app.isFront,
            let source = CGEventSource(stateID: .privateState),
            let down = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: v, keyDown: false)
        else { throw Failure("The destination changed. Choose the prompt again.") }
        let token = board.clearContents()
        guard tookOwnership(board, from: previous, ticket: token) else {
            throw Failure("Clipboard ownership changed. Check the draft.")
        }
        let ok: Bool
        if let picture {
            ok = board.writeObjects([picture])
            board.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        } else {
            let temporary = NSPasteboardItem()
            temporary.setString(value, forType: .string)
            temporary.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
            ok = board.writeObjects([temporary])
        }
        var restored = false
        defer {
            if !restored { _ = restore(board, token: token, items: hold) }
        }
        guard ok, !Session.locked, app.isFront, !IsSecureEventInputEnabled() else { throw Failure("The paste could not start.") }
        if app.terminal, picture == nil { try await moveToEnd(in: app, source: source, validate: validate) }
        try Task.checkCancellation()
        guard ok, board.changeCount == token, !Session.locked, app.isFront, !IsSecureEventInputEnabled(), activity == InputActivity() else {
            throw Failure("The clipboard or destination changed. Check the draft.")
        }
        let flags: CGEventFlags = control ? .maskControl : .maskCommand
        down.flags = flags; up.flags = flags
        issuing?()
        down.postToPid(app.pid); up.postToPid(app.pid)
        // Keep the pasteboard alive until the target actually consumed it. A fast
        // editor need not hold up the next attachment for the entire grace period.
        // Past Cmd+V a cancelled caller still waits: restoring early would paste his old clipboard.
        if let consumed {
            // He left: a busy app can still handle Cmd+V, and must not find his old clipboard then.
            let taken = await Self.waitConsumed(consumed, delays: patient ? Self.patientDelays : [20, 25, 30, 45, 70, 150], grace: 340) {
                board.changeCount != token || !app.isFront || Session.locked || IsSecureEventInputEnabled()
            }
            if taken == nil { return nil }
            if taken == true, picture != nil {
                // A terminal can expose the chip in the same frame the
                // user makes a copy. Let that event reach the pasteboard
                // before restoring its previous contents.
                try await Task.sleep(for: .milliseconds(16))
            }
            if taken == false, patient {
                draftLog.notice("paste: not taken within 2 s, the clipboard keeps the pasted text")
                restored = true
                return nil
            }
        } else {
            await Self.pause(340)
        }
        guard app.isFront, !Session.locked, !IsSecureEventInputEnabled() else { return nil }
        restored = true
        return restore(board, token: token, items: hold)
    }
    static let patientDelays = [20, 25, 30, 45, 70, 150, 250, 400, 500, 600]
    // Waits for `consumed`. true: taken; false: never within the delays; nil: `abandon` said stop, `grace` ms ago (no restore check).
    static func waitConsumed(_ consumed: () -> Bool, delays: [Int], grace: Int = 0, abandon: () -> Bool = { false }) async -> Bool? {
        for delay in delays {
            await pause(delay)
            if abandon() { await pause(grace); return nil }
            if consumed() { return true }
        }
        return false
    }
    // The key that types `letter` on his keyboard: on Dvorak and Bépo the V key is another letter, and another shortcut.
    // `modifiers`: a layout can have its own letters while Command is down. Without an answer: the usual key.
    static func key(_ letter: String, else fixed: Int, modifiers: Int = 0, layout: Data? = nil) -> CGKeyCode {
        let current = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
        guard let data = layout ?? current.flatMap({ TISGetInputSourceProperty($0, kTISPropertyUnicodeKeyLayoutData) })
            .map({ Unmanaged<CFData>.fromOpaque($0).takeUnretainedValue() as Data }) else { return CGKeyCode(fixed) }
        return data.withUnsafeBytes { raw in
            guard let keys = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return CGKeyCode(fixed) }
            func types(_ code: Int) -> Bool {
                var dead: UInt32 = 0, count = 0, out = [UniChar](repeating: 0, count: 4)
                return UCKeyTranslate(keys, UInt16(code), UInt16(kUCKeyActionDown), UInt32(modifiers >> 8) & 0xFF, UInt32(LMGetKbdType()),
                                      OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &count, &out) == noErr
                    && String(utf16CodeUnits: out, count: count).lowercased() == letter
            }
            return CGKeyCode(types(fixed) ? fixed : (0...kVK_ANSI_Grave).first(where: types) ?? fixed)
        }
    }
    // A wait that cancellation does not cut short.
    static func pause(_ ms: Int) async {
        await withCheckedContinuation { done in DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(ms)) { done.resume() } }
    }
}

extension Foreground {
    // A named edition must already be recognized as an agent. This never registers new apps.
    var t3DraftEditor: Bool {
        agent && (Self.isT3Code(bundle) || Self.isT3Code(name) || name.lowercased().hasPrefix("t3 code "))
    }
}

struct DraftEdit {
    let range: CFRange
    let replacement: String
    let expected: String
    let append: Bool
    init(before: String, selection: CFRange, replaceAll: Bool, inserted: String?, current: String, active: CFRange,
         text: String, emptyEditor: Bool = false) throws {
        guard current.utf16.elementsEqual((inserted ?? before).utf16) else {
            throw Failure("The draft changed. Athren Recall left it untouched.")
        }
        guard inserted != nil || (active.location == selection.location && active.length == selection.length) else {
            throw Failure("The insertion point moved. Choose the prompt again.")
        }
        let length = before.utf16.count
        guard selection.location >= 0, selection.location <= length, selection.length >= 0, selection.length <= length - selection.location
        else { throw Failure("The original selection is unavailable.") }
        // A blank contenteditable can expose its placeholder line break through AX.
        // Keep the original value for validation, but never try to select the break.
        if emptyEditor, replaceAll, inserted == nil, before == "\n", selection.location == 0, selection.length == 0 {
            range = selection
            replacement = text
            expected = text
            append = false
            return
        }
        append = replaceAll && !before.isEmpty && current.utf16.starts(with: before.utf16) && text.utf16.starts(with: before.utf16)
        if append {
            range = CFRange(location: length, length: current.utf16.count - length)
            replacement = (text as NSString).substring(from: length)
            expected = text
            if range.length == 0 && replacement.isEmpty { throw Failure("The original draft is unchanged.") }
        } else {
            let original = replaceAll ? NSRange(location: 0, length: length) : NSRange(location: selection.location, length: selection.length)
            range = CFRange(location: original.location, length: current.utf16.count - length + original.length)
            guard range.length >= 0 else { throw Failure("The previous insertion is unavailable.") }
            replacement = text
            expected = (before as NSString).replacingCharacters(in: original, with: text)
        }
    }
}

struct NamedCodexWindow {
    let app: Foreground
    let window: AXUIElement
    let title: String
    let at: Int64
    func matches(_ app: Foreground, _ window: AXUIElement, _ raw: String, now: Int64 = Date().ms) -> Bool {
        self.app == app && CFEqual(self.window, window) && title == app.activityTitle(raw) && (0..<30_000).contains(now - at)
    }
}

// Evidence for a *single* paste in the terminal. The TUI wraps the same text
// differently as the prompt grows. Compare all visible non-whitespace scalars,
// not just the tail or a marker that might already be in the scrollback.
struct TerminalReceipt {
    let line: String
    // These clients and hosts were exercised with the composer's own undo.
    // Claude may combine text with preceding edits, so never guess the depth.
    static func canRevert(_ client: String, host: String) -> Bool {
        client == "Codex CLI" && ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty"].contains(host)
    }
    // Vision reads the reference lines' "·" as "•" and a long dash as "-" (18 Dec, every font tried), and a
    // spaced "·" as "." once image chips share its row (cmux + Codex, "Sidebar . http", VM 18 Dec):
    // fold those look-alikes on both sides; every other scalar must still match.
    static func flat(_ value: String) -> String {
        let all = Array(value)
        return String(all.indices.compactMap { i -> Character? in
            let c = all[i]
            if c.isWhitespace { return nil }
            if c == ".", i > 0, i + 1 < all.count, all[i - 1].isWhitespace, all[i + 1].isWhitespace { return "·" }
            return "•∙⋅".contains(c) ? "·" : "—–".contains(c) ? "-" : c
        })
    }
    static func pasted(_ shown: String, after original: String, adding suffix: String) -> Self? {
        let expected = flat(original + suffix)
        guard !expected.isEmpty, flat(shown).utf16.elementsEqual(expected.utf16) else { return nil }
        return Self(line: shown)
    }
    func matches(_ text: String?) -> Bool { text?.utf16.elementsEqual(line.utf16) == true }
    // OCR varies the spacing around wrapped URLs and chip boundaries as the
    // cursor blinks. Only reflow our generated block, never the user's text.
    // The caller must still have uninterrupted ownership of the paste.
    func reflowed(_ shown: String, after prompt: String) -> Self? {
        guard !prompt.isEmpty, !Draft.hasReferences(prompt) else { return nil }
        func suffix(_ text: String) -> String? {
            guard text.utf16.starts(with: prompt.utf16), text.last?.isWhitespace == false else { return nil }
            let rest = text.dropFirst(prompt.count)
            guard rest.first?.isWhitespace == true else { return nil }
            let block = Self.flat(String(rest))
            return block.hasPrefix(Self.flat(Draft.header)) ? block : nil
        }
        guard let old = suffix(line), let new = suffix(shown), new.utf16.elementsEqual(old.utf16) else { return nil }
        return Self(line: shown)
    }
    func appendingChip(_ shown: String) -> Self? {
        let old = Self.flat(line), fresh = Self.flat(shown)
        let next = old.components(separatedBy: "[Image#").count
        guard fresh.utf16.elementsEqual((old + "[Image#\(next)]").utf16) else { return nil }
        return Self(line: shown)
    }
}

struct PendingImage: Sendable {
    private let entry: Entry
    private let digest: SHA256.Digest
    var id: Int64 { entry.id }

    init?(_ entry: Entry) {
        self.init(entry, data: Shots.data(entry))
    }
    @MainActor static func stage(_ entry: Entry) -> PendingImage? {
        PendingImage(entry, data: Shots.staged(entry))
    }
    private init?(_ entry: Entry, data: Data?) {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) == 1,
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else { return nil }
        self.entry = entry
        digest = SHA256.hash(data: data)
    }
    @MainActor func persist() {
        guard let data = Shots.staged(entry), SHA256.hash(data: data) == digest else { return }
        Shots.keep([entry])
    }
    func bytes() -> Data? {
        guard let data = Shots.data(entry), SHA256.hash(data: data) == digest else { return nil }
        return data
    }
    func intact() -> Bool { bytes() != nil }
}

@MainActor final class InputTarget {
    let app: Foreground
    let field: AXUIElement?
    private let window: AXUIElement
    let project = ""  // No window says which project it is. A terminal tells its folder (`folder`).
    private let document: String
    private let browserTabID: String?
    private var before: String?
    private(set) var revision: DraftRevision?
    private let selection: CFRange?
    private let selected: String
    private let inferredLine: Bool
    private let replaceAll: Bool
    private var inserted: String?
    private var terminalReceipt: TerminalReceipt?
    private var receiptScale: ScreenText.Scale = .native
    private var undoSteps = [TerminalReceipt]()
    private var lastTerminalImage: ContinuousClock.Instant?
    private var deliveryActivity: InputActivity?
    private var uninterruptedPaste = false
    private var restoredBoard: Int?
    let agent: Bool
    var canUndo: Bool { inserted != nil || !undoSteps.isEmpty }
    var canRevertSuffix: Bool { !undoSteps.isEmpty }
    let terminalStart: String?
    // He pressed no key here since his last Return: a suggestion in Claude Code's box goes when a draft goes in.
    let untouched: Bool
    let requestedDraft: Bool
    private let explicitDraft: Bool
    let pane: TerminalView.Pane?
    var possiblePlaceholder: Bool { terminalStart?.isEmpty == false }
    var startedEmpty: Bool { app.terminal ? terminalStart == "" : before == "" }
    private let namedCodex: Bool
    // Claude Code or Codex CLI, from the prompt's chevron. Empty outside a terminal agent.
    let client: String
    // The folder a terminal reports for its window: Ghostty's shell integration sets it.
    let folder: String
    // Recall saw this field empty earlier this session, so the draft was written while it watched.
    var witnessed = false
    var canAutoInsert: Bool {
        // A terminal's selected range is not its command-line caret.
        if app.terminal { return pane == nil && (terminalStart == "" || inferredLine && !selected.isEmpty) && !namedCodex }
        guard agent, field != nil, let before, let selection else { return false }
        return selection.length == 0 && selection.location == before.utf16.count
    }
    var diagnostics: String {
        let at = selection.map { "\($0.location)+\($0.length)" } ?? "none"
        return "agent \(agent) text \((before ?? "").utf16.count) cursor \(at) replaceAll \(replaceAll) watch \(canWatchDraft)"
    }
    var canWatchDraft: Bool {
        if app.terminal { return inferredLine && !selected.isEmpty }
        guard agent, !app.terminal, let before, let selection, selection.length == 0, selection.location == (before as NSString).length else {
            return false
        }
        return replaceAll && !before.isEmpty && before.utf8.count <= 15_000
    }
    var suggestedSuffixOnly: Bool { app.terminal && !selected.isEmpty }
    // The field in screen coordinates, so the pop-up picks its screen and stays off it.
    var frame: CGRect? {
        let box = AX.frame(field ?? window)
        guard !box.isEmpty, let top = NSScreen.screens.first?.frame.maxY else { return nil }
        return CGRect(x: box.minX, y: top - box.maxY, width: box.width, height: box.height)
    }
    var blankDraftEditor: Bool {
        explicitDraft && replaceAll && app.t3DraftEditor
            && before == "\n" && selection?.location == 0 && selection?.length == 0
    }
    var prompt: String { replaceAll ? before ?? "" : selected }
    // A selected fragment can hide a receipt elsewhere in this editor.
    // Only the exact original target can authorize editing that receipt.
    var containsReferences: Bool { Draft.hasReferences(before ?? "") || Draft.hasReferences(prompt) }
    var observedPrompt: String { revision?.observed ?? prompt }

    // A terminal exposes a rendered line, not an editable range. Never
    // replace a previously pasted terminal block by simulating deletions.
    func continueDraft(from prior: InputTarget, words: String) -> Bool {
        guard !app.terminal, agent, replaceAll, revision == nil, inserted == nil,
              sameEditor(as: prior), let current = before, let selection, let delivered = prior.inserted,
              let change = DraftRevision(previous: words, delivered: delivered, current: current, caret: selection)
        else { return false }
        revision = change
        before = change.words
        return true
    }

    // Keep only an empty, identified native editor or an empty Claude Code or
    // Codex prompt recognised by its box. A shell, an arbitrary text box or a
    // background browser tab is never a route.
    var routeTitle: String? {
        if app.terminal {
            let title = app.activityTitle(document.split(separator: "\u{0}", omittingEmptySubsequences: false).first.map(String.init) ?? "")
            // "Claude Code" alone names the CLI, not the session; the folder does.
            let parts = [title, folder].filter { !$0.isEmpty && $0 != client && $0 != "Codex" }.reduce(into: [String]()) { names, part in
                if !names.contains(where: { $0.localizedCaseInsensitiveContains(part) }) { names.append(part) }
            }
            // A window titled only by its CLI is still a session to choose; it just cannot be named by project.
            let name = parts.isEmpty ? title : parts.joined(separator: " · ")
            guard !client.isEmpty, !namedCodex, terminalStart == "" || terminalStart == "Ask Codex to do anything" && client == "Codex CLI",
                !name.isEmpty, name.count <= 200
            else { return nil }
            return name
        }
        guard agent, canAutoInsert, before == "", !app.terminal, !app.browser, !replaceAll,
            DraftDestination.supported(app.bundle), let title = document.split(separator: "\u{0}", omittingEmptySubsequences: false).first,
            !title.isEmpty, title.count <= 200
        else { return nil }
        return String(title)
    }

    // Claude Code titles its terminal with the session's name.
    var windowTitle: String { app.browser ? "" : String(document.split(separator: "\u{0}", omittingEmptySubsequences: false).first ?? "") }
    // The terminal window he types in is where references go, never one of them (a click into
    // the prompt read as "Terminal pane", 15 Dec).
    func owns(_ t: Target) -> Bool {
        app.terminal && t.pid == app.pid && !windowTitle.isEmpty && Pointing.tokens(t.entry.title) == Pointing.tokens(windowTitle)
    }

    func restoreEmptyEditor(from origin: Foreground, prefs: Preferences) async throws -> InputTarget {
        let changed = Failure("That draft changed. Choose an empty agent draft.")
        guard prefs.canRoute, app.allowed(prefs), origin.allowed(prefs), origin.isFront, !Session.locked,
            AXIsProcessTrusted(), !IsSecureEventInputEnabled(), routeTitle != nil,
            let running = NSRunningApplication(processIdentifier: app.pid), running.bundleIdentifier == app.bundle,
            !running.isTerminated, Self.identity(window, app) == document,
            AX.value(window, kAXMinimizedAttribute) as? Bool != true else { throw changed }
        try Task.checkCancellation()
        if !app.isFront && !running.activate(options: []) { throw changed }
        for _ in 0..<18 {
            if app.isFront { break }
            guard origin.isFront else { throw changed }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard app.isFront, !Session.locked, !IsSecureEventInputEnabled() else { throw changed }
        if let active = AX.node(app.element, kAXFocusedWindowAttribute), !CFEqual(active, window) {
            guard AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success else { throw changed }
            try await Task.sleep(for: .milliseconds(55))
        }
        try Task.checkCancellation()
        guard await refreshScreen() else { throw changed }
        guard let fresh = InputTarget(prefs: prefs, enhance: false, automatic: true, dictation: true),
            fresh.routeTitle != nil, sameEditor(as: fresh) else { throw changed }
        try fresh.validate()
        return fresh
    }

    // A shell or a source file in an editor (VS Code, Cursor): never for a prompt, never for a reply.
    nonisolated static let codeBoxes = ["editor content", "code editor", "terminal input", "monaco", "commit message"]
    static func promptField(_ cue: String) -> Bool {
        let words = Set(Pointing.tokens(cue))
        return words.isDisjoint(with: [
            "search", "find", "feedback", "settings", "profile", "instructions", "filter", "rename", "title", "commit",
        ])
            // The Codex app labels its composers "Do anything", "Work with Codex" and "Describe your task…".
            && !words.isDisjoint(with: [
                "prompt", "message", "ask", "reply", "instruct", "chat", "followup", "follow", "composer", "anything", "describe", "codex",
                "chatgpt", "grok", "claude",
            ])
    }

    static func terminalClient(_ title: String) -> Bool {
        !Set(Pointing.tokens(title)).isDisjoint(with: ["codex", "claude", "grok", "gemini", "opencode", "aider"])
    }

    init?(prefs: Preferences, enhance: Bool, automatic: Bool = false, dictation: Bool = false, named: NamedCodexWindow? = nil,
          requestedDraft: Bool = false, untouched: Bool = false) {
        guard !prefs.paused, !Session.locked, AXIsProcessTrusted(), !IsSecureEventInputEnabled(), let app = Foreground.current,
            app.allowed(prefs)
        else {
            return nil
        }
        let ax = app.element
        guard let window = AX.node(ax, kAXFocusedWindowAttribute) else { return nil }
        let input = AX.node(ax, kAXFocusedUIElementAttribute)
        guard !AX.secure(input) else { return nil }
        let role = AX.string(input, kAXRoleAttribute)
        var canSet: DarwinBoolean = false
        if let input { AXUIElementIsAttributeSettable(input, kAXSelectedTextAttribute as CFString, &canSet) }
        let editable =
            canSet.boolValue || ["AXTextArea", "AXTextField", "AXComboBox"].contains(role) || (AX.value(input, "AXEditable") as? Bool == true)
        guard app.terminal ? ["AXTextArea", "AXScrollArea", "AXGroup"].contains(role) : editable else { return nil }
        let title = AX.string(window, kAXTitleAttribute)
        // Classify and capture the same frame. A TUI may repaint between AX calls.
        let view = app.terminal ? AX.visibleTail(input).flatMap {
            TerminalView($0, requested: requestedDraft, review: enhance && !dictation && prefs.assist)
        } : nil
        if app.terminal && view == nil { return nil }
        if let view, TerminalView.beside(view.text, title: title) { return nil }
        pane = view?.pane
        // A review can read only the focused, aligned AX pane. A fallback
        // image can't prove which prompt owns the keyboard.
        if pane != nil && !requestedDraft && ScreenText.needed(input) { return nil }
        explicitDraft = requestedDraft
        let requestedDraft = requestedDraft || pane != nil
        self.requestedDraft = app.terminal && requestedDraft
        let branded = app.terminal && (Self.terminalClient(title) || view.map {
            AX.agentLine(in: $0.text, requested: requestedDraft) != nil ||
                AX.agentLine(in: $0.text, voiceStart: true, requested: requestedDraft) != nil
        } == true)
        let namedCodex = app.terminal && !branded && prefs.agents && prefs.assist && named?.matches(app, window, title) == true
        self.namedCodex = namedCodex
        let terminalAgent = branded || namedCodex
        if app.terminal && !terminalAgent { return nil }
        let url: String
        if app.browser {
            guard let page = ChromeTab.page(app), AX.browserKind(page.url, prefs) == "page",
                AX.inDocument(input, window: window, focus: input, url: page.url) else { return nil }
            url = page.url
            browserTabID = page.id
        } else {
            url = ""
            browserTabID = nil
        }
        let link = URL(string: url)
        let host = link?.host?.lowercased() ?? ""
        let grokOnX = ["x.com", "twitter.com"].contains(host) && (link?.path ?? "").hasPrefix("/i/grok")
        let cue = [
            kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute, "AXDOMIdentifier", kAXSubroleAttribute,
        ].map {
            AX.string(input, $0)
        }.joined(separator: " ").lowercased()
        let other = (Self.codeBoxes + [
            "search", "rename", "address", "url field", "find in", "filter", "title field", "feedback", "instructions", "profile",
        ]).contains(where: cue.contains)
        guard !other else { return nil }
        let promptInput = Self.promptField(cue)
        let agentApp = app.agent && (app.name.lowercased() != "cursor" || promptInput)
        agent =
            !other && (agentApp || grokOnX || ["chatgpt.com", "claude.ai", "grok.com", "chat.openai.com", "gemini.google.com", "t3.chat"].contains(host))
            && (promptInput || (!automatic && enhance && role == "AXTextArea"))
        guard !(automatic || dictation) || agent || terminalAgent else { return nil }
        self.app = app; self.field = input; self.window = window
        document = app.browser ? url : Self.identity(window, app)
        folder = app.terminal
            ? URL(string: AX.string(window, kAXDocumentAttribute))?.lastPathComponent ?? AX.workspaceFolder(window, title: title) ?? "" : ""
        client = view.flatMap { AX.agentClient(in: $0.text) } ?? ""
        var value: String?, range: CFRange?
        if !app.terminal, let part = AX.range(input, kAXSelectedTextRangeAttribute) {
            if let raw = AX.value(input, kAXValueAttribute) as? String, (raw as NSString).length <= 48_000,
                part.location <= (raw as NSString).length, part.length <= (raw as NSString).length - part.location
            {
                value = raw; range = part
            }
        }
        before = value; selection = range
        if automatic && !enhance && !app.terminal && range?.length != 0 { return nil }
        self.untouched = untouched && client == "Claude Code"
        terminalStart =
            terminalAgent && dictation && AX.string(input, kAXSelectedTextAttribute).isEmpty
            ? view.flatMap { AX.agentLine(in: $0.text, voiceStart: true, codexOnly: namedCodex, requested: requestedDraft, untouched: untouched) } : nil
        if app.terminal && !enhance && terminalStart == nil { return nil }
        let selectionText = enhance ? (AX.value(input, kAXSelectedTextAttribute) as? String ?? "") : ""
        let line = enhance && terminalAgent ? view.flatMap { AX.agentLine(in: $0.text, codexOnly: namedCodex, requested: requestedDraft) } : nil
        if terminalAgent && enhance {
            guard let line, selectionText.isEmpty || !automatic && selectionText == line else { return nil }
        }
        inferredLine = enhance && terminalAgent && selectionText.isEmpty
        selected = inferredLine ? line ?? "" : selectionText
        replaceAll = enhance && selected.isEmpty && agent && !app.terminal && !(value ?? "").isEmpty
        if enhance && selected.isEmpty && !replaceAll { return nil }
        if automatic && enhance && !inferredLine && (!selected.isEmpty || !replaceAll) { return nil }
        if dictation && !app.terminal && (range == nil || value == nil || range?.length != 0) { return nil }
        if app.browser && !sameField() { return nil }
    }

    private static func identity(_ window: AXUIElement, _ app: Foreground) -> String {
        app.activityTitle(AX.string(window, kAXTitleAttribute)) + "\u{0}" + AX.string(window, kAXDocumentAttribute)
    }

    func sameEditor(as other: InputTarget, settlingRail: Bool = false) -> Bool {
        guard app == other.app, document == other.document, browserTabID == other.browserTabID, CFEqual(window, other.window),
            pane == other.pane || (settlingRail && requestedDraft && other.requestedDraft && client == "Codex CLI"
                && pane?.movedRail(to: other.pane) == true && other.prompt.utf16.starts(with: prompt.utf16)),
            !requestedDraft || client == other.client,
            let field, let next = other.field
        else { return false }
        return CFEqual(field, next)
    }
    private func refocus(activate: Bool, appending: Bool = false) async throws {
        try Task.checkCancellation()
        guard let running = NSRunningApplication(processIdentifier: app.pid), running.bundleIdentifier == app.bundle, !running.isTerminated
        else { throw Failure("The destination closed. Choose the prompt again.") }
        if !app.isFront {
            guard activate, running.activate(options: []) else { throw Failure("Refocus \(app.name), then try again.") }
            for _ in 0..<20 {
                try await Task.sleep(for: .milliseconds(25))
                if app.isFront { break }
            }
        }
        try validate(appending: appending)
    }
    // A cached prompt can go stale during typing. Checking it before showing
    // Tab is not a delivery attempt and must never report an insert failure.
    var matchesTerminalDraft: Bool { app.terminal && (try? validate(preview: true)) != nil }

    // Retry an Accessibility timeout once. A missing or different object is
    // a conclusive answer. Never reissue a key, a paste or an AX write.
    static func focusRead(retry: () -> Bool, read: (Bool, inout CFTypeRef?) -> AXError) -> AXUIElement? {
        var object: CFTypeRef?
        var status = read(false, &object)
        if status == .cannotComplete, retry() {
            object = nil
            status = read(true, &object)
        }
        guard status == .success, let object, CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
        return (object as! AXUIElement)
    }

    // After text delivery, compare every subsequent paste against the last readback.
    private func validate(appending: Bool = false, preview: Bool = false) throws {
        guard !Session.locked, app.isFront, !IsSecureEventInputEnabled() else { throw Failure("The destination is no longer active. Draft kept.") }
        if !preview { AX.askAgain() }
        let application = app.element, silences = AX.silences
        let activity = InputActivity()
        func uninterrupted() -> Bool {
            !Task.isCancelled && app.isFront && !Session.locked && !IsSecureEventInputEnabled() && activity == InputActivity()
        }
        func focused(_ key: String) -> AXUIElement? {
            Self.focusRead(retry: { app.terminal && !preview && uninterrupted() }) { again, object in
                let context = again ? app.element : application
                if again { AXUIElementSetMessagingTimeout(context, 0.25) }
                let status = AXUIElementCopyAttributeValue(context, key as CFString, &object)
                if again { draftLog.notice("terminal focus: retry \(key, privacy: .public) status \(status.rawValue)") }
                return status
            }
        }
        guard let current = focused(kAXFocusedWindowAttribute) else {
            throw Failure("Couldn’t verify the active window. Draft kept.")
        }
        guard CFEqual(current, window), uninterrupted()
        else { throw Failure("The original window changed. Draft kept.") }
        guard let input = focused(kAXFocusedUIElementAttribute), let field, CFEqual(input, field), uninterrupted()
        else { throw Failure("The focused field changed. Draft kept.") }
        guard !AX.secure(input) else { throw Failure("This field is private.") }
        if !app.browser && Self.identity(current, app) != document { throw Failure("The original document changed. Draft kept.") }
        if app.terminal, appending {
            guard AX.string(input, kAXSelectedTextAttribute).isEmpty, terminalReceipt?.matches(readback()) == true else {
                draftLog.notice("attach refused: prompt, selection or client changed")
                throw Failure("The terminal prompt changed.")
            }
        } else if app.terminal {
            // Which check refused, flags only: a selection in the terminal, an empty prompt that is
            // no longer empty, or a draft that no longer reads the same.
            let selection = !AX.string(input, kAXSelectedTextAttribute).isEmpty
            let current = terminalText(AX.visibleTail(input))
            if let terminalStart, selection || current.flatMap({ AX.agentLine(in: $0, voiceStart: true, codexOnly: namedCodex, requested: requestedDraft, untouched: untouched) }) != terminalStart {
                if !preview { draftLog.notice("insert refused: selection \(selection) start changed \(!selection)") }
                throw Failure("The terminal prompt changed. Draft kept.")
            }
            if !selected.isEmpty {
                let now = current.flatMap { AX.agentLine(in: $0, codexOnly: namedCodex, requested: requestedDraft) }
                guard now?.utf16.elementsEqual(selected.utf16) == true,
                    (AX.value(input, kAXSelectedTextAttribute) as? String ?? "").utf16.elementsEqual((inferredLine ? "" : selected).utf16) else {
                    if !preview {
                        draftLog.notice("insert refused: draft read \(now != nil) same \(now == self.selected) selection \(selection) grew \(now.map { $0.count > self.selected.count } ?? false)")
                    }
                    throw Failure("The terminal prompt changed. Draft kept.")
                }
            }
        } else if app.browser && !sameBrowserTab() {
            throw Failure("The browser tab changed. Draft kept.")
        }
        guard AX.silences == silences else { throw Failure("\(app.name) is not answering. Draft kept.") }
        guard uninterrupted() else { throw Failure("Input changed. Check the draft.") }
    }

    func terminalText(_ raw: String?) -> String? {
        raw.flatMap { Self.terminalText($0, requested: requestedDraft, pane: pane, client: client) }
    }
    static func terminalText(_ raw: String, requested: Bool, pane: TerminalView.Pane?, client: String) -> String? {
        guard let view = TerminalView(raw, requested: requested), view.pane == pane, AX.agentClient(in: view.text) == client else { return nil }
        return view.text
    }

    private func readback() -> String? {
        guard let tail = terminalText(AX.receiptTail(field, bundle: app.bundle)) else { return nil }
        return AX.agentLine(in: tail, whole: true, receipt: ScreenText.collapsing.contains(app.bundle), requested: requestedDraft)
    }

    private func select(_ range: CFRange, on field: AXUIElement) throws {
        var range = range
        guard let box = AXValueCreate(.cfRange, &range),
            AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, box) == .success
        else {
            throw Failure("This field can’t be selected safely. Choose the prompt again.")
        }
    }

    // Only overwrite what was observed on entry or our own exact previous insertion.
    func insert(_ text: String, allowPaste: Bool, activate: Bool = true, current: () -> Bool = { true }) async throws -> Bool {
        let activity = InputActivity()
        try await refocus(activate: activate)
        guard let field, let prior = before, let part = selection else {
            guard allowPaste, !replaceAll && (selected.isEmpty || app.terminal) else {
                throw Failure("Refocus the original prompt to insert safely.")
            }
            guard await refreshScreen() else { throw Failure("Couldn’t verify the active prompt. Nothing inserted.") }
            let screen = readsScreen
            terminalReceipt = nil
            undoSteps.removeAll()
            lastTerminalImage = nil
            func proof() -> TerminalReceipt? {
                guard let line = self.readback() else { return nil }
                return TerminalReceipt.pasted(line, after: self.suggestedSuffixOnly ? self.selected : "", adding: text)
            }
            if app.terminal && activity != InputActivity() { throw Failure("Input changed. Nothing inserted.") }
            func verifyTarget() throws {
                try self.validate()
                guard current() else { throw Failure("Conversation changed") }
            }
            do {
                restoredBoard = try await Clipboard.paste(text, into: app, validate: verifyTarget,
                                                           consumed: app.terminal && !screen ? { proof() != nil } : nil)
            } catch let refusal as Clipboard.Unavailable {
                // A reference review also reads split panes. Only Right Option can type into a verified CLI.
                guard explicitDraft, !activate, app.terminal, !namedCodex, inferredLine || terminalStart != nil,
                      client == "Codex CLI" || client == "Claude Code", activity == InputActivity() else { throw refusal }
                restoredBoard = nil
                try await Clipboard.enter(text, into: app, after: refusal, validate: verifyTarget)
                if !screen { _ = await Clipboard.waitConsumed({ proof() != nil }, delays: [20, 45, 80, 160]) { !self.sameField() } }
            }
            guard app.terminal, field != nil else { return false }
            deliveryActivity = activity
            uninterruptedPaste = screen && suggestedSuffixOnly && inferredLine
            for (delay, scale) in zip([0, 60, 120, 280], ScreenText.Scale.receipt(client)) {
                try await Task.sleep(for: .milliseconds(delay))
                guard sameField() else { return false }
                guard await refreshScreen(at: scale) else { continue }
                if let receipt = proof() {
                    receiptScale = scale
                    terminalReceipt = receipt
                    if inferredLine, suggestedSuffixOnly, TerminalReceipt.canRevert(client, host: app.bundle),
                        !Draft.hasReferences(selected), !selected.contains("[Image #") {
                        undoSteps = [TerminalReceipt(line: selected)]
                    }
                    draftLog.notice("insert \(self.app.name, privacy: .public): verified \(text.utf16.count) characters")
                    return true
                }
            }
            draftLog.notice("insert \(self.app.name, privacy: .public): pasted \(text.utf16.count) chars, not visible in the prompt")
            return false
        }
        guard let current = AX.value(field, kAXValueAttribute) as? String,
            let active = AX.range(field, kAXSelectedTextRangeAttribute)
        else { throw Failure("Refocus the original prompt to insert safely.") }
        if revision != nil, inserted == nil, active.location != part.location || active.length != part.length {
            throw Failure("The insertion point moved. The original references are unchanged.")
        }
        let edit = try DraftEdit(
            before: prior, selection: part, replaceAll: replaceAll, inserted: inserted ?? revision?.observed,
            current: current, active: active, text: text, emptyEditor: blankDraftEditor)
        let changed = active.location != edit.range.location || active.length != edit.range.length
        if changed { try select(edit.range, on: field) }
        func verify() throws {
            try validate()
            guard let value = AX.value(field, kAXValueAttribute) as? String, value.utf16.elementsEqual(current.utf16),
                let range = AX.range(field, kAXSelectedTextRangeAttribute), range.location == edit.range.location,
                range.length == edit.range.length
            else { throw Failure("The selection changed. Athren Recall left the draft untouched.") }
        }
        defer { if changed, (try? verify()) != nil { try? select(active, on: field) } }
        try verify()
        try Task.checkCancellation()
        // chatgpt.com's editor accepts the accessibility write, then rebuilds itself without it
        // and drops the paste that follows (VM, 14 Dec). Paste there directly.
        let pasteOnly = allowPaste && ((blankDraftEditor && inserted == nil)
            || (app.browser && (URL(string: document)?.host ?? "").hasSuffix("chatgpt.com")))
        let status = pasteOnly ? AXError.actionUnsupported : AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, edit.replacement as CFString)
        draftLog.notice("insert \(self.app.name, privacy: .public): write \(status.rawValue) append \(edit.append)")
        var pasted = false
        if status != .success {
            if explicitDraft && !ReplyPlace.refused(status) { return false }
            guard allowPaste, !edit.replacement.isEmpty else { throw Failure("Check the draft or use Undo in \(app.name).") }
            try await Clipboard.paste(edit.replacement, into: app, validate: verify)
            pasted = true
        } else {
            // Some editors acknowledge the write on the next run-loop turn.
            // Never issue a second write after a successful AX response.
            for delay in [10, 20, 45, 80] {
                if let observed = AX.value(field, kAXValueAttribute) as? String,
                    observed.utf16.elementsEqual(edit.expected.utf16) || !observed.utf16.elementsEqual(current.utf16)
                {
                    break
                }
                try await Task.sleep(for: .milliseconds(delay))
                try validate()
            }
            // The Codex app accepts this write and leaves its editor unchanged.
            if allowPaste, !edit.replacement.isEmpty, (AX.value(field, kAXValueAttribute) as? String)?.utf16.elementsEqual(current.utf16) == true {
                draftLog.notice("insert \(self.app.name, privacy: .public): write ignored, pasting")
                try await Clipboard.paste(edit.replacement, into: app, validate: verify)
                pasted = true
            }
        }
        // A pasted block becomes the editor's own paragraphs, so its text can differ in line breaks.
        if pasted, edit.append, let actual = AX.value(field, kAXValueAttribute) as? String, actual.utf16.starts(with: current.utf16),
            actual.filter({ !$0.isNewline }).utf16.elementsEqual(edit.expected.filter { !$0.isNewline }.utf16)
        {
            draftLog.notice("insert \(self.app.name, privacy: .public): pasted \(actual.utf16.count) chars")
            inserted = actual
            return true
        }
        guard let actual = AX.value(field, kAXValueAttribute) as? String, actual.utf16.elementsEqual(edit.expected.utf16) else {
            let seen = (AX.value(field, kAXValueAttribute) as? String)?.utf16.count ?? -1
            draftLog.notice("insert \(self.app.name, privacy: .public): unverified, expected \(edit.expected.utf16.count) chars, found \(seen), before \(current.utf16.count)")
            inserted = nil; return false
        }
        if edit.append, app.isFront, let end = AX.range(field, kAXSelectedTextRangeAttribute), end.length == 0,
            end.location == edit.expected.utf16.count
        {
            try? select(CFRange(location: edit.range.location, length: 0), on: field)
        }
        inserted = edit.expected
        return true
    }

    // A terminal read from its window image: read again before a check that must see the current prompt.
    var readsScreen: Bool { app.terminal && ScreenText.needed(field) }
    @discardableResult func refreshScreen(at scale: ScreenText.Scale = .native, verifyingDelivery: Bool = false) async -> Bool {
        guard readsScreen else { return true }
        return await ScreenText.refresh(app.pid, at: scale, verifyingDelivery: verifyingDelivery)
    }

    // Auto-send: the destination it was switched on for, and the exact prompt it may send.
    var sendKey: String? {
        guard pane == nil else { return nil }
        if app.terminal { return client == "Claude Code" ? "terminal:claude" : client == "Codex CLI" ? "terminal:codex" : nil }
        return agent && !app.browser ? app.bundle : nil
    }
    // Field, text and caret, read back right after a verified insert.
    func snapshot() -> String? {
        guard let field, sameField() else { return nil }
        // A terminal's selected range is not its caret; Return submits the whole prompt there.
        if app.terminal { return AX.agentLine(field, whole: true).map { AutoSend.state(document: document, text: $0, caret: nil) } }
        guard let value = AX.value(field, kAXValueAttribute) as? String, let caret = AX.range(field, kAXSelectedTextRangeAttribute) else { return nil }
        return AutoSend.state(document: document, text: value, caret: caret)
    }
    func verifiedSnapshot() -> String? {
        guard let field, sameField() else { return nil }
        if app.terminal {
            guard let receipt = terminalReceipt, receipt.matches(AX.agentLine(field, whole: true)),
                  AX.answered({ AX.string(field, kAXSelectedTextAttribute).isEmpty }) else { return nil }
            return AutoSend.state(document: document, text: receipt.line, caret: nil)
        }
        guard let value = AX.value(field, kAXValueAttribute) as? String, let inserted, value.utf16.elementsEqual(inserted.utf16),
            let caret = AX.range(field, kAXSelectedTextRangeAttribute), caret.length == 0 else { return nil }
        return AutoSend.state(document: document, text: value, caret: caret)
    }
    private func sameBrowserTab() -> Bool {
        ChromeTab.matches(ChromeTab.page(app), url: document, tabID: browserTabID)
            && AX.inDocument(field, window: window, focus: field, url: document)
    }
    func sameField() -> Bool { AX.answered(sameFieldNow) }
    private func sameFieldNow() -> Bool {
        guard !Session.locked, app.isFront, !IsSecureEventInputEnabled(), let current = AX.node(app.element, kAXFocusedWindowAttribute),
            CFEqual(current, window), let input = AX.node(app.element, kAXFocusedUIElementAttribute), let field, CFEqual(input, field),
            !AX.secure(input)
        else { return false }
        return app.browser ? sameBrowserTab() : Self.identity(current, app) == document
    }
    // A reviewer can be queued for several seconds. Focus alone cannot
    // establish that the draft is still the one the user left in the editor.
    func matchesReviewDraft() -> Bool { AX.answered(matchesReviewDraftNow) }
    private func matchesReviewDraftNow() -> Bool {
        let activity = InputActivity()
        guard sameField(), let field else { return false }
        if app.terminal {
            guard !client.isEmpty, let tail = terminalText(AX.accessibleTail(field)),
                  Sessions.matches(tail, prompt: prompt, terminalStart: terminalStart, requested: requestedDraft),
                  (AX.value(field, kAXSelectedTextAttribute) as? String ?? "").utf16.elementsEqual((inferredLine ? "" : selected).utf16)
            else { return false }
        } else {
            guard let before, let selection, let value = AX.value(field, kAXValueAttribute) as? String,
                  let range = AX.range(field, kAXSelectedTextRangeAttribute),
                  Self.unchanged(before, selection, value, range) else { return false }
        }
        return activity == InputActivity() && !Session.locked && app.isFront
    }
    static func unchanged(_ before: String, _ selection: CFRange, _ value: String, _ range: CFRange) -> Bool {
        selection.location == range.location && selection.length == range.length && before.utf16.elementsEqual(value.utf16)
    }
    // Return only into the same field showing exactly what was verified. Anything else: nothing.
    func pressReturn(expecting expected: String) throws {
        guard let now = snapshot(), now == expected else { throw Failure("The draft changed. Nothing sent.") }
        guard let source = CGEventSource(stateID: .privateState),
            let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Return), keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Return), keyDown: false)
        else { throw Failure("Nothing sent.") }
        down.postToPid(app.pid); up.postToPid(app.pid)
    }

    // Both CLIs include the path in their API payloads when passed a file,
    // even when the editor only shows a chip. Use their clipboard image mode.
    var takesImages: Bool { app.terminal && (client == "Claude Code" || client == "Codex CLI") }
    var canAttach: Bool { app.terminal ? takesImages : agent }
    enum ImageResult { case verified, unverified, blocked }
    // Explicit retry starts a new interaction. A fresh check of the stored
    // draft, app, field and attachment is still mandatory on every paste.
    func retryFromCurrentInteraction() {
        uninterruptedPaste = false
        deliveryActivity = InputActivity()
        restoredBoard = NSPasteboard.general.changeCount
    }

    private var uninterruptedDelivery: Bool {
        deliveryActivity == InputActivity() && restoredBoard == NSPasteboard.general.changeCount
    }

    func attach(_ image: PendingImage) async -> ImageResult {
        guard canAttach, image.intact() else { return .blocked }
        var issued = false
        do {
            try Task.checkCancellation()
            guard app.isFront, !app.terminal || uninterruptedDelivery else { return .blocked }
            if app.bundle == "com.apple.Terminal", client == "Codex CLI", let lastTerminalImage {
                // Terminal can echo the first chip before Codex will accept
                // another paste. Wait only for the remaining part of that gap.
                try await Task.sleep(until: lastTerminalImage + .milliseconds(380), clock: .continuous)
            }
            if readsScreen {
                var confirmed = false
                for scale in ScreenText.Scale.receipt(client, previous: receiptScale) {
                    guard uninterruptedDelivery else { return .blocked }
                    guard await refreshScreen(at: scale, verifyingDelivery: scale == receiptScale),
                          let text = readback(), let receipt = terminalReceipt else { continue }
                    if receipt.matches(text) {
                        receiptScale = scale
                        confirmed = true
                        break
                    }
                    if uninterruptedPaste, uninterruptedDelivery, let updated = receipt.reflowed(text, after: selected) {
                        receiptScale = scale
                        terminalReceipt = updated
                        confirmed = true
                        break
                    }
                }
                guard confirmed else { return .blocked }
            }
            try await refocus(activate: false, appending: true)
            func verify() throws {
                try self.validate(appending: true)
                guard image.intact() else { throw Failure("The screenshot changed.") }
                if self.app.terminal {
                    guard self.uninterruptedDelivery else {
                        throw Failure("Input or clipboard changed during delivery.")
                    }
                }
                if !self.app.terminal {
                    guard let inserted = self.inserted, let field = self.field, let value = AX.value(field, kAXValueAttribute) as? String,
                        value.utf16.elementsEqual(inserted.utf16), AX.range(field, kAXSelectedTextRangeAttribute)?.length == 0
                    else { throw Failure("The draft changed.") }
                }
            }
            if app.terminal {
                guard let before = terminalReceipt else { return .blocked }
                func read() -> TerminalReceipt? {
                    guard let text = self.readback() else { return nil }
                    return before.appendingChip(text)
                }
                restoredBoard = try await Clipboard.paste("", image: image, into: app, validate: verify,
                    issuing: { issued = true; self.lastTerminalImage = .now }, consumed: readsScreen ? nil : { read() != nil })
                for (ms, scale) in zip([0, 70, 135, 250], ScreenText.Scale.receipt(client, previous: receiptScale)) {
                    try await Task.sleep(for: .milliseconds(ms))
                    guard sameField() else { return .unverified }
                    guard await refreshScreen(at: scale) else { continue }
                    if let updated = read(), image.intact() {
                        receiptScale = scale
                        if !undoSteps.isEmpty { undoSteps.append(before) }
                        terminalReceipt = updated
                        return .verified
                    }
                }
            } else {
                try await Clipboard.paste("", image: image, into: app, validate: verify, issuing: { issued = true })
                // No standard AX receipt for an editor's attachment tray.
            }
            return .unverified
        } catch {
            draftLog.notice("attach \(self.app.name, privacy: .public): \((error as? Failure)?.message ?? "interrupted", privacy: .public)")
            return issued ? .unverified : .blocked
        }
    }

    func undo() async throws {
        if canRevertSuffix { try await revertSuffix(); return }
        guard inserted != nil, let part = selection, let prior = before else { throw Failure("Use Undo in the destination app.") }
        if inserted == prior { inserted = nil; return }
        let original = replaceAll ? prior : (prior as NSString).substring(with: NSRange(location: part.location, length: part.length))
        guard try await insert(original, allowPaste: false) else { throw Failure("Check the draft in \(app.name).") }
        inserted = nil
        if let field, (try? validate()) != nil, let value = AX.value(field, kAXValueAttribute) as? String,
            value.utf16.elementsEqual(prior.utf16)
        {
            try? select(part, on: field)
        }
    }

    // User action only. Codex stores each bracketed paste and each clipboard
    // attachment as a separate edit. Require the exact prior state between
    // steps. Never clear a line, retype a user's words or retry a missed key.
    private func revertSuffix() async throws {
        guard TerminalReceipt.canRevert(client, host: app.bundle), app.isFront, !readsScreen,
              let activity = deliveryActivity, activity.keys == InputActivity().keys else {
            throw Failure("The original prompt is no longer active. Check the draft in Codex.")
        }
        let current = InputActivity()
        var changed = false
        defer { if changed { undoSteps.removeAll() } }
        while let expected = undoSteps.last {
            try Task.checkCancellation()
            try validate(appending: true)
            guard current == InputActivity(), let source = CGEventSource(stateID: .privateState),
                  let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_F7), keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_F7), keyDown: false) else {
                throw Failure("Undo paused. Check the draft in Codex.")
            }
            down.flags = .maskSecondaryFn; up.flags = .maskSecondaryFn
            changed = true
            down.postToPid(app.pid); up.postToPid(app.pid)
            var verified = false
            for delay in [30, 55, 100, 175, 215, 260] {
                try await Task.sleep(for: .milliseconds(delay))
                guard current == InputActivity(), sameField(), AX.answered({ AX.string(field, kAXSelectedTextAttribute).isEmpty }) else { break }
                let shown = readback()
                if expected.matches(shown) { verified = true; break }
                if shown != nil, terminalReceipt?.matches(shown) != true { break }
            }
            guard verified else { throw Failure("Undo stopped. Check the draft in Codex.") }
            terminalReceipt = undoSteps.removeLast()
        }
        terminalReceipt = nil
        lastTerminalImage = nil
        deliveryActivity = nil
        restoredBoard = nil
    }
}
