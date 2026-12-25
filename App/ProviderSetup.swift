import AppKit
import SwiftUI

struct DraftTools: Equatable {
    let codex: Bool
    let claude: Bool

    @MainActor static func detect() -> Self {
        Self(codex: ReplyWriter.Codex.shared.find() != nil, claude: ReplyWriter.installed())
    }

    func supports(_ choice: DraftProvider) -> Bool {
        switch choice {
        case .claude: claude
        case .codex: codex
        case .automatic: codex && claude
        }
    }

    func suggested(_ saved: DraftProvider) -> DraftProvider {
        if supports(saved) || saved == .automatic { return saved }
        return codex ? .codex : .claude
    }
}

// What keeps a tap from becoming a reply: one sentence and one button, the same in setup, in Settings and in the notch.
enum WriterGate: Hashable {
    case missing
    case only(DraftProvider)
    case signedOut(DraftProvider, other: Bool)
    case limited(DraftProvider, other: Bool)

    // `switches`: he allowed the other one to take over, which it does by itself.
    static func of(_ writer: DraftProvider, switches: Bool, tools: DraftTools, signedOut: Bool, limited: Bool) -> Self? {
        let other = tools.supports(writer.alternate)
        guard tools.supports(writer) else { return !other ? .missing : switches ? nil : .only(writer.alternate) }
        if switches && other { return nil }
        return signedOut ? .signedOut(writer, other: other) : limited ? .limited(writer, other: other) : nil
    }
    // The words ReplyWriter gives a tap that failed. nil: nothing here can solve it.
    static func of(notice: String, writer: DraftProvider, tools: DraftTools) -> Self? {
        if notice.hasPrefix("Needs ") { return of(writer, switches: false, tools: tools, signedOut: false, limited: false) }
        for tool in [DraftProvider.claude, .codex] {
            if notice == "Check your \(tool.toolName) login" { return .signedOut(tool, other: tools.supports(tool.alternate)) }
            if notice == "\(tool.toolName) is at its usage limit" { return .limited(tool, other: tools.supports(tool.alternate)) }
        }
        return nil
    }

    var text: String {
        switch self {
        case .missing: "Recall writes with Claude Code. It is not on this Mac yet."
        case let .only(tool): "\(tool.toolName) is on this Mac and can write your replies. It then gets the chat you tap in."
        case let .signedOut(tool, other: true): "\(tool.toolName) is signed out. \(tool.alternate.toolName) can write instead. It then gets the chat you tap in."
        case let .signedOut(tool, other: false): "\(tool.toolName) is signed out."
        case let .limited(tool, other: true): "\(tool.toolName) is at its limit. \(tool.alternate.toolName) can take over until \(tool == .claude ? "it resets" : "its own"). It then gets the chat you tap in."
        case let .limited(tool, other: false): "\(tool.toolName) is at its limit. Replies come back when it resets."
        }
    }
    // Empty: only waiting helps.
    var button: String {
        switch self {
        case .missing: "Get Claude Code"
        case let .only(tool): "Use \(tool.toolName)"
        case .signedOut: "Sign in"
        case let .limited(tool, other): !other ? "" : tool == .claude ? "Codex for now" : "Use Claude Code"
        }
    }
    // A second way out, where there is one.
    var instead: DraftProvider? { if case let .signedOut(tool, other: true) = self { tool.alternate } else { nil } }
    @MainActor func solve(_ model: Workspace) {
        switch self {
        case .missing:
            if let page = URL(string: "https://code.claude.com/docs/en/quickstart") { NSWorkspace.shared.open(page) }
        case let .only(tool): model.setDraftRouting(first: tool, fallback: false)
        case let .signedOut(tool, _): if !SignIn.open(tool) { model.problem = "Open Terminal and sign in to \(tool.toolName)." }
        case let .limited(tool, other): if other { if tool == .claude { model.standIn() } else { model.setDraftRouting(first: .claude, fallback: true) } }
        }
    }
}

// The tool's own sign-in, in a Terminal window he can see. It can ask for a code there, which nothing else could answer.
enum SignIn {
    static func script(_ cli: URL, _ tool: DraftProvider) -> String {
        "#!/bin/sh\nclear\nexec \(Agents.quoted(cli.path)) \(tool == .codex ? "login" : "auth login")\n"
    }
    @MainActor static func open(_ tool: DraftProvider) -> Bool {
        guard let cli = tool == .codex ? ReplyWriter.Codex.shared.find() : AgentHost.installed("claude", in: ClaudeSession.home) else { return false }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Sign in to \(tool.toolName).command")
        do {
            try Data(script(cli, tool).utf8).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        } catch { return false }
        return NSWorkspace.shared.open(file)
    }
}

// Is there a writer, is it signed in, is it at its limit? Looked at while a screen shows it, never in the background.
@MainActor @Observable final class WriterCheck {
    private(set) var tools: DraftTools
    private(set) var signedIn: Bool?
    private(set) var limited = false
    @ObservationIgnored var detect: @MainActor () -> DraftTools
    @ObservationIgnored var status: () async -> Bool?
    // At a tap, or while preparing: that one counts while it has an end, because no tap tells it that Claude writes again.
    @ObservationIgnored var atLimit: () -> Bool = { ReplyWriter.claude.quotaReached || ReplyAhead.claude.quotaReached && ReplyAhead.claude.limitEnds != nil }

    init(detect: @escaping @MainActor () -> DraftTools = DraftTools.detect, status: @escaping () async -> Bool? = WriterCheck.ask) {
        self.detect = detect
        self.status = status
        tools = detect()
    }

    func look(_ writer: DraftProvider) async {
        let found = detect(), full = writer == .claude && atLimit()
        if tools != found { tools = found }
        if limited != full { limited = full }
        // Codex says so at a tap. ponytail: `codex login status` could answer it here once somebody needs it.
        let answer = writer == .claude && found.claude ? await status() : nil
        guard signedIn != answer else { return }
        // A session that was started signed out does not see the new login.
        if signedIn == false { ReplyWriter.claude.close(); ReplyAhead.claude.close() }
        signedIn = answer
    }
    func gate(_ model: Workspace) -> WriterGate? {
        WriterGate.of(model.currentWriter, switches: model.draftProvider == .automatic, tools: tools, signedOut: signedIn == false, limited: limited)
    }

    // `claude auth status --json`: 0.3 s, no model, nothing sent. nil: an older Claude Code, which refuses "--json" and
    // answers nothing, or no answer in time. A tap then tells; no answer never counts as signed out.
    nonisolated static func answer(_ output: Data) -> Bool? {
        ((try? JSONSerialization.jsonObject(with: output)) as? [String: Any])?["loggedIn"] as? Bool
    }
    nonisolated static func ask() async -> Bool? {
        // Never the real login from a test program.
        guard Bundle.main.bundleIdentifier == "nl.athren.recall", let cli = AgentHost.installed("claude", in: ClaudeSession.home) else { return nil }
        return await status(cli)
    }
    nonisolated static func status(_ cli: URL, home: URL = ClaudeSession.home) async -> Bool? {
        await Task.detached(priority: .userInitiated) {
            let process = Process(), pipe = Pipe()
            process.executableURL = cli
            process.arguments = ["auth", "status", "--json"]
            process.currentDirectoryURL = FileManager.default.temporaryDirectory
            // As ClaudeSession starts it, so it finds the same login.
            var env = ProcessInfo.processInfo.environment.filter { ["USER", "LOGNAME", "LANG", "TMPDIR", "CLAUDE_CONFIG_DIR"].contains($0.key) }
            env["HOME"] = home.path
            env["PATH"] = AgentHost.path(cli, in: home)
            for key in ["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "DISABLE_AUTOUPDATER", "DISABLE_TELEMETRY", "DISABLE_ERROR_REPORTING"] { env[key] = "1" }
            process.environment = env
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            let late = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: late)
            defer { late.cancel() }
            return answer((try? pipe.fileHandleForReading.readToEnd()) ?? Data())
        }.value
    }
}
