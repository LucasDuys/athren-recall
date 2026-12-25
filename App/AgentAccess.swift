import SwiftUI

// The same opt-in controls appear after the sample and in Agent access.
// One click connects every detected client for every project; each agent
// reads only its own project's items. Ticking a client does not grant access.
struct AgentAccess: View {
    @Environment(\.accessibilityReduceMotion) private var reduce
    let model: Workspace
    var back: (() -> Void)?
    var finish: (() -> Void)?
    @State private var clients = [AgentConnector]()
    @State private var records = [AgentHost: AgentRegistration]()
    @State private var skipped = Set<AgentHost>()
    @State private var resetSharing = false
    @State private var messages = [AgentHost: String]()
    @State private var shared: [Entry]?
    @State private var busy = false
    @State private var details = false
    @State private var example = false
    @State private var removing: AgentConnector?
    @State private var checking: AgentConnector?
    @State private var sample: AgentProbe?
    @State private var reply = ""
    @State private var surface = "CLI"
    @State private var apps = [ConfigClient]()
    @State private var linked = Set<ConfigClient.Kind>()
    @State private var appMessages = [ConfigClient.Kind: String]()
    @State private var pendingApp: ConfigClient?

    private var onboarding: Bool { finish != nil }
    private var choices: [AgentConnector] { clients.filter { $0.cli != nil && records[$0.host] == nil && !skipped.contains($0.host) } }
    private var ready: Bool { !model.prefs.paused && shared != nil }
    private var enabled: Bool { ready && model.prefs.mcp }
    // A registration from before one-click setup still belongs to its folder.
    private func inScope(_ record: AgentRegistration) -> Bool {
        record.project.isEmpty || model.prefs.everywhere || record.project == model.prefs.scope
    }
    private func folder(_ record: AgentRegistration?) -> String {
        guard let project = record?.project, !project.isEmpty else { return "" }
        return " in " + project.replacingOccurrences(of: Memory.home.path, with: "~")
    }

    var body: some View {
        Group {
            if onboarding {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        HStack(spacing: 8) {
                            AthrenMark().frame(width: 29, height: 29)
                            Text("Athren Recall").font(.ui(18, .semibold)).tracking(-0.5)
                            Spacer().frame(height: 32).contentShape(Rectangle()).gesture(WindowDragGesture())
                            Button("Back") { back?() }.buttonStyle(AthrenButton(surface: .clear, height: 32))
                        }
                        VStack(alignment: .leading, spacing: 7) {
                            Text("Review agent access").font(.ui(30, .medium)).tracking(-1.1)
                            Text("Recall connects supported agents during setup. You can disconnect them here or in Settings → Agent access. Autofill works without sharing history with agents.").font(.ui(14))
                                .foregroundStyle(Color.sub)
                        }
                        controls.padding(21).background(Color.well, in: RoundedRectangle(cornerRadius: 19))
                    }.frame(maxWidth: 650).padding(34).frame(maxWidth: .infinity)
                }.background { NativeMaterial().ignoresSafeArea() }.foregroundStyle(Color.ink).font(.ui()).tint(.steel)
            } else {
                controls.padding(.vertical, 9)
            }
        }
        .disabled(busy || model.configuring)
        .onAppear { detect() }
        .onDisappear { stopCheck() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !busy { detect() }
        }
        .task(id: model.prefs) {
            detect()
            shared = nil
            if model.prefs.paused || !model.prefs.mcp || checking?.registration.map(inScope) == false { stopCheck() }
            do {
                let items: [Entry] = try await model.memory.read("list", ["filter": "shared", "limit": 4])
                if !Task.isCancelled { shared = items }
            } catch { model.problem = error.localizedDescription }
        }
        .alert(
            "Disconnect \(removing?.host.name ?? "agent")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Disconnect", role: .destructive) { if let removing { change([removing], disconnect: true) } }
        } message: {
            Text(
                (removing?.host == .codex ? "This removes the shared local CLI, IDE and desktop registration. " : "")
                    + "Previously received context stays with the recipient. Manual setup and hooks are separate.")
        }
        .alert("Connect for every project?", isPresented: $resetSharing) {
            Button("Cancel", role: .cancel) { pendingApp = nil }
            Button("Clear shares and connect", role: .destructive) {
                if let app = pendingApp { connect(app, force: true) } else { connect() }
                pendingApp = nil
            }
        } message: {
            Text("Your shared references were for one folder, so connecting clears them. Share the ones you want again afterward.")
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 13) {
            if model.prefs.mcp || model.prefs.paused {
                consent
                Divider()
            }
            ForEach(clients, id: \.host) { client in
                row(client)
            }
            ForEach(apps, id: \.kind) { app in
                appRow(app)
            }
            if let checking, let sample {
                verification(checking, sample)
            } else {
                HStack(spacing: 10) {
                    if clients.contains(where: { $0.cli != nil && records[$0.host] == nil }) {
                        Button("Connect agents") {
                            if !model.prefs.everywhere && shared?.isEmpty == false { resetSharing = true } else { connect() }
                        }
                            .buttonStyle(AthrenButton(surface: .solid, height: 37, inset: 16)).disabled(!ready || choices.isEmpty)
                    }
                    if busy { ProgressView().controlSize(.small) }
                    if let finish {
                        Button("Open Activity", action: finish)
                            .buttonStyle(AthrenButton(surface: .clear, height: 37))
                    }
                    Spacer()
                    Button("Example") { example.toggle() }.buttonStyle(.plain).foregroundStyle(Color.steel)
                        .popover(isPresented: $example) {
                            Text("Claude can look up the retry pattern you shared while it works.")
                                .font(.ui(14)).frame(width: 234, alignment: .leading).padding(16)
                        }
                }
            }
            if sample == nil { advanced }
        }
    }

    private var consent: some View {
        VStack(alignment: .leading, spacing: 5) {
            if model.prefs.paused {
                note("Paused. Resume Recall to allow lookups.")
            } else if let shared {
                if shared.isEmpty {
                    note("Nothing shared yet. A temporary sample lets you test access.")
                } else {
                    Text(
                        "Shared · " + shared.prefix(3).map { $0.title.isEmpty ? $0.kind : $0.title }.joined(separator: ", ")
                            + (shared.count > 3 ? " …" : "")
                    ).font(.ui(13, .medium)).lineLimit(2)
                    if onboarding {
                        Button("Review all shared references") {
                            finish?(); model.show(.activity, filter: "shared")
                        }.buttonStyle(.plain)
                    }
                }
            } else {
                note("Checking shared items…")
            }
            Toggle(model.prefs.everywhere ? "Memories I approved and my prompts" : "Memories I approved and my prompts in this project", isOn: Binding(
                get: { model.prefs.agent_memory }, set: { value in model.set { $0.agent_memory = value } }
            )).toggleStyle(.checkbox).font(.ui(13, .medium))
            Toggle("Agents can propose memories for my review", isOn: Binding(
                get: { model.prefs.agent_save }, set: { value in model.set { $0.agent_save = value } }
            )).toggleStyle(.checkbox).font(.ui(13, .medium))
            note(
                "Agents read what Recall recorded: pages, apps, chats and mail, the full text only when they open an item"
                    + (model.prefs.agent_memory ? ", plus memories you approved and your prompts" + (model.prefs.everywhere ? " from their project." : " here.") : ".")
                    + " Private windows, excluded apps and sites, and forgotten items stay out. Results may enter the model’s context.")
            if model.prefs.cross_project { note("Reuse across projects is on. Manual clients can use any folder.") }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.ui(13)).foregroundStyle(Color.sub).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ client: AgentConnector) -> some View {
        let host = client.host
        let record = records[host]
        let current = record?.active == true && record?.command == client.command && record.map(inScope) == true && client.cli != nil
        let identity = HStack(spacing: 10) {
            SourceBadge(e: Entry(kind: "prompt", app: host.name), size: 33)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(host.name).font(.ui(14, .semibold))
                    if let record {
                        Text(status(client, record)).font(.ui(12, .medium))
                            .foregroundStyle(current && enabled && record.verified != nil ? Color.moss : Color.sub)
                    } else if client.cli == nil {
                        note("CLI unavailable")
                    }
                }
                note(
                    host == .codex
                        ? "One setup for CLI, IDE and local ChatGPT desktop. Verify each separately."
                        : record?.project.isEmpty == false ? "Only this project." : "Every project.")
            }
            Spacer(minLength: 3)
        }.contentShape(Rectangle())
        return VStack(alignment: .leading, spacing: 4) {
            if record == nil && client.cli != nil {
                Toggle(
                    isOn: Binding(
                        get: { !skipped.contains(host) },
                        set: { value in
                            if value { skipped.remove(host) } else { skipped.insert(host) }
                        })
                ) { identity }
                .toggleStyle(.checkbox).accessibilityLabel("Connect " + host.name)
            } else {
                HStack(spacing: 10) {
                    identity
                    if record != nil {
                        if current {
                            Button("Verify") { startCheck(client) }.buttonStyle(AthrenButton(height: 30))
                                .disabled(!enabled || sample != nil).accessibilityLabel("Verify " + host.name)
                        }
                        Button("Disconnect") { removing = client }.buttonStyle(AthrenButton(surface: .clear, height: 30, inset: 6))
                            .accessibilityLabel("Disconnect " + host.name)
                    }
                }
            }
            if let message = messages[host] {
                Text(message).font(.ui(13)).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // Claude Desktop, Cursor and VS Code: Recall's entry in the app's own MCP settings file.
    private func appRow(_ app: ConfigClient) -> some View {
        let on = linked.contains(app.kind)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                SourceBadge(e: Entry(kind: "prompt", app: app.badge), size: 33)
                Text(app.name).font(.ui(14, .semibold))
                if on {
                    Text(enabled ? "Connected" : "Access off").font(.ui(12, .medium)).foregroundStyle(enabled ? Color.moss : Color.sub)
                }
                Spacer(minLength: 3)
                Button(on ? "Disconnect" : "Connect") { toggle(app, connected: on) }
                    .buttonStyle(AthrenButton(surface: on ? .clear : .pale, height: 30, inset: on ? 6 : 12))
                    .accessibilityLabel((on ? "Disconnect " : "Connect ") + app.name)
            }
            if let message = appMessages[app.kind] {
                Text(message).font(.ui(13)).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func toggle(_ app: ConfigClient, connected: Bool) {
        if !connected { connect(app); return }
        do {
            try app.disconnect()
            appMessages[app.kind] = nil
        } catch { appMessages[app.kind] = error.localizedDescription }
        detect()
    }
    // Like Connect agents: access for every project, after asking when that clears one folder's shares.
    private func connect(_ app: ConfigClient, force: Bool = false) {
        if !force && !model.prefs.everywhere && shared?.isEmpty == false { pendingApp = app; resetSharing = true; return }
        do {
            let original = model.prefs
            try app.connect()
            model.agentsConnected(since: original)
            appMessages[app.kind] = nil
        } catch { appMessages[app.kind] = error.localizedDescription }
        detect()
    }

    private func status(_ client: AgentConnector, _ record: AgentRegistration) -> String {
        if !record.active { return "Access off" }
        if client.cli == nil { return "CLI unavailable" }
        if record.command != client.command { return "App moved · reconnect" }
        if !inScope(record) { return "Other folder · reconnect" }
        if model.prefs.paused { return "Paused" }
        if !model.prefs.mcp { return "Access off" }
        if record.verified != nil { return "Connected · " + (record.surface ?? "CLI") }
        return "Configured · " + record.version
    }

    private func verification(_ client: AgentConnector, _ sample: AgentProbe) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Check " + client.host.name).font(.ui(14, .semibold))
                if client.host == .codex {
                    Picker("Local surface", selection: $surface) {
                        ForEach(["CLI", "IDE", "Desktop"], id: \.self) { Text($0) }
                    }.labelsHidden().frame(width: 108)
                }
            }
            note(
                "In a new local session\(folder(client.registration)), use this prompt and approve the two read-only tools. If tools are missing, reopen that client."
            )
            Text(sample.prompt).font(.ui(13.5)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Copy prompt") { model.copy(sample.prompt) }.buttonStyle(AthrenButton(height: 31))
                TextField("Word from reply", text: $reply).textFieldStyle(.roundedBorder)
                Button("Confirm") {
                    do {
                        try client.confirm(reply, surface: surface)
                        messages[client.host] = nil; stopCheck(); detect()
                    } catch { messages[client.host] = error.localizedDescription }
                }.buttonStyle(AthrenButton(surface: .solid, height: 31)).disabled(reply.isEmpty || !enabled)
                Button("Cancel") { stopCheck() }.buttonStyle(AthrenButton(surface: .clear, height: 31))
            }
        }.padding(14).background(Color.tintFill, in: RoundedRectangle(cornerRadius: 12))
            .task(id: sample.id) {
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
                if self.sample?.id == sample.id { stopCheck(); messages[client.host] = "Check expired. Start a new check." }
            }
    }

    private var advanced: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduce ? nil : Motion.spring) { details.toggle() }
            } label: {
                HStack(spacing: 7) {
                    Rune("chevron.down", 11).rotationEffect(.degrees(details ? 0 : -90))
                    Text("Other clients and advanced setup")
                    Spacer()
                }.frame(minHeight: 34).contentShape(Rectangle())
            }.buttonStyle(TapStyle()).accessibilityLabel("Other clients and advanced setup")
                .accessibilityValue(details ? "Expanded" : "Collapsed")
            if details {
                VStack(alignment: .leading, spacing: 9) {
                    note(
                        "In a local editor or Claude Desktop with stdio support, add the Recall entry to your MCP settings."
                            + (model.prefs.everywhere ? "" : " Start in the chosen folder and turn on read-only access in Settings.")
                    )
                    HStack {
                        Button("Copy JSON") { model.copy(Agents.config) }.buttonStyle(AthrenButton(height: 30))
                        Button("Copy Codex command") { model.copy(Agents.codexCommand) }.buttonStyle(AthrenButton(height: 30))
                        if AgentHost.installed("grok", in: Memory.home) != nil {
                            Button("Copy Grok Build command") {
                                model.copy("grok mcp add recall -- " + Agents.quoted(Agents.executable) + " --mcp")
                            }.buttonStyle(AthrenButton(height: 30))
                        } else {
                            note("Grok Build CLI unavailable")
                        }
                    }
                    note(
                        "Recall can’t distinguish apps using the same registration. ChatGPT web, Grok web, Grok Bot and cloud threads have no local tool access."
                    )
                }.padding(.top, 8)
            }
        }.font(.ui(13, .medium))
    }

    private func detect() {
        clients = AgentHost.allCases.map { AgentConnector($0) }
        for client in clients {
            records[client.host] = client.registration
        }
        apps = ConfigClient.Kind.allCases.map { ConfigClient($0) }.filter { $0.installed() }
        linked = Set(apps.filter(\.connected).map(\.kind))
    }
    private func startCheck(_ client: AgentConnector) {
        do {
            sample = try client.startCheck(); checking = client
            messages[client.host] = nil; surface = "CLI"; reply = ""
        } catch { messages[client.host] = error.localizedDescription }
    }
    private func stopCheck() {
        checking?.cancelCheck(); sample = nil; checking = nil; reply = ""
    }
    private func connect() {
        guard ready else { return }
        change(choices)
    }
    private func change(_ targets: [AgentConnector], disconnect: Bool = false) {
        guard !busy, !targets.isEmpty else { return }
        busy = true; stopCheck()
        let original = model.prefs
        Task {
            defer { detect(); busy = false }
            var successful = false
            for client in targets {
                do {
                    try await Task.detached {
                        try AutoConnect.gate.withLock {
                            if disconnect {
                                try client.disconnect()
                                RecallSkill.remove(client.host)
                            } else {
                                try client.connect(project: "")
                                try? RecallSkill.install(client.host)
                            }
                        }
                    }.value
                    successful = true; messages[client.host] = nil
                } catch { messages[client.host] = error.localizedDescription }
            }
            if !disconnect && successful { model.agentsConnected(since: original) }
        }
    }
}
