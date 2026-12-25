import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Local model only. Never open the app store, capture the screen or submit a draft.
@main enum RankProcessTests {
    static func check(_ ok: Bool, _ why: String) {
        guard ok else { print("FAIL", why); exit(1) }
    }
    static func gone(_ pid: pid_t) -> Bool {
        for _ in 0..<90 {
            if kill(pid, 0) < 0 && errno == ESRCH { return true }
            Thread.sleep(forTimeInterval: 0.025)
        }
        return false
    }
    static func recognition(_ process: RankProcess, _ warm: RankWire.Batch) {
        let w = 500, h = 88
        let box = CGRect(x: 0, y: 0, width: w, height: h)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(box)
        ctx.textPosition = CGPoint(x: 18, y: 30)
        let text = NSAttributedString(string: "Find the earlier animation",
            attributes: [.init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 32, nil)])
        CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
        let image = ctx.makeImage()!
        let pixels = Recognition.pixels(image)!
        let jpeg = NSMutableData()
        let dest = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        check(CGImageDestinationFinalize(dest), "document fixture")
        let crop = Recognition.Options.terminal(size: box.size, factor: 1)
        check(process.recognise(Data(), crop) == nil, "empty image accepted")
        check(process.recognise(pixels, .terminal(size: CGSize(width: w, height: 341), factor: 1)) == nil, "oversized read")
        check(process.recognise(pixels, .terminal(size: box.size, factor: 22)) == nil && process.pid == nil, "invalid scale")
        let web = Recognition.decode(jpeg as Data, .document)
        check(!web.isEmpty && process.recognise(jpeg as Data, .document) == web, "document read differs")
        let active = process.pid
        check(process.logits(warm, onlyIfCold: true)?.count == 1, "OCR alone blocked a cold model warmup")
        for factor in [1.0, 0.85, 1.75, 2.5] {
            let expected = Recognition.recognise(Recognition.resample(image, factor: factor), size: box.size)
            let read = process.recognise(pixels, .terminal(size: box.size, factor: factor))
            check(!expected.isEmpty && read == expected, "different text or geometry at scale \(factor)")
        }
        check(process.recognise(jpeg as Data, crop) == [], "malformed crop")
        check(process.recognise(pixels, .document) == [], "document encoding")
        check(process.logits(warm)?.count == 1 && process.pid == active, "unnecessary second helper")
        process.close()
        check(active != nil && gone(active!) && process.pid == nil, "worker not released on pause")
        print("Readback · same lines and bounds at four scales and in a JPEG, rejected malformed crops, shared one worker")
    }
    // The test worker acknowledges the first prediction and waits for an
    // explicit cancellation. Only counters and empty signals touch disk.
    static func interruption(_ batch: RankWire.Batch) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let child = RankProcess(binary: Bundle.main.executableURL!, folder: root.appendingPathComponent("interrupted"))
        defer { child.close() }
        let done = DispatchSemaphore(value: 0)
        let job = Task.detached {
            let result = child.logits(batch)
            check(result == nil, "cancelled draft returned logits")
            done.signal()
        }
        let started = root.appendingPathComponent("started")
        for _ in 0..<300 {
            if FileManager.default.fileExists(atPath: started.path) { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        check(FileManager.default.fileExists(atPath: started.path), "worker never started")
        job.cancel()
        try Data().write(to: root.appendingPathComponent("continue"))
        check(done.wait(timeout: .now() + 2) == .success, "stale ranking still blocked")
        let next = child.logits(.init(query: "next", candidates: ["current"]))
        check(next == [Double(RerankScorer.rows)], "cancelled work ran beyond one prediction or crossed the next reply")
        print("Ranker · interrupted 48 candidates after 8, next request used the same worker")
    }

    // Loads no model at all: `test-rank --damaged <RecallRank>`.
    static func damaged(_ binary: URL) throws {
        // A model that does not load: three helpers, then none for a while, and one word about it.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp.appendingPathComponent("empty"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        for (binary, name) in [(Bundle.main.executableURL!, "unloadable"), (binary, "empty")] {
            let broken = RankProcess(binary: binary, folder: tmp.appendingPathComponent(name)), told = DispatchSemaphore(value: 0)
            broken.damaged = { told.signal() }
            for _ in 0..<6 { check(broken.logits(.init(query: "test", candidates: ["page"])) == nil, "scores from a model that does not load") }
            check(told.wait(timeout: .now() + 1) == .success && told.wait(timeout: .now()) == .timedOut, "told once that \(name) does not load")
        }
        let starts = (try? Data(contentsOf: tmp.appendingPathComponent("starts")))?.count
        check(starts == 3, "helpers started for a model that does not load: \(starts ?? 0)")
        print("Ranker · a model that does not load: three helpers, then a rest, and ModelStore hears it once")
    }

    static func main() throws {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--damaged" { return try damaged(URL(fileURLWithPath: CommandLine.arguments[2])) }
        if CommandLine.arguments.count == 2 {
            switch URL(fileURLWithPath: CommandLine.arguments[1]).lastPathComponent {
            case "interrupted":
                guard case .rank(let first) = try RankWire.receive(RankWire.Request.self, from: .standardInput) else { exit(1) }
                try Data().write(to: URL(fileURLWithPath: "started"))
                for _ in 0..<800 {
                    if FileManager.default.fileExists(atPath: "continue") { break }
                    Thread.sleep(forTimeInterval: 0.005)
                }
                try RankWire.send(Array(repeating: 1.0, count: first.candidates.count), to: .standardOutput)
                guard case .rank(let second) = try RankWire.receive(RankWire.Request.self, from: .standardInput),
                      second.query == "next" else { exit(1) }
                try RankWire.send([Double(first.candidates.count)], to: .standardOutput)
            case "stalled": Thread.sleep(forTimeInterval: 10)
            case "stubborn":
                signal(SIGTERM, SIG_IGN)
                Thread.sleep(forTimeInterval: 8)
            case "late":
                signal(SIGTERM, SIG_IGN)
                _ = try RankWire.receive(RankWire.Request.self, from: .standardInput)
                Thread.sleep(forTimeInterval: 0.62)
                try RankWire.send([1], to: .standardOutput)
            case "mismatched":
                _ = try RankWire.receive(RankWire.Request.self, from: .standardInput)
                try RankWire.send([1, 2, 3], to: .standardOutput)
            case "unloadable":
                let log = URL(fileURLWithPath: "starts"), old = (try? Data(contentsOf: log)) ?? Data()
                try (old + Data("x".utf8)).write(to: log)
                exit(RankWire.unloadable)
            case "unbounded":
                FileHandle.standardOutput.write(Data(repeating: 255, count: 4))
            default: break
            }
            return
        }
        let binary = URL(fileURLWithPath: CommandLine.arguments[1]), folder = URL(fileURLWithPath: CommandLine.arguments[2])
        guard let direct = RerankScorer.load(folder, thresholds: [0, 0, 0, 0]) else {
            print("Run Scripts/check.sh --model-store to prepare the local test model.")
            exit(1)
        }
        let process = RankProcess(binary: binary, folder: folder, idle: 0.6)
        func batch(_ n: Int) -> RankWire.Batch {
            .init(query: "Use the springy animation I saw earlier 👋", candidates: (0..<n).map { i in
                i == 0 ? "Bounce once | example.test/physics | A spring effect" : "Menu \(i) | example.test/list | v2 \"平滑\"\n"
            })
        }
        try interruption(batch(48))
        let oversized = RankWire.Batch(query: "Test", candidates: [String(repeating: "a", count: 1601)])
        for invalid in [batch(0), batch(49), oversized] {
            check(process.logits(invalid) == nil && process.pid == nil, "rejected before launch")
        }
        var pid: pid_t = -1
        for n in [1, 2, 8, 9, 48] {
            let item = batch(n)
            guard let expected = direct.logits(item.query, item.candidates), let actual = process.logits(item), let active = process.pid
            else { print("FAIL missing score"); exit(1) }
            check(actual == expected && actual.count == n, "direct logits differ for \(n) candidates")
            check(pid == -1 || active == pid, "started a second model between predictions")
            pid = active
        }
        let before = pid
        let warm = batch(1)
        // Focus movement alone must not keep the model resident forever.
        for _ in 0..<4 {
            Thread.sleep(forTimeInterval: 0.1)
            check(process.logits(warm, onlyIfCold: true) == nil, "repeated prediction on warm focus")
        }
        check(gone(before) && process.pid == nil, "model process stayed alive after idle")
        check(process.logits(warm, onlyIfCold: true)?.count == 1, "cold focus didn't prewarm")
        let requests = (1...8).map(batch)
        DispatchQueue.concurrentPerform(iterations: requests.count) { i in
            let item = requests[i]
            check(process.logits(item)?.count == item.candidates.count, "concurrent requests crossed")
        }
        guard let fresh = process.pid else { print("FAIL no model after idle"); exit(1) }
        check(fresh != before, "failed to restart")
        process.close()
        check(gone(fresh) && process.pid == nil, "pause did not stop the model")
        recognition(RankProcess(binary: binary, folder: folder), warm)
        for mode in ["closed", "stalled", "mismatched", "unbounded", "stubborn", "late"] {
            let other = RankProcess(binary: Bundle.main.executableURL!, folder: folder.appendingPathComponent(mode), timeout: 0.55)
            let start = ProcessInfo.processInfo.systemUptime
            check(other.logits(batch(1)) == nil && other.pid == nil, "trusted a broken model: \(mode)")
            check(ProcessInfo.processInfo.systemUptime - start < 3, "no model deadline: \(mode)")
        }
        try damaged(binary)
        print("Ranker · 68/68 identical scores, 8 simultaneous requests, idle release, restart, pause and 6 failure modes passed")
    }
}
