import CryptoKit
import Foundation

enum AgentHost: String, Codable, CaseIterable, Identifiable {
    case codex, claude
    var id: String { rawValue }
    var name: String { self == .codex ? "Codex" : "Claude Code" }
    // An empty project registers for every project: Claude Code's user scope. Codex has one scope.
    func scope(_ project: String) -> [String] { self == .claude ? ["--scope", project.isEmpty ? "user" : "local"] : [] }

    // Folders only: no shell is started, so no profile can hang it.
    static func installed(_ tool: String, in home: URL) -> URL? {
        let home = home.path
        var roots = [
            home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin",
            home + "/.volta/bin", home + "/.npm-global/bin", home + "/.local/share/fnm/aliases/default/bin",
            home + "/.claude/local", home + "/.bun/bin", home + "/Library/pnpm", home + "/Library/pnpm/bin",
        ]
        // npm's own prefix. The file can hold a login too: only this line is read.
        if let settings = try? String(contentsOfFile: home + "/.npmrc", encoding: .utf8) {
            for line in settings.split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'")) }
                guard parts.count == 2, parts[0] == "prefix" else { continue }
                let folder = parts[1].replacingOccurrences(of: "${HOME}", with: home)
                roots.append((folder.hasPrefix("~/") ? home + folder.dropFirst() : folder) + "/bin")
            }
        }
        // One folder per version of Node: the newest that has the tool.
        for (versions, bin) in [
            ("/.nvm/versions/node", "/bin"), ("/.local/share/fnm/node-versions", "/installation/bin"),
            ("/Library/Application Support/fnm/node-versions", "/installation/bin"), ("/.fnm/node-versions", "/installation/bin"),
            ("/.asdf/installs/nodejs", "/bin"), ("/.local/share/mise/installs/node", "/bin"),
        ] {
            let found = (try? FileManager.default.contentsOfDirectory(atPath: home + versions)) ?? []
            roots += found.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { home + versions + "/" + $0 + bin }
        }
        roots += [home + "/.asdf/shims", home + "/.local/share/mise/shims"]
        if tool == "codex" {
            roots += ["/Applications/Codex.app/Contents/Resources", home + "/Applications/Codex.app/Contents/Resources"]
        }
        return roots.map { URL(fileURLWithPath: $0).appendingPathComponent(tool) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
    // PATH for a tool Recall starts. Installed by bun or npm it is a script that needs Node, which can be in another folder.
    static func path(_ cli: URL, in home: URL) -> String {
        let folders = [cli.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        return (folders + [installed("node", in: home)?.deletingLastPathComponent().path].compactMap { $0 }.filter { !folders.contains($0) })
            .joined(separator: ":")
    }
}

// One local registration per host. Its random identifier is a revocation
// handle, not proof of client identity. The project and sharing gates still apply.
// An empty project means every project (one-click setup).
struct AgentRegistration: Codable {
    let host: AgentHost
    let id: UUID
    let project: String
    let command: String
    let fingerprint: String
    let version: String
    var active = true
    var verified: Date?
    var surface: String?
}

struct AgentProbe: Codable {
    let registration: UUID
    let id: Int64
    let expires: Date
    var digest: String?
    var topic: String { "Recall check " + String(id) }
    var prompt: String {
        "Search Recall for “" + topic + "”, fetch that single test reference and reply only with its check word."
    }
}

struct AgentConnector {
    private typealias JSON = [String: Any]
    let host: AgentHost
    let home: URL
    let cli: URL?
    let command: String
    init(_ host: AgentHost, home: URL = Memory.home, cli: URL? = nil, command: String = Agents.executable) {
        self.host = host
        self.home = home.standardizedFileURL.resolvingSymlinksInPath()
        self.command = command
        self.cli = cli ?? AgentHost.installed(host.rawValue, in: self.home)
    }

    private var folder: URL { home.appendingPathComponent("Library/Application Support/Athren Recall/Connections", isDirectory: true) }
    private var receipt: URL { folder.appendingPathComponent(host.rawValue + ".json") }
    private var check: URL { folder.appendingPathComponent(host.rawValue + "-check.json") }
    private var fm: FileManager { .default }
    private var config: URL {
        if host == .codex { return home.appendingPathComponent(".codex/config.toml") }
        if ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] != nil {
            return home.appendingPathComponent(".claude/.claude.json")
        }
        return home.appendingPathComponent(".claude.json")
    }
    private func save(_ item: some Encodable, to url: URL) throws {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard folder.resolvingSymlinksInPath().path == folder.path else { throw Failure("Check the Recall data folder.") }
        try JSONEncoder().encode(item).write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    private func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard url.resolvingSymlinksInPath().path == url.path, let data = try? Data(contentsOf: url), data.count < 8192 else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
    private func digest(_ data: Data) -> String { Data(SHA256.hash(data: data)).base64EncodedString() }
    var registration: AgentRegistration? {
        guard let value = load(AgentRegistration.self, from: receipt), value.host == host else { return nil }
        return value
    }
    func validate(_ id: UUID, project: String) throws {
        guard let record = registration, record.active, record.id == id, record.command == command else {
            throw Failure("This connection is off or out of date. Reconnect in Agent access.")
        }
        guard record.project.isEmpty || record.project == project else {
            throw Failure("Start the client in the project folder selected in Athren Recall.")
        }
    }

    // Only explicit setup or disconnect runs a native client. Do not start a
    // shell, source profiles, change trust, load credentials or echo client logs.
    private func run(_ args: [String], in project: String, allowMissing: Bool = false) throws -> Data? {
        guard let cli, fm.isExecutableFile(atPath: cli.path) else { throw Failure("Install the local \(host.name) CLI, then try again.") }
        let proc = Process(), pipe = Pipe()
        proc.executableURL = cli
        proc.arguments = args
        proc.currentDirectoryURL = URL(fileURLWithPath: project.isEmpty ? home.path : project)
        var env = ProcessInfo.processInfo.environment.filter {
            ["HOME", "USER", "LOGNAME", "LANG", "TMPDIR", "CODEX_HOME", "CLAUDE_CONFIG_DIR"].contains($0.key)
        }
        env["HOME"] = home.path
        env["PATH"] = AgentHost.path(cli, in: home)
        for key in ["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "DISABLE_AUTOUPDATER", "DISABLE_TELEMETRY", "DISABLE_ERROR_REPORTING"] {
            env[key] = "1"
        }
        proc.environment = env
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = pipe
        proc.standardError = pipe
        let error = Failure("Check \(host.name) permissions and local setup, then try again.")
        do { try proc.run() } catch { throw Failure("Couldn’t open \(host.name). Check the app and project folder.") }
        let deadline = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: deadline)
        defer { deadline.cancel() }
        var output = Data()
        while let chunk = try pipe.fileHandleForReading.read(upToCount: 8192), !chunk.isEmpty {
            output.append(chunk)
            if output.count > 65_536 { proc.terminate(); throw error }
        }
        proc.waitUntilExit()
        if proc.terminationStatus == 0 { return output }
        if allowMissing && proc.terminationStatus == 1
            && String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                == "Error: No MCP server named 'recall' found."
        {
            return nil
        }
        throw error
    }

    private var conflict: Failure { Failure("An existing Recall entry is different. Review it in \(host.name).") }
    private func profileMode(in project: String) throws -> Int? {
        let env = ProcessInfo.processInfo.environment
        let configured = env[host == .codex ? "CODEX_HOME" : "CLAUDE_CONFIG_DIR"]
        guard configured.map({ URL(fileURLWithPath: $0).resolvingSymlinksInPath().path == config.deletingLastPathComponent().path }) ?? true,
            config.path.hasPrefix(home.path + "/"), config.resolvingSymlinksInPath().path == config.path,
            (try? fm.destinationOfSymbolicLink(atPath: config.path)) == nil,
            project.isEmpty || project != "/" && project != home.path
                && (try? URL(fileURLWithPath: project).resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        else { throw Failure("Choose one project and use the default local profile. Check for linked settings files.") }
        guard fm.fileExists(atPath: config.path) else { return nil }
        let attrs = try fm.attributesOfItem(atPath: config.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular, let mode = attrs[.posixPermissions] as? Int,
            mode & 0o200 != 0, fm.isWritableFile(atPath: config.path)
        else { throw Failure("The client settings are read-only. Check access before retrying.") }
        return mode
    }

    // Reading Claude's local entry avoids running 'mcp get', which can launch
    // an unknown server. Codex exposes a non-launching inspection command.
    private func entry(in project: String) throws -> JSON? {
        func object(_ file: URL) throws -> JSON {
            guard fm.fileExists(atPath: file.path) else { return [:] }
            guard file.resolvingSymlinksInPath().path == file.path,
                let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 8_000_000,
                let data = try? Data(contentsOf: file), let value = try? JSONSerialization.jsonObject(with: data) as? JSON
            else { throw Failure("Review your local MCP settings. Recall left them unchanged.") }
            return value
        }
        if host == .codex {
            guard let data = try run(["mcp", "get", "recall", "--json"], in: project, allowMissing: true) else { return nil }
            guard let root = try? JSONSerialization.jsonObject(with: data) as? JSON,
                root["name"] as? String == "recall", root["enabled"] as? Bool == true
            else { throw conflict }
            return root
        }
        let root = try object(config)
        if project.isEmpty {
            guard let saved = (root["mcpServers"] as? JSON)?["recall"] else { return nil }
            guard let result = saved as? JSON else { throw conflict }
            return result
        }
        let workspace = try object(URL(fileURLWithPath: project).appendingPathComponent(".mcp.json"))
        for profile in [root, workspace] where (profile["mcpServers"] as? JSON)?["recall"] != nil { throw conflict }
        guard let absolute = realpath(project, nil) else { throw Failure("Choose an existing project folder.") }
        defer { free(absolute) }
        let projects = root["projects"] as? [String: JSON]
        let local = projects?[String(cString: absolute)] ?? projects?[project]
        guard let saved = (local?["mcpServers"] as? JSON)?["recall"] else { return nil }
        guard let result = saved as? JSON else { throw conflict }
        return result
    }
    private func fingerprint(_ entry: JSON) throws -> String {
        digest(try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]))
    }
    private func change(_ args: [String], in project: String, mode: Int?) throws {
        _ = try run(args, in: project)
        if fm.fileExists(atPath: config.path), config.resolvingSymlinksInPath().path == config.path {
            try fm.setAttributes([.posixPermissions: mode ?? 0o600], ofItemAtPath: config.path)
        }
    }

    @discardableResult func connect(project: String) throws -> AgentRegistration {
        guard !Agents.temporary(command) else { throw Agents.moveFirst }
        guard project.isEmpty || project.hasPrefix("/") else { throw Failure("Choose one project folder first.") }
        let project = project.isEmpty ? "" : URL(fileURLWithPath: project).standardizedFileURL.resolvingSymlinksInPath().path
        let mode = try profileMode(in: project)
        if let old = registration, old.project != project || old.command != command {
            throw Failure("Disconnect the previous folder or app location first.")
        }
        let version = try run(["--version"], in: project) ?? Data()
        let number = String(decoding: version, as: UTF8.self).split(whereSeparator: \.isWhitespace)
            .first { $0.first?.isNumber == true && $0.allSatisfy { $0.isNumber || $0 == "." } }
        guard let number, number.count < 24 else { throw Failure("Check the local \(host.name) CLI version.") }
        if let found = try entry(in: project) {
            guard let old = registration, old.active, try fingerprint(found) == old.fingerprint else { throw conflict }
            return old
        }
        let id = UUID()
        let args = ["--mcp", "--connection", host.rawValue, id.uuidString]
        let options = host.scope(project) + (host == .claude ? ["--transport", "stdio"] : [])
        try change(["mcp", "add"] + options + ["recall", "--", command] + args, in: project, mode: mode)
        guard let saved = try entry(in: project), let transport = (host == .codex ? saved["transport"] as? JSON : saved),
            transport["type"] as? String == "stdio", transport["command"] as? String == command,
            transport["args"] as? [String] == args
        else { throw Failure("Check the new entry in \(host.name). Access is still off.") }
        let record = AgentRegistration(
            host: host, id: id, project: project, command: command,
            fingerprint: try fingerprint(saved), version: String(number))
        try save(record, to: receipt)
        return record
    }

    func disconnect() throws {
        guard var old = registration else { throw conflict }
        old.active = false
        try save(old, to: receipt)
        cancelCheck()
        let mode = try profileMode(in: old.project)
        if let found = try entry(in: old.project) {
            guard try fingerprint(found) == old.fingerprint else { throw conflict }
            try change(["mcp", "remove"] + host.scope(old.project) + ["recall"], in: old.project, mode: mode)
            guard try entry(in: old.project) == nil else { throw Failure("Access is off. Remove the entry in \(host.name).") }
        }
        try fm.removeItem(at: receipt)
    }

    func startCheck() throws -> AgentProbe {
        guard let old = registration, old.active, old.command == command else { throw Failure("Reconnect before checking this client.") }
        let sample = AgentProbe(
            registration: old.id, id: Int64.random(in: 1_000_000_000...2_000_000_000), expires: Date().addingTimeInterval(300))
        try save(sample, to: check)
        return sample
    }
    func probe(for id: UUID) -> AgentProbe? {
        guard let item = load(AgentProbe.self, from: check), item.registration == id, item.expires > Date() else { return nil }
        return item
    }
    func issueWord(_ sample: AgentProbe) throws -> String {
        guard var pending = probe(for: sample.registration), pending.id == sample.id else { throw Failure("Start a fresh connection check.") }
        let word = String((0..<9).map { _ in "abcdefghjkmnpqrstuvwxyz".randomElement()! })
        pending.digest = digest(Data(word.utf8))
        try save(pending, to: check)
        return word
    }
    func confirm(_ input: String, surface: String = "CLI") throws {
        guard var old = registration, old.active, old.command == command, let sample = probe(for: old.id),
            sample.digest == digest(Data(input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().utf8))
        else { throw Failure("Use the word from the latest reply. Start a new check after five minutes.") }
        old.verified = Date()
        old.surface = surface
        try save(old, to: receipt)
        cancelCheck()
    }
    func cancelCheck() {
        if check.resolvingSymlinksInPath().path == check.path { try? fm.removeItem(at: check) }
    }
}
