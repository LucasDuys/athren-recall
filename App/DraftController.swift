import AppKit
import AVFoundation
import Carbon
import Combine

// An offer that ran out unanswered: the same sources stay quiet for the rest of that draft in that field, also after a
// look at another app. One he took is not ignored, whatever became of the insert.
@MainActor struct IgnoredOffer {
    private var past: (draft: String, field: AXUIElement?, sources: Set<String>)?
    private var taken = false

    static func same(_ a: AXUIElement?, _ b: AXUIElement?) -> Bool { a.flatMap { a in b.map { CFEqual(a, $0) } } ?? (a == nil && b == nil) }
    mutating func take() { taken = true }
    mutating func end() { taken = false }
    mutating func ranOut(_ draft: String, _ field: AXUIElement?, _ sources: Set<String>) {
        if !taken { past = (draft, field, sources) }
        taken = false
    }
    func covers(_ draft: String, _ field: AXUIElement?, _ sources: Set<String>) -> Bool {
        past.map { Ghost.sameDraft($0.draft, draft) && Self.same($0.field, field) && $0.sources.isSuperset(of: sources) } ?? false
    }
}

enum Surface { case hidden, review, listening, processing, typing, proposal, inserted, toast, capturing, destinations, sending }

@MainActor final class DraftController: ObservableObject {
    let model: Workspace
    private let voice = Voice()
    private var context = UUID()
    private var daily = DraftReview()
    private func observe(_ action: ReviewEvent.Action, _ items: [Reference] = [], count: Int? = nil, ms: Int = 0) {
        daily.observe(action, items, in: model, target: target, count: count, elapsed: ms)
    }
    private var matchTask: Task<Void, Never>?
    private let referenceCodex = ReplyWriter.Codex()
    private var dismissTask: Task<Void, Never>?
    private var following = false
    private var focusPreview: UUID?
    private var capture: Task<Void, Never>?
    private var cutoff: Int64 = 0
    private var words = [SpokenWord]()
    private var started: Int64 = 0
    private var originalSpeech = ""
    private var held = false
    private var priorDraft: Int64?
    private struct Receipt {
        let input: InputTarget
        let words: String
        let links: [Reference]
        let written: ContinuousClock.Instant
        let at = Date().ms
    }
    private var receipt: Receipt?
    private var delivery: Task<Void, Never>?
    // An insert is on its way. Its own paste changes the watched prompt and must not restart it.
    private var delivering = false
    @Published private(set) var sendIn = 0
    private var sending: Task<Void, Never>?
    private var sendKeys: Any?
    private var removed = Set<String>()
    private var chosen = Set<String>()
    private struct Edit {
        let prior: Reference?
        let generation: Int
    }
    private var edits = [String: Edit]()
    private var routeChoice: (example: RankingExample, generation: Int)?
    private(set) var target: InputTarget?
    @Published private(set) var surface = Surface.hidden
    @Published var prompt = ""
    @Published var references = [Reference]()
    @Published var busy = false
    @Published var hint = ""
    @Published var volume = [Double](repeating: 0, count: 24)
    @Published var interim = ""
    @Published var searching = false
    @Published private(set) var swapping: String?
    func sourcePicker(replacing id: String? = nil) {
        libraryQuery = ""; options = []; swapping = id
        searching = !searching || id != nil; hint = ""
    }
    @Published var libraryQuery = ""
    @Published var options = [Entry]()
    var present: ((Surface) -> Void)?
    var highlight: ((CGRect?) -> Void)?
    var ghost: Ghost?
    var selected: [Reference] { references.filter { $0.selected && !$0.needsConsent } }
    var terminal: Bool { target?.app.terminal == true }
    var composed: String {
        Draft.compose(prompt, references, terminal: terminal, files: target?.app.localFiles ?? true,
                      images: target?.takesImages == true, screenshots: model.prefs.referenceImages)
    }
    var canUndo: Bool { target?.canUndo == true }
    var available: Bool { !busy && trayChange == nil && target != nil && !unverified && (!selected.isEmpty || canUndo || !originalSpeech.isEmpty) }
    @Published private(set) var unverified = false
    @Published private(set) var correction: Entry?
    @Published private(set) var recoverable = false
    @Published private(set) var destinations = [DraftDestination]()
    private var routed = false
    // The unchanged draft last offered by a passive watch, so a revisit stays quiet.
    private var lastOffer: Int?
    // The cue only says "noticed": nothing to act on, so at most this long per draft, however long he types on.
    static var cueLimit = 3.0
    private var cue: (draft: String, field: AXUIElement?, end: Task<Void, Never>)?
    @Published private(set) var cueOver = false
    static var offerLimit = 8.0
    private var ignored = IgnoredOffer()
    // Whether the pointer rests on the pop-up, also before there is an offer to hold.
    private var pointed = false
    // Screenshots already pasted into this draft. Removing or restoring a link never pastes them again.
    private var attachedShots = Set<Int64>()
    // A native editor can confirm the text without exposing its attachment
    // tray. Keep attempts distinct from receipts and never paste them twice.
    private var nativeImageAttempts = Set<Int64>()
    enum TrayChange { case update, undo }
    @Published private(set) var trayChange: TrayChange?
    private var pendingImages = [PendingImage]()
    private var parkedReceipt = false
    @Published private(set) var canRetryImages = false
    // The first Tab of a double Tab is down: the dock lights its first key.
    @Published var tabArmed = false
    var destination: String { target?.app.name ?? "" }
    var isRecording: Bool { surface == .listening }
    // Learn an explicitly confirmed correction made in the destination, never a partial keystroke.
    func observeCorrection(in field: InputTarget) -> Bool {
        guard model.prefs.learning, !model.prefs.paused, !originalSpeech.isEmpty,
            surface == .inserted, !busy, target?.sameEditor(as: field) == true,
            let item = Vocabulary.correction(from: originalSpeech, to: field.prompt.components(separatedBy: Draft.marker)[0]),
            !model.dictionary.contains(where: { $0.title == item.title && $0.text == item.text })
        else { return false }
        cancel()
        correction = item
        show(.toast, after: 9)
        return true
    }

    func remember(_ item: Entry) {
        let token = context
        Task {
            do {
                let _: Int64 = try await model.memory.read("saveMemory", ["event": try item.object()])
                await model.reloadDictionary()
                if token == context { correction = nil; hint = "Spelling saved"; show(.toast, after: 2) }
                if model.dashboardVisible && model.area == .memory { model.refresh() }
            } catch { if token == context { correction = nil; fail(error.localizedDescription) } }
        }
    }

    init(_ model: Workspace) {
        self.model = model
        voice.level = { [weak self] value in
            guard let self else { return }
            self.volume.removeFirst(); self.volume.append(value)
        }
        voice.interim = { [weak self] value in self?.interim = value }
        voice.failure = { [weak self] error in self?.fail(error) }
        voice.stopped = { [weak self] in self?.release() }
        model.watcher.pointerChanged = { [weak self] point in
            guard let self, self.isRecording, point.rect.width <= 850, point.rect.height <= 560 else { return }
            self.highlight?(point.rect)
        }
        model.forgetDrafts = { [weak self] in Resolve.wider.clear(); Pointing.forget(); self?.cancel() }
    }

    private func show(_ next: Surface, after: Double? = nil, offered: [Reference]? = nil) {
        if next == .inserted, target?.app.isFront == false {
            parkReceipt()
            return
        }
        dismissTask?.cancel(); dismissTask = nil
        let same = surface == next
        if expanded && next != .proposal && next != .inserted { expanded = false }
        if next == .typing { startCue() }
        surface = next
        if !same { present?(next) }
        if next == .proposal || next == .review {
            observe(.offer, offered ?? references, ms: started == 0 ? 0 : Int(Date().ms - started))
        }
        let after = pointed && (next == .proposal || next == .inserted) ? after.map { max($0, Self.holdLimit) } : after
        // An open list waits for its owner; closing it restarts the timer.
        if let after, !expanded {
            dismissTask = Task {
                do {
                    // An insert under way ends the offer itself.
                    repeat { try await Task.sleep(for: .seconds(after)) } while next == .proposal && delivering
                    if next == .listening { release() }
                    else if next == .typing && busy { show(.hidden) } // Don't cancel a slow re-match.
                    else if next == .inserted && receipt != nil { parkReceipt() }
                    else {
                        if next == .proposal { observe(.timeout); ignored.ranOut(prompt, target?.field, choices) }
                        cancel()
                    }
                } catch {}
            }
        }
    }
    private var choices: Set<String> { Set(references.map { ($0.selected ? "+" : "") + $0.destination }) }
    var repeatsIgnored: Bool { ignored.covers(prompt, target?.field, choices) }
    private func startCue() {
        if let cue, Ghost.sameDraft(cue.draft, prompt), IgnoredOffer.same(cue.field, target?.field) { return }
        cue?.end.cancel()
        cueOver = false
        cue = (prompt, target?.field, Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Self.cueLimit)) } catch { return }
            self?.cueOver = true
        })
    }
    func cancel() {
        daily.begin(.typing)
        context = UUID(); held = false; following = false
        matchTask?.cancel(); capture?.cancel(); delivery?.cancel(); stopSending()
        voice.cancel(); model.watcher.dictating = false; highlight?(nil)
        target = nil; priorDraft = nil; receipt = nil; started = 0; unverified = false; correction = nil
        prompt = ""; hint = ""; interim = ""; originalSpeech = ""; references = []; words = []; cutoff = 0
        searching = false; swapping = nil; libraryQuery = ""; options = []; busy = false; delivering = false
        removed = []; chosen = []; recoverable = false; destinations = []; routed = false
        edits.removeAll(); routeChoice = nil; attachedShots = []; nativeImageAttempts = []; expanded = false
        trayChange = nil
        pendingImages.removeAll(); canRetryImages = false; parkedReceipt = false
        ghost?.withdraw()
        ignored.end()
        show(.hidden)
    }
    // Tab Tab on the ghost: insert now exactly what it named. It is his choice, so a
    // suggestion (mail, a call) goes in with his consent.
    func acceptLive(_ ids: [String]) {
        guard !busy, surface == .proposal, following, !ids.isEmpty, Set(ids).isSubset(of: references.map(\.id)),
            !references.contains(where: { ids.contains($0.id) && $0.entry.conversation }) else { return }
        following = false
        matchTask?.cancel()
        for i in references.indices {
            let named = ids.contains(references[i].id)
            references[i].selected = named
            if named { references[i].personalApproved = references[i].entry.personal; references[i].uncertain = false }
        }
        observe(.tab, selected)
        Sounds.play(.inserted)
        commit(automatic: true, passive: true, viaTab: true)
    }
    // Esc on the ghost: no insert for this draft.
    func dismissLive() {
        observe(.dismiss)
        if following { ghost?.decline(target) }
        cancel()
    }

    func dismissReview() {
        observe(.dismiss)
        cancel()
    }

    // The next edit invalidates both Tab and the pending insert immediately. Keep just
    // the neutral face through a short gap between matches, never stale source names.
    func resumedTyping() {
        guard following, !delivering, surface == .proposal || surface == .typing && dismissTask == nil else { return }
        observe(.edit)
        matchTask?.cancel()
        ghost?.withdraw()
        show(.typing, after: 0.42)
    }

    // The field is empty: he sent or cleared the draft, and the next one starts fresh.
    func clearedDraft() {
        cue?.end.cancel(); cue = nil; ignored = IgnoredOffer(); ghost?.newDraft()
        leftDraft()
    }

    // He sent, cleared or left the draft: nothing passive outlives it.
    func leftDraft() {
        if following || surface == .typing || surface == .proposal, !delivering { cancel(); return }
        if surface == .inserted, !busy, target?.sameField() == false { parkReceipt() }
    }

    // Keep an interrupted delivery recoverable, without showing the previous
    // editor's source names or retry button over a different conversation.
    private func parkReceipt() {
        expanded = false
        parkedReceipt = true
        show(.hidden, after: receipt != nil ? 60 : canRetryImages ? 30 : 8)
    }

    private func stopFollowing() {
        guard following else { return }
        following = false
        matchTask?.cancel()
        ghost?.withdraw(soft: false)
    }

    // Only the resolver's actual offer reaches this point. A pause reveals its action,
    // while the automatic deadline still runs from the original match.
    func presentLive(automatic: Bool, since match: ContinuousClock.Instant = .now, offered: [Reference]? = nil,
                     offer: () -> Ghost.Placement?) async throws -> Bool {
        let token = context
        following = true
        // Each early exit says why, so a pop-up that never inserts explains itself in the log.
        func dropped(_ why: String) -> Bool {
            draftLog.notice("live offer dropped: \(why, privacy: .public)")
            return false
        }
        // The same words matched again with the same outcome: what stands stays, and so does a Tab pressed meanwhile.
        if !automatic, surface == .proposal, let offered, ghost?.stands(offered, for: prompt) == true { return false }
        show(.typing)
        try await Task.sleep(for: .milliseconds(85))
        guard token == context, following, surface == .typing, dismissTask == nil else { return dropped("superseded") }
        if target?.app.isFront == false || model.prefs.paused { cancel(); return false }
        // A terminal can have no value-change notifications. Don't arm Tab on a
        // line that was sampled before the user continued typing.
        if terminal {
            // Ghostty caches its visible range for 500 ms. A second check against
            // the same cached slice can still authorize a truncated draft. Keep
            // the cue up, but only offer Tab after a fresh read can see the pause.
            func idle() -> TimeInterval {
                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
            }
            if target?.app.bundle == "com.mitchellh.ghostty", idle() < 0.53 {
                try await Task.sleep(for: .seconds(max(0, 0.53 - idle())))
            }
            guard token == context, following, surface == .typing, dismissTask == nil else { return dropped("superseded") }
            guard target?.app.isFront == true, !model.prefs.paused else { cancel(); return false }
            if idle() < Double(Date().ms - started) / 1000 {
                resumedTyping(); return dropped("typing resumed")
            }
        }
        let placement = offer()
        if placement == .dismissed { cancel(); return false }
        if placement == .stale { resumedTyping(); return dropped("terminal draft changed") }
        // Also for an automatic one: an insert that never starts must not leave it up.
        show(.proposal, after: Self.offerLimit, offered: placement == nil ? nil : offered)
        guard automatic else { return false }
        // Leave time to decline even when a fresh read consumed most of the delay.
        let deadline = max(match + .milliseconds(800), ContinuousClock.now + .milliseconds(430))
        try await Task.sleep(until: deadline, clock: .continuous)
        guard token == context, following, surface == .proposal else { return dropped("changed before the pause ended") }
        guard target?.app.isFront != false, !model.prefs.paused else { cancel(); return false }
        if placement != nil && ghost?.keys.ready != true { return dropped("Tab listener not ready") }
        following = false
        return true
    }

    // The references, opened in the pop-up. Only a click opens the list.
    @Published private(set) var expanded = false
    func expand() {
        guard surface == .proposal || surface == .inserted else { return }
        stopFollowing()
        expanded.toggle()
        holdReceipt(expanded)
    }
    private func setup(target: InputTarget?) {
        cancel()
        self.target = target
        started = Date().ms
        cutoff = started
    }
    // Trouble that has nothing to do with a draft, said where the other short notices are. Never over what he is doing here.
    func tell(_ message: String) {
        guard surface == .hidden, !busy, !isRecording else { return }
        hint = message
        show(.toast, after: 5)
    }
    private func fail(_ message: String) {
        model.watcher.dictating = false; highlight?(nil)
        busy = false; held = false
        hint = message
        if surface == .review && target != nil { return }
        show(.toast, after: 5)
    }
    private func focusSources(search: Bool) {
        guard !isRecording, !busy, !model.configuring else { return }
        guard !model.prefs.paused else { fail("Recall is paused."); return }
        if surface == .review { cancel(); return }
        let current = InputTarget(prefs: model.prefs, enhance: true, named: model.watcher.namedCodex)
        if let current, let target, current.sameEditor(as: target), surface == .proposal || surface == .inserted {
            review()
            if search && !unverified { sourcePicker() }
            return
        }
        let empty = search ? InputTarget(prefs: model.prefs, enhance: false, automatic: true) : nil
        guard let input = current ?? empty, !input.containsReferences,
            !input.app.terminal || input.suggestedSuffixOnly
        else {
            cancel()
            fail("Focus a draft in your agent, or select its text first.")
            return
        }
        setup(target: input)
        daily.begin(.manual)
        prompt = input.prompt
        if search {
            sourcePicker()
            show(.review)
        } else {
            show(.processing)
            suggest()
        }
    }

    // Hovering the pop-up keeps it up, for at most `holdLimit`: an exit that never came (the island's window changed
    // under a still pointer) must not keep Added up for good.
    static var holdLimit = 20.0
    func holdReceipt(_ entered: Bool) {
        pointed = entered
        guard surface == .inserted || surface == .proposal else { return }
        show(surface, after: entered ? Self.holdLimit : Self.offerLimit)
        if surface == .proposal { ghost?.hold(for: Int64((entered ? Self.holdLimit : Self.offerLimit) * 1000)) }
    }
    func adjust(_ id: String) {
        guard !busy, trayChange == nil else { return }
        if references.contains(where: { $0.id == id && $0.entry.conversation }) { review(); return }
        // One of the posts he may mean: his click is the choice, so it goes in as with Tab Tab.
        if surface == .proposal, Ghost.choice(references).contains(where: { $0.id == id }) { acceptLive([id]); return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        toggle(id)
        if canUndo { commit() }
    }

    func review() {
        if unverified { cancel(); return }
        observe(.openReview)
        stopFollowing()
        hint = ""
        show(.review)
    }

    // The destination owns its image tray. Appending a source preserves
    // the old order. Replacing, removing or reordering an image does not.
    private func preservesTray(_ items: [Reference]) -> Bool {
        guard !nativeImageAttempts.isEmpty else { return true }
        guard let receipt else { return false }
        let prior = receipt.links.compactMap(\.imageSource).map(\.id)
        guard nativeImageAttempts.isSubset(of: prior), let last = prior.lastIndex(where: nativeImageAttempts.contains) else { return false }
        return items.compactMap(\.imageSource).map(\.id).starts(with: prior[...last])
    }

    private func requireTrayChange(_ change: TrayChange) {
        stopFollowing()
        searching = false; hint = ""
        trayChange = change
        show(.review)
    }

    func confirmTrayCleared() {
        guard let change = trayChange, !busy, !unverified, surface == .review,
            let input = target, !model.configuring, !model.prefs.paused else { return }
        guard input.verifiedSnapshot() != nil else {
            hint = "Return to the unchanged draft in \(input.app.name)."
            return
        }
        trayChange = nil
        nativeImageAttempts.removeAll()
        pendingImages.removeAll()
        if change == .undo { undo() } else { commit() }
    }

    func command(_ key: Command, down: Bool) {
        if key == .speak {
            if down { if !held { beginVoice() } } else { release() }
            return
        }
        guard down, !isRecording, !busy else { return }
        AX.askAgain()
        switch key {
        case .sources: focusSources(search: true)
        case .enhance: focusSources(search: false)
        case .clip: saveClip()
        default: break
        }
    }

    private func beginVoice() {
        guard !busy, !isRecording, !model.configuring else { return }
        if model.prefs.paused { fail("Athren Recall is paused."); return }
        setup(target: InputTarget(prefs: model.prefs, enhance: false, dictation: true, named: model.watcher.namedCodex))
        held = true
        let token = context
        Task {
            do {
                if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                    _ = await AVCaptureDevice.requestAccess(for: .audio)
                }
                guard context == token, held else { return }
                matchTask?.cancel()
                volume = [Double](repeating: 0, count: 24); interim = ""; hint = ""
                try voice.start(locale: "en_US", hints: model.dictionary.map(\.text) + Vocabulary.developer)
                started = voice.began
                cutoff = started
                model.watcher.dictating = true
                show(.listening, after: 90)
            } catch { fail(error.localizedDescription) }
        }
    }
    func release() {
        held = false
        guard isRecording, voice.live else { return }
        model.watcher.dictating = false
        highlight?(nil)
        // Resolve the intended destination at release only when recording
        // began away from an editable field. Never retarget a captured draft.
        if target == nil {
            target = InputTarget(prefs: model.prefs, enhance: false, automatic: true, dictation: true, named: model.watcher.namedCodex)
        }
        cutoff = Date().ms
        let token = context
        let origin = Foreground.current
        show(.processing)
        busy = true
        Task {
            do {
                let spoken = try await voice.end()
                guard token == context else { return }
                let cleaned = Vocabulary.refine(spoken.text, corrections: model.dictionary)
                guard !cleaned.isEmpty else { fail("No speech detected."); return }
                originalSpeech = cleaned
                daily.begin(.voice)
                words = spoken.words
                prompt = cleaned
                busy = false
                guard let target, target.app.isFront else {
                    if self.target == nil, let origin { await offerDestinations(from: origin, token: token) }
                    else { keepSpeech() }
                    return
                }
                suggest()
            } catch { if context == token { fail(error.localizedDescription) } }
        }
    }

    #if RECALL_DESKTOP_TEST
        // The VM ladder has no microphone: start from finished dictation, as release() does.
        func testDictation(_ text: String) {
            setup(target: nil)
            originalSpeech = text; prompt = text; cutoff = Date().ms
            daily.begin(.voice)
            let token = context
            Task { if let origin = Foreground.current { await offerDestinations(from: origin, token: token) } }
        }
    #endif

    private func keepSpeech(_ message: String = "Draft kept. Focus an agent to insert.") {
        guard !Session.locked, !model.prefs.paused else { cancel(); return }
        busy = false
        recoverable = true
        destinations = []
        hint = message
        show(.toast)
    }

    private func offerDestinations(from origin: Foreground, token: UUID) async {
        let prefs = model.prefs
        guard prefs.canRoute, origin.allowed(prefs), origin.isFront, !origin.terminal, !origin.agent, !origin.mail,
            AXIsProcessTrusted(), !Session.locked, !IsSecureEventInputEnabled() else { keepSpeech(); return }
        let choices = model.watcher.destinations.options(prefs: prefs)
        guard !choices.isEmpty else { keepSpeech(); return }
        if origin.browser {
            let page = await Task.detached { ChromeTab.glance(origin, prefs: prefs) }.value
            guard context == token else { return }
            guard page != nil else { keepSpeech(); return }
        }
        guard origin.isFront, !AX.secure(AX.node(origin.element, kAXFocusedUIElementAttribute)),
            AX.node(origin.element, kAXFocusedWindowAttribute) != nil
        else { keepSpeech(); return }
        let project = model.watcher.trail.recent.last(where: { $0.start <= cutoff && !$0.entry.project.isEmpty })?.entry.project ?? ""
        let plan = DestinationPlan.match(prompt, candidates: choices, recentProject: project, now: Date().ms)
        guard !plan.choices.isEmpty else { keepSpeech(); return }
        destinations = plan.choices
        recoverable = true
        if let id = plan.automatic, origin.isFront {
            chooseDestination(id, automatic: true)
        } else {
            observe(.routeChoice, count: destinations.count)
            show(.destinations)
        }
    }

    func chooseDestination(_ id: UUID) { chooseDestination(id, automatic: false) }

    private func chooseDestination(_ id: UUID, automatic: Bool) {
        guard recoverable, !busy, !originalSpeech.isEmpty, destinations.contains(where: { $0.id == id }) else { return }
        guard let origin = Foreground.current, origin.allowed(model.prefs),
            let editor = model.watcher.destinations.target(id, prefs: model.prefs)
        else { keepSpeech("Draft kept. That window is no longer available."); return }
        let comparison = destinationChoice(id)
        let token = context
        busy = true
        show(.processing)
        delivery = Task {
            do {
                let ready = try await editor.restoreEmptyEditor(from: origin, prefs: model.prefs)
                guard token == context, !Task.isCancelled, model.prefs.canRoute, ready.app.isFront else {
                    if token == context { keepSpeech() }
                    return
                }
                routeChoice = comparison
                target = ready; destinations = []; recoverable = false; busy = false; hint = ""; routed = true
                observe(automatic ? .routeAuto : .routeManual)
                suggest()
            } catch {
                if token == context { keepSpeech("Draft kept. Check the destination and try again.") }
            }
        }
    }

    func recoverSpeech() {
        guard recoverable, !busy, !model.prefs.paused, !Session.locked else { return }
        guard let input = InputTarget(prefs: model.prefs, enhance: false, automatic: true, dictation: true, named: model.watcher.namedCodex),
            input.canAutoInsert || input.app.terminal
        else {
            hint = "Place the cursor at the end of a supported agent draft."
            return
        }
        routeChoice = destinationChoice(nil)
        target = input; recoverable = false; destinations = []; routed = false; hint = ""
        show(.processing); suggest()
    }

    func assist(_ field: InputTarget, changed: Bool = true) {
        guard !recoverable, !model.configuring, surface != .review else { return }
        if parkedReceipt, let target, target.sameEditor(as: field), target.verifiedSnapshot() != nil {
            parkedReceipt = false
            show(.inserted, after: canRetryImages ? 30 : 8)
            return
        }
        if surface == .inserted, !busy, target?.sameEditor(as: field) == false { parkReceipt() }
        if delivering, target?.sameEditor(as: field) == true {
            draftLog.notice("assist skipped: delivering")
            return
        }
        if changed, field.pane == nil, !delivering, !expanded, model.prefs.assist, !model.prefs.paused,
            let last = receipt, last.written.duration(to: .now) < .seconds(60),
            field.continueDraft(from: last.input, words: last.words) {
            let history = priorDraft, attempted = nativeImageAttempts
            setup(target: field)
            receipt = last; priorDraft = history; nativeImageAttempts = attempted
            prompt = field.prompt
            following = true
            suggest(passive: true)
            return
        }
        if changed && observeCorrection(in: field) { return }
        let followingReceipt = (surface == .inserted || surface == .toast) && changed && !busy
        guard model.prefs.assist, !model.prefs.paused, field.canWatchDraft, field.prompt.count >= 7, field.prompt.count < 5000,
            !Draft.hasReferences(field.prompt), surface == .hidden || surface == .typing || surface == .proposal || followingReceipt
        else {
            if changed { leftDraft() }
            draftLog.notice("assist skipped: watch \(field.canWatchDraft) length \(field.prompt.count) surface \(String(describing: self.surface), privacy: .public)")
            return
        }
        // Keep our own undo out of the change observer. Its scope is the same
        // editor and receipt lifetime. Other windows can use identical wording.
        let same = target?.sameEditor(as: field) == true
        // A focus-only read may race a value-change notification for the
        // same dictation. Only a witnessed edit can promote that first
        // preview. Repeated notifications and our own undo stay suppressed.
        let witnessedEdit = changed && field.witnessed && !field.app.terminal && focusPreview == context
            && (surface == .hidden || surface == .proposal) && !expanded
        if same, prompt.utf16.elementsEqual(field.prompt.utf16), !(surface == .typing && dismissTask != nil), !witnessedEdit { return }
        if changed, same, following, surface == .typing || surface == .proposal {
            resumedTyping()
            context = UUID()
            daily.begin(.typing)
            target = field; started = Date().ms; cutoff = started
        } else {
            setup(target: field)
        }
        following = changed
        focusPreview = changed ? nil : context
        prompt = field.prompt
        suggest(passive: true, changed: changed)
    }

    private func suggest(passive: Bool = false, changed: Bool = true) {
        matchTask?.cancel()
        let token = context, text = prompt
        let sampled = ContinuousClock.now
        busy = true
        var ask: AskClaude.Asker?
        if target?.pane == nil, let provider = model.prefs.referenceProvider, Judge.scorer != nil {
            ask = { [weak self] request in
                await self?.askReference(request, provider: provider, token: token, draft: text) ?? nil
            }
            if provider == .claude { ClaudeSession.shared.warm() }
        }
        matchTask = Task {
            do {
                let destination = target
                var trail = await model.watcher.recent(through: cutoff).filter { destination?.owns($0) != true }
                if let change = destination?.revision, let receipt {
                    trail = change.evidence(trail, since: receipt.at)
                }
                try Task.checkCancellation()
                guard token == context, text == prompt else { return }
                let window = target?.agentWindow(prefs: model.prefs)
                let found = try await Resolve.gather(
                    memory: model.memory, prefs: model.prefs, prompt: destination?.revision?.addition ?? text,
                    project: target?.project ?? "", trail: trail, words: words,
                    start: started, now: cutoff, window: window,
                    onDirectPair: { [weak self] in
                        guard passive, changed, !Task.isCancelled, let self, self.context == token, self.prompt == text,
                            self.following, self.surface == .hidden, !self.expanded, !self.delivering,
                            self.model.prefs.assist, !self.model.prefs.paused, !self.model.configuring,
                            let input = self.target, input.revision == nil, input.canAutoInsert,
                            self.ghost?.suppresses(input) != true, input.sameField(),
                            window?.stillShowsTurn(input.agentWindow(prefs: self.model.prefs)) != false else { return }
                        self.show(.typing)
                    }, ask: ask)
                try Task.checkCancellation()
                guard context == token, text == prompt else { return }
                if destination?.pane != nil && destination?.matchesTerminalDraft != true ||
                    window?.stillShowsTurn(target?.agentWindow(prefs: model.prefs)) == false {
                    if !originalSpeech.isEmpty {
                        target = nil
                        references = []
                        keepSpeech("Draft kept. The conversation changed.")
                    } else if passive {
                        cancel()
                    } else {
                        fail("The conversation changed. Select the draft again.")
                    }
                    return
                }
                if passive, let change = destination?.revision, let last = receipt {
                    busy = false
                    let plan = change.plan(keeping: last.links, found: found, attempted: nativeImageAttempts)
                    #if RECALL_DESKTOP_TEST
                        let anchored = found.first.map { ref in trail.contains { $0.entry.id == ref.entry.id } } ?? false
                        print("Revision plan", last.links.count, found.count, found.filter(\.selected).count, plan?.count ?? 0,
                              "anchored", anchored, "editor", target?.canAutoInsert == true, target?.sameField() == true)
                    #endif
                    if plan == nil, !nativeImageAttempts.isEmpty, target?.sameField() == true,
                        change.plan(keeping: last.links, found: found, attempted: []) != nil {
                        hint = "Check the earlier image in \(destination?.app.name ?? "the draft"). Links unchanged."
                        following = false; show(.toast, after: 6); return
                    }
                    guard let next = plan,
                          let added = next.first(where: { link in !last.links.contains(where: { $0.destination == link.destination }) }),
                          trail.contains(where: { $0.entry.id == added.entry.id }),
                          target?.canAutoInsert == true, target?.sameField() == true else {
                        following = false; show(.hidden, after: 60); return
                    }
                    do { try await model.memory.checkSources(next.map(\.entry)) } catch {
                        draftLog.notice("revision: prior or new source changed")
                        throw error
                    }
                    try Task.checkCancellation()
                    guard token == context, target?.sameField() == true else { return }
                    references = next
                    let automatic = model.prefs.auto_insert
                        && Draft.automatic(added, trail: trail, start: started, crossProject: model.prefs.cross_project) != nil
                    let insert = try await presentLive(automatic: automatic, since: sampled, offered: next) {
                        ghost?.takesKeys() == true ? ghost?.offer(next, in: target, suggestion: !automatic) : nil
                    }
                    #if RECALL_DESKTOP_TEST
                        print("Revision offer", surface, insert, automatic, ghost?.keys.ready == true)
                    #endif
                    if insert, context == token, target?.sameField() == true { commit(automatic: true, passive: true) }
                    return
                }
                var result = references.filter { chosen.contains($0.id) }
                var sources = Set(result.map(\.destination))
                for var r in found.map(\.forReview) where !removed.contains(r.destination) && !sources.contains(r.destination) {
                    if result.filter(\.selected).count >= Draft.maxReferences { r.selected = false }
                    result.append(r); sources.insert(r.destination)
                }
                references = result
                busy = false
                // Kinds only (+ selected, ~ model-only, a window's app), never titles: says which rule a later offer came from.
                let kinds = found.map { ($0.selected ? "+" : "") + $0.entry.kind + ($0.modelOnly ? "~" : "") + ($0.entry.kind == "focus" ? ":" + $0.entry.app : "") }
                draftLog.notice(
                    "suggest: trail \(trail.count) found \(found.count) selected \(result.filter(\.selected).count) kinds \(kinds.joined(separator: ","), privacy: .public)")
                if target != nil {
                    if passive && (target?.app.isFront != true || ghost?.suppresses(target) == true) { cancel(); return }
                    if passive && found.isEmpty { noMatch(); return }
                    if passive && repeatsIgnored { noMatch(); return }
                    // Private conversations have a local preview only. Reading them
                    // never authorizes a paste, a Tab shortcut, or an optional send.
                    if let review = Ghost.review(references, passive: passive, draft: text) {
                        hint = review
                        show(passive ? .proposal : .review, after: passive ? 12 : nil)
                        return
                    }
                    let safe = selected.compactMap {
                        Draft.automatic($0, trail: trail, start: started, crossProject: model.prefs.cross_project)
                    }
                    // A watch the owner did not ask for follows live typing only when the draft
                    // points at something seen, and offers an unchanged draft once, only with safe links.
                    // "found 1 selected 0" in a chatgpt.com thread was irrelevant: only a reference the
                    // resolver itself selected may follow live typing.
                    let pointed = !selected.isEmpty && Pointing.pointsAtScreen(text)
                    // Mail, a call, another tab or an earlier prompt he names is only ever offered:
                    // ghost text that Tab adds, never an insert on the pause.
                    if passive && changed, let ghost, let input = target, input.canAutoInsert || input.pane != nil, input.app.isFront {
                        // A page the words picked that may not go in on its own: Tab adds it.
                        let offered = Ghost.live(references, draft: text, safe: safe)
                        if !offered.isEmpty, (input.pane != nil || offered.count > safe.count), ghost.takesKeys() {
                            // Tab accepts by ID. Keep the pointed link's stripped quote in the actual selection.
                            for link in safe {
                                if let i = references.firstIndex(where: { $0.id == link.id }) { references[i] = link }
                            }
                            _ = try await presentLive(automatic: false, offered: offered) { ghost.offer(offered, in: target, suggestion: true) }
                            return
                        }
                    }
                    // Two or three posts he may mean: listed for him to click, and Tab stays with the app.
                    let tied = Ghost.choice(references)
                    if passive && changed, safe.isEmpty, !tied.isEmpty, let ghost, let input = target, input.canAutoInsert || input.pane != nil, input.app.isFront, ghost.takesKeys() {
                        _ = try await presentLive(automatic: false, offered: tied) { ghost.list(tied, in: target) }
                        return
                    }
                    if passive && (changed ? safe.isEmpty && !pointed : safe.isEmpty) { noMatch(); return }
                    if passive && !changed {
                        var offer = Hasher(); offer.combine(target?.app.pid); offer.combine(text)
                        let key = offer.finalize()
                        guard key != lastOffer else { cancel(); return }
                        lastOffer = key
                        show(.proposal, after: 8); return
                    }
                    draftLog.notice(
                        "automatic: safe \(safe.count) canInsert \(self.target?.canAutoInsert == true) front \(self.target?.app.isFront == true) on \(self.model.prefs.auto_insert)")
                    if !safe.isEmpty || !originalSpeech.isEmpty {
                        if target?.canAutoInsert == true && target?.app.isFront == true {
                            for index in references.indices where references[index].selected {
                                if let link = safe.first(where: { $0.id == references[index].id }) { references[index] = link; continue }
                                references[index].selected = false; references[index].uncertain = true
                                references[index].reason = "Review before including"
                            }
                            if passive {
                                // Count matching time toward the terminal pause,
                                // but always leave a visible opportunity to decline.
                                // Unless he opted in, a strong match is only offered: Tab Tab adds it.
                                let insert = try await presentLive(
                                    automatic: model.prefs.auto_insert, since: terminal ? sampled : .now, offered: selected) {
                                    ghost?.takesKeys() == true ? ghost?.offer(selected, in: target) : nil
                                }
                                guard insert, token == context, text == prompt, target?.app.isFront == true else { return }
                            }
                            commit(automatic: true, passive: passive)
                        } else {
                            if target?.possiblePlaceholder == true {
                                hint = "Check that the Codex prompt is empty before inserting."
                            } else if target?.suggestedSuffixOnly == true {
                                hint = "Place the cursor at the end of the terminal prompt before inserting."
                            }
                            // An unrequested review never takes keyboard focus from the draft.
                            show(passive ? .proposal : .review, after: passive ? 8 : nil)
                        }
                    } else if references.isEmpty {
                        if passive { cancel(); return }
                        observe(.noMatch)
                        hint = "No confident reference. Your draft is unchanged."
                        show(.toast, after: 3.5)
                    } else {
                        show(passive ? .proposal : .review, after: passive ? 8 : nil)
                    }
                } else {
                    cancel()
                }
            } catch is CancellationError {} catch { if token == context { if passive { cancel() } else { fail(error.localizedDescription) } } }
        }
    }
    private func askReference(_ request: AskClaude.Request, provider: AgentHost, token: UUID, draft: String) async -> [Int]? {
        let prefs = model.prefs
        guard let observed = target, prefs.referenceProvider == provider, !prefs.paused,
              AskClaude.mayAsk(draft), request.draft.utf16.elementsEqual(
                Pointing.contextQuery(String((observed.revision?.addition ?? draft).prefix(5000))).utf16)
        else { return nil }
        let consent: AskClaude.Consent = { [weak self] in
            guard let self, !Task.isCancelled, self.context == token, self.prompt.utf16.elementsEqual(draft.utf16),
                  !self.model.configuring, !self.model.suspended, self.model.prefs == prefs,
                  let target = self.target, target === observed, target.agent || target.app.terminal, target.app.allowed(prefs)
            else { return false }
            return target.matchesReviewDraft()
        }
        guard consent() else { return nil }
        defer {
            // Drop this decision if a previously verified editor changed
            // while either provider was busy, even before a change notification.
            if !Task.isCancelled, context == token, target === observed, !observed.matchesReviewDraft() {
                if originalSpeech.isEmpty { cancel() }
                else {
                    matchTask?.cancel()
                    target = nil
                    references = []
                    keepSpeech("Draft kept. The conversation changed.")
                }
            }
        }
        // A failed reference request keeps the local result. Draft writing's
        // automatic provider choice never authorizes sending these pages.
        if provider == .codex {
            guard Date() >= referenceCodex.retry, let cli = referenceCodex.find() else { return nil }
            do {
                let picks = try await CodexReply.references(request, prefs: prefs, cli: cli, consent: consent)
                return consent() ? picks : nil
            } catch {
                if !(error is CancellationError) && !Task.isCancelled {
                    referenceCodex.rest((error as? CodexReply.Failure) == .limited ? 120 : 20)
                }
                return nil
            }
        }
        guard request.permitted(.claude, prefs: prefs) else { return nil }
        let reply = await ClaudeSession.shared.ask(AskClaude.message(request), pages: request.pages.count, consent: consent)
        // An ask for a draft that has since changed belongs to no decision.
        guard ![.resting, .skipped].contains(reply.outcome), consent() else { return nil }
        observe(.askClaude, count: request.pages.count)
        switch reply.outcome {
        case .answered: observe(.claudeAnswered, count: reply.picks?.count ?? 0, ms: reply.ms)
        case .timedOut: observe(.claudeTimeout, count: 0, ms: reply.ms)
        case .refused, .resting, .skipped: observe(.claudeRefused, count: 0, ms: reply.ms)
        }
        return reply.picks
    }
    private func noMatch() {
        if surface == .typing { resumedTyping() } else { cancel() }
    }
    private func destinationChoice(_ choice: UUID?) -> (RankingExample, Int)? {
        guard surface == .destinations, model.prefs.learning, model.prefs.canRoute,
            let example = RankingExample.destination(destinations, chosen: choice, prompt: prompt, now: Date().ms)
        else { return nil }
        return (example, model.rankingGeneration)
    }

    // Keep only the net effect of a deliberate edit. A second toggle cancels
    // the first. Hover, auto-insertion and a dismissed picker are not labels.
    private func changing(_ old: Reference?, to id: String) {
        guard model.prefs.learning, !model.prefs.paused else { return }
        let prior = edits.removeValue(forKey: old?.id ?? id)
        if edits.count < 8 {
            edits[id] = prior ?? Edit(prior: old?.selected == true ? old : nil, generation: model.rankingGeneration)
        }
    }

    private func compareEdits(for token: UUID, project: String) async {
        let generation = model.rankingGeneration
        var choices = [RankingExample]()
        if let routeChoice, routeChoice.generation == generation { choices.append(routeChoice.example) }
        for ref in references {
            guard let edit = edits[ref.id], edit.generation == generation else { continue }
            if let example = RankingExample.reference(
                from: edit.prior, to: ref.selected ? ref : nil, prompt: prompt, project: project, now: Date().ms)
            { choices.append(example) }
        }
        edits.removeAll(); routeChoice = nil
        for choice in choices {
            guard context == token, generation == model.rankingGeneration, model.prefs.learning, !Task.isCancelled else { break }
            _ = try? await choice.record(in: model.memory)
        }
    }

    func toggle(_ id: String) {
        guard let i = references.firstIndex(where: { $0.id == id }) else { return }
        if references[i].entry.conversation && surface != .review { review(); return }
        if references[i].selected {
            removed.insert(references[i].destination)
            chosen.remove(id)
        } else {
            guard selected.count < Draft.maxReferences else { hint = "Choose up to four references."; return }
            chosen.insert(id); removed.remove(references[i].destination)
        }
        changing(references[i], to: id)
        observe(references[i].selected ? .remove : .choose, [references[i]])
        references[i].selected.toggle()
        references[i].personalApproved = references[i].entry.personal && references[i].selected
        references[i].uncertain = false
        references[i].reason = references[i].selected ? "Chosen by you" : "Removed"
        hint = ""
    }
    func choose(_ candidate: Target, for id: String) {
        guard !candidate.entry.conversation else { return }
        guard let i = references.firstIndex(where: { $0.id == id }) else { return }
        if !references[i].selected && selected.count >= Draft.maxReferences { hint = "Choose up to four references."; return }
        removed.insert(references[i].destination)
        changing(references[i], to: id)
        observe(.swap, [references[i]])
        references[i].choose(candidate); chosen.insert(id); removed.remove(references[i].destination)
    }
    func attach(_ item: Entry) {
        guard !item.rejected else { return }
        var ref = item.conversation ? Reference(entry: item).forReview : Reference.chosen(item)
        if let cue = item.cue, !cue.isEmpty {
            ref.label = item.phrase; ref.wordTime = item.cueSeconds
            if ["page", "post", "click"].contains(item.kind) { ref.quote = "" }
        }
        if let swapping, let i = references.firstIndex(where: { $0.id == swapping }) {
            guard references[i].selected || selected.count < Draft.maxReferences else { hint = "Choose up to four references."; return }
            guard !references.contains(where: { $0.id != swapping && ($0.id == ref.id || $0.destination == ref.destination) }) else {
                hint = "Already in this draft."; return
            }
            ref.label = references[i].label; ref.wordTime = references[i].wordTime
            if ["page", "post", "click"].contains(item.kind) { ref.quote = "" }
            removed.insert(references[i].destination); removed.remove(ref.destination)
            chosen.remove(swapping); chosen.insert(ref.id)
            changing(references[i], to: ref.id)
            observe(.swap, [references[i]])
            references[i] = ref; self.swapping = nil
        } else if let match = references.first(where: { $0.destination == ref.destination }) {
            if !match.selected && !match.entry.conversation { toggle(match.id) }
        } else {
            guard selected.count < Draft.maxReferences else { hint = "Choose up to four references."; return }
            chosen.insert(ref.id)
            removed.remove(ref.destination)
            changing(nil, to: ref.id)
            observe(.add, [ref])
            references.append(ref)
        }
        searching = false; hint = ""
    }
    func search(_ text: String) async {
        do {
            if !text.isEmpty { try await Task.sleep(for: .milliseconds(120)) }
            let items: [Entry] = try await model.memory.read("list", ["filter": "search", "query": text, "limit": 20])
            try Task.checkCancellation()
            options = items
        } catch is CancellationError {} catch { hint = error.localizedDescription }
    }

    func commit(automatic: Bool = false, passive: Bool = false, viaTab: Bool = false) {
        guard available, !model.configuring else { return }
        guard let input = target, !model.prefs.paused else { cancel(); return }
        // The entire terminal shares one AX field. Only a deliberate Tab Tab
        // or a manual review can accept a link in a split pane.
        guard input.pane == nil || viaTab || !automatic && !passive else { cancel(); return }
        let token = context, original = prompt, items = selected
        guard preservesTray(items) else {
            if automatic || passive {
                following = false; hint = "Check images in \(input.app.name). Links unchanged."
                show(.toast, after: 6)
            } else {
                requireTrayChange(.update)
            }
            return
        }
        if items.contains(where: { $0.entry.conversation }) {
            guard !automatic, !passive, surface == .review, model.prefs.visible_text, model.prefs.activity,
                  items.filter({ $0.entry.conversation }).allSatisfy({ $0.entry.kind == "message" && $0.entry.id > 0 && !$0.quote.isEmpty && !Draft.suspicious($0.quote) })
            else { hint = "Review the available message excerpt first."; return }
        }
        let activity = InputActivity()
        if input.suggestedSuffixOnly, !original.utf16.elementsEqual(input.prompt.utf16) {
            hint = "Athren Recall can only append links here. Edit the line in your terminal."
            return
        }
        if input.canRevertSuffix {
            // A user changed the source selection on a verified Codex receipt.
            // First restore the untouched original. Never stack two blocks.
            if !automatic && !passive { revert(replace: !items.isEmpty) }
            return
        }
        canRetryImages = false
        ghost?.withdraw(soft: false)
        if !items.isEmpty && !viaTab { observe(automatic ? .automatic : .manual, items) }
        observe(.attempt, items)
        busy = true; hint = ""; delivering = true; ignored.take()
        delivery = Task {
            defer { if token == context { delivering = false } }
            do {
                let verified: Bool
                try await model.memory.checkSources(items.map(\.entry) + items.compactMap(\.imageWindow))
                try Task.checkCancellation()
                let sources = model.prefs.referenceImages ? items.prefix(Draft.maxReferences).compactMap(\.imageSource) : []
                // A page just left can still be in its picture check. Let that picture land first.
                if input.canAttach {
                    let waited = await Shots.waitForChecks(sources.map(\.id))
                    if waited >= .milliseconds(25) {
                        draftLog.notice("insert waited \(Int(waited / .milliseconds(1)), privacy: .public) ms for a picture check")
                        try Task.checkCancellation()
                    }
                }
                guard !model.prefs.paused else { cancel(); return }
                if automatic && !input.app.isFront { throw Failure("Destination changed. Nothing inserted.") }
                if input.app.terminal && activity != InputActivity() { throw Failure("Input changed. Nothing inserted.") }
                // Only a draft containing a literal local path needs a file now.
                // Stage clipboard images in memory until the text is verified.
                if input.app.localFiles && !input.takesImages { Shots.keep(sources) }
                var delivered = attachedShots.union(nativeImageAttempts)
                pendingImages = input.canAttach ? sources.filter { delivered.insert($0.id).inserted }.compactMap { PendingImage.stage($0) } : []
                for source in sources where input.canAttach && !attachedShots.contains(source.id) && !pendingImages.contains(where: { $0.id == source.id }) {
                    draftLog.notice("picture \(source.id, privacy: .public) missing at insert, capture running \(Shots.capturing(source.id), privacy: .public)")
                }
                let payload = Draft.compose(input.suggestedSuffixOnly ? "" : original, items, terminal: input.app.terminal,
                                            files: input.app.localFiles, images: input.takesImages, queued: pendingImages.map(\.id),
                                            screenshots: model.prefs.referenceImages)
                if payload.isEmpty { observe(.failed); busy = false; hint = "Select a reference to append."; return }
                // A terminal has no settable text and some Chromium editors refuse the
                // accessibility write. Paste only after the same field, text and caret check.
                // A terminal prompt only takes a paste, after the same window, field and prompt checks.
                Draft.wrote(items)
                verified = try await input.insert(payload, allowPaste: !routed || input.app.terminal, activate: !automatic && !routed)
                guard token == context else { return }
                let expectedImages = pendingImages.count
                var complete = verified
                if verified, expectedImages > 0 {
                    complete = await attachRemaining(input, token: token, items: items, firstAttempt: true)
                    guard token == context else { return }
                    draftLog.notice("confirmed \(expectedImages - self.pendingImages.count) of \(expectedImages) screenshots")
                }
                // Attachments in a native tray cannot be verified or undone
                // via AX. Recheck the text separately so a source edit is
                // still possible without claiming the screenshots succeeded.
                complete = complete && nativeImageAttempts.isEmpty
                observe(complete ? .verified : .unverified, items)
                unverified = !complete && (!verified || input.app.terminal || input.verifiedSnapshot() == nil)
                if complete && !items.isEmpty { model.watcher.delivered(through: cutoff) }
                var recordError = false
                if !model.prefs.paused && model.prefs.agents
                    && (verified || !originalSpeech.isEmpty || (!passive && input.app.terminal))
                {
                    do {
                        let e = Entry(
                            kind: originalSpeech.isEmpty ? "prompt" : "voice", app: input.app.name,
                            title: complete ? "Inserted prompt" : "Unverified draft", text: original,
                            project: input.project)
                        // Keep a recoverable voice transcript even on an unreadable
                        // field, but credit no source until the text is verified.
                        let saved = try await model.memory.remember(e, references: verified ? items.map(\.attribution) : [], replacing: priorDraft)
                        guard token == context else { return }
                        priorDraft = saved?.id ?? priorDraft
                        if complete, saved != nil { await compareEdits(for: token, project: input.project) }
                        model.changed()
                    } catch { recordError = true }
                }
                guard token == context else { return }
                busy = false
                // Recall heard the dictation itself, or saw the field empty before he wrote in it.
                let seen = input.witnessed || !originalSpeech.isEmpty && input.startedEmpty
                receipt = nil
                if verified, !unverified, !input.app.terminal, !items.isEmpty, !items.contains(where: { $0.entry.personal }),
                    input.verifiedSnapshot() != nil {
                    receipt = Receipt(input: input, words: original, links: items, written: .now)
                }
                if complete, automatic, input.revision == nil, AutoSend.allowed(model.prefs, key: input.sendKey, seen: seen, prompt: input.prompt), let expected = input.verifiedSnapshot() {
                    countdown(input, expected: expected)
                    return
                }
                if verified, automatic, input.sendKey.map(model.prefs.auto_send.contains) == true {
                    draftLog.notice("send: skipped, seen \(seen)")
                }
                if verified && !complete {
                    hint = canRetryImages ? "\(pendingImages.count) image\(pendingImages.count == 1 ? "" : "s") pending" : "Check images in " + input.app.name
                    show(.inserted, after: canRetryImages ? 30 : 12)
                } else if !verified {
                    hint = "Check the draft in " + input.app.name + "."; show(.inserted, after: 12)
                } else if recordError {
                    hint = "Inserted. Local history couldn’t be updated."; show(.inserted, after: 7)
                } else if model.prefs.instant && automatic && !references.contains(where: \.uncertain) {
                    if receipt != nil { parkReceipt() } else { cancel() }
                } else {
                    show(.inserted, after: 8)
                }
            } catch {
                // Failure messages are fixed strings, never draft or source text.
                draftLog.notice("insert failed: \((error as? Failure)?.message ?? String(describing: type(of: error)), privacy: .public)")
                if token == context {
                    observe(.failed)
                    busy = false
                    if passive {
                        if target?.app.isFront == true { show(.proposal, after: 6) } else { cancel() }
                    } else if routed && !input.canUndo {
                        keepSpeech("Check the draft in \(input.app.name). Dictation kept.")
                    } else {
                        fail(error.localizedDescription)
                    }
                }
            }
        }
    }
    // A clipboard write is not a receipt. Only remove the head of the queue
    // after its image is visible. An uncertain paste cannot be repeated safely.
    private func attachRemaining(_ input: InputTarget, token: UUID, items: [Reference], firstAttempt: Bool = false) async -> Bool {
        canRetryImages = false
        let queue = pendingImages
        for image in queue {
            guard token == context, !Task.isCancelled, model.prefs.referenceImages else { return false }
            do { try await model.memory.checkSources(items.map(\.entry) + items.compactMap(\.imageWindow)) } catch { return false }
            guard token == context, !Task.isCancelled, model.prefs.referenceImages else { return false }
            if firstAttempt && image.id == queue.first?.id {
                for staged in queue { staged.persist() }
            }
            let status = await input.attach(image)
            guard token == context else { return false }
            switch status {
            case .verified:
                attachedShots.insert(image.id)
                pendingImages.removeFirst()
            case .blocked:
                canRetryImages = input.takesImages && image.intact()
                return false
            case .unverified:
                if input.app.terminal { return false }
                nativeImageAttempts.insert(image.id)
            }
        }
        return pendingImages.isEmpty
    }

    func retryImages() {
        guard canRetryImages, !busy, let input = target, model.prefs.referenceImages else { return }
        input.retryFromCurrentInteraction()
        observe(.retry, count: pendingImages.count)
        let token = context
        busy = true; delivering = true; canRetryImages = false
        hint = "Checking draft"
        delivery = Task {
            if input.app.bundle == "com.mitchellh.ghostty" {
                do { try await Task.sleep(for: .milliseconds(530)) } catch { return }
                guard token == context else { return }
            }
            let ok = await attachRemaining(input, token: token, items: selected)
            guard token == context else { return }
            busy = false; delivering = false; unverified = !ok
            observe(ok ? .retryVerified : .retryUnverified, selected)
            if ok { model.watcher.delivered(through: cutoff) }
            hint = ok ? "Images added" : canRetryImages ? "Return to the same draft" : "Check images in " + input.app.name
            show(.inserted, after: ok ? 6 : 20)
        }
    }

    private func countdown(_ input: InputTarget, expected: String) {
        let token = context
        show(.sending)
        draftLog.notice("send: countdown \(AutoSend.seconds) s")
        // Any key cancels, Escape included: typing in the field means he is not done.
        sendKeys = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] _ in
            Task { @MainActor in if self?.surface == .sending { self?.cancelSend() } }
        }
        sending = Task {
            let finished = await AutoSend.countdown(from: AutoSend.seconds) { sendIn = $0 }
            guard finished, token == context, surface == .sending else { return }
            stopSending()
            let fresh = await input.refreshScreen()
            guard token == context else { return }
            do {
                guard fresh else { throw Failure("Prompt couldn’t be verified. Nothing sent.") }
                try input.pressReturn(expecting: expected)
                draftLog.notice("send: pressed Return")
                cancel()
            } catch {
                draftLog.notice("send: not sent, the draft changed")
                hint = (error as? Failure)?.message ?? "Nothing sent."
                show(.toast, after: 4)
            }
        }
    }
    func cancelSend() {
        guard surface == .sending else { return }
        stopSending()
        draftLog.notice("send: cancelled")
        show(.inserted, after: 8)
    }
    private func stopSending() {
        sending?.cancel(); sending = nil
        if let sendKeys { NSEvent.removeMonitor(sendKeys); self.sendKeys = nil }
    }

    func undo() {
        guard !busy, trayChange == nil, !unverified else { return }
        if !nativeImageAttempts.isEmpty { requireTrayChange(.undo); return }
        revert(replace: false)
    }

    private func revert(replace: Bool) {
        guard !busy, let input = target, canUndo else { return }
        busy = true; delivering = true
        ghost?.decline(input)
        let token = context
        delivery = Task {
            do {
                if replace { try await model.memory.checkSources(selected.map(\.entry)) }
                guard token == context else { return }
                guard !model.prefs.paused else { cancel(); return }
                try await input.undo()
                guard token == context else { return }
                if !replace { observe(.undo) }
                receipt = nil
                if replace {
                    busy = false; delivering = false
                    attachedShots.removeAll(); pendingImages.removeAll()
                    commit()
                    return
                }
                if let priorDraft { let _: Bool = try await model.memory.read("forget", ["id": priorDraft]); model.changed() }
                guard token == context else { return }
                priorDraft = nil; busy = false; delivering = false
                hint = nativeImageAttempts.isEmpty ? "Undone" : "Text undone · check attachments"
                show(.toast, after: nativeImageAttempts.isEmpty ? 2 : 5)
            } catch {
                guard token == context else { return }
                delivering = false
                fail(error.localizedDescription)
            }
        }
    }

    func saveClip() {
        guard model.prefs.visuals, !model.prefs.paused, !model.configuring else { return }
        setup(target: nil)
        let token = context
        capture = Task {
            do {
                guard let focus = await model.watcher.focusTarget(type: .clip), Draft.permitsImage(focus.entry)
                else { throw Failure("Point to a permitted control or animation.") }
                guard token == context else { return }
                show(.capturing)
                let clip = try await model.watcher.captureClip(focus)
                try Task.checkCancellation()
                guard token == context, let check = await model.watcher.focusTarget(type: .clip), check.pid == focus.pid,
                    check.entry.url == focus.entry.url, check.entry.title == focus.entry.title,
                    check.tabID == focus.tabID, Draft.permitsImage(check.entry)
                else { throw Failure("The source changed. Clip discarded.") }
                var e = focus.entry
                e.kind = "clip"; e.title = String((e.text.isEmpty ? e.title : e.text).prefix(180)); e.text = clip.summary
                let id: Int64 = try await model.memory.read("clip", ["event": try e.object(), "details": try clip.object()])
                // The store timestamps and sanitizes the clip on completion.
                // Use that exact row for a later draft's validity check.
                guard token == context, let saved: Entry = try await model.memory.read("get", ["id": id], as: Entry?.self),
                      token == context, model.prefs.visuals, !model.prefs.paused else { return }
                model.watcher.addClip(saved, from: focus)
                model.changed(); hint = "Clip saved to Library"
                show(.toast, after: 3)
            } catch { if token == context { fail(error.localizedDescription) } }
        }
    }
}
