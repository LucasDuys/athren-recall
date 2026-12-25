import Foundation

// One short-lived worker for Vision and Core ML. The ranker loads only on its first request.
// No listening port, temporary prompts, persistent service or user credentials.
final class RankProcess: @unchecked Sendable {
    private let queue = DispatchQueue(label: "nl.athren.recall.ranking", qos: .userInitiated)
    private let binary: URL, folder: URL
    private let idle: TimeInterval, timeout: TimeInterval
    private var worker: Worker?
    private var stop: DispatchWorkItem?
    // After three helpers in a row that could not load the model its files are damaged: no new one for ten minutes, and
    // `damaged` hears it (ModelStore fetches the model again). A slow helper that was stopped does not count.
    var damaged: (@Sendable () -> Void)?
    private var unloadable = 0, rest = DispatchTime.now()  // queue only

    init(binary: URL, folder: URL, idle: TimeInterval = 45, timeout: TimeInterval = 4) {
        self.binary = binary
        self.folder = folder
        self.idle = idle
        self.timeout = timeout
    }

    private final class Worker {
        let process = Process()
        let input: FileHandle, output: FileHandle

        init(binary: URL, folder: URL) throws {
            let requests = Pipe(), replies = Pipe()
            input = requests.fileHandleForWriting
            output = replies.fileHandleForReading
            guard fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw RankWire.Problem.closed }
            process.executableURL = binary
            process.currentDirectoryURL = folder.deletingLastPathComponent()
            process.arguments = [folder.path]
            process.environment = [:]
            process.standardInput = requests
            process.standardOutput = replies
            process.standardError = FileHandle.nullDevice
            try process.run()
        }

        deinit {
            try? input.close()
            try? output.close()
        }

        var ranked = false
        func perform<T>(timeout: TimeInterval, _ body: (FileHandle, FileHandle) throws -> T) throws -> T {
            // Killing this one child closes both pipes, including if it hung
            // during launch or stopped reading a large request.
            let deadline = DispatchTime.now() + timeout
            let watchdog = DispatchWorkItem { [weak process] in
                guard let process, process.isRunning else { return }
                process.terminate()
                // A child stuck in inference may ignore graceful termination.
                // Only this worker owns the pipes currently blocking the queue.
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(200)) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: deadline, execute: watchdog)
            defer { watchdog.cancel() }
            let result = try body(input, output)
            guard DispatchTime.now() < deadline else { throw RankWire.Problem.invalid }
            return result
        }
    }

    func close() {
        queue.async { self.stop?.cancel(); self.stop = nil; self.worker = nil }
    }

    #if RECALL_RANK_TEST
        var pid: pid_t? { queue.sync { worker?.process.processIdentifier } }
    #endif

    func logits(_ batch: RankWire.Batch, onlyIfCold: Bool = false) -> [Double]? {
        guard batch.valid else { return nil }
        // Core ML already predicts eight rows at a time. Stop issuing work
        // for an obsolete draft at the same boundaries, draining the pending
        // reply before the next request. Keep one deadline for the whole job.
        let all: [Double]? = exchange(ranking: true, onlyIfCold: onlyIfCold) { input, output in
            var scores = [Double]()
            repeat {
                let part = batch.candidates.dropFirst(scores.count).prefix(RerankScorer.rows)
                let request = RankWire.Batch(query: batch.query, candidates: Array(part))
                try RankWire.send(RankWire.Request.rank(request), to: input)
                let values = try RankWire.receive([Double].self, from: output)
                guard values.count == part.count, values.allSatisfy(\.isFinite) else { throw RankWire.Problem.invalid }
                scores += values
            } while scores.count < batch.candidates.count && !Task.isCancelled
            return scores
        }
        guard !Task.isCancelled, all?.count == batch.candidates.count else { return nil }
        return all
    }

    func recognise(_ data: Data, _ options: Recognition.Options) -> [Recognition.Line]? {
        guard options.valid, (1...Recognition.maxBytes).contains(data.count) else { return nil }
        return exchange(ranking: false) { input, output in
            try RankWire.send(RankWire.Request.read(options), to: input)
            try RankWire.write(data, to: input, limit: Recognition.maxBytes)
            return try RankWire.receive([Recognition.Line].self, from: output)
        }
    }

    // Only called by off-main resolution, capture and warmup tasks.
    private func exchange<T>(ranking: Bool, onlyIfCold: Bool = false,
                             _ body: (FileHandle, FileHandle) throws -> T) -> T? {
        guard !Task.isCancelled else { return nil }
        return queue.sync {
            guard !Task.isCancelled, !ranking || rest <= .now() else { return nil }
            if worker?.process.isRunning == false { worker = nil }
            if onlyIfCold && worker?.ranked == true { return nil }
            stop?.cancel()
            stop = nil
            do {
                let active = try worker ?? Worker(binary: binary, folder: folder)
                worker = active
                let result = try active.perform(timeout: timeout, body)
                if ranking { active.ranked = true; unloadable = 0 }
                let expiry = DispatchWorkItem { [weak self] in self?.worker = nil }
                stop = expiry
                queue.asyncAfter(deadline: .now() + idle, execute: expiry)
                return result
            } catch {
                if ranking, let process = worker?.process {
                    for _ in 0..<20 where process.isRunning { usleep(5000) }
                    if !process.isRunning, process.terminationReason == .exit, process.terminationStatus == RankWire.unloadable {
                        unloadable += 1
                        if unloadable == 3 { unloadable = 0; rest = .now() + 600; damaged?() }
                    }
                }
                worker = nil
                return nil
            }
        }
    }
}
