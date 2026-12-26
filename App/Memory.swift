import Foundation
import Security
import LocalAuthentication
import Darwin
import AppKit

struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension Encodable {
    func object() throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) }
}
extension Date {
    var ms: Int64 { Int64(timeIntervalSince1970 * 1000) }
}
struct Entry: Codable, Identifiable, Hashable {
    var id: Int64 = 0
    var at: Int64 = Date().ms
    var kind = "note"
    var app = "Athren Recall"
    var title = ""
    var text = ""
    var url = ""
    var project = ""
    var source = "recall"
    var pinned = false
    var rejected = false
    var shared = false
    var uses = 0
    var parent: Int64? = nil
    var cue: String?
    var cueSeconds: Double? {
        guard let parts = cue?.components(separatedBy: " s · "), parts.count == 2,
            let value = Double(parts[0]), value.isFinite
        else { return nil }
        return value
    }
    var phrase: String {
        guard let cue else { return "" }
        return cueSeconds == nil ? cue : cue.components(separatedBy: " s · ").last ?? cue
    }
    var date: Date { Date(timeIntervalSince1970: Double(at) / 1000) }
    // The local index trims empty leading summaries. Identify the declaration
    // by its source location so the preview and the outgoing link always agree.
    var patternFields: (symbol: String, identity: String, summary: String, constraints: String) {
        guard source == "library" else { return ("", "", "", "") }
        let fields = text.components(separatedBy: "\n")
        for (i, line) in fields.prefix(2).enumerated() {
            guard let separator = line.range(of: " · "), let colon = line.lastIndex(of: ":"),
                colon > separator.upperBound, Int(line[line.index(after: colon)...]) != nil
            else { continue }
            return (
                String(line[..<separator.lowerBound]), line, i == 0 ? "" : fields[0],
                fields.count > i + 2 ? fields[i + 2] : ""
            )
        }
        return ("", "", "", "")
    }
    var patternSymbol: String { patternFields.symbol }
    var earlierCommit: String? { kind == "revision" ? libraryCommit : nil }
    var libraryCommit: String? {
        guard source == "library", let marker = text.range(of: "\n\nCommit ", options: .backwards) else { return nil }
        let sha = String(text[marker.upperBound...])
        guard [40, 64].contains(sha.count), sha.allSatisfy(\.isHexDigit)
        else { return nil }
        return sha
    }
    var libraryRowID: Int64 { kind == "revision" ? (parent ?? id) : id }
    static let chatHosts = [
        "whatsapp.com", "web.telegram.org", "app.slack.com", "teams.microsoft.com", "messenger.com",
        "messages.google.com", "chat.google.com", "teams.live.com", "discord.com", "discordapp.com",
    ]
    // Direct messages on sites that are otherwise ordinary pages.
    static let chatPages = [("linkedin.com", ["/messaging"]), ("x.com", ["/messages", "/i/chat"]), ("twitter.com", ["/messages", "/i/chat"])]
    static func chatSite(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        func on(_ site: String) -> Bool { host == site || host.hasSuffix("." + site) }
        return chatHosts.contains(where: on)
            || chatPages.contains { site, paths in on(site) && paths.contains { url.path == $0 || url.path.hasPrefix($0 + "/") } }
    }
    // Older captures can be tagged as a page or click. Source privacy still applies.
    var conversation: Bool {
        if kind == "message" { return true }
        if source == "screen" && ["whatsapp", "slack", "messages", "telegram", "signal", "discord", "microsoft teams", "messenger"]
            .contains(app.lowercased()) { return true }
        guard !url.isEmpty, let link = URL(string: url) else { return false }
        return Self.chatSite(link)
    }
    var personal: Bool { kind == "mail" || kind == "call" || conversation }
    // Private windows can appear in Activity, but never in a draft or an attached image.
    var privateWindow: Bool {
        (source == "screen" || source == "browser") && recall_private_window(app + "\n" + title) != 0
    }

    // Imported transcripts and local components use absolute filesystem paths.
    // Web capture still requires a fully qualified URL at its own boundary.
    var validLocation: Bool {
        guard !url.isEmpty else { return true }
        guard url.utf8.count <= 4096, !url.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
        if url.hasPrefix("/") { return !url.hasPrefix("//") && !["post", "page", "mail"].contains(kind) }
        guard let scheme = URL(string: url)?.scheme?.lowercased(), !["javascript", "data", "blob", "vbscript"].contains(scheme) else { return false }
        return recall_recovery_url(url) == 0
    }
    var isPrompt: Bool { kind == "prompt" || kind == "voice" }
    var turn: String? {
        guard source == "codex", app == "Codex", kind == "prompt" else { return nil }
        let result = title.components(separatedBy: " · ").first ?? ""
        return ["Reply received", "Turn ended", "Interrupted", "Failed"].contains(result) ? result : nil
    }
    var preview: String {
        let linked = parent != nil && (kind == "post" || kind == "page") && !text.isEmpty
        return String((source == "memory" || kind == "click" || linked ? text : headline).prefix(135))
            .replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
    }
    static func activitySubject(_ text: String, kind: String, app: String) -> String {
        var title = text
        if ["post", "page", "focus"].contains(kind), !app.isEmpty {
            for divider in [" - ", " — ", " – "] where title.hasSuffix(divider + app) {
                title.removeLast(divider.count + app.count)
                break
            }
        }
        if kind == "click", !title.isEmpty { return "Clicked " + title }
        if kind == "point", !title.isEmpty { return "Pointed at " + title }
        return title
    }
    var activitySubject: String { Self.activitySubject(preview, kind: kind, app: app) }
    var headline: String {
        if isPrompt || kind == "note" || kind == "selection" || kind == "point" { return text.isEmpty ? title : text }
        return title.isEmpty ? (text.isEmpty ? url : text) : title
    }
    var site: String {
        guard !url.isEmpty, var host = URL(string: url)?.host?.lowercased() else { return "" }
        if host.hasSuffix(".") { host.removeLast() }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
    var logo: String {
        switch kind {
        case "voice": return "mic"
        case "prompt": return "terminal"
        case "mail": return "mail"
        case "post", "message": return "message-square-text"
        case "click", "point": return "activity"
        case "page": return "globe"
        case "note": return "bookmark"
        case "selection": return "pencil"
        default: return "layers-2"
        }
    }
    var kindName: String {
        switch kind {
        case "voice": return "Dictated"
        case "prompt": return "Prompt"
        case "mail": return "Email"
        case "message": return text.isEmpty ? "Visit only" : "Visible excerpt"
        case "post": return "X post"
        case "click": return "Clicked"
        case "point": return "Pointed"
        case "focus": return "Opened"
        case "page": return "Page"
        case "selection": return "Selected"
        case "note": return "Note"
        default: return kind.capitalized
        }
    }
}

struct Preferences: Codable, Equatable {
    var paused = false
    var days = 30
    var activity = true
    var snippets = false
    var visible_text = true
    var screenshots = true
    var referenceImages: Bool { activity && screenshots && !paused }
    var browser = false
    var safari = false
    var mail = false
    var agents = true
    var custom_agents = [String: String]()
    var custom_browsers = [String: String]()
    var excluded_apps: [String] = []
    var excluded_domains: [String] = []
    var instant = false
    var assist = true
    // Strong matches go in on a pause, without Tab Tab. Off unless he turns it on.
    var auto_insert = false
    var destinations = true
    var semantics = true
    var hooks = false
    var mcp = false
    var scope = ""
    // One-click access: each connected agent works in its own project folder.
    var everywhere = false
    var cross_project = false
    var agent_memory = false
    var agent_save = false
    var library = true
    var repositories: [String]?
    var visuals = false
    var learning = true
    var daily_review = false
    // Destinations where Recall presses Return after its countdown (AutoSend.choices keys). Off by default.
    var auto_send: [String] = []
    var calls = true
    // Independent of the draft writer. Only one explicit choice permits sharing uncertain references.
    var ask_claude = false
    var ask_codex = false
    // The draft key types a reply in his own style. On by default; off forgets the learned style.
    var replies = true
    var codex_replies = false
    // The modifier tapped for a draft (ReplyKey.all): a right Option tap unless he picks another.
    var reply_key = "right_option_tap"
    // A chat or Claude Code window in front of him that waits for his answer goes to Claude before he taps. Off unless he turns it on.
    var replies_ahead = false
    // The same on a phone's hotspot. Off unless he turns it on.
    var replies_hotspot = false
}
struct Summary: Codable, Equatable {
    var total = 0, today = 0, prompts = 0, pinned = 0
    var earliest: Int64 = 0
    var asOf: Int64 = Date().ms
    var hours = [Int](repeating: 0, count: 24)
}
// The size took something his days still promise: from when his history is whole, and the most Recall keeps.
struct KeptSince: Codable, Equatable {
    let at: Int64, bytes: Int64
    var note: String {
        "At \(bytes.formatted(.byteCount(style: .file))) the oldest go first. Complete since \(Date(timeIntervalSince1970: Double(at) / 1000).formatted(date: .abbreviated, time: .shortened))."
    }
}
struct ImportReport: Codable {
    var added = 0
    var updated: Int?
    var trimming: Bool?
    var errors = [String]()
}
struct Match: Codable, Identifiable, Equatable {
    var event: Entry
    var reason: String
    var score: Int
    var selected: Bool
    var quote: String
    var id: Int64 { event.id }
}

// Read the v1 name only to preserve existing links, drafts and encrypted history.
enum PreviousRelease {
    static let name = "Spool"
    static let scheme = name.lowercased()
    static let identifier = "nl." + scheme + ".mac"
    static let marker = "[" + name + " references"

    static func migrate(to current: URL, running: Bool, verifyAccess: () throws -> Void) throws -> Bool {
        let fm = FileManager.default
        let previous = current.deletingLastPathComponent().appendingPathComponent(name, isDirectory: true)
        let index = previous.appendingPathComponent("Memory.sqlite")
        guard fm.fileExists(atPath: index.path) else { return false }
        guard !fm.fileExists(atPath: current.path) else {
            throw Failure("Two local history folders were found. Both have been left intact. Move the previous folder aside and retry.")
        }
        guard !running else { throw Failure("Quit the earlier version of Recall, then choose Retry.") }
        for (url, kind) in [(previous, FileAttributeType.typeDirectory), (index, FileAttributeType.typeRegular)] {
            let attributes = try fm.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == kind, (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
                throw Failure("Recall couldn’t verify the previous history folder. Your files were left intact.")
            }
        }
        try verifyAccess()
        // Move the service record and encrypted store atomically, retaining the original ACL.
        try Data(identifier.utf8).write(to: previous.appendingPathComponent("key-service"), options: [.atomic])
        try fm.moveItem(at: previous, to: current)
        return true
    }
}

private enum LocalKey {
    static func get(create: Bool, interactive: Bool, service: String = "nl.athren.recall") throws -> String {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: "local-index-v1",
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: false,
        ]
        var match = query
        match[kSecReturnData as String] = true
        match[kSecMatchLimit as String] = kSecMatchLimitOne
        if !interactive { let ctx = LAContext(); ctx.interactionNotAllowed = true; match[kSecUseAuthenticationContext as String] = ctx }
        // The context alone still shows the login keychain's "wants to use" dialog for a build it has not seen
        // (lab, 18 Dec: every agent's MCP server and hook asked after each rebuild). Only this keeps them quiet.
        if !interactive { SecKeychainSetUserInteractionAllowed(false) }
        defer { if !interactive { SecKeychainSetUserInteractionAllowed(true) } }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(match as CFDictionary, &result)
        // Existing encrypted stores retain their original Keychain item and ACL.
        // Hooks must never prompt, create a key, or perform a migration.
        if status == errSecItemNotFound && !create && service != PreviousRelease.identifier {
            return try get(create: false, interactive: interactive, service: PreviousRelease.identifier)
        }
        let data: Data
        if status == errSecItemNotFound && create {
            var bytes = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, 32, &bytes) == errSecSuccess else {
                throw Failure("Couldn’t create an encryption key.")
            }
            data = Data(bytes)
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            query[kSecAttrLabel as String] = "Athren Recall local history"
            let added = SecItemAdd(query as CFDictionary, nil)
            guard added == errSecSuccess else { throw Failure("Keychain couldn’t save the local key (\(added)).") }
        } else if status == errSecSuccess, let saved = result as? Data, saved.count == 32 {
            data = saved
        } else {
            throw Failure("Unlock your login keychain to open Athren Recall (\(status)). Your history was left intact.")
        }
        return data.map { String(format: "%02x", $0) }.joined()
    }
}

final class Memory: @unchecked Sendable {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let folder = home.appendingPathComponent("Library/Application Support/Athren Recall", isDirectory: true)
    private let handle: OpaquePointer
    private let reader: Memory?
    private static let queries: Set<String> = [
        "list", "workSessions", "sessionTail", "get", "summary", "recall", "details", "versions", "neighbors", "attached", "permitted", "libraryProjects", "webClip",
        "namedCodex", "seen", "sessions", "checkSources",
    ]
    private let queue = DispatchQueue(label: "nl.athren.recall.index", qos: .userInitiated)
    private let fileManager = FileManager.default

    convenience init(hook: Bool = false, agentCounters: Bool = false) throws {
        var dir = Self.folder
        let db = dir.appendingPathComponent("Memory.sqlite")
        let fm = FileManager.default
        var existingKey: String?
        if !hook {
            let running = !NSRunningApplication.runningApplications(withBundleIdentifier: PreviousRelease.identifier).isEmpty
            let migrated = try PreviousRelease.migrate(to: dir, running: running) {
                existingKey = try LocalKey.get(create: false, interactive: true, service: PreviousRelease.identifier)
            }
            if migrated, let preferences = UserDefaults.standard.persistentDomain(forName: PreviousRelease.identifier) {
                for key in ["RecallAppearance"] where preferences[key] != nil {
                    UserDefaults.standard.set(preferences[key], forKey: key)
                }
            }
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard (try fm.attributesOfItem(atPath: dir.path)[.type] as? FileAttributeType) == .typeDirectory else {
                throw Failure("Athren Recall needs a private folder.")
            }
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            for file in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                // A copy that a crash left behind, with the files SQLite keeps beside it.
                let name = file.lastPathComponent.replacingOccurrences(of: #"\.sqlite-(wal|shm|journal)$"#, with: ".sqlite", options: .regularExpression)
                if name.hasPrefix("Read-"), name.hasSuffix(".sqlite"), UUID(uuidString: String(name.dropFirst(5).dropLast(7))) != nil {
                    try fm.removeItem(at: file)
                }
            }
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try dir.setResourceValues(values)
        } else if !fm.fileExists(atPath: db.path) {
            throw Failure("Open Athren Recall first.")
        }
        let legacy =
            fm.fileExists(atPath: db.path)
            && (try? String(contentsOf: dir.appendingPathComponent("key-service"), encoding: .utf8)) == PreviousRelease.identifier
        let key =
            try existingKey
            ?? LocalKey.get(
                create: !hook && !fm.fileExists(atPath: db.path), interactive: !hook,
                service: legacy ? PreviousRelease.identifier : "nl.athren.recall")
        try self.init(path: db.path, key: key, readOnly: hook, agentCounters: agentCounters)
        // The app answers agents from its own query-only handle (AgentBroker), so they never need the key.
        if !hook { agent = try? Memory(path: db.path, key: key, readOnly: true, agentCounters: true) }
    }
    private(set) var agent: Memory?

    init(path: String, key: String, readOnly: Bool = false, agentCounters: Bool = false) throws {
        var error: UnsafeMutablePointer<CChar>?
        guard let pointer = recall_open(path, key, readOnly ? (agentCounters ? 2 : 1) : 0, &error) else {
            var cause = "The encrypted history could not be opened."
            if let error {
                let s = String(cString: error)
                recall_free(error)
                if let result = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any], let reason = result["error"] as? String
                {
                    cause += " " + reason
                }
            }
            throw Failure(cause)
        }
        // WAL readers can use the last committed snapshot while history imports.
        // Never open a second :memory: database or recursively create readers.
        if !readOnly && path != ":memory:" {
            do { reader = try Memory(path: path, key: key, readOnly: true) } catch { recall_close(pointer); throw error }
        } else {
            reader = nil
        }
        handle = pointer
    }
    deinit { recall_close(handle) }

    // Queue observations with writes and Clear in call order. Never wait on
    // the main thread or let logging change what gets pasted.
    func enqueueReview(_ body: [String: Any]) {
        queue.async { [self] in
            _ = try? request("reviewRecord", body, as: Bool.self)
        }
    }

    private struct Reply<T: Decodable>: Decodable { let error: String?; let value: T? }
    func request<T: Decodable>(_ op: String, _ fields: [String: Any] = [:], as type: T.Type = T.self) throws -> T {
        var body = fields
        body["op"] = op
        return try Self.decode(raw(try JSONSerialization.data(withJSONObject: body)), as: T.self)
    }
    // One core call, reply bytes as the core wrote them. AgentBroker forwards these unchanged.
    func raw(_ request: Data) -> Data {
        guard let response = recall_call(handle, String(decoding: request, as: UTF8.self)) else {
            return Data(#"{"error":"No reply from local history."}"#.utf8)
        }
        defer { recall_free(response) }
        return Data(bytes: response, count: strlen(response))
    }
    static func decode<T: Decodable>(_ data: Data, as type: T.Type) throws -> T {
        let reply = try JSONDecoder().decode(Reply<T>.self, from: data)
        if let cause = reply.error { throw Failure(cause) }
        if let v = reply.value { return v }
        return try JSONDecoder().decode(T.self, from: Data("null".utf8))
    }
    func read<T: Decodable>(_ op: String, _ fields: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        let owner = Self.queries.contains(op) ? reader ?? self : self
        return try await withCheckedThrowingContinuation { continuation in
            owner.queue.async { continuation.resume(with: Result { try owner.request(op, fields, as: T.self) }) }
        }
    }
    // `late`: seen earlier than now and refused then. It keeps the time it was seen.
    func remember(_ entry: Entry, references: [Entry] = [], replacing: Int64? = nil, late: Bool = false) async throws -> Entry? {
        guard let id: Int64 = try await read("add", [
            "event": try entry.object(), "references": try references.object(), "replacing": replacing ?? 0, "late": late,
        ], as: Int64?.self)
        else { return nil }
        return try await read("get", ["id": id], as: Entry?.self)
    }
    // A receipt or a context menu can outlive its source. Hover targets have no stored ID.
    func checkSources(_ entries: [Entry]) async throws {
        guard entries.allSatisfy({ $0.validLocation && !$0.privateWindow }) else { throw Failure("This source is unavailable or private.") }
        try Task.checkCancellation()
        let saved = entries.filter { $0.id > 0 }
        guard !saved.isEmpty else { return }
        guard try await read("checkSources", ["entries": try saved.object()], as: Bool.self)
        else { throw Failure("A source changed or was removed. Choose the reference again.") }
    }
    func matches(_ query: String, project: String = "", point: Int64 = 0, through: Int64 = Date().ms) async throws -> [Match] {
        try await read("recall", ["query": query, "project": project, "point": point, "through": through])
    }
    func importHistory(_ prefs: Preferences, scope: String) async throws -> ImportReport {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(
                    with: Result {
                        var snap: URL?
                        var notice: String?
                        let skipChrome = prefs.excluded_apps.contains {
                            ["com.google.chrome", "google chrome", "chrome"].contains($0.lowercased())
                        }
                        if !skipChrome && !prefs.paused && (prefs.browser || prefs.mail) && scope != "agents" {
                            let chrome = Self.home.appendingPathComponent("Library/Application Support/Google/Chrome/Default/History")
                            if self.fileManager.fileExists(atPath: chrome.path) {
                                let dest = Self.folder.appendingPathComponent("Read-\(UUID().uuidString).sqlite")
                                // Chrome locks History. Use a short-lived APFS clone, never query a live file as immutable.
                                if clonefile(chrome.path, dest.path, 0) == 0 {
                                    snap = dest
                                } else {
                                    notice = "Chrome history is unavailable. Live pages can still be captured."
                                }
                            }
                        }
                        defer { if let snap, self.fileManager.fileExists(atPath: snap.path) { try? self.fileManager.removeItem(at: snap) } }
                        var report: ImportReport = try self.request(
                            "sync", ["home": Self.home.path, "snapshot": snap?.path ?? "", "scope": scope])
                        if let notice { report.errors.append(notice) }
                        return report
                    })
            }
        }
    }
}
