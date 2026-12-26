import SwiftUI
import UniformTypeIdentifiers
import ApplicationServices
import AVFoundation

enum Appearance: String, CaseIterable {
    case light = "Light", dark = "Dark", system = "System"
    static let key = "RecallAppearance"
    @MainActor static func apply() {
        let mode = Self(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .light
        NSApp.appearance = mode == .system ? nil : NSAppearance(named: mode == .dark ? .darkAqua : .aqua)
    }
}

struct SettingsPane: View {
    @AppStorage(Appearance.key) private var appearance = Appearance.light
    let model: Workspace
    @State var group = "sources"
    @State private var deniedBrowsers = Set<String>()
    @State var mic = AVCaptureDevice.authorizationStatus(for: .audio)
    @State var screen = false
    @State var exclude = ""
    @State var domain = true
    @State var confirmClear = false
    @State private var progress = false
    @State var confirmShareReset = false
    @State var nextScope: String?
    @State var hooks = [Bool: Bool]()
    @State var confirmExclude = false
    @State var confirmHook: Bool?
    @State var confirmDays: Int?
    @State var confirmMail = false
    @State var removeProject: String?
    @State private var ranking: RankingStats?
    @State private var fates = [String: [Int]]()
    @State private var kept: KeptSince?
    var items: [Segment] {
        [
            Segment("sources", "Sources", "layers-2"), Segment("prompt", "Prompting", "mic"), Segment("access", "Agent access", "terminal"),
            Segment("you", "About you", "person"),
            Segment("privacy", "Privacy", "shield-check"), Segment("review", "Daily review", "activity"),
        ]
    }
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items) { item in
                    Button {
                        group = item.id
                    } label: {
                        HStack(spacing: 10) {
                            Rune(item.icon)
                            Text(item.label).lineLimit(1).minimumScaleFactor(0.9)
                            Spacer(minLength: 0)
                        }
                        .font(.ui(14, .semibold)).foregroundStyle(group == item.id ? Color.steel : Color.sub)
                        .padding(.horizontal, 12).frame(height: 38)
                        .background(group == item.id ? Color.tintFill : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(group == item.id ? .isSelected : [])
                }
                Spacer()
                Text("Athren Recall " + Agents.displayVersion).font(.ui(12)).foregroundStyle(Color.muted).padding(.leading, 12).padding(.bottom, 5)
            }.padding(17).frame(width: 204).background(Color.wash)
            Rectangle().fill(Color.rule).frame(width: 0.75)
            Group {
                if group == "review" {
                    ReviewPane(model: model)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            switch group {
                            case "prompt": prompting
                            case "access": agents
                            case "you": AboutYou(model: model)
                            case "privacy": privacy
                            default: sources
                            }
                        }.frame(maxWidth: 785, alignment: .leading).padding(28).frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }.modifier(Arrive(x: 10, y: 0)).id(group)
        }.disabled(model.configuring)
            .overlay {
                if model.configuring && progress {
                    ProgressView(model.clearing ? "Clearing history…" : "Updating settings…")
                        .controlSize(.small).padding(18)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                        .allowsHitTesting(false)
                }
            }
            .task(id: model.configuring) {
                progress = false
                guard model.configuring else { return }
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                progress = model.configuring
            }
            .onAppear { refresh() }
            .onChange(of: model.settingsPage, initial: true) {
                if let page = model.settingsPage { group = page; model.settingsPage = nil }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
            .alert("Clear local history?", isPresented: $confirmClear) {
                Button("Cancel", role: .cancel) {}
                Button("Clear everything", role: .destructive) { model.clear() }
            } message: {
                Text(
                    "This deletes local events, daily reviews, pinned items, learned memories and clips. Original files stay in place. Existing library items won’t be indexed again."
                )
            }
            .alert("Remove excluded items?", isPresented: $confirmExclude) {
                Button("Cancel", role: .cancel) {}
                Button("Exclude and remove", role: .destructive) { addExclusion() }
            } message: {
                Text("Existing matching entries, including pins, will be forgotten. Removing this exclusion allows new activity.")
            }
            .alert("Remove imported webmail links?", isPresented: $confirmMail) {
                Button("Cancel", role: .cancel) {}
                Button("Remove and disable", role: .destructive) { model.set { $0.mail = false } }
            }
            .alert(
                "Remove this project from Athren Recall?",
                isPresented: Binding(get: { removeProject != nil }, set: { if !$0 { removeProject = nil } })
            ) {
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) {
                    if let root = removeProject { model.set { $0.repositories = model.repositories.filter { $0 != root } } }
                }
            } message: {
                Text("Remove the project’s local references, including pins and grants. The Git repository stays untouched.")
            }
            .alert("Change the project scope?", isPresented: $confirmShareReset) {
                Button("Cancel", role: .cancel) { nextScope = nil }
                Button("Clear grants and change") { applyScope() }
            } message: {
                Text("This revokes all current sharing grants. Share the references you want to use in the new scope.")
            }
            .alert("Shorten local history?", isPresented: Binding(get: { confirmDays != nil }, set: { if !$0 { confirmDays = nil } })) {
                Button("Cancel", role: .cancel) {}
                Button("Remove older activity", role: .destructive) { if let days = confirmDays { model.set { $0.days = days } } }
            } message: {
                Text("Unpinned items older than \(confirmDays ?? 0) days will be removed.")
            }
            .alert("Update prompt hook?", isPresented: Binding(get: { confirmHook != nil }, set: { if !$0 { confirmHook = nil } })) {
                Button("Cancel", role: .cancel) {}
                Button("Update") { if let codex = confirmHook { changeHook(codex) } }
            } message: {
                Text(confirmHook.map { Agents.hookFile(codex: $0).path.replacingOccurrences(of: Memory.home.path, with: "~") } ?? "")
            }
    }
    private func refresh() {
        model.checkAccess()
        model.checkBrowsers()
        Task { await model.writer.look(model.currentWriter) }
        Task { ranking = try? await model.memory.read("rankingStats") }
        Task { fates = ((try? await model.memory.read("replyStyle", as: StyleBook?.self)) ?? nil)?.fates ?? [:] }
        mic = AVCaptureDevice.authorizationStatus(for: .audio)
        screen = CGPreflightScreenCaptureAccess()
        for codex in [true, false] { hooks[codex] = Agents.installed(Agents.hookFile(codex: codex)) }
    }
    private func setting(_ text: String, _ path: WritableKeyPath<Preferences, Bool>, note: String = "") -> some View {
        row(text, note) { Toggle(text, isOn: model.binding(path)).labelsHidden().toggleStyle(.switch).controlSize(.small) }
    }
    private func row<T: View>(_ label: String, _ details: String = "", @ViewBuilder control: () -> T) -> some View {
        HStack(spacing: 15) {
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.ui(14, .medium))
                if !details.isEmpty { Text(details).font(.ui(12.5)).foregroundStyle(Color.sub).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 4); control()
        }.frame(minHeight: 33).padding(.vertical, 5)
    }
    private func block<C: View>(_ text: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text).font(.ui(17, .semibold)).tracking(-0.2).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 2) { content() }
                .padding(.vertical, 7).padding(.horizontal, 16)
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.rule))
        }
    }
    @ViewBuilder private func accessButton(_ enabled: Bool, _ text: String = "Allow", _ action: @escaping () -> Void) -> some View {
        if enabled {
            HStack(spacing: 5) {
                Rune("check", 15); Text("Allowed")
            }.font(.ui(13, .medium)).foregroundStyle(Color.moss)
        } else {
            Button(text, action: action).buttonStyle(AthrenButton(height: 30))
        }
    }
    private func settings(_ page: String) {
        if !MacAccess.settings(page) { model.notice("Open Privacy & Security in System Settings.") }
    }

    private var sources: some View {
        Group {
            block("Your Mac") {
                row("Accessibility", "Identify controls and insert links into editable drafts.") {
                    accessButton(model.trusted, "Set up") { model.repairAccess() }
                }
                ForEach(model.browsers) { browser in
                    row(browser.name + " tabs", "Automation reads the active tab in regular windows.") {
                        accessButton(browser.allowed, deniedBrowsers.contains(browser.id) ? "Open Automation" : "Allow") {
                            if deniedBrowsers.contains(browser.id) {
                                if !MacAccess.settings("Automation") { model.notice("Open Privacy & Security → Automation.") }
                                return
                            }
                            Task {
                                let ok = await MacAccess.askBrowser(browser)
                                if !ok {
                                    deniedBrowsers.insert(browser.id);
                                    model.notice("Allow \(browser.name) under Privacy & Security → Automation.")
                                }
                                refresh()
                            }
                        }
                    }
                }
                row("Screen recording") {
                    accessButton(screen) {
                        _ = MacAccess.askForScreenRecording(); refresh()
                    }
                }
                row("Microphone", "Only during dictation.") {
                    accessButton(mic == .authorized) {
                        if mic == .notDetermined {
                            Task {
                                _ = await AVCaptureDevice.requestAccess(for: .audio); refresh()
                            }
                        } else {
                            settings("Microphone")
                        }
                    }
                }
                row("Appearance") {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(Appearance.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 223)
                        .onChange(of: appearance) { Appearance.apply() }
                }
                row("Setup guide") {
                    Button("Open") { model.setup = .welcome }.buttonStyle(AthrenButton(height: 30))
                }
            }
            block("Activity") {
                setting("Foreground windows, tabs and controls", \.activity)
                setting("Reference screenshots", \.screenshots,
                        note: "Include images in drafts. Turning this off clears cached screenshots.")
                setting(
                    "Remember visible text", \.visible_text,
                    note: "Index text from windows, chats and email locally. Turning this off clears those excerpts.")
                setting("Text you select", \.snippets).disabled(!model.prefs.activity)
                setting("Prompt history", \.agents, note: "Athren Recall drafts and local Codex and Claude Code prompts.")
                setting("Wispr Flow calls", \.calls)
                setting("Chrome history", \.browser)
                setting("Safari history", \.safari, note: "Requires access to Safari’s local history.").disabled(
                    !model.prefs.browser && !model.prefs.mail)
                row("Webmail history", "Previously visited webmail links. No inbox sync.") {
                    Toggle(
                        "Webmail history",
                        isOn: Binding(
                            get: { model.prefs.mail }, set: { v in if v { model.set { $0.mail = true } } else { confirmMail = true } })
                    ).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
            }
            block("Library") {
                setting("Local Git projects", \.library)
                if model.prefs.library {
                    ForEach(model.repositories, id: \.self) { path in
                        row(path.replacingOccurrences(of: Memory.home.path, with: "~")) {
                            IconAction("x", "Remove project") { removeProject = path }
                        }
                    }
                    Button("Add Git folder…") { model.addRepository() }.buttonStyle(AthrenButton(height: 30)).padding(.vertical, 4)
                }
                setting("Learn from prompts and choices", \.learning, note: "Review suggested memories before using them.")
                setting("Visual clips", \.visuals, note: "Save a short crop around one control with " + Command.clip.keys + ".")
            }
            HStack {
                if let date = model.lastSynced {
                    Text("Updated " + date.formatted(date: .omitted, time: .shortened)).foregroundStyle(Color.sub)
                }
                Spacer()
                Button(model.importing ? "Indexing…" : "Refresh now") { model.sync() }.buttonStyle(AthrenButton()).disabled(
                    model.importing || model.prefs.paused)
            }
            ForEach(model.syncWarnings, id: \.self) { warning in Text(warning).font(.ui(13)).foregroundStyle(Color.danger) }
        }
    }

    private func chooseApp(agent: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = agent ? "Add agent" : "Add browser"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else {
            model.notice("Choose an application with a bundle identifier."); return
        }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).first
        let name = Foreground.registrationName(bundle, runningName: running?.localizedName)
        guard let app = Foreground(pid: 1, bundle: id, name: name)
        else { model.notice("Choose an application with a bundle identifier."); return }
        guard !app.builtInAgent, !app.builtInBrowser, !app.terminal, !app.mail, !app.messaging else {
            model.notice("Recall already recognizes " + name + "."); return
        }
        guard model.prefs.custom_agents[id] == nil, model.prefs.custom_browsers[id] == nil else {
            model.notice("Remove " + name + " before changing its role."); return
        }
        model.set {
            if agent { $0.custom_agents[id] = name }
            else { $0.custom_browsers[id] = name }
        }
    }

    private func applications(agent: Bool) -> some View {
        let apps = agent ? model.prefs.custom_agents : model.prefs.custom_browsers
        return Group {
            row(agent ? "Agent apps" : "Browsers", agent
                ? "Look for references in prompt fields. Agent access is managed separately."
                : "Read page addresses through Accessibility. Private windows may be recorded. Privacy exclusions still apply.") {
                Button(agent ? "Add agent…" : "Add browser…") { chooseApp(agent: agent) }
                    .buttonStyle(AthrenButton(height: 30))
            }
            ForEach(apps.keys.sorted(), id: \.self) { id in
                row(apps[id] ?? id, id) {
                    Button("Remove") {
                        model.set {
                            if agent { $0.custom_agents[id] = nil }
                            else { $0.custom_browsers[id] = nil }
                        }
                    }.buttonStyle(AthrenButton(height: 30)).accessibilityLabel("Remove " + (apps[id] ?? id))
                }
            }
        }
    }

    private var prompting: some View {
        Group {
            block("Shortcuts") {
                if MacAccess.wisprInstalled {
                    row("Wispr Flow") { Text("Use your usual Wispr shortcut").foregroundStyle(Color.sub) }
                }
                ForEach(Command.allCases, id: \.rawValue) { command in
                    let name: [Command: String] = [
                        .speak: "Hold for Recall dictation", .sources: "Find a reference for the focused draft",
                        .enhance: "Add context to typed or Wispr text",
                        .history: "Show Athren Recall", .clip: "Capture a visual clip",
                    ]
                    row(name[command] ?? "") {
                        Text(command.keys).font(.ui(13, .semibold)).padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.wash, in: RoundedRectangle(cornerRadius: 6)).foregroundStyle(
                                model.conflicts.contains(command.keys) ? Color.danger : Color.sub)
                    }.opacity(command == .clip && !model.prefs.visuals ? 0.45 : 1)
                }
                if !model.conflicts.isEmpty {
                    Text("Shortcut conflict · " + model.conflicts.joined(separator: ", ")).foregroundStyle(Color.danger)
                }
            }
            block("Additional apps") {
                applications(agent: true)
                Divider()
                applications(agent: false)
            }.disabled(model.configuring)
            block("Drafts") {
                setting(
                    "Attach recent links as I type", \.assist,
                    note: "Check focused agent drafts after a pause and suggest matches. Tab Tab adds them.")
                setting("Insert strong matches on their own", \.auto_insert).disabled(!model.prefs.assist)
                row("Uncertain references", "If selected, Codex or Claude Code receives your draft, page titles, links, app names and visit times.") {
                    Picker("Uncertain references", selection: Binding(
                        get: { model.prefs.referenceProvider },
                        set: { provider in model.set { $0.referenceProvider = provider } }
                    )) {
                        Text("Local only").tag(AgentHost?.none)
                        Text("Codex").tag(AgentHost?.some(.codex)).disabled(AgentHost.installed("codex", in: ClaudeSession.home) == nil)
                        Text("Claude Code").tag(AgentHost?.some(.claude)).disabled(!ClaudeSession.installed)
                    }.labelsHidden().fixedSize()
                }
                if model.prefs.replies, let gate = model.writer.gate(model) {
                    row(gate.text) {
                        if let other = gate.instead {
                            Button("Use \(other.toolName)") { model.setDraftRouting(first: other, fallback: false) }.buttonStyle(AthrenButton(surface: .clear, height: 30))
                        }
                        if !gate.button.isEmpty { Button(gate.button) { gate.solve(model) }.buttonStyle(AthrenButton(height: 30)) }
                    }
                }
                setting("Write replies with " + ReplyKey.named(model.prefs.reply_key).name, \.replies, note: (model.writer.gate(model) == nil ? ReplyWriter.problem(provider: model.draftProvider) : nil)
                        ?? model.draftProvider.disclosure(ahead: model.prefs.replies_ahead))
                setting("Prepare replies before I tap", \.replies_ahead,
                        note: model.currentWriter == .claude
                            ? "The chat, mail, post or Claude Code window in front of you goes to Claude before you tap, with the words you are typing there. Uses more of your limit."
                            : "Only Claude Code prepares replies. Codex writes when you tap.")
                    .disabled(!model.prefs.replies)
                if model.prefs.replies && model.prefs.replies_ahead { setting("Prepare replies on a phone hotspot", \.replies_hotspot) }
                ForEach(fates.sorted { $0.value.reduce(0, +) > $1.value.reduce(0, +) }.filter { $0.value.count == 3 }, id: \.key) { app, n in
                    row("Drafts in \(app)") {
                        Text("\(n[0]) kept · \(n[1]) changed · \(n[2]) deleted").font(.ui(13)).monospacedDigit().foregroundStyle(Color.sub)
                    }
                }
                row("Draft provider") {
                    Picker("Draft provider", selection: Binding(get: { model.currentWriter }, set: { model.pick($0) })) {
                        Text("Claude Code").tag(DraftProvider.claude)
                        Text("Codex").tag(DraftProvider.codex)
                    }.labelsHidden().fixedSize()
                }
                row("Switch at usage limit", model.currentWriter == .claude || model.draftProvider == .automatic && ReplyWriter.Codex.shared.back != nil
                    ? "Codex writes while Claude Code is at its limit." : "Start with Codex, then stay on Claude Code until its limit.") {
                    Toggle("Switch at usage limit", isOn: Binding(get: { model.draftProvider == .automatic }, set: { model.switching($0) })).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                row("Draft key") {
                    Picker("Draft key", selection: Binding(get: { model.prefs.reply_key }, set: { key in model.set { $0.reply_key = key } })) {
                        ForEach(Replies.keys, id: \.id) { Text($0.name).tag($0.id) }
                    }.labelsHidden().fixedSize()
                }.disabled(!model.prefs.replies)
                setting("Silent insertion", \.instant, note: "Hide the undo indicator after a verified Tab Tab or automatic insert.")
                row("Press Return for me \(AutoSend.seconds) s after adding links") {
                    Menu(model.prefs.auto_send.isEmpty ? "Off" : "\(model.prefs.auto_send.count) on") {
                        ForEach(AutoSend.choices, id: \.key) { choice in
                            Toggle(choice.name, isOn: Binding(
                                get: { model.prefs.auto_send.contains(choice.key) },
                                set: { on in model.set { $0.auto_send.removeAll { $0 == choice.key }; if on { $0.auto_send.append(choice.key) } } }))
                        }
                    }.fixedSize()
                }
                setting(
                    "Find an agent for dictation", \.destinations,
                    note: "Outside an agent, name the app and thread or choose a recent empty draft.")
                setting("Resolve close matches locally", \.semantics, note: "Use the Mac’s English sentence model when available.")
                if model.prefs.learning {
                    row("Local ranking", "Compares your choices on this Mac. Never controls insertion.") {
                        Button("Reset\(ranking.map { " (\($0.total))" } ?? "")") {
                            model.rankingGeneration += 1
                            Task {
                                do {
                                    let _: Bool = try await model.memory.read("resetRanking")
                                    ranking = try await model.memory.read("rankingStats")
                                } catch { model.notice("Couldn’t reset the local comparison.") }
                            }
                        }.buttonStyle(AthrenButton(height: 30)).disabled(ranking?.total == 0)
                    }
                }
                row("Codex in Terminal", "If Recall misses a prompt, open /title in Codex and include App name.") {
                    Text("/title").font(.system(size: 13, weight: .medium, design: .monospaced)).textSelection(.enabled)
                }
            }
            block("Startup") {
                row("Open at login") { LoginSwitch { model.problem = $0 }.labelsHidden() }
            }
        }
    }

    private var agents: some View {
        Group {
            block("Shared references") {
                // One-click access follows each agent's own folder.
                if !model.prefs.everywhere { row(
                    "Project folder",
                    model.prefs.scope.isEmpty ? "No folder selected" : model.prefs.scope.replacingOccurrences(of: Memory.home.path, with: "~")
                ) {
                    Button("Choose…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
                        if panel.runModal() == .OK, let url = panel.url {
                            let folder = url.standardizedFileURL.resolvingSymlinksInPath().path
                            if model.prefs.scope.isEmpty && !model.prefs.cross_project { model.set { $0.scope = folder } }
                            else if model.prefs.scope != folder { nextScope = folder; confirmShareReset = true }
                        }
                    }.buttonStyle(AthrenButton(height: 30))
                } }
                row("Allow reuse across projects", "Manual clients and submit hooks can read shared items from any folder.") {
                    Toggle(
                        "Allow reuse across projects",
                        isOn: Binding(
                            get: { model.prefs.cross_project },
                            set: { _ in
                                nextScope = nil; confirmShareReset = true
                            })
                    ).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                row("Manage shared items") {
                    Button("Review") { model.show(.activity, filter: "shared") }.buttonStyle(AthrenButton(height: 30))
                }
            }
            block("Local agents") {
                setting("Read-only agent access", \.mcp, note: "Turning this off stops lookups for all local clients.")
                AgentAccess(model: model)
            }
            block("Terminal prompts") {
                setting(
                    "Include shared matches on submit", \.hooks,
                    note: "Only after you press Send. Shared references stay out of drafts that already have Recall links.")
                ForEach([true, false], id: \.self) { codex in
                    row(
                        codex ? "Codex" : "Claude Code",
                        codex && hooks[codex] == true ? "Review the Recall command in /hooks before first use." : ""
                    ) {
                        Button(hooks[codex] == true ? "Remove hook…" : "Install hook…") { confirmHook = codex }
                            .buttonStyle(AthrenButton(height: 30))
                    }
                }
            }
        }
    }
    private func applyScope() {
        if let scope = nextScope { model.set { $0.scope = scope } } else { model.set { $0.cross_project.toggle() } }
        nextScope = nil
    }
    private func changeHook(_ codex: Bool) {
        do {
            try Agents.changeHook(Agents.hookFile(codex: codex), install: hooks[codex] != true)
            refresh()
        } catch { model.problem = error.localizedDescription }
    }

    private var privacy: some View {
        Group {
            block("Local history") {
                row("Capture", model.prefs.paused ? "Imports and agent access are paused." : "Encrypted on this Mac with a key in Keychain.") {
                    Button(model.prefs.paused ? "Resume" : "Pause") { model.togglePause() }.buttonStyle(AthrenButton(height: 30))
                }
                row("Keep unpinned activity", kept?.note ?? "") {
                    Picker(
                        "Days",
                        selection: Binding(
                            get: { model.prefs.days },
                            set: { days in
                                if days < model.prefs.days { confirmDays = days } else { model.set { $0.days = days } }
                            })
                    ) {
                        ForEach([1, 7, 14, 30, 90, 180, 365], id: \.self) { days in Text(days == 1 ? "1 day" : "\(days) days").tag(days) }
                    }.labelsHidden().frame(width: 114)
                }
                // Again after another choice of days, and after Clear.
                .task(id: model.configuring) { if !model.configuring { kept = try? await model.memory.read("keptSince", as: KeptSince?.self) } }
            }
            block("Exclusions") {
                HStack(spacing: 10) {
                    Picker("Exclude", selection: $domain) {
                        Text("Website").tag(true); Text("App").tag(false)
                    }.labelsHidden().frame(width: 113)
                    TextField(domain ? "example.org" : "App name", text: $exclude).textFieldStyle(.roundedBorder)
                    Button("Exclude…") { confirmExclude = true }.buttonStyle(AthrenButton(height: 30)).disabled(
                        exclude.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.padding(.vertical, 7)
                ForEach(model.prefs.excluded_domains, id: \.self) { item in
                    row(item) { IconAction("x", "Remove domain exclusion") { model.set { $0.excluded_domains.removeAll { $0 == item } } } }
                }
                ForEach(model.prefs.excluded_apps, id: \.self) { item in
                    row(item) { IconAction("x", "Remove app exclusion") { model.set { $0.excluded_apps.removeAll { $0 == item } } } }
                }
            }
            block("Delete") {
                row("Including memories, pins and clips") {
                    Button("Clear local history…") { confirmClear = true }.buttonStyle(AthrenButton(surface: .remove))
                }
            }
        }
    }
    private func addExclusion() {
        let text = exclude.trimmingCharacters(in: .whitespacesAndNewlines)
        model.set { p in
            if domain {
                let host = (URL(string: text)?.host ?? text).lowercased()
                if !p.excluded_domains.contains(host) { p.excluded_domains.append(host) }
            } else if !p.excluded_apps.contains(text) {
                p.excluded_apps.append(text)
            }
        }
        exclude = ""
    }
}
