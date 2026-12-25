import AppKit
import ApplicationServices
import Carbon
import os

// Draft pipeline decisions. Counts and flags only, never prompt text. `log show --predicate 'subsystem == "nl.athren.recall"'`.
let draftLog = Logger(subsystem: "nl.athren.recall", category: "draft")

enum Session {
    static var locked: Bool { protected(CGSessionCopyCurrentDictionary() as? [String: Any]) }
    static var available: Bool {
        let display = CGMainDisplayID()
        return display != kCGNullDirectDisplay && CGDisplayIsAsleep(display) == 0 && !locked
    }
    static func protected(_ state: [String: Any]?) -> Bool {
        guard let state, state[kCGSessionOnConsoleKey as String] as? Bool == true,
            state[kCGSessionLoginDoneKey as String] as? Bool == true else { return true }
        return state["CGSSessionScreenIsLocked"] as? Bool == true
    }

    static func shouldRetry(wasSecure: Bool, locked: Bool, secure: Bool, trusted: @autoclosure () -> Bool) -> Bool {
        !locked && !secure && (wasSecure || trusted())
    }
}

// A wake notification can arrive before macOS marks this login session
// active. Keep the screen private until a fresh check succeeds. A second
// lock cancels the checks, and any later foreground change can retry.
@MainActor final class SessionWake {
    private let available: () -> Bool
    private let resume: () -> Void
    private var retry: Task<Void, Never>?
    private(set) var waiting = false

    init(available: @escaping () -> Bool = { Session.available }, resume: @escaping () -> Void) {
        self.available = available
        self.resume = resume
    }

    func suspend() {
        retry?.cancel()
        retry = nil
        waiting = true
    }

    func check() {
        guard waiting else { return }
        if available() {
            retry?.cancel()
            retry = nil
            waiting = false
            resume()
        } else if retry == nil {
            retry = Task { [weak self] in
                for delay in [120, 320, 750, 1500, 3000] {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                    guard let self, !Task.isCancelled, self.waiting else { return }
                    self.check()
                    if !self.waiting { return }
                }
                self?.retry = nil
            }
        }
    }
}

// Chrome Automation can read the foreground tab but cannot notify us when
// it changes. Use only elapsed time since any interaction, never its contents.
enum TabPolling {
    static let interval: TimeInterval = 0.1
    // Cover two timer firings with coalescing tolerance so a browser still
    // painting the previous tab on the first read gets a second chance.
    static let burst = 2 * interval * 1.12
    static func due(elapsed: Int64, idle: TimeInterval) -> Bool {
        guard idle <= 12 else { return false }
        return elapsed < 0 || elapsed >= (idle <= burst ? 80 : 340)
    }

    struct IdleTab {
        private var last: Int64?
        private var tab: String?
        private var reading = false

        mutating func begin(at now: Int64) -> Bool {
            guard !reading else { return false }
            if let last, now >= last, now - last < 340 { return false }
            last = now
            reading = true
            return true
        }

        mutating func changed(to id: String?) -> Bool {
            guard reading else { return false }
            reading = false
            defer { tab = id }
            return id != tab
        }
    }
}

// A terminal often emits no value changes. The system reports one elapsed time,
// never which key was pressed. Keep the 850 ms activity timer independent of
// the draft probe. Read an accessible draft at most every 260 ms during a burst,
// then confirm the settled text. A screen-only pane is read only after the pause.
struct TerminalCadence {
    static let interval: TimeInterval = 0.06
    // Ghostty caches AX text for 500 ms. Allow the last key to echo before that interval starts.
    static func draftDelay(bundle: String, keyAge: TimeInterval = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)) -> Int {
        guard bundle == "com.mitchellh.ghostty", keyAge >= 0, keyAge < 0.56 else { return 0 }
        return 560 - Int(keyAge * 1000)
    }
    // macOS Terminal also posts a value change for nearly every character.
    // Coalesce those notifications until the normal 55 ms pause. The timer
    // still samples long bursts, and a paste with no recent key stays quick.
    static func changeDelay(keyAge: TimeInterval) -> Int {
        guard keyAge >= 0, keyAge < 0.055 else { return 12 }
        return max(12, 55 - Int(keyAge * 1000))
    }
    private let bound: Int64
    private var sampled: Int64
    private var checked: Int64
    private var settled = true
    private let ghostty: Bool
    private var confirmation: TimeInterval?
    init(at time: Int64, bundle: String = "") {
        bound = time; sampled = time; checked = time
        ghostty = bundle == "com.mitchellh.ghostty"
    }
    private func nextConfirmation(after age: TimeInterval) -> TimeInterval? {
        if age < 0.235 { return 0.235 }
        if ghostty && age < 0.525 { return 0.525 }
        return age < 0.63 ? 0.63 : nil
    }
    mutating func awaitPause() { settled = false }
    mutating func due(at now: Int64, keyAge: TimeInterval, screen: Bool) -> Bool {
        guard (0...2.5).contains(keyAge), now >= bound else { return false }
        let key = now - Int64((keyAge * 1000).rounded())
        guard key > bound else { return false }
        if key <= sampled + 3 && settled {
            guard !screen, let next = confirmation, keyAge >= next else { return false }
            confirmation = nextConfirmation(after: keyAge)
            return true
        }
        let pause = keyAge >= (screen ? 0.15 : 0.055)
        guard pause || !screen && now - checked >= 260 && key > sampled + 3 else { return false }
        checked = now; sampled = key; settled = pause
        confirmation = screen ? nil : nextConfirmation(after: keyAge)
        return true
    }
}

// One search per prompt text and destination. An agent repaints its transcript under an unchanged prompt, and a read in
// the middle of a repaint can show an empty box, no box, or an earlier prompt further up. A change no key press explains
// is read again before it counts as a new draft or as the end of this one.
struct PromptGate {
    enum Seen: Equatable { case draft(Int), empty, unreadable }
    enum Step { case search, same, again, gone }
    static let recheck = 260
    // A terminal can show a key this long after it was pressed: Ghostty caches its text for 500 ms.
    static let echo: Int64 = 700
    private var accepted: Int?
    private var at: Int64 = 0
    private var odd: Seen?
    private var tries = 0

    // `key`: when a key was last pressed, on the same clock as `now`.
    mutating func read(_ seen: Seen, key: Int64, now: Int64) -> Step {
        if case .draft(let value) = seen, value == accepted { odd = nil; tries = 0; at = now; return .same }
        let expected = accepted == nil || odd == seen || seen != .unreadable && (key > at || now - key < Self.echo)
        if !expected, tries < 3 {
            odd = seen; tries += 1
            return .again
        }
        odd = nil; tries = 0
        // Frames that never settle are not a new draft.
        if expected, case .draft(let value) = seen { accepted = value; at = now; return .search }
        // The same words after an unreadable frame are the draft already searched; after an empty box, a new one.
        if seen == .empty { accepted = nil }
        return .gone
    }
}

// A site changes its address before it draws the page: for a moment the last mail, post or conversation stands under the
// next one's address. The same words under a new address in the same tab are not read yet.
struct Drawn {
    private var tab: String?, place = "", words = 0
    private var since: Int64?

    // What the address opens, or nil where the words cannot tell. Gmail's "#inbox/ID" and "#all/ID" are one mail.
    static func place(_ url: String, kind: String) -> String? {
        guard let link = URLComponents(string: url), let host = link.host else { return nil }
        if kind == "message" { return thread(url) ? link.path : nil }
        let part = link.fragment ?? ""
        if kind == "mail", let id = part.split(separator: "/").last, id.count >= 12 { return host + "/" + id }
        return host + link.path + "?" + (link.query ?? "") + (part.contains("/") ? "#" + part : "")
    }
    // LinkedIn's own address of a conversation. "new" is a message he has not sent yet.
    static func thread(_ url: String) -> Bool {
        guard url.contains("linkedin.com/messaging/thread/"), let id = URLComponents(string: url)?.path.split(separator: "/").last else { return false }
        return id != "thread" && id != "new"
    }

    // `patience`: how long the same words are taken for the last page. After that two addresses do show the same.
    mutating func behind(_ place: String?, tab: String?, words: Int, now: Int64, patience: Int64) -> Bool {
        guard let place else { return false }
        if tab == self.tab, place != self.place, words == self.words {
            let first = since ?? now
            since = first
            if now - first < patience { return true }
        }
        self.tab = tab; self.place = place; self.words = words; since = nil
        return false
    }
}

extension Target {
    // The window as it calls itself: a later look at it compares equal also when its title was not fit to keep.
    var windowKey: Int { window ?? entry.windowKey }
    var fit: Target {
        var t = self
        t.window = windowKey
        t.entry = SignInCode.fit(entry)
        return t
    }
}

// When a terminal that shows Accessibility no text (cmux, Warp) may be read from its picture again. A read that macOS never
// answers is over after eight seconds, and with the visit. After two slow ones without a usable prompt the next ones wait,
// longer each time: after hours macOS can take seconds for a picture (lab, 22 Dec), and a prompt read that late is of no use.
struct ScreenPace {
    static let limit: Int64 = 8000
    private var started: Int64?, turn = 0, next: Int64 = 0
    private(set) var misses = 0

    func reading(at now: Int64) -> Bool { started.map { now - $0 <= Self.limit } ?? false }
    func wait(at now: Int64) -> Int64 { max(0, next - now) }
    mutating func begin(at now: Int64) -> Int? {
        if let started, now - started > Self.limit { miss(at: now) }
        guard started == nil, now >= next else { return nil }
        turn += 1; started = now
        return turn
    }
    // False for a read that was given up in the meantime.
    mutating func end(_ turn: Int, used: Bool, at now: Int64) -> Bool {
        guard turn == self.turn, let started else { return false }
        // A quick refusal (another window over the prompt) costs nothing: the next key looks again.
        if used || now - started < 1000 { self.started = nil; misses = 0; next = 0 } else { miss(at: now) }
        return true
    }
    mutating func leave() { turn += 1; started = nil; misses = 0; next = 0 }
    private mutating func miss(at now: Int64) {
        started = nil; misses += 1
        next = misses < 2 ? now : now + min(20_000, 5000 << min(misses - 2, 2))
    }
}

// Wheel events, drag events and the count of keys during an active
// conversation can request refreshes. An entire burst earns one trailing
// read. There is no per-key listener or extra polling of unrelated apps.
struct ScrollCadence {
    static let minimum: Int64 = 82
    private var motion: Int64?
    private var read: Int64?
    private var keys: UInt32?
    private var drags: UInt32?

    mutating func moved(at now: Int64) { motion = now }
    mutating func input(at now: Int64, keys current: UInt32, drags count: UInt32) {
        if let keys, let drags, keys != current || drags != count { moved(at: now) }
        keys = current; drags = count
    }
    mutating func observeInput(at now: Int64) {
        input(at: now, keys: CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown),
              drags: CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDragged))
    }
    mutating func due(at now: Int64) -> Bool {
        // Set back, the clock would leave both in the future: the wheel would wait until it gets there.
        if let motion, motion > now { self.motion = now }
        if let read, read > now { self.read = nil }
        guard let motion, read.map({ now - $0 >= Self.minimum }) ?? true else { return false }
        let settled = now - motion >= 170
        guard settled || read.map({ motion > $0 }) ?? true else { return false }
        read = now
        if settled { self.motion = nil }
        return true
    }
}

@MainActor final class Watcher {
    private let memory: Memory
    private let queue = DispatchQueue(label: "nl.athren.recall.frontmost", qos: .utility)
    // A one-second visit can end while the next visible-text walk is
    // waiting on Accessibility. Keep just the two document checks separate.
    private let imageChecks = DispatchQueue(label: "nl.athren.recall.document", qos: .userInitiated)
    private var workspaceTokens = [NSObjectProtocol]()
    private var mouse: Any?
    private var timer: Timer?
    private var listener: AXObserver?
    private var current: Foreground?
    private var activePID: pid_t?
    private var spaceCheck: Task<Void, Never>?
    private var observing = true
    private let sessionAvailable: () -> Bool
    private lazy var wake = SessionWake(available: sessionAvailable) { [weak self] in
        guard let self else { return }
        self.resume?()
        if self.observing && !self.workspaceTokens.isEmpty { self.switchApp() }
    }
    private var session = 0
    private var sampleInFlight = false
    private var hovering = false
    private var nextHover: (() async -> Target?)?
    private var resample = false
    private var observedWindow: AXUIElement?
    private var terminalTitleChange: Task<Void, Never>?
    private var threadCheck: Task<Void, Never>?
    private var checkedTitle: (value: String, at: Int64)?
    private(set) var namedCodex: NamedCodexWindow?
    private var promptGate = PromptGate()
    private var draftTimer: Timer?
    private var terminalCadence = TerminalCadence(at: 0)
    private var screenOnly = false
    private var changedPending = false
    private var lastTextRead: Int64 = 0
    private var viewportChanged = false
    private var scroll = ScrollCadence()
    private var scrollRead: Task<Void, Never>?
    private var overlap = MessageOverlap()
    private var missedReads = 0
    private var missedKey: Int?
    private var drawn = Drawn()
    private var generation = 0
    private var previousPointer = CGPoint.zero
    private var pending: Task<Void, Never>?
    private var confirmed: (visit: Int, key: Int, textHash: Int, target: Target)?
    private var activeTrust = false
    private var retry: Timer?
    private var valueObserver: AXUIElement?
    private var lastModelWarm: ContinuousClock.Instant?
    // The watched field last seen empty, so a later draft there was written while Recall watched.
    private var seenEmpty: AXUIElement?
    // A terminal read from its window image (cmux, Warp): when it was last read, and whether a read is under way.
    private var screenRead: Int64 = 0
    private var screenPace = ScreenPace()
    private var screenRetry: Task<Void, Never>?
    private var starting: Task<Void, Never>?
    private var proposal: Task<Void, Never>?
    var propose: ((InputTarget, Bool) -> Void)?
    // The bound prompt field's text changed, or nil when it was left. True asks for a quick match.
    var edited: ((AXUIElement?) -> Bool)?
    // A labelled chat on screen has a line that was not stored yet.
    var heard: (() -> Void)?
    // The bound prompt field is empty: the draft was sent or cleared, not only left.
    var emptied: (() -> Void)?
    private var lastGlance: Int64 = 0
    private var idleTab = TabPolling.IdleTab()
    private var mouseOrigin: CGPoint?
    private(set) var trail = Trail()
    let destinations = DraftDestinations()
    var preferences: Preferences { didSet { if oldValue != preferences { reset(restart: !workspaceTokens.isEmpty) } } }
    var dictating = false { didSet { if dictating != oldValue { schedule() } } }
    var recorded: ((Entry) -> Void)?
    var trustChanged: ((Bool) -> Void)?
    // Why nothing he sees is kept, in one sentence, or nil once it is again.
    var saving: ((String?) -> Void)?
    // The store refuses (a full disk, a locked file): said once. No page is read in the meantime, and what it refused last is
    // offered again every five seconds, also when he is away or somewhere else by then.
    static let rest: Int64 = 5000
    private(set) var refusedAt: Int64?
    private var offer: Task<Void, Never>?
    private var dropped: Int?, misses = 0
    var pointerChanged: ((Target) -> Void)?
    var suspend: (() -> Void)?
    var resume: (() -> Void)?
    init(memory: Memory, preferences: Preferences, sessionAvailable: @escaping () -> Bool = { Session.available }) {
        self.memory = memory; self.preferences = preferences
        self.sessionAvailable = sessionAvailable
    }
    func start() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceTokens.append(
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                // Reading frontmostApplication later loses a short visit during a quick return.
                let running = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let app = Foreground(running)
                let time = Date().ms
                draftLog.notice("activated \(running?.localizedName ?? "?", privacy: .public) known \(app != nil)")
                Task { @MainActor in
                    guard let self else { return }
                    if self.wake.waiting { self.wake.check() }
                    else { self.switchApp(app, at: time) }
                }
            })
        workspaceTokens.append(
            center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.checkSpace() }
            })
        for n in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspaceTokens.append(
                center.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.unlock() }
                })
        }
        for n in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willSleepNotification] {
            workspaceTokens.append(
                center.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.lock() }
                })
        }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(lock), name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(unlock), name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        switchApp()
    }
    @objc func lock() {
        wake.suspend()
        reset(restart: observing)
        suspend?()
    }
    @objc func unlock() {
        if !wake.waiting && !sessionAvailable() { lock() }
        if wake.waiting { wake.check() } else { switchApp() }
    }
    func checkSession() { wake.check() }
    func reset(restart: Bool = true) {
        observing = restart
        lastModelWarm = nil
        Judge.releaseModel()
        ClaudeSession.shared.close()
        ReplyWriter.claude.close()
        ReplyAhead.claude.close()
        ReplyWriter.Codex.shared.close()
        invalidatePending()
        spaceCheck?.cancel()
        generation += 1
        trail.clear()
        Shots.discardPending()
        detach()
        if restart && !wake.waiting { switchApp() }
    }
    func addClip(_ entry: Entry, from focus: Target) {
        var clip = focus; clip.entry = entry; clip.type = .clip; clip.end = Date().ms
        trail.add(clip)
    }
    // `mark`: what was refused. A full disk or a locked file passes, so the same is offered again. Anything else can be the
    // item itself: it is dropped, and only three different ones in a row mean that the store takes nothing.
    private func refused(_ error: Error, _ mark: Int, again: @escaping () async -> Void) {
        let passing = error.localizedDescription.contains("disk is full") || error.localizedDescription.contains("is locked")
        if mark != dropped { misses += 1 }
        dropped = mark
        guard passing || misses >= 3 else { return draftLog.notice("one item not saved: \(error.localizedDescription, privacy: .public)") }
        let first = refusedAt == nil, epoch = session
        refusedAt = Date().ms
        offer?.cancel(); offer = nil
        if passing { offer = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(Self.rest)) } catch { return }
            // Behind what is under way, as any other visit.
            guard let self, epoch == self.session else { return }
            let previous = self.pending
            self.pending = Task { [weak self] in
                await previous?.value
                guard let self, epoch == self.session, self.refusedAt != nil, !self.preferences.paused else { return }
                await again()
            }
        } }
        guard first else { return }
        draftLog.notice("not saving: \(error.localizedDescription, privacy: .public)")
        saving?(Self.sentence(error.localizedDescription))
    }
    private func kept() {
        misses = 0; dropped = nil
        guard refusedAt != nil else { return }
        offer?.cancel(); offer = nil
        refusedAt = nil
        draftLog.notice("saving again")
        saving?(nil)
    }
    static func sentence(_ error: String) -> String {
        let why = error.contains("disk is full") ? "this Mac’s disk is full." : error.contains("is locked") ? "another program is using Recall’s history." : error
        return "Not saving what you see: " + why
    }
    private func invalidatePending() {
        scrollRead?.cancel(); scrollRead = nil
        scroll = ScrollCadence()
        overlap = MessageOverlap()
        destinations.clear()
        idleTab = .init()
        session += 1
        pending?.cancel()
        pending = nil
        confirmed = nil
        sampleInFlight = false
        hovering = false; nextHover = nil
    }
    func discard(_ entry: Entry) {
        invalidatePending()
        trail.remove(entry)
        Shots.remove(entry.id)
    }
    func recent(through cutoff: Int64) async -> [Target] {
        let epoch = session
        await pending?.value
        guard epoch == session, !preferences.paused else { return [] }
        return trail.recent.compactMap { target in
            guard target.start <= cutoff else { return nil }
            var value = target
            value.end = min(value.end, cutoff)
            return value
        }
    }
    func delivered(through cutoff: Int64) { trail.delivered(through: cutoff) }
    private func leave(at time: Int64) {
        scrollRead?.cancel(); scrollRead = nil
        scroll = ScrollCadence()
        overlap = MessageOverlap()
        let epoch = session
        guard let previous = pending else { trail.leave(time); confirmed = nil; return }
        pending = Task { [weak self] in
            await previous.value
            guard let self, epoch == self.session else { return }
            self.trail.leave(time)
            self.confirmed = nil
        }
    }
    private func detach() {
        idleTab = .init()
        resetThread()
        terminalTitleChange?.cancel(); terminalTitleChange = nil
        screenRetry?.cancel(); screenRetry = nil; screenPace.leave()
        starting?.cancel(); starting = nil
        retry?.invalidate(); retry = nil
        timer?.invalidate(); timer = nil
        draftTimer?.invalidate(); draftTimer = nil
        changedPending = false; screenOnly = false
        if let mouse { NSEvent.removeMonitor(mouse); self.mouse = nil }
        if let listener {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(listener), .commonModes)
            self.listener = nil
        }
        proposal?.cancel(); valueObserver = nil; seenEmpty = nil; _ = edited?(nil); ScreenText.forget()
        current = nil; activePID = nil; sampleInFlight = false; resample = false; observedWindow = nil
        hovering = false; nextHover = nil
        mouseOrigin = nil
    }
    #if RECALL_DESKTOP_TEST
        var testPIDs: Set<pid_t> = []
        var unavailableWindow: pid_t?
        private(set) var withheldWindows = 0
    #endif
    // A Space notification can precede the change of frontmost application.
    // Reconcile briefly after the transition instead of polling while idle.
    private func checkSpace() {
        spaceCheck?.cancel()
        spaceCheck = Task { [weak self] in
            for delay in [120, 300] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                self?.switchApp()
            }
        }
    }
    func switchApp() {
        guard observing, !wake.waiting else { return }
        switchApp(Foreground.current, at: Date().ms)
    }
    private func switchApp(_ app: Foreground?, at time: Int64) {
        guard observing, !wake.waiting else { return }
        // Secure typing elsewhere no longer pauses capture; only a locked screen does.
        let trusted = AXIsProcessTrusted(), locked = Session.locked
        if !trusted || locked { destinations.clear() }
        if trusted != activeTrust { trustChanged?(trusted) }
        transition(to: app, at: time, trusted: trusted, protected: locked)
        guard retry == nil, !locked, !trusted, observing, !preferences.paused,
            preferences.activity || preferences.assist
        else { return }
        // Resume the app and tab path once Accessibility is granted.
        let tick = Timer(timeInterval: 1.4, repeats: true) { [weak self] timer in
            guard Session.shouldRetry(wasSecure: false, locked: Session.locked, secure: false,
                                      trusted: AXIsProcessTrusted()) else { return }
            Task { @MainActor in
                guard let self, timer === self.retry else { return }
                self.switchApp()
            }
        }
        tick.tolerance = 0.3
        retry = tick
        RunLoop.main.add(tick, forMode: .common)
    }
    @discardableResult func transition(to app: Foreground?, at time: Int64, trusted: Bool, protected: Bool) -> Task<Void, Never>? {
        if let app, app.agent {
            draftLog.notice(
                "transition \(app.name, privacy: .public): observing \(self.observing) waking \(self.wake.waiting) protected \(protected) trusted \(trusted) same \(self.activePID == app.pid) observe \(app.canObserve(self.preferences)) front \(app.isFront)")
        }
        guard observing, !wake.waiting else { return nil }
        if !protected, trusted == activeTrust, let activePID, activePID == app?.pid {
            if current != nil { sample(.glance) }
            return nil
        }
        generation += 1
        leave(at: time)
        detach()
        activeTrust = trusted
        lastGlance = 0; lastTextRead = 0; viewportChanged = false; missedReads = 0
        guard !protected, !preferences.paused, preferences.activity || preferences.assist, let app else { return nil }
        #if RECALL_DESKTOP_TEST
            guard testPIDs.contains(app.pid) else { return nil }
        #endif
        if let visit = app.visit(at: time, prefs: preferences, trusted: trusted) {
            activePID = app.pid
            let stamp = session
            return Task { [weak self] in
                guard let self, stamp == session else { return }
                do {
                    if let entry = try await memory.remember(visit), stamp == session { kept(); recorded?(entry) }
                } catch { if stamp == session { refused(error, visit.hashValue) { [weak self] in await self?.keep(visit) } } }
            }
        }
        guard app.canObserve(preferences), trusted || app.chrome && preferences.activity else { return nil }
        guard app.isFront else { checkSpace(); return nil }
        activePID = app.pid
        if !trusted {
            current = app
            schedule()
            sample(.glance)
            return nil
        }
        observe(app)
        return nil
    }
    private func observe(_ app: Foreground) {
        current = app
        // The idle guard can skip every tick until the first Page Down.
        // Establish the two aggregate counters before that first gesture.
        if preferences.activity, preferences.visible_text, app.messaging || app.browser {
            scroll.observeInput(at: Date().ms)
        }
        if app.agent { draftLog.notice("watching \(app.name, privacy: .public): assist \(self.preferences.assist) agents \(self.preferences.agents)") }
        var asks = [() -> AXError]()
        if app.chrome && (preferences.assist || preferences.activity && preferences.visible_text) {
            // Chromium builds the web accessibility tree on demand.
            asks.append { AXUIElementSetAttributeValue(app.element, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) }
        }
        if app.agent && preferences.assist && AX.node(app.element, kAXFocusedUIElementAttribute) == nil {
            // Electron agents expose their editor only after an accessibility client asks. The Codex app
            // refuses AXManualAccessibility and builds its tree about 3 s after AXEnhancedUserInterface,
            // without a focus notification, so look again until the prompt appears or the visit ends.
            AXUIElementSetAttributeValue(app.element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(app.element, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            let visit = generation
            Task { [weak self] in
                for delay in [500, 1000, 1500, 2000, 3000] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    guard let self, self.generation == visit, self.valueObserver == nil else { return }
                    self.observeDraft()
                }
            }
        }
        var token: AXObserver?
        let callback: AXObserverCallback = { observer, sender, name, ctx in
            guard let ctx else { return }
            let owner = Unmanaged<Watcher>.fromOpaque(ctx).takeUnretainedValue()
            let key = name as String
            Task { @MainActor in
                guard let listener = owner.listener, CFEqual(listener, observer) else { return }
                switch key {
                case kAXFocusedUIElementChangedNotification:
                    owner.observeDraft()
                    if owner.current?.browser == true { owner.sample(.glance) }
                case kAXValueChangedNotification:
                    guard let bound = owner.valueObserver, CFEqual(bound, sender) else { return }
                    owner.scheduleProposal(quick: owner.edited?(sender) == true, notification: true)
                case kAXFocusedWindowChangedNotification, kAXWindowCreatedNotification:
                    owner.bindWindow(); owner.observeDraft(); owner.sample(.glance)
                case kAXTitleChangedNotification where owner.current?.terminal == true:
                    owner.checkTerminalTitle()
                case kAXTitleChangedNotification where owner.current?.agent == true:
                    owner.observeDraft(recheck: true); owner.sample(.glance)
                default: owner.observeDraft(); owner.sample(.glance)
                }
            }
        }
        if AXObserverCreate(app.pid, callback, &token) == .success, let token {
            listener = token
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(token), .commonModes)
            let element = app.element
            let context = Unmanaged.passUnretained(self).toOpaque()
            var changes = [kAXFocusedWindowChangedNotification, kAXWindowCreatedNotification]
            if app.browser || preferences.assist && (app.agent || app.terminal) { changes.append(kAXFocusedUIElementChangedNotification) }
            if app.browser { changes.append(kAXSelectedChildrenChangedNotification) }
            for change in changes { asks.append { AXObserverAddNotification(token, element, change as CFString, context) } }
        }
        let watched = generation
        starting = Self.insist(asks, here: { [weak self] in self?.generation == watched }) { [weak self] in
            // It answers now: what it had to say in the meantime was not heard.
            self?.bindWindow(); self?.observeDraft(); self?.sample(.glance)
        }
        bindWindow()
        observeDraft()
        guard preferences.activity else { if app.terminal && preferences.assist { schedule() }; return }
        if let location = CGEvent(source: nil)?.location { previousPointer = location }
        let visit = generation
        mouse = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .scrollWheel]) { [weak self] e in
            if e.type == .scrollWheel {
                if let self, self.generation == visit { self.viewportMoved() }
                return
            }
            let down = e.type == .leftMouseDown
            let p = e.cgEvent?.location ?? CGEvent(source: nil)?.location
            Task { @MainActor in
                guard let self, visit == self.generation, let p else { return }
                if app.messaging || app.mail || self.confirmed?.target.entry.kind == "message" {
                    if !down { self.viewportMoved() }
                    return
                }
                if down {
                    self.mouseOrigin = p; self.sample(.click, point: p)
                } else if self.preferences.snippets, let origin = self.mouseOrigin, hypot(origin.x - p.x, origin.y - p.y) > 7 {
                    self.sample(.selection)
                }
            }
        }
        schedule()
        sample(.glance)
    }
    // Coalesce a stream of title notifications without starving a real tab change.
    // Focus changes, clicks and browser switches stay immediate.
    private func checkTerminalTitle() {
        guard terminalTitleChange == nil else { return }
        terminalTitleChange = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(260)) } catch { return }
            guard let self else { return }
            self.terminalTitleChange = nil
            guard let app = self.current, app.terminal, app.isFront, !Session.locked else { return }
            let title = app.activityTitle(AX.string(self.observedWindow, kAXTitleAttribute))
            if self.confirmed?.visit == self.generation, self.confirmed?.target.entry.title == title { return }
            self.observeDraft()
            self.sample(.glance)
        }
    }
    // An app that is still starting, or hangs, answers late. What it did not take is asked again during this visit.
    static func insist(_ asks: [() -> AXError], delays: [Int] = [500, 1000, 2000, 4000], here: @escaping () -> Bool, late: @escaping () -> Void) -> Task<Void, Never>? {
        let settled: [AXError] = [.success, .notificationAlreadyRegistered, .notificationUnsupported, .attributeUnsupported]
        // The first question without an answer ends the round: each one after it would hold Doug and right Option as long.
        func round(_ asks: [() -> AXError]) -> [() -> AXError] {
            var left = [() -> AXError]()
            for (i, ask) in asks.enumerated() {
                let answer = ask()
                if settled.contains(answer) { continue }
                left.append(ask)
                if answer == .cannotComplete { return left + asks[(i + 1)...] }
            }
            return left
        }
        var open = round(asks)
        guard !open.isEmpty else { return nil }
        return Task { @MainActor in
            for delay in delays {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard here() else { return }
                let before = open.count
                open = round(open)
                if open.count < before { late() }
                if open.isEmpty { return }
            }
        }
    }
    private func bindWindow() {
        guard let listener, let current else { return }
        var next = AX.node(current.element, kAXFocusedWindowAttribute)
        #if RECALL_DESKTOP_TEST
            if unavailableWindow == current.pid, next != nil {
                next = nil
                withheldWindows += 1
            }
        #endif
        if next == nil && observedWindow == nil { return }
        if let old = observedWindow {
            if let next, CFEqual(next, old) { return }
            AXObserverRemoveNotification(listener, old, kAXTitleChangedNotification as CFString)
        }
        resetThread()
        terminalCadence = TerminalCadence(at: Date().ms, bundle: current.bundle)
        screenOnly = false
        observedWindow = next
        if let next {
            AXObserverAddNotification(listener, next, kAXTitleChangedNotification as CFString, Unmanaged.passUnretained(self).toOpaque())
            if current.terminal, preferences.assist { AX.prepareFolder(next) }
        }
    }

    private func resetThread() {
        threadCheck?.cancel(); threadCheck = nil
        checkedTitle = nil; namedCodex = nil; promptGate = PromptGate()
    }

    // Ghostty and cmux can show only a named thread and folder. This is
    // supporting evidence for a review, never a license to paste into a shell.
    private func terminalEligible(_ app: Foreground) -> Bool {
        // A terminal can expose its editor before the focused window is
        // available, with no second window notification. Rebind on the next
        // normal draft check. Never infer a window from the title or text.
        if observedWindow == nil { bindWindow() }
        guard let window = observedWindow else { return false }
        let silences = AX.silences, label = app.activityTitle(AX.string(window, kAXTitleAttribute))
        guard AX.silences == silences else { return false }
        if checkedTitle?.value != label && checkedTitle != nil { resetThread() }
        if InputTarget.terminalClient(label) || AX.agentScreen(AX.node(app.element, kAXFocusedUIElementAttribute)) { return true }
        guard preferences.agents,
            ["com.mitchellh.ghostty", "com.cmuxterm.app", "com.apple.Terminal", "com.googlecode.iterm2"].contains(app.bundle),
            label.contains(" | ")
        else { return false }
        let now = Date().ms
        if namedCodex?.matches(app, window, label, now: now) == true { return true }
        if let checkedTitle, (0..<30_000).contains(now - checkedTitle.at) { return false }
        checkedTitle = (label, now); namedCodex = nil
        threadCheck?.cancel()
        threadCheck = Task { [weak self, memory] in
            let verified: Bool? = try? await memory.read("namedCodex", ["home": Memory.home.path, "label": label])
            guard verified == true, !Task.isCancelled, let self, self.current == app, app.isFront,
                !Session.locked, !IsSecureEventInputEnabled(), AXIsProcessTrusted(), let selected = self.observedWindow,
                CFEqual(window, selected), label == app.activityTitle(AX.string(selected, kAXTitleAttribute))
            else { return }
            self.namedCodex = NamedCodexWindow(app: app, window: window, title: label, at: now)
            self.observeDraft()
        }
        return false
    }
    private func readScreen(_ app: Foreground, then: @escaping () -> Void) {
        let now = Date().ms, visit = generation
        guard let turn = screenPace.begin(at: now) else {
            // Too soon after slow reads: this draft is looked at once when the wait is over.
            guard !screenPace.reading(at: now), screenRetry == nil else { return }
            let wait = screenPace.wait(at: now)
            screenRetry = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(wait)) } catch { return }
                guard let self, self.generation == visit else { return }
                self.screenRetry = nil
                self.observeDraft()
            }
            return
        }
        screenRead = now
        Task { [weak self] in
            let fresh = await ScreenText.refresh(app.pid)
            guard let self else { return }
            // A read that took longer than a prompt stays fresh has nothing to say.
            let used = fresh && ScreenText.tail(for: AX.node(app.element, kAXFocusedUIElementAttribute)) != nil
            guard self.screenPace.end(turn, used: used, at: Date().ms), fresh,
                self.generation == visit, self.current == app, app.isFront, !Session.locked else { return }
            if used { then() } else if self.screenPace.misses == 1 { self.observeDraft() }
        }
    }
    private func observeDraft(recheck: Bool = false) { AX.hurried { observeDraftNow(recheck: recheck) } }
    private func observeDraftNow(recheck: Bool) {
        guard preferences.assist, !preferences.paused, !Session.locked, !IsSecureEventInputEnabled(), let app = current, app.isFront,
            app.browser || app.agent || app.terminal
        else {
            if let app = current, app.agent {
                draftLog.notice(
                    "observe \(app.name, privacy: .public) stopped: assist \(self.preferences.assist) paused \(self.preferences.paused) locked \(Session.locked) secure \(IsSecureEventInputEnabled()) front \(app.isFront)")
            }
            return
        }
        // A terminal that shows Accessibility no text: read its window image first, then look again.
        // An app that does not answer is left alone until the next key or change. Each further question would wait as long.
        let silences = AX.silences
        if app.terminal, let field = AX.node(app.element, kAXFocusedUIElementAttribute) {
            screenOnly = ScreenText.needed(field)
            if screenOnly, ScreenText.tail(for: field) == nil {
                if Date().ms - screenRead > 1500 { readScreen(app) { [weak self] in self?.observeDraft() } }
                return
            }
        }
        if app.terminal, AX.silences != silences { return }
        let eligible = !app.terminal || terminalEligible(app)
        if app.terminal, AX.silences != silences { return }
        let focused = eligible ? AX.node(app.element, kAXFocusedUIElementAttribute) : nil
        if !eligible {
            // Why a terminal is not treated as a prompt (flags only, never text).
            let field = AX.node(app.element, kAXFocusedUIElementAttribute)
            draftLog.notice(
                "observe \(app.name, privacy: .public): not a prompt, window \(self.observedWindow != nil) box \(AX.agentScreen(field)) own text \(field.flatMap(AX.accessibleTail) != nil) image \(ScreenText.needed(field))")
        }
        if let old = valueObserver, let focused, CFEqual(old, focused) {
            if recheck { destinations.remove(old); scheduleProposal(changed: false) }
            return
        }
        proposal?.cancel(); changedPending = false
        if let old = valueObserver, let listener { AXObserverRemoveNotification(listener, old, kAXValueChangedNotification as CFString) }
        valueObserver = nil; _ = edited?(nil)
        promptGate = PromptGate()
        guard let input = focused,
            !AX.secure(input),
            ["AXTextArea", "AXTextField"].contains(AX.string(input, kAXRoleAttribute))
                || !app.terminal && AX.value(input, "AXEditable") as? Bool == true
        else {
            draftLog.notice("observe \(app.name, privacy: .public): no prompt field, focused \(AX.string(focused, kAXRoleAttribute), privacy: .public)")
            return
        }
        draftLog.notice("observe \(app.name, privacy: .public): bound \(AX.string(input, kAXRoleAttribute), privacy: .public)")
        valueObserver = input
        prewarmModel(app)
        // Dictation can land before the delayed focus probe. Remember only
        // whether this particular field was empty when observation began.
        if !app.terminal {
            seenEmpty = AX.value(input, kAXNumberOfCharactersAttribute) as? Int == 0 ? input : nil
        }
        if let listener {
            AXObserverAddNotification(listener, input, kAXValueChangedNotification as CFString, Unmanaged.passUnretained(self).toOpaque())
        }
        // A dictation tool may paste before the observer binds. Focus alone can only offer review.
        scheduleProposal(changed: false)
    }
    // Load on a newly bound agent editor, or when typing resumes after a
    // break. This never passes the contents of the field to the model.
    private func prewarmModel(_ app: Foreground) {
        guard lastModelWarm.map({ $0.duration(to: .now) >= .seconds(15) }) ?? true,
              app.agent || app.terminal || app.browser && confirmed?.target.agent == true,
              Bundle.main.bundleIdentifier == "nl.athren.recall", !preferences.paused, Session.available,
              !IsSecureEventInputEnabled(), app.isFront else { return }
        lastModelWarm = .now
        Judge.warm(onlyIfCold: true)
    }

    private func scheduleProposal(changed: Bool = true, quick: Bool = false, notification: Bool = false) {
        guard preferences.assist, let app = current, let valueObserver, changed || !changedPending else { return }
        let age = changed ? CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) : .infinity
        if age < 1 { prewarmModel(app) }
        proposal?.cancel()
        changedPending = changed
        if changed { destinations.remove(valueObserver) }
        proposal = Task {
            // A draft that points at the screen matches within a frame or two, so its ghost keeps up with typing.
            let terminalDelay = notification ? TerminalCadence.changeDelay(keyAge: age) : 12
            let delay = changed ? (app.terminal ? terminalDelay : quick ? 20 : 110) : (app.terminal ? 75 : 320)
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            changedPending = false
            guard app.isFront, !dictating, !preferences.paused, !Session.locked, !IsSecureEventInputEnabled() else {
                _ = edited?(nil); return
            }
            // What this terminal read means, and one more read after a doubtful frame.
            @MainActor func step(_ seen: PromptGate.Seen) -> PromptGate.Step {
                let now = Date().ms, keyAge = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
                let next = promptGate.read(seen, key: now - Int64(min(keyAge, 1e9) * 1000), now: now)
                if next == .again {
                    Task { [weak self, visit = generation] in
                        try? await Task.sleep(for: .milliseconds(PromptGate.recheck))
                        guard let self, self.generation == visit else { return }
                        self.scheduleProposal(changed: changed)
                    }
                }
                return next
            }
            let silences = AX.silences, start = app.terminal ? AX.hurried { AX.agentLine(valueObserver, voiceStart: true) } : nil
            if app.terminal, AX.silences != silences { return }
            if app.terminal ? start == "" || start == "Ask Codex to do anything" : AX.value(valueObserver, kAXNumberOfCharactersAttribute) as? Int == 0 {
                if app.terminal, step(.empty) == .again { return }
                seenEmpty = valueObserver
                emptied?()
                _ = edited?(nil)
            }
            if preferences.canRoute, DraftDestination.supported(app.bundle) || app.terminal && start != nil,
                !changed || app.terminal || AX.value(valueObserver, kAXNumberOfCharactersAttribute) as? Int == 0,
                let draft = AX.hurried({ InputTarget(prefs: preferences, enhance: false, automatic: true, dictation: true) }),
                let title = draft.routeTitle, let element = draft.field, CFEqual(valueObserver, element)
            {
                let epoch = session
                let source = Entry(kind: "focus", app: app.name, title: title, project: draft.project, source: "screen")
                if let clean: Entry = try? await memory.read("permitted", ["event": try source.object()], as: Entry?.self),
                    !Task.isCancelled, epoch == session, preferences.canRoute, app.isFront, !Session.locked, AXIsProcessTrusted(),
                    !clean.title.isEmpty, clean.title == title {
                    destinations.remember(draft, title: clean.title)
                }
                return
            }
            guard let field = AX.hurried({ InputTarget(prefs: preferences, enhance: true, automatic: true, named: namedCodex) }), let element = field.field,
                CFEqual(element, valueObserver)
            else {
                draftLog.notice("proposal \(app.name, privacy: .public): not a usable agent prompt")
                if app.terminal, start != "", step(.unreadable) == .again { return }
                _ = edited?(nil)
                return
            }
            field.witnessed = seenEmpty.map { CFEqual($0, element) } ?? false
            if app.terminal {
                var fingerprint = Hasher()
                fingerprint.combine(field.prompt)
                fingerprint.combine(field.pane)
                switch step(.draft(fingerprint.finalize())) {
                case .search: break
                case .gone: _ = edited?(nil); return
                case .same, .again: return
                }
            }
            draftLog.notice("proposal \(app.name, privacy: .public): \(field.diagnostics, privacy: .public) seen \(field.witnessed)")
            propose?(field, changed)
        }
    }

    private func probeDraft() { AX.hurried { probeDraftNow() } }
    private func probeDraftNow() {
        let age = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        guard !screenPace.reading(at: Date().ms), terminalCadence.due(at: Date().ms, keyAge: age, screen: screenOnly),
              let app = current, app.terminal, app.isFront, !dictating, preferences.assist, !preferences.paused,
              !Session.locked, !IsSecureEventInputEnabled(), AXIsProcessTrusted() else { return }
        let silences = AX.silences, field = AX.node(app.element, kAXFocusedUIElementAttribute)
        guard AX.silences == silences else { return }
        guard !AX.secure(field) else { _ = edited?(nil); return }
        screenOnly = ScreenText.needed(field)
        if screenOnly {
            // A pane can switch from text to image fallback during a burst.
            guard age >= 0.15 else { terminalCadence.awaitPause(); return }
            let started = Date().ms
            readScreen(app) { [weak self] in
                guard let self, CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) >= Double(Date().ms - started) / 1000 else { return }
                self.observeDraft()
                self.scheduleProposal()
            }
        } else {
            if field == nil || valueObserver == nil || !CFEqual(field, valueObserver) { observeDraft() }
            scheduleProposal()
        }
    }

    private func schedule() {
        timer?.invalidate()
        draftTimer?.invalidate(); draftTimer = nil
        guard let app = current, preferences.activity || app.terminal && preferences.assist else { return }
        if activeTrust && app.terminal && preferences.assist && !dictating {
            terminalCadence = TerminalCadence(at: Date().ms, bundle: app.bundle)
            let draft = Timer(timeInterval: TerminalCadence.interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.probeDraft() }
            }
            draft.tolerance = 0.006
            draftTimer = draft
            RunLoop.main.add(draft, forMode: .common)
        }
        let rate: TimeInterval
        if !activeTrust && app.chrome { rate = TabPolling.interval }
        else { rate = dictating ? 0.115 : app.browser || (app.messaging && preferences.visible_text) ? 0.18 : 0.85 }
        let tick = Timer(timeInterval: rate, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
        tick.tolerance = rate * 0.12
        timer = tick
        RunLoop.main.add(tick, forMode: .common)
    }
    private func viewportMoved() {
        viewportChanged = true
        if preferences.visible_text, preferences.activity, !preferences.paused,
            current?.messaging == true || confirmed?.target.entry.kind == "message" {
            scroll.moved(at: Date().ms)
            // Read after the next display update. Keep one pending wakeup
            // even when a trackpad generates hundreds of events per second.
            guard activeTrust, scrollRead == nil else { return }
            let delay = max(28, ScrollCadence.minimum - max(0, Date().ms - lastTextRead))
            let epoch = session, visit = generation
            scrollRead = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, epoch == self.session, visit == self.generation else { return }
                self.scrollRead = nil
                guard self.preferences.visible_text, self.preferences.activity, !self.preferences.paused,
                      self.current?.messaging == true || self.confirmed?.target.entry.kind == "message",
                      self.scroll.due(at: Date().ms) else { return }
                self.sample(.glance, viewport: true)
            }
        }
    }

    private func tick() {
        let now = Date().ms
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .init(rawValue: UInt32.max)!)
        let probe = idle > 12 && !dictating && current?.chrome == true
        if probe {
            guard preferences.activity, !preferences.paused, !sampleInFlight, idleTab.begin(at: now) else { return }
        } else {
            idleTab = .init()
            if !activeTrust && !TabPolling.due(elapsed: now - lastGlance, idle: dictating ? min(idle, 1) : idle) { return }
        }
        guard !Session.locked, AXIsProcessTrusted() == activeTrust, let app = current, app.isFront else {
            idleTab = .init(); switchApp(); return
        }
        if probe { checkSelectedTab(app); return }
        if idle > 12 && !dictating { return }
        if !activeTrust {
            if app.chrome { sample(.glance) }
            return
        }
        guard preferences.activity else { return }
        let chat = app.messaging || confirmed?.target.entry.kind == "message"
        if chat && preferences.visible_text {
            scroll.observeInput(at: now)
        }
        let refresh = chat && preferences.visible_text && scroll.due(at: now)
        if refresh || now < lastGlance || now - lastGlance >= (app.browser ? 145 : 1600) { sample(.glance, viewport: refresh) }
        guard !chat, !app.mail, let point = CGEvent(source: nil)?.location else { return }
        let travel = hypot(previousPointer.x - point.x, previousPointer.y - point.y)
        if travel >= 5 || dictating && !app.agent {
            previousPointer = point
            sample(.hover, point: point)
        } else {
            // Behind any queued sample, so a rest never lengthens an older target.
            let epoch = session, visit = generation, previous = pending
            pending = Task { [weak self] in
                await previous?.value
                guard let self, epoch == self.session, visit == self.generation else { return }
                self.trail.rest(now)
            }
        }
    }

    private func checkSelectedTab(_ app: Foreground) {
        let visit = generation, epoch = session, prefs = preferences, started = lastGlance
        queue.async { [weak self] in
            let id = ChromeTab.selectedID(app, prefs: prefs)
            Task { @MainActor [weak self] in
                guard let self, self.generation == visit, self.session == epoch else { return }
                guard self.lastGlance == started else { self.idleTab = .init(); return }
                let changed = self.idleTab.changed(to: id)
                guard app.isFront,
                    self.preferences.activity, !self.preferences.paused, Session.available
                else { return }
                guard self.activeTrust == AXIsProcessTrusted() else { self.switchApp(); return }
                if changed {
                    if id == nil { self.leave(at: Date().ms) }
                    else { self.sample(.glance) }
                } else if id != nil, let seen = self.confirmed, seen.visit == visit {
                    self.trail.stillViewing(seen.target, at: Date().ms)
                }
            }
        }
    }

    private func sample(_ type: Attention, point: CGPoint? = nil, viewport: Bool = false) {
        guard let app = current, app.isFront, !preferences.paused, preferences.activity else { return }
        let tabsOnly = !activeTrust
        guard !tabsOnly || type == .glance && app.chrome else { return }
        if type == .glance {
            if sampleInFlight {
                resample = true
                if viewport { lastTextRead = 0; viewportChanged = true }
                return
            }
            lastGlance = Date().ms
            sampleInFlight = true
        }
        let p = preferences, queue = queue
        let current = confirmed?.visit == generation ? confirmed : nil
        // A clock set back does not stop the reading until it catches up.
        let elapsed = lastGlance < lastTextRead ? .max : lastGlance - lastTextRead
        let refreshText =
            type == .glance && p.visible_text
            && (viewport || current == nil
                // A page still loading when he arrived: look again before a short visit is over.
                || elapsed >= 700 && current.map { $0.target.entry.text.isEmpty && lastGlance - $0.target.start < 3000 } == true
                || elapsed >= 1250
                    && (viewportChanged || current?.target.entry.personal == true
                        || current?.target.entry.text.isEmpty == true && elapsed >= 1900 || elapsed >= 6500))
        if refreshText { lastTextRead = lastGlance; viewportChanged = false }
        let previous = refreshText ? nil : current?.key
        enqueue(type) {
            await withCheckedContinuation { result in
                queue.async {
                    let target = tabsOnly ? ChromeTab.glance(app, prefs: p)
                        : AX.sample(app: app, prefs: p, at: point, type: type, previous: previous)
                    result.resume(returning: target)
                }
            }
        }
    }
    // Read the foreground immediately. Only order persistence, including the boundary
    // between visits, so a slow write cannot erase the last tab before a prompt.
    func enqueue(_ type: Attention, read: @escaping () async -> Target?) {
        if let refusedAt, (0..<Self.rest).contains(Date().ms - refusedAt) {
            if type == .glance { sampleInFlight = false }
            return
        }
        // One read under the pointer at a time, then the newest place: on a slow page they would keep the next page waiting.
        if type == .hover {
            if hovering { nextHover = read; return }
            hovering = true
        }
        let previous = pending, epoch = session, visit = generation
        pending = Task { [weak self] in
            guard self?.session == epoch else { return }
            let target = await read()
            if type == .hover, let self, self.generation == visit, self.session == epoch {
                self.hovering = false
                if let next = self.nextHover { self.nextHover = nil; self.enqueue(.hover, read: next) }
            }
            if type == .glance, let self, self.generation == visit, self.session == epoch {
                self.sampleInFlight = false
                if self.resample { self.resample = false; self.sample(.glance) }
            }
            await previous?.value
            guard let self, epoch == self.session, !self.preferences.paused else { return }
            guard let target else {
                if type == .glance, visit == self.generation {
                    self.trail.leave(Date().ms)
                    self.confirmed = nil
                }
                return
            }
            if type == .hover && visit != self.generation { return }
            await self.accept(target, visit: visit)
        }
    }
    private func acceptMessages(_ target: Target, visit: Int) async throws {
        let epoch = session, item = target.entry, key = target.windowKey
        let same = confirmed?.visit == visit && confirmed?.key == key && confirmed?.target.tabID == target.tabID
        if missedKey != key { missedKey = key; missedReads = 0 }
        var failed = target.viewport?.rows.isEmpty == true
        if !failed, let rows = target.viewport?.rows {
            // The last conversation is still drawn, or LinkedIn is still on its way to a conversation's own address.
            failed = drawn.behind(Drawn.place(item.url, kind: item.kind), tab: target.tabID, words: rows.hashValue, now: target.start, patience: .max)
                || target.viewport?.chat != nil && !Drawn.thread(item.url) && (missedReads < 3 || item.url.contains("/thread/new"))
        }
        let view = failed ? nil : target.viewport
        func currentView() -> Bool {
            guard visit == generation, epoch == session, preferences.activity, !preferences.paused,
                  let active = current, active.pid == target.pid, active.isFront, active.allowed(preferences),
                  Session.available else { return false }
            return view == nil || preferences.visible_text && activeTrust && AXIsProcessTrusted() && !IsSecureEventInputEnabled()
        }
        guard currentView() else { return }
        if !same { overlap = MessageOverlap(); trail.leave(target.start) }
        // A chat still being drawn can answer too late. A short visit has no time for the usual next read.
        if failed || view?.partial == true {
            let again = missedReads < 3
            if again { missedReads += 1; viewportMoved() }
            draftLog.notice("chat \(item.app, privacy: .public): \(failed ? "nothing read" : "a row not read", privacy: .public), again \(self.missedReads)")
            // No empty item for a conversation that the next read has.
            if failed && again { return }
        } else if view != nil { missedReads = 0 }
        var next = overlap
        let last: Entry?
        if let view {
            var rows = next.additions(view).map { view.rows[$0] }
            guard !rows.isEmpty else { return }
            // A chat whose bubbles name it is one item: every visible line, in order, who said it and when.
            var event = item
            let chat = view.chat.map { (chat: $0, lines: view.rows) } ?? ChatBubble.conversation(view.rows)
            if let chat { event.title = chat.chat; rows = chat.lines }
            let saved: [Entry] = try await memory.read("passages", [
                "event": try event.object(), "rows": rows, "partial": view.partial, "conversation": chat != nil,
            ])
            guard currentView() else { return }
            if !saved.isEmpty { kept() }
            for entry in saved { recorded?(entry) }
            if chat != nil, !saved.isEmpty { heard?() }
            // Counts only, never words. A labelled chat is one item, however many lines it shows.
            draftLog.notice(
                "chat \(item.app, privacy: .public): \(rows.count) lines on screen, \(saved.isEmpty ? "nothing new" : chat == nil ? "\(saved.count) items added" : "item updated", privacy: .public), row not read \(view.partial)")
            last = saved.last
        } else {
            guard !same else { return }
            var message = item
            message.text = ""
            message.project = ""
            last = try await memory.remember(message)
            if last != nil { kept() }
            if let last, currentView() { recorded?(last) }
        }
        guard currentView() else { return }
        overlap = next
        if var stored = last {
            // Message retrieval goes through the encrypted, permission-checked
            // index only. Don't feed a private viewport into pointing or clips.
            stored.text = ""
            var metadata = target
            metadata.entry = stored; metadata.viewport = nil
            confirmed = (visit, key, 0, metadata)
        }
    }

    // One he has left since the store refused it: only its row is still missing.
    private func keep(_ entry: Entry) async {
        let epoch = session
        do {
            if let entry = try await memory.remember(entry, late: true), epoch == session { kept(); recorded?(entry) }
        } catch { if epoch == session { refused(error, entry.hashValue) { [weak self] in await self?.keep(entry) } } }
    }
    private func accept(_ given: Target, visit: Int) async {
        let epoch = session, before = confirmed
        // As it goes to the store: joined, and without a sign-in code whose words stood in the view before.
        var ready: Entry?
        do {
            var target = given.fit
            let key = target.windowKey
            if target.type == .glance, let c = confirmed, visit == c.visit, key == c.key, c.target.tabID == target.tabID {
                target.entry = SignInCode.fit(target.entry, after: c.target.entry.text)
            }
            let item = target.entry
            if target.type == .glance, item.kind == "message" {
                try await acceptMessages(target, visit: visit)
                return
            }
            if target.type == .glance { overlap = MessageOverlap() }
            // Not stored: the page he left already has these words, and the next glance has the new ones.
            if target.type == .glance, ["mail", "page", "post"].contains(item.kind), item.text.count >= 40,
                drawn.behind(Drawn.place(item.url, kind: item.kind), tab: target.tabID, words: item.text.hashValue, now: target.start,
                             patience: item.kind == "mail" ? 10_000 : 3000) {
                draftLog.notice("\(item.kind, privacy: .public) from \(item.app, privacy: .public) not drawn yet")
                return
            }
            if target.type == .glance {
                if let confirmed, visit == confirmed.visit, key == confirmed.key, confirmed.target.tabID == target.tabID,
                    item.text.isEmpty || item.text.hashValue == confirmed.textHash
                {
                    var same = confirmed.target
                    same.start = target.start; same.end = target.end; trail.add(same)
                    return
                }
            }
            guard let safe: Entry = try await memory.read("permitted", ["event": try item.object()], as: Entry?.self),
                epoch == session, !preferences.paused
            else {
                if target.type == .glance, epoch == session { trail.leave(target.start); confirmed = nil }
                return
            }
            target.entry = safe
            // A page first read before its text or title had loaded: the next read within 2 s of
            // arriving is the same visit, so it replaces that record instead of starting another.
            let loading = target.type != .glance ? nil : confirmed.flatMap { c in
                visit == c.visit && c.target.tabID == target.tabID && target.start - c.target.start < 2000
                    && (key == c.key || !item.url.isEmpty && item.url == c.target.entry.url) ? c.target : nil
            }
            // The same page read again: scrolled, or further than the last time. The store keeps both where neither has
            // the other (replace_visit).
            var earlier = loading?.entry.id, longer: Target?
            if target.type == .glance, ["mail", "page", "post"].contains(item.kind), let c = confirmed, visit == c.visit, key == c.key, c.target.tabID == target.tabID {
                switch PageText.together(c.target.entry.text, safe.text, join: item.kind == "mail") {
                case .same:
                    confirmed?.textHash = item.text.hashValue
                    var same = c.target
                    same.start = target.start; same.end = target.end; trail.add(same)
                    return
                case .one(let text):
                    // Words about a code and the code can come into view one after the other.
                    target.entry.text = text
                    if text != safe.text { target.entry = SignInCode.fit(target.entry) }
                    earlier = c.target.entry.id; longer = c.target
                case .apart: break
                }
            }
            if target.type == .glance {
                if loading == nil { trail.leave(target.start) }
                confirmed = nil
            }
            if target.type != .hover {
                ready = target.entry
                guard let entry = try await memory.remember(target.entry, replacing: earlier, late: refusedAt != nil), epoch == session, !preferences.paused
                else { return }
                kept()
                target.entry = entry
                if let loading { target.start = loading.start }
                draftLog.notice("recorded \(entry.kind, privacy: .public) from \(entry.app, privacy: .public)")
                if target.type == .glance {
                    confirmed = (visit, key, item.text.hashValue, target)
                    if let old = (loading ?? longer)?.entry { Shots.carry(old, to: entry) }
                    if let app = current, app.pid == target.pid, visit == generation,
                        preferences.referenceImages, activeTrust, !entry.personal, !target.foreign, !target.agent, !app.terminal {
                        let tab = target.tabID, checks = imageChecks, prefs = preferences
                        Shots.capture(entry, seen: safe.text, pid: target.pid, browser: app.browser, tab: tab) { [weak self] in
                            guard let self, self.generation == visit, self.session == epoch, self.preferences.referenceImages else { return .gone("he left") }
                            guard self.confirmed?.target.entry.id == entry.id else { return .gone("a newer read of this page took over") }
                            let page: Shots.Page = await withCheckedContinuation { result in
                                checks.async {
                                    var why = ""
                                    let area = AX.captureArea(item, app: app, prefs: prefs, tabID: tab) { why = $0 }
                                    result.resume(returning: area.map { Shots.Page.at($0) } ?? .missing(why))
                                }
                            }
                            guard self.session == epoch, self.generation == visit,
                                self.confirmed?.target.entry.id == entry.id, self.preferences.referenceImages,
                                app.allowed(self.preferences) else { return .gone("he left") }
                            return page
                        }
                    }
                }
                recorded?(entry)
            } else if visit != generation {
                return
            }
            // The store may have put this read in the earlier one's place: what he looked at then is this one now.
            if let old = loading ?? longer { trail.refill(old, with: target) } else { trail.add(target) }
            if visit == generation && dictating && target.type != .glance { pointerChanged?(target) }
        } catch {
            guard epoch == session else { return }
            let mark = given.viewport?.rows.hashValue ?? (given.entry.title + given.entry.url + given.entry.text).hashValue
            // As it was, so that the next try finds the page it goes on from.
            if visit == generation { confirmed = before }
            refused(error, mark) { [weak self] in
                guard let self else { return }
                if visit == self.generation { await self.accept(given, visit: visit) } else if let ready { await self.keep(ready) }
            }
            // Dropped: he can still point at it, and it is not read again and again.
            if refusedAt == nil, visit == generation, given.type == .glance, given.entry.kind != "message", var target = ready.map({ e in var t = given.fit; t.entry = e; return t }) {
                target.entry.id = 0
                confirmed = (visit, given.fit.windowKey, given.fit.entry.text.hashValue, target)
                trail.add(target)
            }
        }
    }
    func captureClip(_ focus: Target) async throws -> VisualClip {
        let visit = generation, epoch = session, checks = imageChecks, prefs = preferences
        return try await VisualClip.capture(rect: focus.rect, pid: focus.pid) { [weak self] in
            guard let self, let app = self.current, app.pid == focus.pid, app.isFront, app.allowed(self.preferences),
                  self.generation == visit, self.session == epoch, self.preferences.visuals, self.preferences.activity,
                  !self.preferences.paused, Session.available, !IsSecureEventInputEnabled() else { return false }
            let area = await withCheckedContinuation { result in
                checks.async { result.resume(returning: AX.captureArea(focus.entry, app: app, prefs: prefs, tabID: focus.tabID)) }
            }
            return self.generation == visit && self.session == epoch && self.preferences.visuals &&
                self.preferences.activity && !self.preferences.paused && app.isFront && Session.available &&
                !IsSecureEventInputEnabled() && area?.contains(focus.rect) == true
        }
    }

    func focusTarget(type: Attention = .hover) async -> Target? {
        guard let app = Foreground.current, let point = CGEvent(source: nil)?.location, preferences.activity, !preferences.paused else {
            return nil
        }
        let p = preferences
        let result = await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: AX.sample(app: app, prefs: p, at: point, type: type)) }
        }
        guard var result = result?.fit, let object = try? result.entry.object(),
            let safe = try? await memory.read("permitted", ["event": object], as: Entry?.self)
        else { return nil }
        result.entry = safe
        return result
    }
}
