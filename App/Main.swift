import AppKit
import SwiftUI

@main @MainActor enum Launch {
    static func main() {
        switch CommandLine.arguments.dropFirst().first {
        case "--hook": Agents.runHook(); return
        case "--mcp":
            // Never opens the history or the keychain: each tool call asks the running app (AgentChannel).
            do { try AgentServer(AppChannel(), arguments: Array(CommandLine.arguments.dropFirst(2))).run() } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
            return
        case "--version": print("Athren Recall " + Agents.displayVersion); return
        case "--daily-review":
            Task {
                do {
                    try await ReviewDay.printReport(Array(CommandLine.arguments.dropFirst(2)))
                    exit(0)
                } catch {
                    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                    exit(1)
                }
            }
            RunLoop.main.run()
            return
        case "--self-check":
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            Task { @MainActor in
                do {
                    if CommandLine.arguments.contains("--access") {
                        print("Accessibility", AXIsProcessTrusted() ? "allowed" : "off")
                        for item in await MacAccess.browsers(Preferences()) {
                            print(item.name, "Automation", item.allowed ? "allowed" : "off")
                        }
                        print("Reduce Motion", NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? "on" : "off")
                        exit(0)
                    }
                    if CommandLine.arguments.contains("--source-matrix") {
                        try await SelfCheck.sourceMatrix()
                        exit(0)
                    }
                    try await SelfCheck.run()
                    if CommandLine.arguments.contains("--activity") { try await ActivityCheck.run() }
                    exit(0)
                } catch {
                    FileHandle.standardError.write(Data(("Check failed. " + error.localizedDescription + "\n").utf8))
                    exit(1)
                }
            }
            RunLoop.main.run()
            return
        default: break
        }
        let app = NSApplication.shared
        let owner = Desktop()
        app.delegate = owner
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(owner) { app.run() }
    }
}

@MainActor final class Desktop: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private var workspace: Workspace?
    private var composer: DraftController?
    private var panels: Panels?
    private var replies: Replies?
    private let keys = Shortcuts()
    private var dashboard: NSWindow?
    private var status: NSStatusItem?
    private var pending: (id: Int64, commit: String?)?
    private lazy var startup = SessionWake { [weak self] in self?.load() }
    private var ring: Any?
    private var broker: AgentBroker?
    private var loaded = false, accessLost = false
    private var fronted: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AX.limitWaits()
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        draftLog.notice("launched build \(build, privacy: .public) trusted \(AXIsProcessTrusted()) screen \(CGPreflightScreenCaptureAccess())")
        // Screen Recording is asked for in setup after Accessibility, not here: at launch the
        // request could open behind the Welcome window.
        Shots.start()
        Appearance.apply()
        Assets.register()
        buildMenu()
        Updater.start { [weak self] in self?.composer.map { $0.surface != .hidden || $0.busy } ?? false }
        ring = PressRing.install()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.toolTip = "Athren Recall"
        item.button?.setAccessibilityLabel("Athren Recall")
        let menu = NSMenu(); menu.delegate = self; item.menu = menu
        status = item
        updateIcon()
        if !Session.available {
            startup.suspend()
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(onUnlock), name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
            for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
                NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(onUnlock), name: name, object: nil)
            }
            startup.check()
        } else {
            load()
        }
    }
    @objc private func onUnlock() {
        if startup.waiting { startup.check() }
        else { workspace?.watcher.checkSession() }
    }
    private func load() {
        do {
            let state = try Workspace(Memory())
            ModelStore.start { state.prefs.paused }
            let draft = DraftController(state)
            workspace = state; composer = draft
            if let agent = state.memory.agent { AgentBroker.keep(agent) { [weak self] in self?.broker = $0 } }
            let replies = Replies(state)
            self.replies = replies
            let panels = Panels(draft, replies: replies)
            self.panels = panels
            panels.repair = { [weak self] in self?.repairAccess() }
            replies.landed = { [cheer = replies.landed, weak state] in cheer?(); state?.firstReply() }
            let ghost = Ghost(draft)
            draft.ghost = ghost
            replies.phraseKeys.yields = { [keys = ghost.keys] pid, now in keys.guards(pid, now: now) }
            state.watcher.propose = { [weak draft, weak ghost, weak replies] field, changed in
                if !field.app.terminal { ghost?.prompt = field.field }
                replies?.typed(field)
                draft?.assist(field, changed: changed)
            }
            state.watcher.heard = { [weak replies] in replies?.heard() }
            state.watcher.edited = { [weak ghost] field in ghost?.edited(field) ?? false }
            state.watcher.emptied = { [weak draft] in draft?.clearedDraft() }
            state.configChanged = { [weak self] prefs in self?.configured(prefs) }
            state.savingChanged = { [weak self, weak draft] why in
                self?.updateIcon()
                if !why.isEmpty { draft?.tell(why) }
            }
            keys.onKey = { [weak self] key, down in
                guard !Session.locked else { return }
                guard state.started else {
                    if down { self?.showDashboard() }
                    return
                }
                if key == .history && down {
                    self?.history()
                } else {
                    self?.composer?.command(key, down: down)
                }
            }
            keys.install()
            state.auto = AutoConnect()
            let silent = CommandLine.arguments.contains("--background-update"), begun = UserDefaults.standard.string(forKey: SetupStep.key) != nil
            state.launch(replay: CommandLine.arguments.contains("--replay-setup"), silent: silent)
            loaded = true
            noticeAccess()
            fronted = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated { self?.askForTabs(app) }
            }
            // Screen Recording ends with Quit & Reopen: he comes back to where he asked for it.
            if state.setup == nil, MacAccess.returns(silent: silent, allowed: CGPreflightScreenCaptureAccess()) {
                showDashboard()
                state.show(.activity, filter: "screenshots")
                Task { await Shots.confirm() }
            }
            let complete = UserDefaults.standard.bool(forKey: SetupStep.finished)
            if Updater.opensWindow(setup: state.setup != nil, complete: complete, begun: begun, arguments: CommandLine.arguments) || pending != nil {
                showDashboard()
                if let pending { state.inspect(pending.id, commit: pending.commit); self.pending = nil }
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Athren Recall couldn’t open your local history"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "Retry"); alert.addButton(withTitle: "Quit")
            if alert.runModal() == .alertFirstButtonReturn { DispatchQueue.main.async { self.load() } } else { NSApp.terminate(nil) }
        }
    }

    private func configured(_ prefs: Preferences) {
        keys.enableClip(prefs.visuals && !prefs.paused)
        workspace?.configure(replies)
        workspace?.conflicts = keys.conflicts
        updateIcon()
        noticeAccess()
    }
    // Accessibility went, or an update broke it: the notch says so and leads to the one step. Never during setup.
    private func noticeAccess() {
        guard loaded, let workspace, let panels else { return }
        if workspace.trusted { UserDefaults.standard.set(AccessLoss.build, forKey: AccessLoss.key) }
        let lost = workspace.setup == nil && workspace.needsAccess && !workspace.prefs.paused && AccessLoss.now(trusted: workspace.trusted) != nil
        guard lost != accessLost else { return }
        accessLost = lost
        panels.show(lost ? Panels.Ask(text: Replies.deaf, button: "Fix", act: panels.repair) : nil)
    }
    // Once for each browser, the first time he is in it for a moment after setup: without this none of its tabs is
    // remembered. Only for who set up with a build that no longer asks there.
    private func askForTabs(_ app: NSRunningApplication?) {
        let defaults = UserDefaults.standard
        guard let id = app?.bundleIdentifier, Foreground.chromium.contains(id), defaults.bool(forKey: MacAccess.later),
              !defaults.bool(forKey: MacAccess.later + id) else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, let state = workspace, state.setup == nil, state.trusted, state.prefs.activity, !state.prefs.paused, app?.isActive == true,
                  let browser = await MacAccess.browsers(state.prefs).first(where: { $0.id == id }), !browser.allowed, app?.isActive == true else { return }
            defaults.set(true, forKey: MacAccess.later + id)
            panels?.show(Panels.Ask(text: "Recall can’t remember \(browser.name) tabs yet", button: "Allow") {
                Task { _ = await MacAccess.askBrowser(browser); state.checkBrowsers() }
            })
        }
    }
    private func updateIcon() {
        let trouble = workspace?.needsAccess == true ? "Athren Recall needs Accessibility" : workspace?.notSaving ?? ""
        status?.button?.image =
            workspace?.prefs.paused == true ? NSImage(systemSymbolName: "pause.circle", accessibilityDescription: "Athren Recall paused")
            : !trouble.isEmpty ? NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: trouble)
            : Assets.menuMark
    }
    private func item(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }
    private func buildMenu() {
        let bar = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let menu = NSMenu(title: title)
            let item = NSMenuItem(); item.submenu = menu; bar.addItem(item)
            return menu
        }
        let app = submenu("Athren Recall")
        app.addItem(item("Open Athren Recall", #selector(showDashboard)))
        app.addItem(item("Settings…", #selector(settings), ","))
        app.addItem(.separator())
        app.addItem(item("Quit Athren Recall", #selector(quit), "q"))
        let edit = submenu("Edit")
        for (label, cmd, key) in [
            ("Undo", "undo:", "z"), ("Redo", "redo:", "Z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"),
            ("Select All", "selectAll:", "a"),
        ] {
            edit.addItem(withTitle: label, action: Selector(cmd), keyEquivalent: key)
        }
        let windows = submenu("Window")
        windows.addItem(item("Activity", #selector(history), "1"))
        windows.addItem(item("Library", #selector(library), "2"))
        windows.addItem(item("Memory", #selector(memories), "3"))
        windows.addItem(.separator())
        windows.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.mainMenu = bar
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        onUnlock()
        menu.removeAllItems()
        guard let workspace else {
            menu.addItem(item("Quit Athren Recall", #selector(quit))); return
        }
        for (title, action, key) in [
            ("Find a reference", #selector(findSource), Command.sources), ("Add context", #selector(enhance), Command.enhance),
            ("Activity", #selector(history), Command.history),
        ] {
            let option = item(title, action, String(key.keys.suffix(1)).lowercased())
            option.keyEquivalentModifierMask = [.control, .shift]; menu.addItem(option)
        }
        menu.addItem(item("Library", #selector(library)))
        menu.addItem(item("Memory", #selector(memories)))
        menu.addItem(item("Daily review", #selector(dailyReview)))
        if workspace.started && workspace.setup == nil && workspace.needsAccess {
            menu.addItem(item("Set up Accessibility…", #selector(repairAccess)))
        }
        if !workspace.prefs.paused, !workspace.notSaving.isEmpty { menu.addItem(withTitle: workspace.notSaving, action: nil, keyEquivalent: "") }
        if let composer, composer.canUndo { menu.addItem(item("Undo insertion", #selector(undoInsert))) }
        menu.addItem(.separator())
        menu.addItem(item(workspace.prefs.paused ? "Resume capture" : "Pause capture", #selector(togglePause)))
        let visible = item("Remember visible text", #selector(toggleText))
        visible.state = workspace.prefs.visible_text ? .on : .off
        visible.toolTip = "Include visible excerpts from apps, mail and messages. Turning this off clears these excerpts."
        menu.addItem(visible)
        menu.addItem(item("Settings…", #selector(settings), ","))
        menu.addItem(item(workspace.setup == nil ? "Setup guide" : "Continue setup", #selector(guide)))
        menu.addItem(.separator())
        menu.addItem(item("Quit Athren Recall", #selector(quit), "q"))
    }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func guide() { if workspace?.setup == nil { workspace?.setup = .welcome }; showDashboard() }
    @objc private func repairAccess() {
        showDashboard()
        if let workspace, workspace.needsAccess { workspace.repairAccess() }
    }
    @objc private func history() { showDashboard(); workspace?.show(.activity) }
    @objc private func settings() { showDashboard(); workspace?.show(.settings) }
    @objc private func dailyReview() {
        workspace?.requestedReview = true
        settings()
    }
    @objc private func library() { showDashboard(); workspace?.show(.library) }
    @objc private func memories() { showDashboard(); workspace?.show(.memory) }
    @objc private func findSource() {
        guard workspace?.started == true else { showDashboard(); return }
        composer?.command(.sources, down: true)
    }
    @objc private func enhance() {
        guard workspace?.started == true else { showDashboard(); return }
        composer?.command(.enhance, down: true)
    }
    @objc private func undoInsert() { composer?.undo() }
    @objc private func toggleText() { workspace?.set { $0.visible_text.toggle() } }
    @objc private func togglePause() {
        guard workspace?.started == true else { showDashboard(); return }
        workspace?.togglePause()
    }

    @objc private func showDashboard() {
        onUnlock()
        guard let workspace, Session.available else { return }
        if dashboard == nil {
            let bounds = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
            let size = NSSize(width: min(1170, max(1024, bounds.width - 40)), height: min(790, max(654, bounds.height - 44)))
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "Athren Recall"; window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
            window.animationBehavior = .documentWindow
            window.isMovableByWindowBackground = false
            window.isReleasedWhenClosed = false; window.delegate = self
            window.backgroundColor = .windowBackgroundColor
            window.minSize = NSSize(width: 1024, height: 654)
            let host = NSHostingView(rootView: Dashboard(model: workspace).ignoresSafeArea())
            host.sizingOptions = []
            window.contentView = host
            window.center()
            window.setFrameAutosaveName("RecallActivity")
            dashboard = window
        }
        workspace.dashboardVisible = true; workspace.checkAccess(); workspace.checkBrowsers(); workspace.refresh()
        NSApp.activate(ignoringOtherApps: true)
        if dashboard?.isMiniaturized == true { dashboard?.deminiaturize(nil) }
        dashboard?.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === dashboard else { return }
        workspace?.closeSetup()
        workspace?.endRepair()
        workspace?.dashboardVisible = false
        workspace?.unload()
        dashboard = nil
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        onUnlock()
        workspace?.checkAccess()
        if workspace?.dashboardVisible == true { workspace?.checkBrowsers() }
        if let workspace, workspace.dashboardVisible && workspace.area == .activity && workspace.setup == nil {
            workspace.changed()
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showDashboard(); return true }
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first, [PreviousRelease.scheme, "athren-recall"].contains(url.scheme), url.host == "event",
            let id = Int64(url.lastPathComponent),
            id > 0
        else { return }
        let query = url.query
        let commit = query.map { String($0.dropFirst("commit=".count)) }
        if let commit {
            guard query == "commit=" + commit, [40, 64].contains(commit.count), commit.allSatisfy(\.isHexDigit) else { return }
        }
        guard let workspace else { pending = (id, commit); return }
        showDashboard(); workspace.inspect(id, commit: commit)
    }
    func applicationWillTerminate(_ notification: Notification) {
        if let ring { NSEvent.removeMonitor(ring) }
        if let fronted { NSWorkspace.shared.notificationCenter.removeObserver(fronted) }
        broker?.stop()
        keys.stop(); composer?.cancel(); workspace?.stop()
        if let status { NSStatusBar.system.removeStatusItem(status) }
    }
}
