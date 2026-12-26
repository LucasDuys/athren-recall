import AppKit
import Observation
import SwiftUI

enum Area: String, CaseIterable {
    case activity = "Activity", library = "Library", memory = "Memory", settings = "Settings"
    var filters: [Segment] {
        switch self {
        case .activity:
            return [
                Segment("all", "All", "list.bullet"),
                Segment("prompts", "Prompts", "message-square-text"), Segment("web", "Web pages", "globe"),
                Segment("activity", "Apps & actions", "cursorarrow.click"), Segment("screenshots", "Screenshots", "photo"),
            ]
        case .library:
            return [
                Segment("library", "All"), Segment("interfaces", "UI"), Segment("motion", "Motion"), Segment("features", "Features"),
                Segment("backend", "Backend"), Segment("inspiration", "Web"), Segment("favorites", "Pinned"),
            ]
        case .memory:
            return [
                Segment("profile", "Personal", "person"), Segment("spellings", "Dictation", "mic"),
                Segment("rejected", "Dismissed", "tray"),
            ]
        case .settings: return []
        }
    }
}

@MainActor @Observable final class Workspace {
    let memory: Memory
    let watcher: Watcher
    private(set) var prefs: Preferences
    // The writer uses the CLI logins installed on this Mac. Older versions only stored a Codex toggle.
    private(set) var draftProvider: DraftProvider
    var currentWriter: DraftProvider {
        draftProvider == .automatic ? ReplyWriter.Codex.shared.preferred : draftProvider
    }
    func setDraftRouting(first: DraftProvider, fallback: Bool) {
        guard first != .automatic else { return }
        let provider: DraftProvider = fallback ? .automatic : first
        guard draftProvider != provider || first != currentWriter else { return }
        forgetReplies?()
        if fallback { ReplyWriter.Codex.shared.choose(first) }
        draftProvider = provider
        UserDefaults.standard.set(provider.rawValue, forKey: DraftProvider.key)
        configChanged?(prefs)
    }
    // Codex chosen while Claude is at its limit, by a button or in Settings: it writes until that limit is over, and then Claude is
    // back. For that the two may switch from here on.
    func standIn(until end: Date? = [ReplyWriter.claude, ReplyAhead.claude].compactMap(\.limitEnds).max()) {
        setDraftRouting(first: .claude, fallback: true)
        ReplyWriter.Codex.shared.movedOff(.claude, until: end)
    }
    // The list in Settings. Codex picked while Claude can write is his own choice, and stays.
    func pick(_ tool: DraftProvider) {
        if tool == .codex, currentWriter == .claude, writer.atLimit() { return standIn() }
        setDraftRouting(first: tool, fallback: draftProvider == .automatic)
    }
    // "Switch at usage limit". Off leaves the one that writes now, alone.
    func switching(_ on: Bool) {
        if on, draftProvider == .codex, writer.atLimit() { return standIn() }
        setDraftRouting(first: currentWriter, fallback: on)
    }
    var area = Area.activity
    private(set) var displayed = Area.activity
    private(set) var day: Date?
    private(set) var hour: DateInterval?
    private(set) var displayedFilter = "all"
    private(set) var activityPinned = false
    private(set) var displayedPinned = false
    private(set) var activityGrouped = true
    let tree = SessionTree()
    private(set) var displayedPeriod: WorkPeriod?
    // Per-filter bookmarks contain positions and IDs only. Always re-read the
    // permitted rows, including when returning from another filter.
    private struct ActivityPosition {
        let selection: Int64?
        let inspected: Int64?
        let count: Int
        let offset: CGFloat
    }
    @ObservationIgnored private var bookmarks = [String: ActivityPosition]()
    @ObservationIgnored private var inspected: Int64?
    @ObservationIgnored private var activityOffset: CGFloat = 0
    @ObservationIgnored private(set) var layoutOffset: CGFloat = 0
    @ObservationIgnored private(set) var restoredOffset: CGFloat = 0
    @ObservationIgnored private var summaryAt: Date?
    @ObservationIgnored private var chartTask: Task<Void, Never>?
    private(set) var libraryProjects = [String]()
    private(set) var libraryProject = ""
    // The Settings page to open with.
    var settingsPage: String?
    var requestedReview: Bool {
        get { settingsPage == "review" }
        set { settingsPage = newValue ? "review" : nil }
    }
    func showSettings(_ page: String) { settingsPage = page; show(.settings) }
    @ObservationIgnored private var setupReview: (id: Int64, start: ContinuousClock.Instant)?
    var setup: SetupStep? {
        didSet {
            repairingAccess = false
            if setup != oldValue { replied = false }
            if setup == nil { setupReview = nil }
            UserDefaults.standard.set(setup?.rawValue, forKey: SetupStep.key)
        }
    }
    // A reply landed in his own app during setup.
    private(set) var replied = false
    func firstReply() {
        guard setup == .app, !replied else { return }
        replied = true
        reviewSetup(.completed)
        markFinished()
    }
    private func markFinished() {
        let defaults = UserDefaults.standard
        // Not for who only looks at the guide again: he gave his permissions in setup.
        if !defaults.bool(forKey: SetupStep.finished) { defaults.set(true, forKey: MacAccess.later) }
        defaults.set(true, forKey: SetupStep.finished)
    }
    func finishSetup() {
        guard setup != nil else { return }
        if !replied { reviewSetup(.completed) }
        markFinished()
        setup = nil
    }
    // The window closed. His own app ends setup, and the guide never stays in the way of who finished before.
    func closeSetup() {
        if setup == .app { finishSetup() } else if UserDefaults.standard.bool(forKey: SetupStep.finished) { setup = nil }
    }
    let writer = WriterCheck()

    // His AI apps, connected once. Only the app sets this: nothing else may write to their settings.
    @ObservationIgnored var auto: AutoConnect?
    // The switch for them is shown as long as it decides something: not once they are being connected. Then Settings undoes it.
    var offersAgents: Bool { !autoTried && (auto?.open ?? !started) }
    // The first look at launch, and one more try after a run that was cut short.
    @ObservationIgnored var autoLaunched = false
    @ObservationIgnored var autoTried = false
    // His answer there. It is kept at once: he can close the window, quit, or give Accessibility before the next click.
    var connects = UserDefaults.standard.object(forKey: "RecallConnectsAgents") as? Bool ?? true {
        didSet { UserDefaults.standard.set(connects, forKey: "RecallConnectsAgents") }
    }
    // What watches and imports. Tests put nothing here.
    @ObservationIgnored lazy var work: () -> Void = { [unowned self] in watcher.start(); sync() }

    // At launch. Who agreed before goes on, everyone else starts at the first screen. `silent`: started by an update that came
    // by itself.
    func launch(replay: Bool, silent: Bool = false) {
        let defaults = UserDefaults.standard, saved = defaults.string(forKey: SetupStep.key)
        if defaults.bool(forKey: SetupStep.agreed) { start() }
        configChanged?(prefs)
        describe()
        setup = SetupStep.initial(started: started, complete: defaults.bool(forKey: SetupStep.finished), replay: replay, trusted: trusted,
                                  saved: saved)
        // He has not seen it, so the next update does not take it for one that it interrupted.
        if silent, saved == nil { defaults.removeObject(forKey: SetupStep.key) }
    }
    // His yes on the first screen. Until then nothing is recorded, sent or connected.
    func agree() {
        if !started { start(); UserDefaults.standard.set(true, forKey: SetupStep.agreed) }
        if !connects, let auto, auto.open { auto.finish([]) }
        configChanged?(prefs)
        describe()
    }
    // The key and his AI apps, by his settings. Accessibility can be left from an earlier install: a tap sends nothing
    // before he agreed.
    func configure(_ replies: Replies?) {
        var heard = prefs
        if !started { heard.replies = false }
        replies?.configure(heard)
        autoConnect()
    }
    // About you is written from what Recall kept, and asks Claude.
    private func describe() {
        Profile.of(memory).start { [weak self] in self.map { $0.prefs.paused || $0.clearing || $0.suspended || !$0.started } ?? true }
    }
    func reviewSetup(_ action: ReviewEvent.Action) {
        guard setup != nil, prefs.daily_review, !prefs.paused, !configuring, !suspended else { return }
        if action == .started && setupReview != nil { return }
        // Screen Recording can restart the process mid-setup. Give the
        // remaining actions a new group without counting a second start.
        if setupReview == nil { setupReview = (ReviewEvent.fresh(), .now) }
        guard let setupReview else { return }
        let entry = ReviewEvent(episode: setupReview.id, channel: .setup, client: .other, action: action,
                                ms: ReviewEvent.milliseconds(since: setupReview.start))
        memory.enqueueReview(entry.fields)
    }
    private(set) var repairingAccess = false
    // Why nothing he sees is kept right now, in one sentence, or empty. With Activity off, or paused, nothing is meant to be kept.
    private var refused = ""
    var notSaving: String { prefs.activity && !prefs.paused ? refused : "" }
    @ObservationIgnored var savingChanged: ((String) -> Void)?
    var needsAccess: Bool { !trusted && (prefs.activity || prefs.assist || prefs.replies) }
    var browsers = [MacAccess.Browser]()
    var missingTabAccess: Bool { prefs.activity && browsers.contains { !$0.allowed } }
    var captureStatus: String {
        if prefs.paused { return "Paused" }
        if needsAccess { return "Accessibility off" }
        if !prefs.activity { return "Activity off" }
        if !notSaving.isEmpty { return "Not saving" }
        if missingTabAccess { return browsers.contains(where: { $0.allowed }) ? "Some tabs" : "Tabs off" }
        return "Live"
    }
    var captureColor: Color {
        if prefs.paused { return .muted }
        if needsAccess || missingTabAccess || !notSaving.isEmpty { return .amber }
        return prefs.activity ? .moss : .muted
    }
    // An empty list says so when nothing is being recorded. An earlier day or hour is empty for its own reason.
    var emptyText: String {
        if !query.isEmpty { return "No matching items" }
        if prefs.paused { return "Capture is paused" }
        if displayedFilter == "shared" { return "Nothing shared yet" }
        let current = displayed == .activity && displayedFilter != "prompts" && hour == nil && day.map(Calendar.current.isDateInToday) != false
        if current && needsAccess { return "Recall needs Accessibility" }
        if current && !prefs.activity { return "Activity is off" }
        if current && !notSaving.isEmpty { return notSaving }
        return "No items here yet"
    }
    @ObservationIgnored private var browserCheck: Task<Void, Never>?
    func checkBrowsers() {
        browserCheck?.cancel()
        browserCheck = Task { [weak self, prefs] in
            let result = await MacAccess.browsers(prefs)
            guard !Task.isCancelled, let self, self.prefs == prefs else { return }
            if browsers != result { browsers = result }
        }
    }
    // Permission alone does not establish a successful visit. Reuse the short
    // foreground trail so a paused or forgotten page cannot outlive its source.
    func latestTab(in browser: MacAccess.Browser, now: Int64 = Date().ms) -> Entry? {
        guard browser.allowed, prefs.activity, !prefs.paused, !suspended else { return nil }
        return watcher.trail.recent.last {
            $0.pid == browser.pid && $0.type == .glance && $0.entry.id > 0 && $0.entry.webSource
                && $0.end >= now - Trail.lifetime
        }?.entry
    }
    func repairAccess() { repairingAccess = true }
    func endRepair() { repairingAccess = false }
    private(set) var revision = 0
    private(set) var inspectorRevision = 0
    private(set) var loading = false
    private var unseenActivity = Set<Int64>()
    var newActivityCount: Int { unseenActivity.count }
    private(set) var activityWaiting = false
    var hasNewActivity: Bool { activityWaiting || !unseenActivity.isEmpty }
    @ObservationIgnored private var activityAtTop = true
    @ObservationIgnored private var refreshPending = false
    private(set) var todayShots = false
    func resetScreenshotDay() {
        clearPositions()
        tree.clear()
        day = Calendar.current.startOfDay(for: Date())
        refresh(reset: true)
    }
    var filter = "all" {
        didSet {
            guard oldValue != filter else { return }
            if todayShots {
                day = nil
                todayShots = false
                tree.invalidate()
            }
            if filter == "screenshots", day == nil, hour == nil, tree.selected == 0 {
                todayShots = true
                day = Calendar.current.startOfDay(for: Date())
                tree.invalidate()
            }
        }
    }
    private var search = ""
    var query: String {
        get { search }
        set {
            guard search != newValue else { return }
            search = newValue
            clearPositions()
            refresh(debounce: true, reset: true)
        }
    }
    var rows = [Entry]()
    private(set) var unlinkedScreenshots = [Shots.Unlinked]()
    var selected: Entry?
    var staged = [Entry]()
    var summary = Summary()
    var more = false
    var editing: Entry?
    private(set) var saving = false
    private var lastEdit: (before: Entry, after: Entry)?
    var canUndoEdit: Bool { lastEdit != nil && !saving && editing == nil }
    var message = ""
    var problem = ""
    var pending: Entry?
    @ObservationIgnored var pendingAction = ""
    func confirm(_ entry: Entry, op: String) { pendingAction = op; pending = entry }
    var importing = false
    var configuring = false
    private(set) var clearing = false
    var lastSynced: Date?
    var conflicts = [String]()
    var syncWarnings = [String]()
    // Losing Accessibility silently disables prompts everywhere: show it in the menu bar.
    var trusted = AXIsProcessTrusted() {
        didSet {
            guard oldValue != trusted else { return }
            draftLog.notice("accessibility trusted \(self.trusted)")
            configChanged?(prefs)
        }
    }
    var dictionary = [Entry]()
    @ObservationIgnored var configChanged: ((Preferences) -> Void)?
    @ObservationIgnored var forgetDrafts: (() -> Void)?
    @ObservationIgnored var forgetReplies: (() -> Void)?
    @ObservationIgnored var rankingGeneration = 0
    @ObservationIgnored var dashboardVisible = false
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var trimTask: Task<Void, Never>?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var count = 0
    var repositories: [String] { prefs.repositories ?? [] }
    @ObservationIgnored private var pendingSync = false
    private(set) var suspended = false

    init(_ memory: Memory, sessionAvailable: @escaping () -> Bool = { Session.available }) throws {
        self.memory = memory
        let config: Preferences = try memory.request("preferences")
        prefs = config
        AppRecognition.apply(config)
        Shots.days = min(7, Double(config.days))
        draftProvider = DraftProvider.saved(UserDefaults.standard.string(forKey: DraftProvider.key), legacyCodex: config.codex_replies)
        watcher = Watcher(memory: memory, preferences: config, sessionAvailable: sessionAvailable)
        watcher.trustChanged = { [weak self] allowed in self?.trusted = allowed }
        watcher.recorded = { [weak self] entry in
            guard let self else { return }
            self.changed(entry)
        }
        watcher.saving = { [weak self] why in
            guard let self else { return }
            if problem == refused { problem = "" }
            refused = why ?? ""
            if dashboardVisible, let why { problem = why }
            savingChanged?(notSaving)
        }
        watcher.suspend = { [weak self] in
            self?.suspended = true
            self?.trimTask?.cancel()
            self?.forgetDrafts?()
            self?.forgetReplies?()
            self?.unload()
        }
        watcher.resume = { [weak self] in
            guard let self, self.suspended else { return }
            self.suspended = false
            self.configChanged?(self.prefs)
            if self.dashboardVisible { self.refresh() }
        }
    }

    var started: Bool { timer != nil }
    func start() {
        guard !started else { return }
        tree.restoreLayout(.standard)
        work()
        Task { await reloadDictionary() }
        let t = Timer(timeInterval: 90, repeats: true) { [weak self] _ in Task { @MainActor in self?.beat() } }
        t.tolerance = 12; RunLoop.main.add(t, forMode: .common); timer = t
    }
    func beat() {
        // A slow wake can outlast the checks right after it.
        if suspended {
            watcher.checkSession()
            // Pictures on disk are not encrypted: their days end also while the screen is locked.
            Task { if let clean: Int64 = try? await memory.read("cleanTime") { Shots.prune(now: Date(timeIntervalSince1970: Double(clean) / 1000)) } }
            return
        }
        guard !importing else { return }
        count += 1
        // Paused, nothing comes in, but what is past its time still goes.
        if !prefs.paused || count % 10 == 0 { sync(full: count % 10 == 0) }
    }
    func stop() {
        timer?.invalidate()
        syncTask?.cancel()
        chartTask?.cancel(); chartTask = nil
        watcher.reset(restart: false)
        refreshTask?.cancel()
        noticeTask?.cancel()
        trimTask?.cancel()
    }
    func unload() {
        chartTask?.cancel(); chartTask = nil
        clearPositions()
        tree.clear(); displayedPeriod = nil
        summaryAt = nil
        dismissEdit()
        refreshTask?.cancel(); loading = false; more = false
        unseenActivity.removeAll(); activityWaiting = false; activityAtTop = true; refreshPending = false
        inspectorRevision &+= 1
        rows = []; unlinkedScreenshots = []; selected = nil; staged = []; pending = nil; editing = nil
        libraryProject = ""; libraryProjects = []
    }
    @ObservationIgnored var readAccess: () -> Bool = AXIsProcessTrusted
    func checkAccess() {
        let now = readAccess()
        if now != trusted { trusted = now; if started && !suspended { watcher.reset() } }
    }

    func show(_ next: Area, filter: String? = nil) {
        if next == .activity, area == .activity, let filter {
            filterActivity(filter, pinned: activityPinned)
            return
        }
        if area != next { day = nil; hour = nil; search = ""; clearPositions(); tree.clear() }
        activityPinned = false
        area = next
        self.filter = filter ?? next.filters.first?.id ?? ""
        refresh(reset: true)
    }
    private func clearPositions() {
        bookmarks.removeAll()
        inspected = nil
        restoredOffset = 0
        activityOffset = 0
    }
    private func activityKey(_ filter: String, _ pinned: Bool, _ grouped: Bool, _ session: Int64) -> String {
        "\(session)-\(filter)-\(pinned)-\(grouped)"
    }
    private func rememberPosition() {
        guard displayed == .activity, area == .activity else { return }
        let key = activityKey(displayedFilter, displayedPinned, activityGrouped, displayedPeriod?.id ?? 0)
        if bookmarks.count >= 96, bookmarks[key] == nil, let old = bookmarks.keys.first { bookmarks.removeValue(forKey: old) }
        bookmarks[key] = .init(selection: selected?.id, inspected: inspected, count: rows.count, offset: activityOffset)
    }
    func selectVisit(_ entry: Entry) {
        inspected = entry.id
        selected = entry
    }
    func setActivityOffset(_ y: CGFloat) {
        guard displayed == .activity, area == .activity else { return }
        activityOffset = max(0, y)
        setActivityAtTop(y <= 1)
    }
    func toggleSidebar() {
        layoutOffset = activityOffset
        // A wider row changes SwiftUI's estimated height for the lazy stack.
        // Keep the user's offset instead of compensating for that estimate.
        withTransaction(\.scrollContentOffsetAdjustmentBehavior, .disabled) { tree.toggleLayout() }
    }
    func filterActivity(_ next: String, pinned: Bool, session: Int64? = nil) {
        guard Area.activity.filters.contains(where: { $0.id == next }) else { return }
        if let session, session != 0, !tree.periods.contains(where: { $0.id == session }) { return }
        if area == .activity { rememberPosition() }
        if let session { tree.select(session) }
        if area != .activity { area = .activity }
        if filter != next { filter = next }
        if activityPinned != pinned { activityPinned = pinned }
        refresh(reset: true, restore: true)
    }
    func groupActivity(_ grouped: Bool) {
        guard activityGrouped != grouped else { return }
        rememberPosition()
        activityGrouped = grouped
        let key = activityKey(displayedFilter, displayedPinned, grouped, displayedPeriod?.id ?? 0)
        restoredOffset = bookmarks[key]?.offset ?? 0
        activityOffset = restoredOffset
        revision &+= 1
    }
    func resetActivityFilters() {
        clearPositions(); tree.invalidate()
        day = nil; hour = nil; search = ""
        activityPinned = false; filter = "all"
        refresh(reset: true)
    }
    func selectDay(_ date: Date?) {
        todayShots = false
        clearPositions(); tree.clear()
        hour = nil
        day = date.map { Calendar.current.startOfDay(for: $0) }
        refresh(reset: true)
    }
    func filterLibrary(_ project: String) {
        libraryProject = project
        refresh(reset: true)
    }
    func selectHour(_ interval: DateInterval?) {
        todayShots = false
        clearPositions(); tree.clear()
        hour = interval
        day = nil
        refresh(reset: true)
    }
    func loadEarlierSessions() async {
        guard dashboardVisible, !suspended, area == .activity, displayed == .activity else { return }
        do { try await tree.loadEarlier(memory, range: hour ?? day.flatMap { Calendar.current.dateInterval(of: .day, for: $0) }) }
        catch is CancellationError {} catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }
    func setActivityAtTop(_ atTop: Bool) {
        guard activityAtTop != atTop else { return }
        activityAtTop = atTop
        // Back at the top nothing can move under the reader, so show what was held.
        guard atTop, hasNewActivity, area == .activity else { return }
        unseenActivity.removeAll(); activityWaiting = false
        if loading { refreshPending = true } else { refresh(debounce: true, live: true) }
    }
    func showLatest() {
        guard area == .activity, hasNewActivity else { return }
        refresh(reset: true)
    }
    // The chart covers all activity, even when the current filter doesn't.
    // One trailing refresh also covers the last visit before the user stops.
    private func scheduleChart() {
        guard chartTask == nil, dashboardVisible, !suspended, area == .activity, hour == nil else { return }
        chartTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.25)) } catch { return }
            guard let self else { return }
            chartTask = nil
            guard dashboardVisible, !suspended, area == .activity, hour == nil else { summaryAt = nil; return }
            do { try await updateChart() }
            catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }
    private func updateChart() async throws {
        let requestedAt = Date()
        let counts: Summary = try await memory.read("summary", ["hoursOnly": true])
        try Task.checkCancellation()
        guard dashboardVisible, !suspended, area == .activity, hour == nil,
              summaryAt.map({ $0 <= requestedAt }) ?? true else { return }
        if summary != counts { summary = counts }
        summaryAt = requestedAt
    }
    func changed(_ entry: Entry? = nil) {
        tree.invalidate()
        guard dashboardVisible, !suspended, area == .activity else { summaryAt = nil; return }
        if entry == nil || hour != nil { summaryAt = nil } else { scheduleChart() }
        if let entry, let hour, !(hour.start <= entry.date && entry.date < hour.end) { return }
        if let entry, (!matchesActivity(entry) || (activityPinned && !entry.pinned)) { return }
        if !activityAtTop {
            if let entry, let day, !Calendar.current.isDate(entry.date, inSameDayAs: day) { return }
            if let entry, let period = displayedPeriod, !period.contains(entry), tree.periods.first?.id != period.id { return }
            guard let entry else { return }
            guard search.isEmpty else { activityWaiting = true; return }
            if rows.contains(where: { $0.id == entry.id }) { activityWaiting = true; return }
            unseenActivity.insert(entry.id)
            return
        }
        if loading { refreshPending = true } else { refresh(debounce: true, live: true) }
    }
    private func matchesActivity(_ entry: Entry) -> Bool {
        let web = entry.kind == "post" || entry.kind == "page"
        switch filter {
        case "web": return web
        case "activity": return entry.source == "screen" && !web
        case "screenshots": return false // A visit alone has no saved image. Shots.changed refreshes this filter.
        case "prompts": return entry.isPrompt
        default: return entry.source != "memory" && entry.source != "library"
        }
    }
    func refresh(
        debounce: Bool = false, append: Bool = false, reset: Bool = false, inspecting id: Int64? = nil, live: Bool = false,
        restore: Bool = false, commit: String? = nil
    ) {
        guard dashboardVisible, !suspended, !clearing, !append || (!loading && more && displayed == area) else { return }
        if live && area == .activity && !activityAtTop { activityWaiting = true; return }
        refreshTask?.cancel()
        if reset { activityAtTop = true; unseenActivity.removeAll(); activityWaiting = false; refreshPending = false }
        if area == .settings && id == nil { displayed = .settings; loading = false; return }
        let prior = selected?.id
        let offPage = !reset && !append && prior != nil && !rows.contains { $0.id == prior }
        let range = id == nil ? (hour ?? day.flatMap { Calendar.current.dateInterval(of: .day, for: $0) }) : nil
        let position = restore ? bookmarks[activityKey(filter, activityPinned, activityGrouped, tree.selected)] : nil
        let page = append ? 48 : reset ? max(48, position?.count ?? 0) : max(48, rows.count)
        loading = true
        refreshTask = Task {
            defer {
                if !Task.isCancelled {
                    loading = false
                    if refreshPending { refreshPending = false; refresh(debounce: true, live: true) }
                }
            }
            do {
                if debounce { try await Task.sleep(for: .milliseconds(live ? 8 : 42)) }
                try Task.checkCancellation()
                // A linked item can lie outside the current page. Keep it in the inspector
                // without inserting an out-of-order duplicate into the paginated results.
                var linked: Entry?
                var target = area, segment = filter
                if let requested = id ?? (offPage ? prior : nil) {
                    var fields: [String: Any] = ["id": requested]
                    if let commit { fields["commit"] = commit }
                    linked = try await memory.read("get", fields, as: Entry?.self)
                    try Task.checkCancellation()
                }
                if id != nil {
                    guard let linked else { throw Failure("This item was removed or expired.") }
                    target = linked.source == "library" ? .library : linked.source == "memory" ? .memory : .activity
                    segment = linked.rejected ? "rejected" : linked.kind == "correction" ? "spellings" : target.filters.first?.id ?? ""
                }
                if target == .library && !append {
                    let names: [String] = try await memory.read("libraryProjects")
                    try Task.checkCancellation()
                    if names != libraryProjects { libraryProjects = names }
                    if id != nil || !names.contains(libraryProject) { libraryProject = "" }
                }
                if target == .activity && id == nil && !append { try await tree.load(memory, range: range) }
                try Task.checkCancellation()
                let period = target == .activity && id == nil ? (append ? displayedPeriod : tree.current) : nil
                let pictures = segment == "screenshots"
                let (ids, older) = pictures && showsScreenshots ? await Task.detached { Shots.catalog() }.value : ([], [])
                try Task.checkCancellation()
                var before = append ? rows.last : nil
                // Anything already saved is included in this read. Changes that land
                // while the read is in flight need one follow-up, not a cancelled page.
                if !append { refreshPending = false }
                let pending = unseenActivity
                var results = [Entry]()
                var hasMore = !pictures || !ids.isEmpty
                var wanted = page
                while hasMore && results.count < wanted {
                    let limit = min(300, wanted - results.count)
                    let batch: [Entry] = try await memory.read(
                        "list",
                        [
                            "filter": segment, "query": id == nil ? query : "",
                            "pinned": target == .activity && id == nil && activityPinned,
                            "project": target == .library ? libraryProject : "", "screenshotIds": ids,
                            "limit": limit, "after": period?.firstAt ?? range?.start.ms ?? 0, "afterId": period?.firstId ?? 0,
                            "before": before?.at ?? period?.lastAt ?? range?.end.ms ?? 0,
                            "beforeId": before?.id ?? period.map { $0.lastId + 1 } ?? 0,
                        ])
                    try Task.checkCancellation()
                    // Preserve the tail of a scrolled list when fresh events arrive at the top.
                    if !append, !reset, page > 48, results.isEmpty, let first = rows.first, let offset = batch.firstIndex(where: { $0.id == first.id }) {
                        wanted += offset
                    }
                    // A stale or mismatched file cannot consume a result slot.
                    // Advance the cursor over the raw page, including skipped rows.
                    if pictures {
                        let verified = await Task.detached { batch.filter { Shots.imageSource($0) != nil } }.value
                        try Task.checkCancellation()
                        results.append(contentsOf: verified)
                    } else { results.append(contentsOf: batch) }
                    hasMore = batch.count == limit
                    before = batch.last
                }
                if live, linked == nil, let inspected, selected?.id == inspected, !results.contains(where: { $0.id == inspected }) {
                    // A burst can push the inspected item off the first page.
                    // Revalidate it rather than retaining a stale in-memory copy.
                    linked = try await memory.read("get", ["id": inspected], as: Entry?.self)
                    try Task.checkCancellation()
                }
                guard dashboardVisible, !suspended else { return }
                // A gesture may have started while this page was being read.
                if live && area == .activity && !activityAtTop {
                    if results != rows { activityWaiting = true }
                    return
                }
                if id != nil {
                    guard selected?.id == prior else { return }
                    clearPositions(); tree.clear(); activityPinned = false
                    area = target; filter = segment; search = ""; day = nil; hour = nil
                }
                // Follow the latest visit until the reader chooses an item.
                // Recheck at publication, since a click can land during the read.
                let follow = live && target == .activity && inspected == nil && selected?.id == rows.first?.id
                if append { rows.append(contentsOf: results) } else if rows != results { rows = results }
                if !append { unseenActivity.subtract(pending); activityWaiting = false }
                if !unseenActivity.isEmpty { unseenActivity.subtract(results.map(\.id)) }
                more = hasMore
                let choice: Entry?
                if reset {
                    let preferred = position?.selection ?? (restore ? prior : nil)
                    choice = linked ?? rows.first(where: { $0.id == preferred }) ?? rows.first
                    inspected = (linked?.id ?? position?.inspected) == choice?.id ? choice?.id : nil
                } else if follow {
                    choice = rows.first
                } else if let linked, linked.id == selected?.id, linked.rejected == selected?.rejected {
                    choice = linked
                } else if let selected {
                    choice = rows.first { $0.id == selected.id } ?? (append ? selected : rows.first)
                } else {
                    choice = rows.first
                }
                if inspected != choice?.id { inspected = nil }
                if selected != choice { selected = choice }
                displayed = area; displayedFilter = segment; displayedPinned = activityPinned
                if displayedPeriod != period { displayedPeriod = period }
                // Cache dates are known, but text, pins and session membership are not.
                unlinkedScreenshots = period == nil && !activityPinned && query.isEmpty && showsScreenshots
                    ? older.filter { range?.contains($0.saved) ?? true } : []
                if reset {
                    restoredOffset = position?.offset ?? 0
                    activityOffset = restoredOffset
                    activityAtTop = restoredOffset <= 1
                    revision &+= 1
                }
                loading = false
                if area == .activity && id != nil { try await tree.load(memory, range: nil) }
                if area == .activity && !append && hour == nil && (summaryAt.map { Date().timeIntervalSince($0) > 60 } ?? true) {
                    try await updateChart()
                }
            } catch is CancellationError {} catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }
    func loaded() async {
        while let active = refreshTask {
            await active.value
            if active == refreshTask { break }
        }
    }
    func inspect(_ id: Int64, commit: String? = nil) { refresh(reset: true, inspecting: id, commit: commit) }
    func refreshAfterImport(_ report: ImportReport, full: Bool) {
        if report.trimming == true { continueTrimming() }
        guard full || report.added > 0 || (report.updated ?? 0) > 0 else { return }
        summaryAt = nil; tree.invalidate()
        if area == .activity && !activityAtTop {
            if report.added > 0 || (report.updated ?? 0) > 0 { activityWaiting = true }
            return
        }
        if loading { refreshPending = true } else { refresh(live: true) }
    }
    func sync(full: Bool = true) {
        if suspended { watcher.checkSession() }
        guard !suspended, !clearing else { return }
        if importing { pendingSync = pendingSync || full; return }
        importing = true
        syncTask = Task {
            defer {
                importing = false
                syncTask = nil
                if pendingSync { pendingSync = false; sync() }
            }
            do {
                try Task.checkCancellation()
                // Before the import, which fails on a full disk: pictures do not wait for that.
                if full, let clean: Int64 = try? await memory.read("cleanTime") { Shots.prune(now: Date(timeIntervalSince1970: Double(clean) / 1000)) }
                let report = try await memory.importHistory(prefs, scope: full || count % 3 == 0 ? "all" : "agents")
                try Task.checkCancellation()
                var warnings = report.errors
                if area != .library { refreshAfterImport(report, full: full) }
                if full && prefs.library {
                    for root in repositories where !prefs.paused && prefs.library && !suspended && repositories.contains(root) {
                        let repo = URL(fileURLWithPath: root, isDirectory: true)
                        do {
                            let items = try await Task.detached(priority: .utility) { try Discovery.scan(repository: repo) }.value
                            guard !Task.isCancelled else { return }
                            if !suspended && prefs.library && !prefs.paused && repositories.contains(root) {
                                let _: Int = try await memory.read("patterns", ["patterns": try items.object(), "root": root])
                            }
                        } catch { warnings.append(repo.lastPathComponent + " · " + error.localizedDescription) }
                        try Task.checkCancellation()
                    }
                }
                syncWarnings = warnings
                if !prefs.paused { lastSynced = Date() }
                if area == .library { refreshAfterImport(report, full: full) }
            } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }
    // A lot past its days, or a history over its size, goes in short steps. Give the serial
    // writer back to new visits and draft changes between them. Paused, what is past its days still goes.
    private func continueTrimming() {
        guard trimTask == nil, !suspended else { return }
        trimTask = Task { [weak self] in
            defer { self?.trimTask = nil }
            do {
                while true {
                    try await Task.sleep(for: .seconds(1))
                    guard let self, !suspended else { return }
                    if importing { continue }
                    let more: Bool = try await memory.read("trim")
                    if !more { return }
                }
            } catch is CancellationError {} catch {
                self?.problem = error.localizedDescription
            }
        }
    }
    func reloadDictionary() async {
        do { dictionary = try await memory.read("dictionary") } catch { problem = error.localizedDescription }
    }

    func set(_ mutate: (inout Preferences) -> Void) {
        guard !configuring else { return }
        let old = prefs
        var next = old
        mutate(&next)
        guard next != old else { return }
        dismissEdit()
        configuring = true
        if !next.ask_claude { ClaudeSession.shared.close() }
        if next.custom_agents != old.custom_agents || next.custom_browsers != old.custom_browsers
            || next.paused || next.activity != old.activity || next.excluded_apps != old.excluded_apps
            || next.excluded_domains != old.excluded_domains || next.mail != old.mail || next.repositories != old.repositories
            || next.library != old.library || next.assist != old.assist || next.snippets != old.snippets
            || next.visible_text != old.visible_text || next.screenshots != old.screenshots
            || next.visuals != old.visuals || next.learning != old.learning || next.daily_review != old.daily_review
            || next.agents != old.agents || next.destinations != old.destinations || next.browser != old.browser || next.safari != old.safari
            || next.cross_project != old.cross_project || next.scope != old.scope || next.days != old.days
        {
            watcher.reset(restart: false); forgetDrafts?(); forgetReplies?(); staged = []
        } else if next.ask_claude != old.ask_claude || next.ask_codex != old.ask_codex {
            forgetDrafts?()
        }
        Task {
            defer { configuring = false }
            do {
                prefs = try await memory.read("configure", ["preferences": try next.object()])
                AppRecognition.apply(prefs)
                Shots.days = min(7, Double(prefs.days))
                if !prefs.daily_review || prefs.paused { setupReview = nil }
                clearPositions(); tree.clear(); displayedPeriod = nil; summaryAt = nil
                if old.screenshots && !prefs.screenshots {
                    do { try await Shots.reconcile(memory, clear: true) }
                    catch { problem = error.localizedDescription }
                } else if old.excluded_apps != prefs.excluded_apps || old.excluded_domains != prefs.excluded_domains
                    || old.visible_text && !prefs.visible_text || old.mail && !prefs.mail || prefs.days < old.days {
                    do { try await Shots.reconcile(memory) }
                    catch { problem = error.localizedDescription }
                }
                watcher.preferences = prefs
                configChanged?(prefs)
                await reloadDictionary()
                refresh()
                if started && !prefs.paused
                    && (old.paused || old.agents != prefs.agents || old.days < prefs.days
                        || old.browser != prefs.browser || old.safari != prefs.safari || old.mail != prefs.mail || old.library != prefs.library
                        || old.repositories != prefs.repositories)
                {
                    sync()
                }
            } catch { watcher.reset(restart: started); problem = error.localizedDescription }
        }
    }
    func binding<T>(_ path: WritableKeyPath<Preferences, T>) -> Binding<T> {
        Binding(get: { self.prefs[keyPath: path] }, set: { v in self.set { $0[keyPath: path] = v } })
    }
    func togglePause() { set { $0.paused.toggle() } }
    private func dismissEdit() {
        guard lastEdit != nil else { return }
        lastEdit = nil
        noticeTask?.cancel()
        message = ""
    }
    func notice(_ text: String, edit: (before: Entry, after: Entry)? = nil) {
        noticeTask?.cancel()
        lastEdit = edit
        message = text
        let duration = edit == nil ? 2.4 : 9.0
        noticeTask = Task {
            do { try await Task.sleep(for: .seconds(duration)); message = ""; lastEdit = nil } catch {}
        }
    }
    func undoEdit() {
        guard canUndoEdit, let edit = lastEdit else { return }
        save(edit.before, replacing: edit.after, undo: true)
    }
    func stage(_ item: Entry) {
        guard !item.conversation else { selected = item; return }
        if let n = staged.firstIndex(where: { $0.id == item.id }) {
            staged.remove(at: n)
        } else if staged.count < Draft.maxReferences && !item.rejected {
            staged.append(item)
        } else {
            notice("Choose up to four references.")
        }
    }
    @discardableResult func change(_ op: String, _ entry: Entry) -> Task<Void, Never> {
        dismissEdit()
        return Task {
            do {
                var fields: [String: Any] = ["id": entry.id]
                // Approve exactly what was on screen: an agent can still revise a pending proposal.
                if op == "pin" && entry.source == "memory" && !entry.pinned { fields["expected"] = entry.text }
                let ok: Bool = try await memory.read(op, fields)
                guard ok else { throw Failure("This item is unavailable for that action.") }
                if ["forget", "reject", "share"].contains(op) || (op == "pin" && entry.source == "memory" && entry.pinned) {
                    watcher.discard(entry)
                    staged.removeAll { $0.id == entry.id || $0.parent == entry.id }
                    forgetDrafts?()
                }
                if op == "forget" || op == "reject" {
                    clearPositions(); tree.invalidate(); summaryAt = nil
                    inspectorRevision &+= 1
                    // The links in a prompt stand above it and go with it.
                    let place = rows.prefix { $0.id != entry.id }.filter { op != "forget" || $0.parent != entry.id }.count
                    rows.removeAll { $0.id == entry.id || (op == "forget" && $0.parent == entry.id) }
                    // The next older item takes its place, so he can go on from there.
                    if selected?.id == entry.id || (op == "forget" && selected?.parent == entry.id) {
                        selected = rows.indices.contains(place) ? rows[place] : rows.last
                    }
                }
                refresh()
                if entry.kind == "correction" || op == "forget" || op == "reject" { await reloadDictionary() }
            } catch { problem = error.localizedDescription }
        }
    }
    func addRepository() {
        guard prefs.library && !prefs.paused else { problem = "Enable Local Git projects in Settings → Sources first."; return }
        let chooser = NSOpenPanel()
        chooser.canChooseDirectories = true; chooser.canChooseFiles = false
        chooser.prompt = "Index folder"
        guard chooser.runModal() == .OK, let url = chooser.url?.resolvingSymlinksInPath() else { return }
        guard FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path)
        else { problem = "Choose a Git repository’s root folder."; return }
        guard !repositories.contains(url.path) else { notice("Project is already in the Library."); return }
        set { $0.repositories = repositories + [url.path] }
    }
    @discardableResult func save(_ item: Entry, replacing original: Entry? = nil, undo: Bool = false) -> Task<Void, Never> {
        guard !saving else { return Task {} }
        dismissEdit()
        saving = true
        return Task {
            defer { saving = false }
            do {
                if item.id > 0 {
                    guard let original, original.id == item.id else { throw Failure("Open the item again to edit it.") }
                    let _: Bool = try await memory.read("edit", ["id": item.id, "body": item.text, "expected": original.text])
                    staged.removeAll { $0.id == item.id || $0.parent == item.id }
                    forgetDrafts?()
                } else if item.kind == "note" {
                    guard try await memory.remember(item) != nil else { throw Failure("This note was excluded or recording is paused.") }
                } else {
                    let _: Int64 = try await memory.read("saveMemory", ["event": try item.object()])
                }
                await reloadDictionary()
                guard dashboardVisible, !suspended else { return }
                editing = nil
                if item.id > 0, let original {
                    refresh()
                    if undo {
                        notice("Edit undone")
                    } else if item.source == "memory", !configuring, item.text != original.text {
                        notice(item.kind == "correction" ? "Spelling saved" : "Memory saved", edit: (original, item))
                    }
                } else {
                    show(item.kind == "note" ? .library : .memory, filter: item.kind == "correction" ? "spellings" : nil)
                }
            } catch { problem = error.localizedDescription }
        }
    }
    func clear() {
        guard !configuring else { return }
        configuring = true; clearing = true
        pendingSync = false; syncTask?.cancel(); trimTask?.cancel()
        watcher.reset(restart: false); forgetDrafts?(); forgetReplies?()
        let profile = Profile.of(memory)
        profile.invalidate()
        unload(); dictionary = []; summary = Summary()
        Task {
            defer {
                clearing = false; configuring = false
                watcher.reset(restart: started)
                configChanged?(prefs)
                refresh(reset: true)
            }
            do {
                let _: Bool = try await memory.read("clear")
                try await Shots.reconcile(memory, clear: true)
                notice("Local history cleared")
            } catch {
                problem = error.localizedDescription
                await reloadDictionary()
            }
            await profile.load()
        }
    }
    func reopen(_ e: Entry) {
        guard let url = URL(string: e.url), ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil,
            NSWorkspace.shared.open(url)
        else {
            problem = "No accessible web address for this item."; return
        }
    }
    func copy(_ text: String) {
        if Clipboard.copy(text) { notice("Copied") } else { problem = "Couldn’t copy this selection." }
    }
    func drag(_ item: Entry) -> NSItemProvider {
        drag(staged.contains(where: { $0.id == item.id }) ? staged : [item])
    }
    func drag(_ all: [Entry]) -> NSItemProvider {
        let provider = NSItemProvider()
        let sources = Array(all.prefix(Draft.maxReferences))
        guard !sources.isEmpty, !prefs.paused, !configuring, !sources.contains(where: { $0.rejected || $0.id <= 0 || $0.conversation }) else { return provider }
        // A drop can arrive after a pause, revocation or deletion.
        provider.registerObject(ofClass: NSString.self, visibility: .all) { [weak self] complete in
            Task { @MainActor in
                do {
                    guard let self, !self.suspended, !self.configuring, !self.prefs.paused else { throw Failure("Sharing is paused.") }
                    try await self.memory.checkSources(sources)
                    if self.prefs.referenceImages { Shots.keep(sources) }
                    let payload = Draft.compose("", sources.map(Reference.chosen), terminal: true, screenshots: self.prefs.referenceImages)
                    guard !self.suspended, !self.configuring, !self.prefs.paused, Draft.canPasteIntoTerminal(payload) else {
                        throw Failure("Review these references before sharing.")
                    }
                    complete(payload.trimmingCharacters(in: .whitespaces) as NSString, nil)
                } catch { complete(nil, error) }
            }
            return nil
        }
        return provider
    }
}
