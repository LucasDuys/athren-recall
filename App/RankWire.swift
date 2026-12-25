import Foundation

// Only bounded local model inputs or a single permitted crop travel on these
// inherited pipes. No file handles, source IDs or project history are sent.
enum RankWire {
    static let limit = 48
    static let bytes = 128 * 1024
    // The helper's exit code when the model does not load.
    static let unloadable: Int32 = 3
    enum Problem: Error { case closed, invalid }

    struct Batch: Codable {
        let query: String
        let candidates: [String]
        var valid: Bool {
            query.utf8.count <= 1200 && (1...limit).contains(candidates.count) &&
                candidates.allSatisfy { $0.utf8.count <= 1600 }
        }
    }

    enum Request: Codable {
        case rank(Batch)
        case read(Recognition.Options)
    }

    static func send<T: Encodable>(_ value: T, to output: FileHandle) throws {
        try write(JSONEncoder().encode(value), to: output, limit: bytes)
    }

    static func receive<T: Decodable>(_ type: T.Type, from input: FileHandle) throws -> T {
        try JSONDecoder().decode(T.self, from: read(from: input, limit: bytes))
    }

    static func write(_ data: Data, to output: FileHandle, limit: Int) throws {
        guard (1...limit).contains(data.count) else { throw Problem.invalid }
        var length = UInt32(data.count).littleEndian
        try output.write(contentsOf: withUnsafeBytes(of: &length) { Data($0) })
        try output.write(contentsOf: data)
    }

    static func read(from input: FileHandle, limit: Int) throws -> Data {
        func read(_ count: Int) throws -> Data {
            var data = Data()
            while data.count < count {
                guard let part = try input.read(upToCount: count - data.count), !part.isEmpty else { throw Problem.closed }
                data.append(part)
            }
            return data
        }
        let length = try read(4).withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        guard (1...limit).contains(length) else { throw Problem.invalid }
        return try read(length)
    }
}
