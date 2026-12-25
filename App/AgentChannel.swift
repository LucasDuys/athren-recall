import Darwin
import Foundation

// Agents never open the encrypted history. `Recall --mcp` and `--hook` ask the
// running app over a Unix socket in its private folder; the app answers from a
// query-only handle under the same rules as before. No key, no keychain, no network.
protocol Requesting: AnyObject {
    func request<T: Decodable>(_ op: String, _ fields: [String: Any], as type: T.Type) throws -> T
}
extension Requesting {
    func request<T: Decodable>(_ op: String, _ fields: [String: Any] = [:]) throws -> T { try request(op, fields, as: T.self) }
}
extension Memory: Requesting {}

enum AgentSocket {
    static var path: String { Memory.folder.appendingPathComponent("agent.sock").path }
    static let closed = "Athren Recall isn't running. Open Athren Recall, then try again."

    static func address(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        return addr
    }
    static func connect(_ path: String, timeout: Double) -> Int32? {
        guard var addr = address(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var nosig: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
        limit(fd, timeout)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        if ok != 0 { close(fd); return nil }
        return fd
    }
    static func limit(_ fd: Int32, _ seconds: Double) {
        var t = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - seconds.rounded(.down)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
    }
    static func send(_ fd: Int32, _ data: Data) -> Bool {
        var line = data
        line.append(10)
        return line.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + sent, raw.count - sent)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }
    // One newline-terminated line, at most `cap` bytes; nil on timeout, EOF or overflow.
    static func line(_ fd: Int32, buffer: inout Data, cap: Int) -> Data? {
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            if let end = buffer.firstIndex(of: 10) {
                let line = buffer[buffer.startIndex..<end]
                buffer.removeSubrange(buffer.startIndex...end)
                return Data(line)
            }
            if buffer.count > cap { return nil }
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { return nil }
            buffer.append(chunk, count: n)
        }
    }
}

// The agent side: one short connection per request, so an app restart never strands a session.
final class AppChannel: Requesting {
    let path: String, timeout: Double, deadline: Date?
    // deadline: one budget for every request (the submit hook has 3 s in all).
    init(path: String = AgentSocket.path, timeout: Double = 10, deadline: Date? = nil) {
        self.path = path; self.timeout = timeout; self.deadline = deadline
    }
    func request<T: Decodable>(_ op: String, _ fields: [String: Any], as type: T.Type) throws -> T {
        var body = fields
        body["op"] = op
        let data = try JSONSerialization.data(withJSONObject: body)
        let left = min(timeout, deadline?.timeIntervalSinceNow ?? timeout)
        guard left > 0.05 else { throw Failure("Athren Recall didn't answer in time. Try again.") }
        guard let fd = AgentSocket.connect(path, timeout: left) else { throw Failure(AgentSocket.closed) }
        defer { close(fd) }
        var buffer = Data()
        guard AgentSocket.send(fd, data), let reply = AgentSocket.line(fd, buffer: &buffer, cap: 8 << 20) else {
            throw Failure("Athren Recall didn't answer in time. Try again.")
        }
        return try Memory.decode(reply, as: T.self)
    }
}

// The app side. Only this user can connect (0700 folder, 0600 socket, peer uid
// check), and only the agent operations pass; the handle itself is query-only.
final class AgentBroker: @unchecked Sendable {
    static let ops: Set<String> = [
        "agentSearch", "agentFetch", "agentRecent", "agentHistory", "agentSave", "reviewRecord", "hook", "preferences", "profile",
    ]
    private let engine: Memory
    private let path: String
    private let fd: Int32

    init?(engine: Memory, path: String = AgentSocket.path) {
        // Another copy of the app already answers: leave its socket alone.
        if let live = AgentSocket.connect(path, timeout: 0.5) { close(live); return nil }
        guard var addr = AgentSocket.address(path) else { return nil }
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 16) == 0 else { close(fd); unlink(path); return nil }
        self.engine = engine; self.path = path; self.fd = fd
        Thread.detachNewThread { [self] in accept() }
    }
    // While another copy of the app answers, look again: once that one quits, agents have only this one.
    @MainActor static func keep(_ engine: Memory, path: String = AgentSocket.path, every seconds: Double = 60, _ started: @escaping @MainActor (AgentBroker) -> Void) {
        if let broker = AgentBroker(engine: engine, path: path) { return started(broker) }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { keep(engine, path: path, every: seconds, started) }
    }
    func stop() { shutdown(fd, SHUT_RDWR); close(fd); unlink(path) }

    private func accept() {
        while true {
            let client = Darwin.accept(fd, nil, nil)
            if client < 0 {
                switch errno {
                case EBADF, EINVAL: return  // stop() closed the socket
                case EMFILE, ENFILE: usleep(100_000); continue
                default: continue
                }
            }
            var uid = uid_t(), gid = gid_t()
            guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { close(client); continue }
            DispatchQueue.global(qos: .userInitiated).async { [self] in serve(client) }
        }
    }
    // One request per connection, as AppChannel sends; an idle client is dropped after 5 s.
    private func serve(_ client: Int32) {
        defer { close(client) }
        var nosig: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
        AgentSocket.limit(client, 5)
        var buffer = Data()
        if let line = AgentSocket.line(client, buffer: &buffer, cap: 1 << 20) { _ = AgentSocket.send(client, answer(line)) }
    }
    func answer(_ line: Data) -> Data {
        guard var body = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let op = body["op"] as? String,
            Self.ops.contains(op)
        else { return Data(#"{"error":"Not an agent request."}"#.utf8) }
        // The profile is only ever the agent-approved view.
        if op == "profile" { body["agent"] = true }
        guard let request = try? JSONSerialization.data(withJSONObject: body) else { return Data(#"{"error":"Bad request."}"#.utf8) }
        let reply = engine.raw(request)
        // Agents only need to know whether they may read and propose, not the rest of Settings.
        guard op == "preferences", var all = try? JSONSerialization.jsonObject(with: reply) as? [String: Any],
            let prefs = all["value"] as? [String: Any]
        else { return reply }
        all["value"] = prefs.filter { ["mcp", "agent_save", "paused"].contains($0.key) }
        return (try? JSONSerialization.data(withJSONObject: all)) ?? reply
    }
}
