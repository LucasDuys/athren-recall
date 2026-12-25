import AppKit
import Combine
import SwiftUI

private final class FocusPanel: NSPanel {
    private let interactive: Bool
    override var canBecomeKey: Bool { interactive }
    override var canBecomeMain: Bool { false }
    init(interactive: Bool) {
        self.interactive = interactive
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        isOpaque = false; backgroundColor = .clear
        isReleasedWhenClosed = false; hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isFloatingPanel = true; level = .floating
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hasShadow = interactive
        isMovableByWindowBackground = interactive
    }
    // Doug's island sits over the menu bar and the notch: never pushed below them.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        interactive ? super.constrainFrameRect(frameRect, to: screen) : frameRect
    }
}

// The island never takes focus, so its first click has to count.
private final class IslandHost: NSHostingView<IslandView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor final class Panels {
    let draft: DraftController
    // Reply drafts and phrase offers, shown in the same island.
    let replies: Replies?
    private var panel: FocusPanel?
    // Doug's island, one panel from rest to added so it changes in place. It never becomes key. Its view is the
    // whole screen; the window covers only the part in use.
    private var island: (panel: FocusPanel, view: IslandHost, screen: NSScreen)?
    private let hover = DockHover()
    private var home = IslandHome.saved
    // Clicking Doug opens the settings, by tab; nil while closed.
    private var settingsTab: String?
    // Clicks in other apps while the island is open: they close it.
    private var outside: Any?
    private var today: [DockToday]?
    private var counted = Date.distantPast
    // Doug is carried: the window covers his screen until he lands.
    private var carried = false
    // What the island shows now, and whether the pointer is on Doug or its black shape: only then does its window
    // take the mouse (a cue never does). Followed with mouse-move monitors, so no work per frame.
    private var shown: (layout: IslandLayout, cue: Bool)?
    private var onIsland = false
    private var moves: [Any] = []
    private var screens: (any NSObjectProtocol)?
    // A reply just went in: Doug's happy beat, then rest.
    private var cheering = false
    private var cheerTask: Task<Void, Never>?
    // One line and one button for what only he can do. It goes when he acts, or after a while.
    struct Ask { let text: String, button: String, act: () -> Void }
    private var ask: Ask?
    private var askTask: Task<Void, Never>?
    var repair: () -> Void = {}
    private var ring: FocusPanel?
    private var hideRing: Task<Void, Never>?
    private var updates: AnyCancellable?
    private var sizing = false
    private var collapse: Task<Void, Never>?
    // What the hover card shows per source, read once per hover: stored images and clips only, never a new capture.
    private var pictures = [Int64: DockPicture]()

    // `order` puts Doug's window on the screen; a test keeps it off.
    private let order: (NSPanel) -> Void
    init(_ draft: DraftController, replies: Replies? = nil, order: @escaping (NSPanel) -> Void = { $0.orderFrontRegardless() }) {
        self.draft = draft
        self.order = order
        self.replies = replies
        replies?.changed = { [weak self] in
            guard let self else { return }
            // The reply he asked for replaces a passive offer: the reply changes the prompt it was for.
            if self.replies?.drafting == true, self.passive { self.draft.cancel() } else { self.fitDock() }
        }
        replies?.phraseChanged = { [weak self] _ in self?.fitDock() }
        replies?.landed = { [weak self] in self?.cheer() }
        draft.present = { [weak self] surface in self?.show(surface) }
        draft.highlight = { [weak self] rect in self?.highlight(rect) }
        hover.changed = { [weak self] in self?.fitDock() }
        // Doug is in his home from launch.
        DispatchQueue.main.async { [weak self] in self?.fitDock(); self?.watchPrefs() }
        // Moves go to the active app (never Recall, whose panels don't activate), so the global monitor sees them all;
        // the local one covers Recall's own windows being active.
        let moved: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.pointer() } }
        screens = Self.onScreens(.default) { [weak self] in
            guard let self else { return }
            self.carried = false
            self.hideIsland()
            self.fitDock()
        }
        moves = [NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: moved),
                 NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { moved($0); return $0 }].compactMap { $0 }
        updates = draft.objectWillChange.sink { [weak self] _ in
            guard let self, self.draft.surface != .hidden, !self.sizing else { return }
            self.sizing = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.sizing = false
                if self.replies?.drafting == true, self.passive { self.draft.cancel(); return }
                if self.draft.surface == .review, let panel = self.panel { self.fit(panel) }
                self.fitDock()
            }
        }
    }

    private var screen: NSRect {
        (NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1170, height: 800)
    }
    private var passive: Bool { [.typing, .proposal].contains(draft.surface) }
    // The field Doug looks at and the island stays off: the reply's while it is written, else the draft's.
    private var fieldFrame: CGRect? { replies?.drafting == true ? replies?.fieldFrame : draft.target?.frame }
    // The screen with the prompt field, else the pointer's screen.
    private var promptScreen: NSScreen? {
        let field = fieldFrame
        let point = field.map { CGPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main ?? NSScreen.screens.first
    }
    // Where Doug rests: the screen with the notch when that is his home, else the pointer's.
    private var restScreen: NSScreen? {
        home == .notch ? NSScreen.screens.first { $0.auxiliaryTopLeftArea != nil } ?? promptScreen : promptScreen
    }
    private var popUp: Bool { [.processing, .capturing, .typing, .proposal, .inserted, .sending].contains(draft.surface) }

    private var asking: Ask? {
        settingsTab == nil && replies?.drafting != true && replies?.notice == nil && !popUp && !cheering && replies?.phrase == nil ? ask : nil
    }
    // The time counts from when he is there: an update installs itself only while nobody touches the Mac.
    static func wait(_ time: Duration, step: Duration = .seconds(1), idle: () -> TimeInterval = {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .init(rawValue: UInt32.max)!)
    }) async throws {
        while idle() > 3 { try await Task.sleep(for: step) }
        try await Task.sleep(for: time)
    }
    func show(_ next: Ask?, for time: Duration = .seconds(30)) {
        ask = next
        askTask?.cancel()
        if next != nil {
            askTask = Task { [weak self] in
                do { try await Self.wait(time) } catch { return }
                self?.ask = nil
                self?.fitDock()
            }
        }
        fitDock()
    }
    // What the button beside a failed tap does.
    private var remedy: Ask? {
        guard let notice = replies?.notice else { return nil }
        if notice == Replies.deaf { return Ask(text: notice, button: "Fix", act: repair) }
        if notice == Replies.unseen { return Ask(text: notice, button: "Allow") { _ = MacAccess.askForScreenRecording() } }
        let model = draft.model
        guard let gate = WriterGate.of(notice: notice, writer: model.currentWriter, tools: .detect()), !gate.button.isEmpty else { return nil }
        return Ask(text: notice, button: gate.button) { gate.solve(model) }
    }

    private var state: DockState {
        if let tab = settingsTab {
            let p = draft.model.prefs
            let settings = DockSettings(
                tab: tab, adding: !p.assist ? "off" : p.auto_insert ? "auto" : "tab2",
                home: home.name,
                look: UserDefaults.standard.string(forKey: Appearance.key) ?? "Light", sounds: Sounds.enabled ? "on" : "off", today: today)
            return DockState(open: true, settings: settings, phase: "settings")
        }
        if replies?.drafting == true { return .drafting(ReplyKey.named(draft.model.prefs.reply_key)) }
        if let notice = replies?.notice {
            var state = DockState.quiet(notice)
            state.card?.action = remedy?.button ?? ""
            return state
        }
        if popUp { return draft.dockState }
        if cheering { return DockState(open: true, card: DockCard(text: "Inserted", done: true, dismiss: false), phase: "ready") }
        if let replies, let offer = replies.phrase { return DockState(phrase: offer, armed: replies.phraseArmed) }
        if let ask { return DockState(open: true, card: DockCard(text: ask.text, action: ask.button), phase: "ask") }
        return DockState()
    }
    private var actions: DockActions {
        var a = DockActions()
        a.toggle = { [weak self] id in if self?.draft.unverified == false { self?.draft.adjust(id) } }
        a.apply = { [weak self] in
            guard let self else { return }
            let d = self.draft
            if let remedy = self.remedy { return remedy.act() }
            if let ask = self.asking { self.show(nil); return ask.act() }
            if d.canRetryImages { d.retryImages() } else if d.surface == .sending { d.cancelSend() } else if d.unverified { d.cancel() } else if d.canUndo { d.undo() } else { d.review() }
        }
        a.dismiss = { [weak self] in if self?.asking != nil { self?.show(nil) } else { self?.draft.dismissLive() } }
        a.settings = { [weak self] open in self?.openSettings(open) }
        a.tab = { [weak self] tab in
            self?.settingsTab = tab
            if tab == "today" { self?.loadToday() }
            self?.fitDock()
        }
        a.adding = { [weak self] value in self?.draft.model.set { $0.assist = value != "off"; $0.auto_insert = value == "auto" } }
        a.home = { [weak self] name in self?.move(IslandHome(name: name)) }
        a.sounds = { [weak self] on in UserDefaults.standard.set(on == "on", forKey: Sounds.key); self?.fitDock() }
        a.look = { [weak self] look in UserDefaults.standard.set(look, forKey: Appearance.key); Appearance.apply(); self?.fitDock() }
        a.held = { [weak self] held in
            self?.carried = held
            if held { self?.hover.id = nil }
            self?.fitDock()
        }
        a.drop = { [weak self] point, velocity in
            guard let self, let screen = self.island?.screen else { return }
            self.carried = false
            self.move(Island.home(releasedAt: point, velocity: velocity, on: IslandScreen(screen)))
        }
        return a
    }
    // A click on Doug opens his island at once: on Today when it has counts, else on Recall. A click on Doug again or
    // anywhere outside the island closes it.
    private func openSettings(_ open: Bool) {
        if !draft.model.prefs.daily_review || !Calendar.current.isDateInToday(counted) { today = nil }
        settingsTab = open ? DockSettings.first(today) : nil
        hover.id = nil
        if open {
            loadToday()
            outside = outside ?? NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor in self?.openSettings(false) }
            }
        } else if let monitor = outside {
            NSEvent.removeMonitor(monitor)
            outside = nil
        }
        fitDock()
    }
    private func cheer() {
        cheering = true
        fitDock()
        cheerTask?.cancel()
        cheerTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1300)) } catch { return }
            self?.cheering = false
            self?.fitDock()
        }
    }
    private func move(_ to: IslandHome) {
        home = to
        home.save()
        fitDock()
        Sounds.play(.moved)
    }
    // Today in the settings: what was offered, added and dismissed per client (Daily review counts).
    private func loadToday() {
        guard draft.model.prefs.daily_review else { today = nil; return }
        let memory = draft.model.memory
        Task { [weak self] in
            guard let log = try? await ReviewDay.load(memory, on: Date()) else { return }
            var rows = [DockToday]()
            let names: [(ReviewEvent.Client, String)] = [(.claude, "Claude Code"), (.codex, "Codex"), (.terminal, "Terminal"), (.editor, "Editors"), (.other, "Other")]
            for (client, name) in names {
                let events = log.events.filter { $0.client == client }
                let row = DockToday(
                    id: name, offered: events.filter { $0.action == .offer }.count, added: events.filter { $0.action == .verified }.count,
                    dismissed: events.filter { $0.action == .dismiss }.count)
                if row.offered + row.added + row.dismissed > 0 { rows.append(row) }
            }
            self?.today = rows
            self?.counted = Date()
            self?.fitDock()
        }
    }
    private func hideIsland() {
        collapse?.cancel()
        island?.panel.orderOut(nil)
        island = nil
    }
    // A screen came, went or changed its size: the island is made again for where Doug rests now.
    nonisolated static func onScreens(_ center: NotificationCenter, _ act: @escaping @MainActor () -> Void) -> any NSObjectProtocol {
        center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { act() }
        }
    }
    private func watchPrefs() {
        withObservationTracking { _ = draft.model.prefs } onChange: { [weak self] in
            DispatchQueue.main.async { self?.fitDock(); self?.watchPrefs() }
        }
    }
    // One window for the island, kept from rest to settings so it changes in place (and a drag survives a state
    // change). It covers only the part in use: grows at once, shrinks once the springs and flights have settled.
    private func fitDock() {
        var state = self.state
        // A draft's island opens on the prompt's screen; at rest and in his settings Doug stays in the notch.
        // A carried Doug stays on his screen until he lands.
        // None while the lid is shut and the last screen goes. The next one brings him back (screensChanged).
        guard let screen = carried ? island?.screen ?? promptScreen : state.open && settingsTab == nil ? promptScreen : restScreen else { return hideIsland() }
        if island == nil || island?.screen != screen {
            hideIsland()
            let box = FocusPanel(interactive: false)
            // Above the menu bar, so Doug can live in the notch; on every Space and beside full-screen apps.
            box.level = .statusBar
            // The island is black whatever the look; its words and keys take the dark colours.
            box.appearance = NSAppearance(named: .darkAqua)
            let host = IslandHost(rootView: IslandView(state: DockState(), home: home, screen: IslandScreen(screen), hover: hover))
            host.sizingOptions = []
            box.contentView = NSView()
            box.contentView?.addSubview(host)
            island = (box, host, screen)
            place(CGRect(x: screen.frame.midX - 1, y: screen.frame.maxY - 1, width: 1, height: 1))
            order(box)
        }
        guard let island else { return }
        // Tab Tab goes to the phrase only while the island shows it.
        replies?.phraseShown(settingsTab == nil && replies?.drafting != true && !popUp && replies?.phrase != nil)
        if let id = hover.id, let i = state.rings.firstIndex(where: { $0.id == id }), let e = state.rings[i].entry {
            state.rings[i].picture = picture(e)
        } else if hover.id == nil {
            pictures.removeAll()
        }
        let geometry = IslandScreen(island.screen)
        let gaze = state.open ? lookAt(island.screen) : nil
        let field = state.open ? fieldFrame.map { local($0, island.screen) } : nil
        island.view.rootView = IslandView(state: state, home: home, screen: geometry, hover: hover, gaze: gaze, field: field, act: actions)
        if !state.open { hover.id = nil }
        // The lab reads this name from the window list: rest, cue, working, ready or settings.
        island.panel.title = "Athren Recall " + state.phase
        let hovered = hover.id.map { id in state.rings.contains { $0.id == id } } ?? false
        let layout = Island.layout(state, hovered: hovered, home: home, on: geometry, avoid: field)
        shown = (layout, state.phase == "cue")
        pointer()
        var need = layout.extent
        if carried { need = CGRect(origin: .zero, size: geometry.size) }
        if let gaze, Island.mode(state, hovered: hovered) == .added { need = need.union(CGRect(x: gaze.x - 30, y: gaze.y - 30, width: 60, height: 60)) }
        let f = island.screen.frame
        let rect = CGRect(x: f.minX + need.minX, y: f.maxY - need.maxY, width: need.width, height: need.height).integral.intersection(f)
        let current = island.panel.frame
        let grown = f.contains(current) ? rect.union(current) : rect
        collapse?.cancel()
        if grown != current { place(grown) }
        if grown != rect, !carried {
            collapse = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(900)); self?.place(rect) } catch {}
            }
        }
    }
    // Pointer on Doug or the black shape: the window takes clicks and holds an open pop-up up; off it, every click in
    // the window's transparent rest reaches the app below, and a hover card closes.
    func pointer(_ m: CGPoint = NSEvent.mouseLocation) {
        guard let island, let shown, !carried else { return }
        let f = island.screen.frame
        let inside = f.contains(m) && Island.takesClick(shown.layout, at: CGPoint(x: m.x - f.minX, y: f.maxY - m.y))
        if island.panel.ignoresMouseEvents != (!inside || shown.cue) { island.panel.ignoresMouseEvents = !inside || shown.cue }
        guard inside != onIsland else { return }
        onIsland = inside
        // Today is counted before he can click, so the click knows whether there is something to show.
        if inside, settingsTab == nil { loadToday() }
        if !inside, hover.id != nil { hover.id = nil; hover.changed?() }
        draft.holdReceipt(inside)
    }
    // The window's frame, with the screen-sized view kept still on its screen inside it: both change before the
    // window draws again.
    private func place(_ frame: CGRect) {
        guard let island else { return }
        let s = island.screen.frame
        island.panel.setFrame(frame, display: false)
        island.view.frame = CGRect(x: s.minX - frame.minX, y: s.minY - frame.minY, width: s.width, height: s.height)
    }
    // A rect in screen coordinates (origin bottom left) on the island's screen, origin top left.
    private func local(_ r: CGRect, _ screen: NSScreen) -> CGRect {
        CGRect(x: r.minX - screen.frame.minX, y: screen.frame.maxY - r.maxY, width: r.width, height: r.height)
    }
    // What Doug looks at and the references fly into, on the island's screen: the caret where the field says,
    // else a terminal's prompt line at the bottom of its window, else the field's middle.
    private func lookAt(_ screen: NSScreen) -> CGPoint? {
        let caret = replies?.drafting != true && draft.target?.app.terminal == false
            ? draft.target?.field.flatMap { Ghost.caret($0, text: draft.prompt) } : nil
        guard let field = fieldFrame else { return nil }
        let p = caret.map { CGPoint(x: $0.minX, y: $0.midY) }
            ?? (draft.target?.app.terminal == true && replies?.drafting != true
                ? CGPoint(x: field.minX + min(140, field.width / 3), y: field.minY + min(40, field.height / 4))
                : CGPoint(x: field.midX, y: field.midY))
        return local(CGRect(origin: p, size: .zero), screen).origin
    }
    private func picture(_ e: Entry) -> DockPicture {
        if let known = pictures[e.id] { return known }
        var found = DockPicture.none
        if e.kind == "clip" {
            Task { [weak self, memory = draft.model.memory] in
                guard let clip: VisualClip = try? await memory.read("details", ["id": e.id]), !clip.frames.isEmpty, let self,
                      self.pictures[e.id] != nil else { return }
                self.pictures[e.id] = .clip(clip.frames, clip.offsets)
                self.fitDock()
            }
        } else if e.isPrompt || e.kind == "session" {
            let line = AgentLog.clean(e.text.isEmpty ? e.title : e.text).split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            if !line.isEmpty { found = .line(String(line.prefix(240))) }
        } else if let data = Shots.staged(e) {
            found = .still(data)
        }
        pictures[e.id] = found
        return found
    }
    private func show(_ surface: Surface) {
        panel?.orderOut(nil); panel = nil
        // A new draft takes the island back from its settings.
        if popUp, settingsTab != nil { openSettings(false) }
        fitDock()
        guard surface != .hidden, !popUp else { return }
        let review = surface == .review
        let box = FocusPanel(interactive: review)
        if review {
            let view = NSHostingView(rootView: SourceReview(draft: draft))
            view.sizingOptions = [.intrinsicContentSize]
            box.contentView = view
        } else if surface == .destinations {
            let view = NSHostingView(rootView: DestinationPicker(
                items: draft.destinations, choose: draft.chooseDestination, recover: draft.recoverSpeech, cancel: draft.cancel))
            view.sizingOptions = [.intrinsicContentSize]
            box.contentView = view
        } else {
            let view = NSHostingView(rootView: Indicator(draft: draft))
            view.sizingOptions = [.intrinsicContentSize]
            box.contentView = view
        }
        panel = box
        fit(box, initial: true)
        box.orderFrontRegardless()
        if review { box.makeKey() }
        fadeIn(box)
    }
    private func fadeIn(_ box: FocusPanel, cue: Bool = false) {
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduce && !cue { box.alphaValue = 1; return }
        box.alphaValue = 0
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = cue ? 0.085 : 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            box.animator().alphaValue = 1
        }
    }
    private func fit(_ panel: FocusPanel, initial: Bool = false) {
        guard let content = panel.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return }
        if !initial && abs(panel.frame.height - size.height) < 1 && abs(panel.frame.width - size.width) < 1 { return }
        let display = initial ? screen : panel.screen?.visibleFrame ?? screen
        let y =
            initial
            ? (draft.surface == .review ? display.midY - size.height / 2 + display.height * 0.075 : display.minY + 26)
            : panel.frame.maxY - size.height
        let x = initial ? display.midX - size.width / 2 : panel.frame.midX - size.width / 2
        let next = NSRect(
            x: min(display.maxX - size.width, max(display.minX, x)),
            y: max(display.minY + 10, min(display.maxY - size.height - 10, y)),
            width: size.width, height: size.height
        ).integral
        panel.setFrame(next, display: true)
        panel.invalidateShadow()
    }
    private func highlight(_ rect: CGRect?) {
        hideRing?.cancel()
        guard let rect, !rect.isEmpty, let display = NSScreen.screens.first else { ring?.orderOut(nil); ring = nil; return }
        let box = ring ?? FocusPanel(interactive: false)
        if ring == nil {
            ring = box
            box.ignoresMouseEvents = true
            box.level = .popUpMenu
            let line = RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color(0x64B5F8), lineWidth: 1.75)
                .shadow(color: Color(0x367BAE).opacity(0.35), radius: 3).padding(4)
            let view = NSHostingView(rootView: line)
            view.sizingOptions = []; box.contentView = view
        }
        let area = NSRect(x: rect.minX, y: display.frame.maxY - rect.maxY, width: rect.width, height: rect.height).insetBy(dx: -7, dy: -7)
        if area.integral != box.frame { box.setFrame(area.integral, display: true) }
        if !box.isVisible { box.orderFrontRegardless() }
        hideRing = Task {
            do { try await Task.sleep(for: .milliseconds(370)); box.orderOut(nil) } catch {}
        }
    }
}
