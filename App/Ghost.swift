import AppKit
import ApplicationServices
import Carbon

// Ghost text, the way Codex offers its next message: the match shows in grey right after the
// caret, and a double Tab drops it in. A single Tab still reaches the app, a moment later and
// unchanged, except in Codex CLI, which sends an idle draft on Tab: there a lone Tab does
// nothing while an offer shows. Esc drops it for this draft. Every other key, and Tab whenever no ghost is up,
// reaches the app untouched. The pop-up carries the same offer even where the caret has no position.

struct GhostOffer: Equatable {
    let pid: pid_t
    var at: Int64
    // The draft is in Codex CLI.
    var codex = false
    // A list to choose from: Esc closes it, Tab adds nothing and stays with the app.
    var list = false
    // How long its keys are Recall's: as long as it is on screen.
    var life = GhostRules.stale
}

enum GhostRules {
    // hold: a first Tab waits for a second. accept: the second came in time.
    // keep: the key is kept from the app and does nothing.
    enum Action: Equatable { case pass, hold, accept, dismiss, keep }
    static let tab = Int64(kVK_Tab), escape = Int64(kVK_Escape)
    static let stale: Int64 = 8_000
    // Two Tabs this close add the offer. A single Tab reaches the app this much later.
    static let double: Int64 = 300
    // Codex CLI: after an offer leaves, Tabs stay with Recall this long. The pop-up can still be on
    // screen and a Tab Tab already on its way when a re-match withdraws the offer.
    static let shield: Int64 = 1_000
    // Decided on the tap thread from memory only: a waiting key never waits on another app.
    // A key typed since the match was made leaves Tab to the app until the next match.
    // `held` is when a first Tab was held back. `replay`: it was a single Tab, so it goes to the
    // app unchanged and ahead of this key, which then counts as typing.
    // `codex`: the draft is in Codex CLI, which sends an idle draft on Tab, and an offer is up, was
    // just up, or a Tab is held for one. There no Tab without modifiers reaches the app: only a
    // Tab Tab on a live offer does anything.
    static func decide(
        key: Int64, flags: CGEventFlags, repeating: Bool, target: pid_t, offer: GhostOffer?, typed: Bool, held: Int64? = nil,
        codex: Bool = false, now: Int64
    ) -> (action: Action, replay: Bool) {
        let bare = flags.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand]).isEmpty
        let plain = !repeating && bare
        let live = offer.map { (target == 0 || target == $0.pid) && (0..<$0.life).contains(now - $0.at) } == true
        if offer?.list == true {
            // Codex CLI sends an idle draft on Tab: with the list up, or right after an offer it replaced, no Tab reaches it.
            if codex && key == tab && bare { return (.keep, false) }
            return (live && plain && key == escape ? .dismiss : .pass, false)
        }
        if codex && key == tab && bare {
            guard plain, live, !typed else { return (.keep, false) }
            if let held, (0..<double).contains(now - held) { return (.accept, false) }
            return (.hold, false)
        }
        if let held {
            if key == tab, plain, live, !typed, (0..<double).contains(now - held) { return (.accept, false) }
            // Codex: any other key goes on as usual; the held Tab is dropped.
            if codex { return (decide(key: key, flags: flags, repeating: repeating, target: target, offer: offer, typed: typed, now: now).action, false) }
            return (decide(key: key, flags: flags, repeating: repeating, target: target, offer: offer, typed: true, now: now).action, true)
        }
        guard live, plain, key == tab || key == escape else { return (.pass, false) }
        if key == escape { return (.dismiss, false) }
        return (typed ? .pass : .hold, false)
    }
}

// What the key tap knows. The main actor sets it, the tap thread reads it under the lock.
final class GhostKeys: @unchecked Sendable {
    private let lock = NSLock()
    private let control: DispatchQueue
    private var offer: GhostOffer?
    private var typed = false
    // Keys whose press was taken: their repeats and key-up are swallowed too.
    private var held = Set<Int64>()
    // The first Tab of a possible double Tab, the offer it was pressed on, and its key-up once
    // seen. `serial` names its window.
    private var first: (at: Int64, pid: pid_t, revision: UInt64, codex: Bool, events: [CGEvent], up: Bool)?
    private var serial: UInt64 = 0
    // Codex CLI: the app whose offer just left, and until when its Tabs stay with Recall.
    private var shield: (pid: pid_t, until: Int64)?
    private var revision: UInt64 = 0
    private var transition: UInt64 = 0
    private var checking: UInt64?
    private var enabled = false
    private var drive: (@Sendable (Bool) -> Void)?
    private var isEnabled: (@Sendable () -> Bool)?
    // nil drops the ghost: a click moved the caret, Return sent the draft, or the system switched the tap off.
    var act: @Sendable (GhostRules.Action?, UInt64) -> Void = { _, _ in }

    // One invalidation per offer. No key information leaves the tap.
    var changed: @Sendable (UInt64) -> Void = { _ in }

    // The dock lights its first Tab key while a double Tab waits for the second.
    var armed: @Sendable (Bool) -> Void = { _ in }
    private var armedShown = false
    private func reportArmed() {
        let change: Bool? = lock.withLock {
            let on = first != nil
            guard on != armedShown else { return nil }
            armedShown = on
            return on
        }
        if let change { armed(change) }
    }

    // A single Tab whose window ended with no key after it goes straight to its app.
    var replay: @Sendable ([CGEvent], pid_t) -> Void = { events, pid in events.forEach { $0.postToPid(pid) } }

    // The phrase tap, installed later, sits ahead of the ghost's. When the dock swapped its phrase for the ghost's
    // pop-up, the phrase's Codex shield kept the pop-up's Tab Tab from the ghost too (VM 19 Dec, Terminal and iTerm2:
    // "Tab kept from Codex" twice, nothing inserted). A shield yields where another tap guards that Codex app, so
    // those Tabs still never reach Codex. Called under this tap's lock: the other tap must never call back.
    var yields: @Sendable (pid_t, Int64) -> Bool = { _, _ in false }
    // Whether this tap keeps a bare Tab to `pid` from Codex now: an offer, a held Tab or a shield there.
    func guards(_ pid: pid_t, now: Int64) -> Bool {
        lock.withLock {
            offer.map { $0.codex && $0.pid == pid } == true || first.map { $0.codex && $0.pid == pid } == true
                || shield.map { $0.pid == pid && now < $0.until } == true
        }
    }

    init(control: DispatchQueue = DispatchQueue(label: "nl.athren.recall.tap", qos: .userInteractive)) {
        self.control = control
    }

    // Installation starts with a disabled tap. Serialize OS calls outside the state
    // lock and off the tap thread, including when a key-up releases a swallowed key.
    func bind(drive: @escaping @Sendable (Bool) -> Void, isEnabled: @escaping @Sendable () -> Bool) {
        lock.withLock {
            self.drive = drive; self.isEnabled = isEnabled
            enabled = false; transition &+= 1
            reconcile()
        }
    }
    private func reconcile() {
        let wanted = offer != nil || !held.isEmpty || first != nil || shield != nil
        guard wanted != enabled else { return }
        enabled = wanted; transition &+= 1
        if let drive { control.async { drive(wanted) } }
    }

    // macOS may report our own disable, even after the next offer has arrived.
    // A real timeout is already off: acknowledging it must never issue another off.
    private func disabled() {
        let unbound: (UInt64, UInt64)? = lock.withLock {
            guard enabled, checking != transition else { return nil }
            let change = transition, version = revision
            guard let isEnabled else { return (change, version) }
            checking = change
            control.async { [weak self] in
                self?.confirmDisabled(change, version, off: !isEnabled())
            }
            return nil
        }
        if let unbound { confirmDisabled(unbound.0, unbound.1) }
    }
    private func confirmDisabled(_ change: UInt64, _ version: UInt64, off: Bool = true) {
        var lone: (events: [CGEvent], pid: pid_t)?
        let dropped = lock.withLock {
            if checking == change { checking = nil }
            guard off, enabled, transition == change else { return false }
            enabled = false
            // Keys pass untouched while the tap is off: a held Tab goes on now, not after its window.
            lone = endFirst()
            if lone != nil { typed = true }
            if revision != version && offer != nil { reconcile(); return false }
            let dropped = offer != nil
            offer = nil; held.removeAll()
            return dropped
        }
        if let lone { send(lone.events) { replay($0, lone.pid) } }
        if dropped { act(nil, version) }
        reportArmed()
    }

    var live: Bool { lock.withLock { offer != nil } }
    // A held Tab may still reach the app: nothing goes in on its own meanwhile.
    var ready: Bool { lock.withLock { offer != nil && !typed && first == nil } }
    func current(_ version: UInt64) -> Bool { lock.withLock { revision == version } }
    func set(_ next: GhostOffer?, releaseHeld: Bool = false, now: Int64 = Date().ms) {
        let lone = lock.withLock {
            if next != offer { leave(now) }
            revision &+= 1; offer = next; typed = false
            var lone: (events: [CGEvent], pid: pid_t)?
            if releaseHeld { held.removeAll(); lone = endFirst() }
            reconcile()
            return lone
        }
        if let lone { send(lone.events) { replay($0, lone.pid) } }
        reportArmed()
    }
    func stale() { lock.withLock { typed = true } }
    // The same offer for longer. A key typed since stays typed, and an offer that is gone stays gone.
    func extend(for ms: Int64, now: Int64 = Date().ms) -> Bool {
        lock.withLock {
            guard var same = offer, (0..<same.life).contains(now - same.at) else { return false }
            same.at = now; same.life = ms
            offer = same
            return true
        }
    }

    // Under the lock: the offer goes. A Codex CLI offer leaves a shield behind it.
    private func leave(_ now: Int64) {
        if let gone = offer, gone.codex {
            let until = now + GhostRules.shield
            shield = (gone.pid, until)
            control.asyncAfter(deadline: .now() + .milliseconds(Int(GhostRules.shield))) { [weak self] in
                guard let self else { return }
                self.lock.withLock { if self.shield?.until == until { self.shield = nil; self.reconcile() } }
            }
        }
        offer = nil
    }

    // Under the lock: the held first Tab leaves the tap's keeping.
    private func takeFirst() -> (events: [CGEvent], pid: pid_t)? {
        defer { first = nil }
        return first.map { ($0.events, $0.pid) }
    }
    // Under the lock: the held first Tab is over. It goes on to its app, except in Codex CLI,
    // where it is dropped and the rest of that press is kept from the app too.
    private func endFirst() -> (events: [CGEvent], pid: pid_t)? {
        guard first?.codex == true else { return takeFirst() }
        dropFirst()
        return nil
    }
    private func dropFirst() {
        if first?.up == false { held.insert(GhostRules.tab) }
        first = nil
        draftLog.notice("ghost: lone Tab kept from Codex")
    }
    private func send(_ events: [CGEvent], _ post: ([CGEvent]) -> Void) {
        post(events)
        draftLog.notice("ghost: single Tab sent on")
    }
    // No second Tab in time: the first was a single Tab, and it counts as typing.
    private func expire(_ window: UInt64) {
        var version: UInt64 = 0, invalidated = false
        let lone: (events: [CGEvent], pid: pid_t)? = lock.withLock {
            guard serial == window, let f = first else { return nil }
            defer { reconcile() }
            if f.codex { dropFirst(); return nil }
            invalidated = offer != nil && !typed; version = revision; typed = true
            return takeFirst()
        }
        reportArmed()
        guard let lone else { return }
        send(lone.events) { replay($0, lone.pid) }
        if invalidated { changed(version) }
    }

    // True swallows the event. A swallowed Tab or Esc also swallows its repeats and key-up.
    // A first Tab waits for a second. When the next key or click shows it was a single Tab,
    // `before` gets it, unchanged, to reach the app ahead of that event.
    // Return sends the draft: the ghost goes, so the next Esc is the agent's.
    func handle(
        _ type: CGEventType, key: Int64, flags: CGEventFlags, repeating: Bool, target: pid_t, now: Int64 = Date().ms,
        event: CGEvent? = nil, before: ([CGEvent]) -> Void = { _ in }
    ) -> Bool {
        defer { reportArmed() }
        let sent = type == .keyDown && (key == Int64(kVK_Return) || key == Int64(kVK_ANSI_KeypadEnter))
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            disabled()
            return false
        }
        var version: UInt64 = 0
        var lone: (events: [CGEvent], pid: pid_t)?
        if type == .leftMouseDown || sent {
            // A click in Recall's own non-key panel is handled by its buttons: the offer stays.
            let own = type == .leftMouseDown && target == getpid()
            let dropped = lock.withLock {
                defer { reconcile() }
                lone = endFirst()
                if own && lone != nil { typed = true }
                guard !own, offer != nil else { return false }
                version = revision
                if sent { offer = nil } else { leave(now) }
                return true
            }
            if let lone { send(lone.events, before) }
            if dropped { act(nil, version) }
            return false
        }
        var invalidated = false
        let (swallow, action): (Bool, GhostRules.Action) = lock.withLock {
            defer { reconcile() }
            if held.contains(key) && (type == .keyUp || repeating) {
                if type == .keyUp { held.remove(key) }
                return (true, .pass)
            }
            // The first Tab's release waits with it.
            if type == .keyUp, key == GhostRules.tab, var f = first, !f.up {
                if let up = event?.copy() { f.events.append(up) }
                f.up = true; first = f
                return (true, .pass)
            }
            guard type == .keyDown else { return (false, .pass) }
            held.remove(key)
            // A second Tab adds only the offer the first was pressed on: a new offer ends that wait.
            var stale = false
            if let f = first, f.revision != revision { lone = endFirst(); stale = lone != nil }
            if held.contains(key) && repeating { return (true, .pass) }
            func here(_ pid: pid_t) -> Bool { target == 0 || target == pid }
            let codex = first?.codex == true || offer.map { $0.codex && here($0.pid) } == true
                || shield.map { here($0.pid) && now < $0.until && !yields($0.pid, now) } == true
            let (action, single) = GhostRules.decide(
                key: key, flags: flags, repeating: repeating, target: target, offer: offer, typed: typed || stale, held: first?.at,
                codex: codex, now: now)
            if single {
                lone = takeFirst()
            } else if first != nil && action != .accept && !(action == .keep && repeating) {
                dropFirst()
            }
            switch action {
            case .pass:
                invalidated = offer != nil && !typed
                version = revision
                typed = true
                return (false, .pass)
            case .hold:
                serial &+= 1
                let window = serial
                first = (now, target != 0 ? target : offer?.pid ?? 0, revision, offer?.codex == true, event?.copy().map { [$0] } ?? [], false)
                control.asyncAfter(deadline: .now() + .milliseconds(Int(GhostRules.double))) { [weak self] in self?.expire(window) }
                return (true, .hold)
            case .accept, .dismiss:
                version = revision; held.insert(key); first = nil
                if action == .accept { leave(now) } else { offer = nil }
                return (true, action)
            case .keep:
                // Codex: a Tab that cannot add anything. A repeat of a held Tab stays part of that press.
                if !(repeating && first != nil) { held.insert(key) }
                return (true, .keep)
            }
        }
        if let lone { send(lone.events, before) }
        if invalidated { changed(version) }
        if action == .keep && !repeating { draftLog.notice("ghost: Tab kept from Codex") }
        if action == .accept || action == .dismiss { act(action, version) }
        return swallow
    }
}

// The grey text after the caret. It never takes clicks or focus and stays inside the field.
@MainActor final class GhostOverlay {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }
    let panel: NSPanel = Panel(
        contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    let label = NSTextField(labelWithString: "")

    init() {
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.ignoresMouseEvents = true; panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false
        // Above an agent's own floating composer (ChatGPT's companion, Claude's quick entry).
        panel.level = .popUpMenu; panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        // A mid grey reads on light and dark editors alike.
        label.textColor = NSColor(calibratedWhite: 0.52, alpha: 1)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        panel.contentView = label
    }

    // On the caret line, after the caret, inside the field (screen points, origin bottom left).
    // nil when the caret is outside the field or there is no room for a name.
    func place(_ text: String, caret: CGRect, field: CGRect) -> NSRect? {
        let x = caret.maxX + 3, room = field.maxX - 6 - x
        guard room >= 48, caret.minX >= field.minX - 2, caret.minY >= field.minY - 2, caret.maxY <= field.maxY + 2 else { return nil }
        label.font = .systemFont(ofSize: min(22, max(11, (caret.height / 1.2).rounded())))
        label.stringValue = text
        let fit = label.intrinsicContentSize
        let height = ceil(fit.height)
        return NSRect(x: x, y: (caret.midY - height / 2).rounded(), width: min(ceil(fit.width), room), height: height)
    }
    func show(_ frame: NSRect) {
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
    func hide() { if panel.isVisible { panel.orderOut(nil) } }
}

@MainActor final class Ghost {
    enum Placement { case inline, popup, dismissed, stale }
    private weak var draft: DraftController?
    let keys = GhostKeys()
    let overlay = GhostOverlay()
    private var tap: CFMachPort?
    // The non-terminal field the matcher last took for an agent prompt. Only its text, or the
    // text of a field with a ghost up, is ever read here.
    var prompt: AXUIElement?
    private var shown: (field: AXUIElement, text: String, label: String)?
    // The exact sources behind the current Tab and Esc actions.
    private var offered: (pid: pid_t, field: AXUIElement, text: String, ids: [String])?
    private var dismissed: (pid: pid_t, field: AXUIElement, text: String)?
    private var expiry: Task<Void, Never>?
    // Names the pop-up shows as "Tab Tab · add …".
    private(set) var popupNames: [String]?

    init(_ draft: DraftController) {
        self.draft = draft
        keys.act = { [weak self] action, version in
            Task { @MainActor in
                guard let self, self.keys.current(version) else { return }
                self.handle(action)
            }
        }
        keys.armed = { [weak self] on in
            Task { @MainActor in self?.draft?.tabArmed = on }
        }
        keys.changed = { [weak self] version in
            Task { @MainActor in
                guard let self, self.keys.current(version), self.keys.live, !self.keys.ready else { return }
                self.draft?.resumedTyping()
            }
        }
    }

    static func label(_ names: [String]) -> String { "→ " + names.joined(separator: " · ") }
    static func names(_ links: [Reference]) -> [String] {
        links.map { $0.title.count > 48 ? String($0.title.prefix(47)) + "…" : $0.title }
    }
    // What he names but never had on screen, which the resolver returns only when the draft
    // refers to it: mail, a call, another agent tab, an earlier prompt, or the page the model ranks first
    // for what he wrote but below its bar to insert. Offered, never inserted on a pause.
    static func suggestions(_ refs: [Reference]) -> [Reference] {
        // A double Tab cannot settle a tie between two private sources. A chat line is never offered here, so it is no tie.
        let personal = refs.filter { $0.entry.personal && !$0.entry.conversation && !$0.entry.rejected }
        return Array(
            refs.filter { r in
                // A topic-only tie between two old prompts is not him naming one.
                !r.entry.rejected && !r.entry.conversation && (!r.entry.personal || personal.count == 1)
                    && (["mail", "call", "session"].contains(r.entry.kind) || r.modelOnly && r.selected && !r.confident
                        || refs.count == 1 && r.uncertain && r.reason.hasPrefix("Visit time · ") && !r.entry.personal && r.entry.validLocation
                        || refs.count == 1 && r.uncertain && r.measuredMotion && Draft.permitsImage(r.entry)
                        || r.entry.isPrompt && (r.selected || r.uncertain && !["Two close matches", "Different project"].contains(r.reason)))
            }.prefix(Draft.maxReferences))
    }
    // A private chat, or a choice between private sources, opens for review in the pop-up: the hint it shows, else nil.
    // While he types only a chat line the draft asks about by speaker or app ("what did Noor say on WhatsApp"): this
    // pop-up was once redrawn on each key because "message", "email" or "call" was a word in the draft. One mail or call the draft names still comes as ghost text (`suggestions`).
    static func review(_ refs: [Reference], passive: Bool, draft: String = "") -> String? {
        let ts = Pointing.tokens(draft), said = " " + ts.joined(separator: " ") + " "
        // "write a message to Noor", "message Noor that…", "stuur Noor een bericht": a new one, none of his.
        let writing = Pointing.asksForNew(draft) || ts.indices.contains { i in
            ["message", "text", "bericht", "app"].contains(ts[i])
                && (i == 0 || ["to", "please", "and", "then", "can", "could", "you", "i", "we", "lets", "let", "will", "even"].contains(ts[i - 1]))
        }
        let speaker = Pointing.speaker(draft)
        // The chat's own app ("Messages", "WhatsApp"), or a name Core/search.rs also reads as that app.
        func named(_ m: Reference) -> Bool {
            guard !writing else { return false }
            let app = Pointing.tokens(m.entry.app), home = (m.entry.app + " " + m.entry.site).lowercased()
            let chat = Pointing.tokens(m.entry.title)
            if let speaker, ChatBubble.names(speaker, in: m.entry) { return true }
            return !app.isEmpty && said.contains(" " + app.joined(separator: " ") + " ")
                || chatApps.contains { said.contains(" " + $0.said + " ") && home.contains($0.app) }
                // "Noor's message", "het bericht van Noor": the chat's name beside a word for a message.
                || !chat.isEmpty && said.contains(" " + chat.joined(separator: " ") + " ")
                    && [" message ", " messages ", " bericht ", " berichtje ", " chat "].contains(where: said.contains)
        }
        if refs.contains(where: { $0.entry.kind == "message" && $0.needsConsent && (!passive || named($0)) }) { return "Private message" }
        return !passive && refs.filter(\.needsConsent).count > 1 ? "Choose a source" : nil
    }
    private static let chatApps: [(said: String, app: String)] = [
        ("whatsapp", "whatsapp"), ("whats app", "whatsapp"), ("slack", "slack"), ("discord", "discord"), ("telegram", "telegram"),
        ("imessage", "messages"), ("messages", "messages"), ("wechat", "wechat"), ("messenger", "messenger"), ("signal", "signal"),
        ("teams", "teams"),
    ]
    // What live typing offers once `review` passed: the safe links, else the suggestions, with the picks when the
    // draft points at the screen. No mail or call of his when the draft asks for a new one. The evals count this.
    static func live(_ refs: [Reference], draft: String, safe: [Reference]) -> [Reference] {
        if !safe.isEmpty {
            // A second page he explicitly names joins a pointed link for Tab Tab only.
            guard safe.count == 1, safe[0].pointed, Pointing.asksForBoth(Pointing.tokens(draft)),
                let named = refs.first(where: { $0.named }) ?? refs.first(where: { $0.selected && $0.destination != safe[0].destination }), named.destination != safe[0].destination,
                ["page", "post"].contains(named.entry.kind), !named.entry.personal, !named.entry.privateWindow,
                !named.entry.rejected, !named.entry.url.isEmpty, named.entry.validLocation
            else { return safe }
            return safe + [named]
        }
        let fresh = Pointing.asksForNew(draft)
        var offered = suggestions(refs).filter { !(fresh && $0.entry.personal) }, picks = refs.filter { $0.selected && !$0.needsConsent }
        // The one item the draft names by author, topic or recency (decided in Resolve.gather; a chat line goes to `review`).
        if let named = refs.first(where: { $0.named && !$0.entry.conversation }) {
            offered = [named] + offered.filter { $0.id != named.id && !($0.entry.personal && named.entry.personal) }
        }
        // What he says he saw shows as he types, however it was found: a page matched by its words went unseen.
        guard !picks.isEmpty, Pointing.pointsAtScreen(draft) || SourceHint.recalls(Cues.english(draft)) else { return offered }
        return Array((offered + picks.filter { p in !offered.contains { $0.id == p.id } }).prefix(Draft.maxReferences))
    }
    // Two or three posts he may mean, to choose from in the pop-up. Tab adds none of them.
    static func choice(_ refs: [Reference]) -> [Reference] {
        let tied = refs.filter(\.choice)
        return (2...3).contains(tied.count) && !refs.contains(where: \.selected) ? tied : []
    }
    // Esc holds for this draft: the same field, still starting the way it did.
    static func sameDraft(_ a: String, _ b: String) -> Bool {
        let n = min(12, a.count, b.count)
        return n > 0 && a.prefix(n) == b.prefix(n)
    }

    func suppresses(_ target: InputTarget?) -> Bool {
        guard let d = dismissed, let target, let field = target.field else { return false }
        return d.pid == target.app.pid && CFEqual(d.field, field) && Self.sameDraft(d.text, target.prompt)
    }

    func decline(_ target: InputTarget?) {
        guard let target, let field = target.field else { return }
        decline(pid: target.app.pid, field: field, text: target.prompt)
    }
    func decline(pid: pid_t, field: AXUIElement, text: String) { dismissed = (pid, field, text) }
    // Sent or cleared: Esc was for that draft, not for the next one that starts the same.
    func newDraft() { dismissed = nil }

    // Without a key tap there is no ghost: Tab would go to the app.
    func takesKeys() -> Bool {
        if tap.map(CFMachPortIsValid) != true { tap = Self.install(keys) }
        return tap != nil
    }

    // The draft's live match. Returns where it shows, .dismissed when Esc already dropped a
    // match for this draft, or nil when there is nothing to show.
    func offer(_ links: [Reference], in target: InputTarget?, suggestion: Bool = false) -> Placement? {
        guard let target, let field = target.field else { return nil }
        if target.app.terminal && !target.matchesTerminalDraft { drop(); return .stale }
        return offer(
            links, pid: target.app.pid, field: field, text: target.observedPrompt, terminal: target.app.terminal, suggestion: suggestion,
            codex: target.app.terminal && target.client == "Codex CLI")
    }
    func offer(
        _ links: [Reference], pid: pid_t, field: AXUIElement, text: String, terminal: Bool, suggestion: Bool = false, codex: Bool = false
    ) -> Placement? {
        guard !links.isEmpty else { return nil }
        if let d = dismissed, d.pid == pid, CFEqual(d.field, field), Self.sameDraft(d.text, text) { return .dismissed }
        dismissed = nil
        let names = Self.names(links), label = Self.label(names)
        let started = Date()
        // Edits can land while matching. A stale offer cannot take Tab or advertise it.
        let current = terminal ? text : AX.value(field, kAXValueAttribute) as? String ?? ""
        guard current.utf16.elementsEqual(text.utf16) else { drop(); return .stale }
        var placed = false
        if !terminal, let box = Self.frame(field), let caret = Self.caret(field, text: current),
            let frame = overlay.place(label, caret: caret, field: box)
        {
            overlay.show(frame)
            placed = true
            shown = (field, text, label)
        } else {
            overlay.hide()
            shown = nil
        }
        offered = (pid, field, text, links.map(\.id))
        setPopup(names)
        keys.set(GhostOffer(pid: pid, at: Date().ms, codex: codex))
        expire(after: GhostRules.stale)
        draftLog.notice(
            "ghost: \(placed ? "inline" : "popup", privacy: .public) \(links.count) \(suggestion ? "suggested" : "links", privacy: .public) in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        return placed ? .inline : .popup
    }

    // Two or three posts to choose from: nothing for Tab, Esc and a click elsewhere close it.
    func list(_ refs: [Reference], in target: InputTarget?) -> Placement? {
        guard let target, let field = target.field else { return nil }
        if target.app.terminal && !target.matchesTerminalDraft { drop(); return .stale }
        return list(refs, pid: target.app.pid, field: field, text: target.observedPrompt, codex: target.app.terminal && target.client == "Codex CLI")
    }
    func list(_ refs: [Reference], pid: pid_t, field: AXUIElement, text: String, codex: Bool = false) -> Placement? {
        if let d = dismissed, d.pid == pid, CFEqual(d.field, field), Self.sameDraft(d.text, text) { return .dismissed }
        drop()
        offered = (pid, field, text, refs.map(\.id))
        keys.set(GhostOffer(pid: pid, at: Date().ms, codex: codex, list: true))
        expire(after: GhostRules.stale)
        draftLog.notice("ghost: \(refs.count) to choose from")
        return .popup
    }
    private func expire(after ms: Int64) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(ms)) } catch { return }
            self?.drop()
        }
    }
    // This very offer is up for these words, and no key came since.
    func stands(_ refs: [Reference], for text: String) -> Bool {
        keys.ready && offered.map { $0.ids == refs.map(\.id) && $0.text.utf16.elementsEqual(text.utf16) } == true
    }
    // The pointer rests on the pop-up, or left it: its keys last as long as it does.
    func hold(for ms: Int64) {
        guard keys.extend(for: ms) else { return }
        expire(after: ms)
    }

    // The draft moved on. Tab stops at once; the grey text lingers a beat so a re-match
    // on the next keystroke replaces it without a flicker.
    func withdraw(soft: Bool = true) {
        guard soft, shown != nil else { drop(); return }
        offered = nil
        keys.set(nil)
        setPopup(nil)
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            self?.drop()
        }
    }

    private func drop() {
        expiry?.cancel(); expiry = nil
        offered = nil
        keys.set(nil); setPopup(nil)
        overlay.hide(); shown = nil
    }

    private func setPopup(_ names: [String]?) {
        guard popupNames != names else { return }
        popupNames = names
        draft?.objectWillChange.send()
    }

    // The Watcher's bound field changed its text, or nil when the field or app was left.
    // Follows the caret at once and returns true to match sooner while a ghost is up or the
    // draft points at the screen.
    func edited(_ field: AXUIElement?) -> Bool {
        guard let field else {
            keys.set(nil, releaseHeld: true)
            draft?.leftDraft()
            if shown != nil || popupNames != nil { drop() }
            return false
        }
        if let shown, !CFEqual(shown.field, field) { drop() }
        let inline = shown != nil
        guard inline || prompt.map({ CFEqual($0, field) }) == true,
            let text = AX.value(field, kAXValueAttribute) as? String, text.utf16.count <= 15_000
        else {
            if inline { drop() }
            return false
        }
        if text.isEmpty { newDraft(); draft?.clearedDraft() }
        if text != draft?.prompt { keys.stale(); draft?.resumedTyping() }
        if let shown {
            // Only while he keeps adding to the draft it was made for: a send or an edit drops it.
            if text.utf16.starts(with: shown.text.utf16), let caret = Self.caret(field, text: text), let box = Self.frame(field),
                let frame = overlay.place(shown.label, caret: caret, field: box)
            {
                overlay.show(frame)
            } else {
                drop()
            }
        }
        return (draft?.surface == .typing || draft?.surface == .hidden) && (inline || Pointing.pointsAtScreen(text))
    }

    private func handle(_ action: GhostRules.Action?) {
        guard let action else { drop(); draft?.leftDraft(); return }
        let target = offered
        drop()
        switch action {
        case .accept:
            draftLog.notice("ghost: tab")
            draft?.acceptLive(target?.ids ?? [])
        case .dismiss:
            draftLog.notice("ghost: esc")
            if let target { dismissed = (target.pid, target.field, target.text) }
            draft?.dismissLive()
        case .pass, .hold, .keep: break
        }
    }

    static func frame(_ field: AXUIElement) -> CGRect? {
        let box = AX.frame(field)
        guard !box.isEmpty, let top = NSScreen.screens.first?.frame.maxY else { return nil }
        return CGRect(x: box.minX, y: top - box.maxY, width: box.width, height: box.height)
    }

    // The insertion point's line on screen (origin bottom left): the right edge of the last
    // character, from the field's own text layout. nil when the field does not say, or the
    // caret starts a new line (an empty range there sits a line too high in AppKit): the pop-up takes over.
    static func caret(_ field: AXUIElement, text: String) -> CGRect? {
        let end = (text as NSString).length
        guard end > 0, !text.hasSuffix("\n"), let at = AX.range(field, kAXSelectedTextRangeAttribute), at.length == 0, at.location == end,
            let top = NSScreen.screens.first?.frame.maxY
        else { return nil }
        var range = CFRange(location: end - 1, length: 1)
        var out: CFTypeRef?
        guard let arg = AXValueCreate(.cfRange, &range),
            AXUIElementCopyParameterizedAttributeValue(field, kAXBoundsForRangeParameterizedAttribute as CFString, arg, &out) == .success,
            let out, CFGetTypeID(out) == AXValueGetTypeID()
        else { return nil }
        var last = CGRect.zero
        guard AXValueGetValue(out as! AXValue, .cgRect, &last), last.origin.x.isFinite, last.origin.y.isFinite, last.height.isFinite,
            last.width.isFinite, last.height > 4, last.height < 120, last.width >= 0
        else { return nil }
        return CGRect(x: last.maxX, y: top - last.maxY, width: 0, height: last.height)
    }

    // A filtering tap on its own thread, so a key never waits on the main thread. Off until a
    // ghost shows. The split-pane trial can exercise it only in the disposable guest.
    static func install(_ keys: GhostKeys) -> CFMachPort? {
        #if RECALL_DESKTOP_TEST
            let fm = FileManager.default
            let splitTrial = CommandLine.arguments.dropFirst().elementsEqual(["split-references"])
                && fm.currentDirectoryPath == "/Users/admin/lab" && fm.fileExists(atPath: "/Users/admin/.recall-lab-ready")
                && fm.isExecutableFile(atPath: "/opt/homebrew/bin/tart-guest-agent")
            guard splitTrial || Bundle.main.bundleIdentifier == "nl.athren.recall", AXIsProcessTrusted() else { return nil }
        #else
            guard Bundle.main.bundleIdentifier == "nl.athren.recall", AXIsProcessTrusted() else { return nil }
        #endif
        let mask = [CGEventType.keyDown, .keyUp, .leftMouseDown].reduce(CGEventMask(0)) { $0 | CGEventMask(1) << $1.rawValue }
        let callback: CGEventTapCallBack = { proxy, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let keys = Unmanaged<GhostKeys>.fromOpaque(info).takeUnretainedValue()
            let swallow = keys.handle(
                type, key: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags,
                repeating: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                target: pid_t(truncatingIfNeeded: event.getIntegerValueField(.eventTargetUnixProcessID)),
                event: event, before: { $0.forEach { $0.tapPostEvent(proxy) } })
            return swallow ? nil : Unmanaged.passUnretained(event)
        }
        guard
            let port = CGEvent.tapCreate(
                tap: .cgAnnotatedSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
                callback: callback, userInfo: Unmanaged.passUnretained(keys).toOpaque())
        else {
            draftLog.notice("ghost: no key tap, Tab stays with the app")
            return nil
        }
        CGEvent.tapEnable(tap: port, enable: false)
        // The run-loop thread owns the source. Only the serial control queue
        // subsequently enables or queries this immutable port.
        struct Tap: @unchecked Sendable { let port: CFMachPort }
        let installed = Tap(port: port)
        keys.bind(drive: { CGEvent.tapEnable(tap: installed.port, enable: $0) }, isEnabled: { CGEvent.tapIsEnabled(tap: installed.port) })
        let thread = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, installed.port, 0), .commonModes)
            withExtendedLifetime(keys) { CFRunLoopRun() }
        }
        thread.name = "Recall ghost keys"
        thread.qualityOfService = .userInteractive
        thread.start()
        return port
    }
}
