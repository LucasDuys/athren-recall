import Accessibility
import ApplicationServices
import ServiceManagement
import SwiftUI

// Four screens: agree and allow Accessibility, a first reply in a sample chat, the choice to have replies ready before a
// tap, and his own app. Everything else is asked when it is needed (Workspace.ask, Settings).
enum SetupStep: String, CaseIterable {
    case welcome, sample, prepare, app
    static let key = "RecallSetupStep", agreed = "seenDashboard", finished = "didCompleteRecallWelcome"

    // Who finished setup in any build never sees it again. Who quit halfway goes on where he was.
    static func initial(started: Bool, complete: Bool, replay: Bool, trusted: Bool = false, saved: String? = nil) -> Self? {
        if replay { return .welcome }
        if complete { return nil }
        guard started else { return .welcome }
        // He agreed on the first screen, and the permission came while Recall was closed.
        let step = saved.flatMap(Self.init) ?? .welcome
        return step == .welcome && trusted ? .sample : step
    }

    // Only Claude prepares replies, so with Codex there is nothing to choose.
    func next(claude: Bool) -> Self {
        switch self {
        case .welcome: .sample
        case .sample: claude ? .prepare : .app
        case .prepare, .app: .app
        }
    }

    var label: String {
        switch self {
        case .welcome: "Allow"
        case .sample: "Try it"
        case .prepare: "Ready before you tap"
        case .app: "Your app"
        }
    }
}

// Why Accessibility is missing where it worked before: switched off, or macOS no longer knows Recall after an update and
// keeps an entry that looks switched on.
enum AccessLoss: Hashable {
    case off, update
    static let key = "RecallAccessBuild"
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }

    // `had`: the last build that had it. 60 and older kept none, so there `finished` and a request he made have to do.
    static func of(trusted: Bool, had: String?, build: String, finished: Bool) -> Self? {
        guard !trusted, had != nil || finished else { return nil }
        return had == build ? .off : .update
    }
    static func now(trusted: Bool) -> Self? {
        let d = UserDefaults.standard
        return of(trusted: trusted, had: d.string(forKey: key), build: build,
                  finished: d.bool(forKey: SetupStep.finished) && d.bool(forKey: "requestedAccessibility") && !d.bool(forKey: MacAccess.later))
    }
}

@MainActor enum MacAccess {
    // He finished a setup that leaves tabs and pictures for later; he asked for Screen Recording from Screenshots.
    nonisolated static let later = "RecallAsksLater", returning = "RecallReturnsToScreenshots"
    // Once, and never over his work: not after a no, and not after an update that installed itself.
    static func returns(silent: Bool, allowed: Bool) -> Bool {
        defer { UserDefaults.standard.removeObject(forKey: returning) }
        return UserDefaults.standard.bool(forKey: returning) && allowed && !silent
    }
    static var wisprInstalled: Bool {
        ["com.electron.wispr-flow", "com.wisprflow.desktop"].contains {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
        }
    }

    static func settings(_ page: String) -> Bool {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + page) else { return false }
        return NSWorkspace.shared.open(url)
    }

    static func askForAccessibility() -> Bool {
        ask("requestedAccessibility", page: "Accessibility", granted: AXIsProcessTrusted()) { AX.trust() }
    }

    // Ask only while Recall's window is in front and nothing activates it afterwards,
    // so the system request stays on top. A request at launch opened behind Welcome.
    static func askForScreenRecording() -> Bool {
        ask("requestedScreenRecording", page: "ScreenCapture", granted: CGPreflightScreenCaptureAccess()) {
            CGRequestScreenCaptureAccess()
        }
    }

    // macOS shows its own request once. After that, open the matching Privacy pane.
    private static func ask(_ key: String, page: String, granted: Bool, request: () -> Void) -> Bool {
        guard !granted else { return true }
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: key) { return settings(page) }
        defaults.set(true, forKey: key)
        request()
        return true
    }

    struct Browser: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let pid: pid_t
        var allowed: Bool
    }

    static func browsers(_ prefs: Preferences) async -> [Browser] {
        let active = Foreground.chromium.compactMap { id -> Browser? in
            guard let app = Foreground(NSRunningApplication.runningApplications(withBundleIdentifier: id).first),
                app.allowed(prefs)
            else { return nil }
            return Browser(id: id, name: id == "com.google.Chrome" ? "Chrome" : app.name, pid: app.pid, allowed: false)
        }
        return await Task.detached {
            active.map { item in
                var browser = item
                browser.allowed = ChromeTab.access(item.pid)
                return browser
            }
        }.value
    }

    static func askBrowser(_ browser: Browser) async -> Bool {
        guard NSRunningApplication(processIdentifier: browser.pid)?.bundleIdentifier == browser.id else { return false }
        return await Task.detached { ChromeTab.access(browser.pid, ask: true) }.value
    }
}

// Whether Recall opens when he logs in: one switch, in Settings and on the last page of setup. Tests put their own in place
// of macOS.
@MainActor enum LoginItem {
    // Off for a new install: the user switches it on.
    static let startsOn = false
    static var status: () -> SMAppService.Status = { SMAppService.mainApp.status }
    static var change: (Bool) throws -> Void = { if $0 { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
    static var on: Bool { [.enabled, .requiresApproval].contains(status()) }
    static let offered = "RecallLoginOffered"
    // Once, and not for who finished setup before: what he chose himself stays.
    static func offer(startsOn: Bool = LoginItem.startsOn) {
        let defaults = UserDefaults.standard
        guard startsOn, !defaults.bool(forKey: SetupStep.finished), !defaults.bool(forKey: offered) else { return }
        defaults.set(true, forKey: offered)
        try? change(true)
    }
}
struct LoginSwitch: View {
    var setup = false
    let failed: (String) -> Void
    @State private var on = false
    var body: some View {
        Toggle("Open at login", isOn: Binding(get: { on }, set: { value in
            do {
                try LoginItem.change(value)
                if value, LoginItem.status() == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            } catch { failed(error.localizedDescription) }
            on = LoginItem.on
        })).toggleStyle(.switch).controlSize(.small)
            .onAppear { if setup { LoginItem.offer() }; on = LoginItem.on }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in on = LoginItem.on }
    }
}

enum PracticeExample {
    static let prompt = "Use that animation on the sidebar."
    static let post = Entry(
        id: 1, at: 0, kind: "post", app: "Google Chrome", title: "Timeline animation",
        url: "https://x.com/floanimates/status/2130000000000000042", source: "screen")
    static let sidebar = Entry(
        id: 2, at: 0, kind: "page", app: "Google Chrome", title: "Reports sidebar",
        url: "https://app.athren.example/components", project: "Athren", source: "screen")

    static func resolve(_ text: String) -> [Reference] {
        let now: Int64 = 20_000
        let trail = [post, sidebar].enumerated().map { n, entry in
            var item = entry
            item.at = now - (n == 0 ? 5600 : 2100)
            return Target(entry: item, start: item.at, end: item.at + 1000, type: .glance)
        }
        return Pointing.resolve(text, start: now, trail: trail, now: now)
    }
}

// What the setup window shows now. One place decides, so every state can be drawn and checked.
enum SetupFace: Hashable {
    // macOS runs a hidden copy from a random place when he opens Recall where the download landed.
    static let misplaced = Bundle.main.bundlePath.contains("/AppTranslocation/")
    case stray, consent, access(AccessLoss?), sample, gate(WriterGate), prepare, app, landed

    static func of(_ step: SetupStep, repairing: Bool, trusted: Bool, asked: Bool, loss: AccessLoss?, gate: WriterGate?,
                   passed: WriterGate?, replied: Bool, stray: Bool = SetupFace.misplaced) -> Self {
        if stray { return .stray }
        if repairing { return .access(loss) }
        let open = gate == passed ? nil : gate
        switch step {
        case .welcome: return asked && !trusted ? .access(loss) : .consent
        case .sample: return .sample
        case .prepare: return open.map(Self.gate) ?? .prepare
        case .app: return replied ? .landed : !trusted ? .access(loss) : open.map(Self.gate) ?? .app
        }
    }
}

// The apps of this Mac in which a reply can be tried, the ones already open first.
struct TryPlace: Identifiable {
    let id: String, name: String, app: URL

    @MainActor static func here(claude: Bool, limit: Int = 4) -> [TryPlace] {
        let space = NSWorkspace.shared
        func find(_ ids: [String]) -> URL? {
            let found = ids.compactMap { id in space.urlForApplication(withBundleIdentifier: id).map { (id, $0) } }
            return (found.first { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.0).isEmpty } ?? found.first)?.1
        }
        var places = [("net.whatsapp.WhatsApp", "WhatsApp"), ("com.tinyspeck.slackmacgap", "Slack"), ("ru.keepcoder.Telegram", "Telegram"),
                      ("com.apple.MobileSMS", "Messages")].compactMap { id, name in find([id]).map { TryPlace(id: id, name: name, app: $0) } }
        func open(_ place: TryPlace) -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: place.id).isEmpty }
        places = Array((places.filter(open) + places.filter { !open($0) }).prefix(2))
        if let web = URL(string: "https://example.org"), let browser = space.urlForApplication(toOpen: web) {
            places.append(TryPlace(id: "web", name: "Gmail, LinkedIn or X", app: browser))
        }
        if claude, let terminal = find(["com.mitchellh.ghostty", "com.googlecode.iterm2", "com.apple.Terminal"]) {
            places.append(TryPlace(id: "terminal", name: "Claude Code", app: terminal))
        }
        return Array(places.prefix(limit))
    }
}

// Sentences and a picture under each other: the picture on top where both fit in the room there is, else the sentences.
private struct PictureFirst: Layout {
    let room: CGFloat
    private let gap: CGFloat = 18
    init(room: CGFloat) { self.room = room }
    private func heights(_ width: CGFloat?, _ parts: Subviews) -> [CGFloat] {
        parts.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.replacingUnspecifiedDimensions().width, height: heights(proposal.width, subviews).reduce(gap, +))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let heights = heights(bounds.width, subviews)
        var y = bounds.minY
        for part in heights.reduce(gap, +) <= room ? [1, 0] : [0, 1] {
            subviews[part].place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: heights[part]))
            y += heights[part] + gap
        }
    }
}

struct SetupView: View {
    let model: Workspace
    @Environment(\.accessibilityReduceMotion) var reduce
    @State private var asked: Bool
    @State private var choosing: Bool
    @State private var tries = 0
    @State private var passed: WriterGate?
    @State private var places: [TryPlace]
    @State private var practiced: Bool
    @State private var error = ""
    @AccessibilityFocusState private var heading: Bool
    private let shownLoss: AccessLoss?
    private let moment: Double?

    // The arguments put a state on screen for pictures and tests.
    init(model: Workspace, asked: Bool = false, choosing: Bool = false, practiced: Bool = false, loss: AccessLoss? = nil, places: [TryPlace] = [], moment: Double? = nil) {
        self.model = model
        self.moment = moment
        shownLoss = loss
        _asked = State(initialValue: asked)
        _choosing = State(initialValue: choosing)
        _practiced = State(initialValue: practiced)
        _places = State(initialValue: places)
    }

    private var step: SetupStep { model.setup ?? .welcome }
    private var key: ReplyKey { ReplyKey.named(model.prefs.reply_key) }
    private var gesture: String { key.taps == 1 ? "Tap \(key.name)" : "Use \(key.name)" }
    // Who gets what he taps in, by his choice and what is on this Mac.
    private var writer: String {
        let tools = model.writer.tools, chosen = model.currentWriter
        if model.draftProvider == .automatic, tools.supports(.automatic) { return "Claude or Codex" }
        return (tools.supports(chosen) || !tools.supports(chosen.alternate) ? chosen : chosen.alternate) == .claude ? "Claude" : "Codex"
    }
    private var hourly: Bool { model.writer.tools.claude || !model.writer.tools.codex }
    // Only in the guide of who answered before.
    private var answer: Bool? { UserDefaults.standard.bool(forKey: SetupStep.finished) ? model.prefs.replies_ahead : nil }
    private var face: SetupFace {
        SetupFace.of(step, repairing: model.repairingAccess, trusted: model.trusted, asked: asked, loss: shownLoss ?? AccessLoss.now(trusted: model.trusted),
                     gate: model.writer.gate(model), passed: passed, replied: model.replied)
    }

    private var title: String {
        switch face {
        case .stray: "Drag Athren Recall into Applications, then open it there."
        case .consent: choosing ? "What stays, what goes." : "Recall what you\njust saw."
        case .access(.update): "Remove Athren Recall with −, then drag it in."
        case .access: "Switch on Athren Recall."
        case .sample: gesture + "."
        case let .gate(gate): gate.text
        case .prepare: choosing ? "What Claude gets." : "Ready before you tap?"
        case .app: "Now your own app."
        case .landed: "Your reply is in."
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { geo in
                if face == .consent { if choosing { staysGoes } else { welcome(geo.size) } } else if poster { posterBody } else {
                HStack(spacing: 53) {
                    ViewThatFits(in: .vertical) {
                        VStack(alignment: .leading, spacing: 26) { reading; actions }
                        // Large text in a low window: the button comes after the last line.
                        ScrollView { VStack(alignment: .leading, spacing: 20) { reading; actions }.padding(.trailing, 12) }.scrollIndicators(.visible)
                    }.frame(width: min(390, geo.size.width * 0.39), height: geo.size.height, alignment: .leading)
                        .id(face).transition(.opacity.combined(with: .offset(x: 12)))
                    picture.frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.well, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                }.frame(maxWidth: 1110, maxHeight: .infinity).frame(maxWidth: .infinity)
                }
            }.padding(.horizontal, 58).padding(.top, wide ? 28 : 41).padding(.bottom, wide ? 30 : 54)
        }
        .background { NativeMaterial().ignoresSafeArea() }.foregroundStyle(Color.ink).font(.ui()).tint(.steel)
        .animation(reduce ? nil : Motion.soft, value: face)
        .animation(reduce ? nil : Motion.spring, value: choosing)
        .onChange(of: face, initial: true) { heading = true }
        .onChange(of: choosing) { heading = true }
        .task(id: step) {
            if places.isEmpty { places = TryPlace.here(claude: model.writer.tools.claude) }
            await model.writer.look(model.currentWriter)
        }
        // A permission or a login can come at any time, so this looks for as long as the screen waits for one.
        .task(id: face) {
            guard face.waits else { return }
            for round in 0... {
                // After five minutes he is not doing it now. Coming back to Recall looks at once.
                do { try await Task.sleep(for: .milliseconds(!face.isGate ? 500 : round < 150 ? 2000 : 30_000)) } catch { return }
                if face.isGate { await model.writer.look(model.currentWriter) } else { model.checkAccess() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.checkAccess()
            Task { await model.writer.look(model.currentWriter) }
        }
        .onChange(of: model.trusted) { _, now in if now { granted() } }
        .onChange(of: model.currentWriter) { _, now in if step == .prepare, now == .codex { go(.app) } }
        .task(id: practiced) {
            guard practiced, step == .sample else { return }
            // Long enough to read the reply where it stands.
            do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
            if step == .sample { go(step.next(claude: model.currentWriter == .claude)) }
        }
    }

    // A picture that says it, with a few words around it. The sentences stand behind one button.
    private var poster: Bool { !choosing && face == .prepare }
    // Without a column of its own for the headline. All others share live's measures, so the scene does not jump.
    private var wide: Bool { poster || (choosing && face == .consent) }
    // Build 60's Welcome: its headline, its example, its measures. One line says what is true, one button opens the rest.
    private func welcome(_ size: CGSize) -> some View {
        HStack(spacing: 53) {
            VStack(alignment: .leading, spacing: 17) {
                Text(title).font(.ui(size.height < 550 ? 34 : 39, .medium)).tracking(-1.68).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader).accessibilityFocused($heading)
                Text(stays).font(.ui(16)).lineSpacing(3).foregroundStyle(Color.sub).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 10) {
                    main(model.trusted ? "Start" : "Allow Accessibility", agree).disabled(model.configuring)
                    quiet("What stays, what goes") { choosing = true }.padding(.leading, -9)
                    if !error.isEmpty { Text(error).font(.ui(13)).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true) }
                }.padding(.top, 8)
            }.frame(width: min(390, size.width * 0.39), alignment: .leading)
            FirstGlance().frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.well, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        }.frame(maxWidth: 1110, maxHeight: .infinity).frame(maxWidth: .infinity).transition(.opacity)
    }
    // Twelve words that promise no more than is so: who gets parts, and what parts, stands behind the button.
    private var stays: String {
        // The hourly lines about him go to Claude, whoever writes.
        let who = writer == "Codex" && hourly ? "Claude and Codex" : writer
        return "It stays on this Mac. " + (model.connects ? "\(who) and your AI apps get parts." : who.contains(" and ") ? "\(who) get parts." : "\(who) gets parts.")
    }
    // The picture, every sentence and every switch at once. A low window shows the sentences first and lets the rest run over
    // its edge, so none of them hides and it shows that there is more.
    private var staysGoes: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.ui(31, .medium)).tracking(-1.2).accessibilityAddTraits(.isHeader).accessibilityFocused($heading)
            GeometryReader { room in
                ScrollView {
                    PictureFirst(room: room.size.height - 26) { promises; scene }.padding(.trailing, 14).padding(.bottom, 26)
                }.scrollIndicators(.visible).scrollBounceBehavior(.basedOnSize)
                    .mask { VStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 26) } }
            }
            actions
        }.frame(maxWidth: 1110, maxHeight: .infinity).frame(maxWidth: .infinity).transition(.opacity)
    }
    // Left what stays, right what goes.
    private var promises: some View {
        HStack(alignment: .top, spacing: 30) {
            ForEach([Array(consent.prefix(2)), Array(consent.dropFirst(2))], id: \.first?.id) { part in
                VStack(alignment: .leading, spacing: 10) { ForEach(part) { promise($0.icon, $0.text) } }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.fixedSize(horizontal: false, vertical: true)
    }
    private var scene: some View {
        HStack(spacing: 18) {
            Fitted(size: StayGoPicture.size) {
                StayGoPicture(writer: writer, hourly: hourly, apps: model.connects,
                              text: model.prefs.visible_text, pages: model.prefs.activity, prompts: model.prefs.agents)
            }.padding(18).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.well, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                // Read out, the picture is the sentences beside it.
                .accessibilityHidden(true)
            sources
        }
    }
    private var posterBody: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(.ui(34, .medium)).tracking(-1.3).lineLimit(1).minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader).accessibilityFocused($heading)
                HStack(spacing: 18) { readyChoice(true); readyChoice(false) }
                quiet("What Claude gets") { choosing = true }.padding(.leading, -9)
        }.frame(maxWidth: 1110, maxHeight: .infinity).frame(maxWidth: .infinity)
            .transition(.opacity)
    }
    private func readyChoice(_ yes: Bool) -> some View {
        VStack(spacing: 0) {
            Moving(moment: moment, seconds: ReadyPicture.seconds, still: ReadyPicture.still) { time in Fitted(size: ReadyPicture.size) { ReadyPicture(ready: yes, time: time) } }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(yes ? "Claude gets the chat before you tap. The reply is there after 0.3 seconds. " + early.joined(separator: " ")
                                    : "Claude gets the chat when you tap. The reply is there after about 2 seconds.")
            Button { choose(yes) } label: {
                reply(yes ? "Yes, ready" : "No, on tap", answer == yes).frame(maxWidth: .infinity)
            }.buttonStyle(AthrenButton(height: 46, inset: 14)).disabled(model.configuring).padding(14)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.paper, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .shadow(color: .black.opacity(0.05), radius: 12, y: 7)
    }

    private var reading: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title).font(.ui(face.isGate ? 29 : 37, .medium)).tracking(face.isGate ? -1 : -1.5)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader).accessibilityFocused($heading)
            words
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var actions: some View {
        VStack(alignment: .leading, spacing: 14) {
            buttons
            if !error.isEmpty {
                Text(error).font(.ui(13)).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private var header: some View {
        HStack(spacing: 9) {
            AthrenMark().frame(width: 31, height: 31).offset(y: -2)
            Text("Athren Recall").font(.ui(19, .semibold)).tracking(-0.65)
            Spacer().frame(height: 32).contentShape(Rectangle()).gesture(WindowDragGesture())
            if model.repairingAccess {
                back { model.endRepair() }
            } else {
                HStack(spacing: 5) {
                    ForEach(SetupStep.allCases, id: \.self) { item in
                        Capsule().fill(place(item) <= place(step) ? Color.steel : Color.rule).frame(width: 22, height: 4)
                    }
                }.accessibilityElement(children: .ignore)
                    .accessibilityLabel("Step \(place(step) + 1) of \(SetupStep.allCases.count), \(step.label)")
                if step != .welcome { back { go(place(step) == 1 ? .welcome : .sample) } }
            }
        }.padding(.horizontal, 46).padding(.top, 42)
    }
    private func back(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) { Rune("chevron.left", 12); Text("Back") }
        }.buttonStyle(AthrenButton(surface: .clear, height: 32, inset: 9)).keyboardShortcut(.cancelAction)
    }
    private func place(_ step: SetupStep) -> Int { SetupStep.allCases.firstIndex(of: step) ?? 0 }

    // What is kept, what leaves this Mac, and to whom: the sentences behind the picture, and what it says when it is read
    // out. docs/PRIVACY.md has it in full; keep the two the same.
    private struct Promise: Identifiable { let icon: String, text: String; var id: String { text } }
    private var consent: [Promise] {
        let calls = MacAccess.wisprInstalled ? ", and it reads your Wispr Flow calls" : ""
        var all = [
            Promise(icon: "eye", text: "Recall remembers what is on your screen, mail and chats too, your earlier prompts to Claude Code and Codex, webmail links from Chrome and patterns from your Git projects\(calls). It keeps this on this Mac."),
            Promise(icon: "lock", text: "Private windows are kept too. No AI gets those with “Private” in their title."),
            Promise(icon: "arrow-up-right", text: "A tap sends that conversation, what you typed, examples of your writing and a few lines about you, with your name and email address, to \(writer). You press Send."),
        ]
        if hourly {
            all.append(Promise(icon: "person", text: "Once an hour Claude can get those lines too, with names of your apps, sites and projects, your languages and how you write."))
        }
        all.append(Promise(icon: "terminal", text: "AI apps on this Mac, such as Claude Code, can look things up, and propose memories that wait for your OK. What they find goes to their AI."))
        return all
    }
    // What Claude gets before a tap, and when.
    private let early = [
        "Claude needs about two seconds for a reply. It can start before you tap.",
        "Then it gets the chat, mail or post in front of you, or your Claude Code window, each time you open it, click, scroll or stop typing there, and when something new comes in. With the words you typed, also if you never tap or send.",
        "This uses more of your Claude limit.",
    ]

    @ViewBuilder private var words: some View {
        switch face {
        case .prepare:
            VStack(alignment: .leading, spacing: 13) { ForEach(early, id: \.self) { line($0) } }
        case .access where tries > 1 && face != .access(.update): line("Already on? Remove it with −, then drag it in from here.")
        case .app:
            // A click in a box, then the key.
            HStack(spacing: 11) {
                Rune("cursorarrow.click", 26)
                Rune("arrow-right", 15).foregroundStyle(Color.muted)
                Text(key.flag == .control ? "⌃" : "⌥").font(.ui(19, .medium)).foregroundStyle(Color.keyText).frame(width: 48, height: 44).background { RaisedFace(surface: .solid) }
            }.accessibilityElement(children: .ignore).accessibilityLabel("Click in a message box, then \(gesture.prefix(1).lowercased() + gesture.dropFirst()).")
            login
        case .landed: login
        default: EmptyView()
        }
    }
    private func line(_ text: String, _ size: CGFloat = 15) -> some View {
        Text(text).font(.ui(size)).lineSpacing(3).foregroundStyle(Color.sub).fixedSize(horizontal: false, vertical: true)
    }
    private var login: some View { LoginSwitch(setup: true) { error = $0 }.font(.ui(15)).fixedSize() }
    private func promise(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 11) {
            Rune(icon, 14).foregroundStyle(Color.steel).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
            line(text, 14)
        }
    }

    @ViewBuilder private var buttons: some View {
        // A button without a face starts where the text does.
        HStack(spacing: 12) {
            switch face {
            case .stray:
                main("Quit and show Applications") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications", isDirectory: true))
                    NSApp.terminate(nil)
                }
            case .consent:
                main(model.trusted ? "Start" : "Allow Accessibility", agree).disabled(model.configuring)
                quiet("Close") { choosing = false }
            case .access:
                main("Open System Settings", openAccess)
                if !model.repairingAccess { quiet("Not now") { step == .app ? finish() : go(.sample) } }
            case .sample:
                Menu("Other key") {
                    ForEach(ReplyKey.all, id: \.id) { other in
                        Button(other.name) { practiced = false; model.set { $0.reply_key = other.id } }
                    }
                }.menuStyle(.button).buttonStyle(AthrenButton(surface: .clear, height: 38, inset: 9)).fixedSize().padding(.leading, -9)
                quiet("Skip") { go(step.next(claude: model.currentWriter == .claude)) }
            case let .gate(gate):
                if gate.button.isEmpty {
                    main("Continue") { passed = gate }
                } else {
                    main(gate.button) { gate.solve(model) }
                    if let other = gate.instead { quiet("Use \(other.toolName)") { model.setDraftRouting(first: other, fallback: false) } }
                    // Without a writer there is nothing to have ready.
                    quiet("Skip") { passed = gate; if step == .prepare, !model.writer.tools.claude { go(.app) } }
                }
            case .prepare:
                // Two equal answers and no default: this one is his to give.
                Group {
                    Button { choose(true) } label: { reply("Yes, ready", answer == true) }
                    Button { choose(false) } label: { reply("No, on tap", answer == false) }
                }.buttonStyle(AthrenButton(height: 44, inset: 14)).disabled(model.configuring)
                quiet("Close") { choosing = false }
            case .app: quiet("Finish", finish).padding(.leading, -9)
            case .landed: main("Done", finish)
            }
        }
    }
    private func main(_ name: String, _ action: @escaping () -> Void) -> some View {
        Button(name, action: action).buttonStyle(AthrenButton(surface: .solid, height: 44, inset: 20)).keyboardShortcut(.defaultAction)
    }
    private func reply(_ text: String, _ now: Bool) -> some View {
        HStack(spacing: 7) { if now { Rune("check", 14) }; Text(text) }.accessibilityValue(now ? "Chosen now" : "")
    }
    private func quiet(_ name: String, _ action: @escaping () -> Void) -> some View {
        Button(name, action: action).buttonStyle(AthrenButton(surface: .clear, height: 38, inset: 9))
    }

    @ViewBuilder private var picture: some View {
        switch face {
        case .stray: AccessPicture(shows: .app)
        case .access(.update): AccessPicture(shows: .old)
        case .access: AccessPicture(shows: .toggle)
        case .app: apps
        case .prepare: Fitted(size: ReadyPicture.size) { ReadyPicture(ready: true) }.padding(20).accessibilityHidden(true)
        case .landed: DougFigure(mood: .happy).frame(width: 150, height: 132).accessibilityHidden(true)
        default:
            ChatSample(key: key, replied: practiced || step == .prepare || step == .app, tap: face == .sample ? tap : nil)
        }
    }

    // Everything Recall may keep or read, each with its switch.
    private var sources: some View {
        VStack(alignment: .leading, spacing: 6) {
            source("Text on screen, mail and chats too", model.binding(\.visible_text))
            source("Apps, windows and tabs", model.binding(\.activity))
            source("My prompts to Claude Code and Codex", model.binding(\.agents))
            source("Patterns in my Git projects", model.binding(\.library))
            // Later, switching it off also removes what was taken in, and Settings asks first.
            if !model.started { source("Webmail links from Chrome", model.binding(\.mail)) }
            if MacAccess.wisprInstalled { source("Wispr Flow calls", model.binding(\.calls)) }
            Divider()
            source("Suggest links while I write to an AI", model.binding(\.assist))
            source("Screenshots with those links", model.binding(\.screenshots)).disabled(!model.prefs.activity)
            line("Links go into your draft. Some AI apps sync a draft before you send it.", 13)
            if model.offersAgents {
                Divider()
                source("AI apps can look things up", Binding(get: { model.connects }, set: { model.connects = $0 }))
            }
        }.padding(16).frame(width: 350).frame(maxHeight: .infinity)
            .background(Color.paper, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
    private func source(_ title: String, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) { Text(title).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) }
            .toggleStyle(.switch).controlSize(.small).font(.ui(14)).disabled(model.configuring)
    }

    private func placeRow(_ place: TryPlace) -> some View {
        let icon = NSWorkspace.shared.icon(forFile: place.app.path)
        return HStack(spacing: 13) {
            Image(nsImage: icon).resizable().frame(width: 38, height: 38).accessibilityHidden(true)
            if place.id == "web" {
                // The sites themselves instead of their names.
                HStack(spacing: 13) { ForEach(["gmail", "linkedin", "x"], id: \.self) { mark in
                    if let icon = WebsiteMarks.icons[mark] { Image(nsImage: icon).resizable().scaledToFit().frame(width: 22, height: 22) }
                } }
            } else { Text(place.name).font(.ui(17, .medium)).tracking(-0.3) }
            Spacer(minLength: 0)
            Rune("arrow.up.right", 14).foregroundStyle(Color.muted)
        }.padding(.horizontal, 16).frame(height: 64).contentShape(Rectangle())
            .background(Color.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
    private var apps: some View {
        VStack(spacing: 10) {
            ForEach(places) { place in
                Button {
                    NSWorkspace.shared.openApplication(at: place.app, configuration: NSWorkspace.OpenConfiguration())
                } label: {
                    placeRow(place)
                }.buttonStyle(TapStyle()).accessibilityLabel("Open " + place.name)
            }
        }.frame(maxWidth: 400).padding(28)
    }

    // His yes: from here on Recall records, and connects the AI apps unless he switched that off.
    private func agree() {
        error = ""
        model.reviewSetup(.started)
        model.agree()
        if model.trusted { go(.sample) } else { asked = true; openAccess() }
    }
    private func openAccess() {
        tries += 1
        if !MacAccess.askForAccessibility() { error = "Open Privacy & Security in System Settings." }
    }
    private func granted() {
        guard model.dashboardVisible else { return }
        // It counts when it comes while the screen is locked too: nothing would tell him again.
        if !Session.locked, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences" { NSApp.activate(ignoringOtherApps: true) }
        if model.repairingAccess { model.endRepair(); model.notice("Accessibility is on"); return }
        if step == .welcome, model.started { go(.sample) }
    }
    private func tap() {
        guard step == .sample, !practiced else { return }
        practiced = true
        model.reviewSetup(.practiced)
        AccessibilityNotification.Announcement("Reply written: " + SampleChat.reply).post()
    }
    private func choose(_ ahead: Bool) {
        model.set { $0.replies_ahead = ahead }
        go(.app)
    }
    private func go(_ next: SetupStep) {
        error = ""; asked = false; practiced = false; choosing = false
        if next == .sample { passed = nil }
        model.setup = next
    }
    private func finish() {
        model.finishSetup()
        model.show(.activity)
    }
}

private extension SetupFace {
    // A sentence instead of a title.
    var isGate: Bool { if case .gate = self { true } else { self == .stray } }
    // A limit ends by itself, not by what he does now.
    var waits: Bool { switch self { case .gate(.limited): false; case .access, .gate: true; default: false } }
}

// What System Settings shows: the row to switch on, or after an update the old one to take out with − first. The app
// itself can be dragged from here into that list.
private struct AccessPicture: View {
    enum Shows { case app, toggle, old }
    let shows: Shows
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) var reduce

    var body: some View {
        VStack(spacing: 26) {
            if shows == .old {
                VStack(spacing: 0) {
                    row.opacity(0.45)
                    Divider()
                    HStack(spacing: 0) {
                        Rune("plus", 13).foregroundStyle(Color.muted).frame(width: 34, height: 30)
                        Rune("minus", 13).foregroundStyle(Color.keyText).frame(width: 34, height: 30)
                            .background(Color.keyFace, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        Spacer()
                    }.padding(7)
                }.background(Color.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                Rune("arrow.up", 18).foregroundStyle(Color.steel)
            }
            row.background(Color.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: .black.opacity(0.06), radius: 9, y: 5)
                .onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }
        }.frame(maxWidth: 400).padding(28)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(shows == .toggle ? "Athren Recall in the Accessibility list, switched on" : "Athren Recall, to drag")
            .task {
                guard shows == .toggle else { return }
                guard !reduce else { on = true; return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(on ? 2.2 : 0.9)) } catch { return }
                    withAnimation(Motion.spring) { on.toggle() }
                }
            }
    }
    private var row: some View {
        HStack(spacing: 13) {
            AthrenMark().frame(width: 27, height: 27).frame(width: 40, height: 40)
                .background(Color.sheet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text("Athren Recall").font(.ui(17, .medium)).tracking(-0.3)
            Spacer()
            if shows == .toggle {
                Capsule().fill(on ? Color.steel : Color.well).frame(width: 46, height: 26)
                    .overlay(alignment: on ? .trailing : .leading) { Circle().fill(Color.white).padding(3).shadow(color: .black.opacity(0.2), radius: 1, y: 1) }
            }
        }.padding(.horizontal, 18).frame(height: 72)
    }
}
