import CryptoKit
import Foundation
import Network
import os

// The judge's reranker ships once, beside the app rather than inside it. Resources/Rerank.json names the model's
// SHA-256 and the thresholds measured for it; the weights and tokenizer (Rerank-<sha>.zip, about 136 MB) download
// from the release store into Application Support, checked against that hash. App updates that keep the model
// download nothing more. Until the model is there the judge stays off, as before it existed.
enum ModelStore {
    struct Manifest: Decodable {
        let sha256: String
        let thresholds: [Double]
    }
    private static let log = Logger(subsystem: "nl.athren.recall", category: "update")
    static let files = ["Rerank.mlmodelc", "Rerank.merges", "Tokens.json"]

    // The bundle's Resources, or Resources/ when a test binary runs from the repository root.
    static var manifest: Manifest? {
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("Rerank.json")
        let url = bundled.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/Rerank.json")
        guard let data = try? Data(contentsOf: url), let m = try? JSONDecoder().decode(Manifest.self, from: data),
            m.sha256.count == 64, m.sha256.allSatisfy(\.isHexDigit), m.thresholds.count == 4
        else { return nil }
        return m
    }
    // RECALL_MODELS points a test at its own store; the app always uses Application Support.
    static var root: URL {
        if let path = ProcessInfo.processInfo.environment["RECALL_MODELS"] { return URL(fileURLWithPath: path, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Athren Recall/Models", isDirectory: true)
    }
    // Same store as the app releases; the name carries the hash, so a published model never changes.
    static func url(_ sha256: String) -> URL? {
        Updater.releases?.appendingPathComponent("models/Rerank-\(sha256).zip")
    }
    static func installed(_ sha256: String, in root: URL = root) -> URL? {
        let folder = root.appendingPathComponent(sha256, isDirectory: true)
        return files.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) } ? folder : nil
    }
    // This build's model, if it is installed.
    static func scorer(in root: URL = root) -> RerankScorer? {
        guard let m = manifest, let folder = installed(m.sha256, in: root) else { return nil }
        return RerankScorer.load(folder, thresholds: m.thresholds)
    }

    static func serving() -> (any CandidateScorer)? {
        guard Bundle.main.bundleIdentifier == "nl.athren.recall" else { return scorer() }
        guard let m = manifest, let folder = installed(m.sha256) else { return nil }
        let binary = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/RecallRank")
        let scorer = LocalScorer(binary: binary, folder: folder, thresholds: m.thresholds)
        scorer?.process.damaged = { Task { @MainActor in repair(m.sha256) } }
        return scorer
    }

    // macOS keeps a compiled copy (about 135 MB) of a model for each program and each place it was loaded from, and never
    // removes one. RecallRank loads nothing but this store's models.
    static func compiled() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("RecallRank/com.apple.e5rt.e5bundlecache", isDirectory: true)
    }
    // At launch, before anything loads the model. A copy made before the model in use was installed is of a model before it,
    // and one in the folder of another macOS build is of no use here. The copy of the model in use is younger than the model
    // and stays: making it again takes a while.
    static func tidy(_ model: URL, copies: URL = compiled(), system: String = system) {
        let fm = FileManager.default
        func made(_ url: URL) -> Date? { (try? fm.attributesOfItem(atPath: url.path))?[.creationDate] as? Date }
        func names(_ url: URL) -> [String] { (try? fm.contentsOfDirectory(atPath: url.path)) ?? [] }
        guard copies.lastPathComponent == "com.apple.e5rt.e5bundlecache", copies.resolvingSymlinksInPath().path == copies.standardizedFileURL.path,
              let installed = made(model) else { return }
        for build in names(copies) where build.range(of: #"^\d{2}[A-Z]\d+[a-z]?$"#, options: .regularExpression) != nil {
            let folder = copies.appendingPathComponent(build)
            if build != system { try? fm.removeItem(at: folder); continue }
            for copy in names(folder).map(folder.appendingPathComponent) where made(copy).map({ $0 < installed }) == true { try? fm.removeItem(at: copy) }
        }
    }
    static var system: String {
        var size = 0
        sysctlbyname("kern.osversion", nil, &size, nil, 0)
        var name = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("kern.osversion", &name, &size, nil, 0)
        return String(cString: name)
    }

    // Verify, unpack beside the final folder, move it into place in one rename, then drop other models.
    // A wrong or cut-off download fails the hash and leaves nothing behind.
    static func install(zip: URL, sha256: String, in root: URL = root) throws -> URL {
        let fm = FileManager.default
        let digest = SHA256.hash(data: try Data(contentsOf: zip, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
        guard digest == sha256.lowercased() else { throw Updater.Problem("The model download does not match the checksum in this app.") }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let unpack = root.appendingPathComponent(".unpack-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: unpack) }
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, unpack.path]
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0, files.allSatisfy({ fm.fileExists(atPath: unpack.appendingPathComponent($0).path) }) else {
            throw Updater.Problem("The model download is not a Recall model.")
        }
        let folder = root.appendingPathComponent(sha256.lowercased(), isDirectory: true)
        try? fm.removeItem(at: folder)
        try fm.moveItem(at: unpack, to: folder)
        // By name: listed URLs can spell the same folder differently (/var vs /private/var).
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where name != folder.lastPathComponent && !name.hasPrefix(".unpack-") {
            try? fm.removeItem(at: root.appendingPathComponent(name))
        }
        return folder
    }

    @MainActor private static var timer: Timer?
    @MainActor private static var fetching = false
    @MainActor private static var paused: @MainActor () -> Bool = { false }
    // Whole downloads in a row that did not end in a model that works (a full disk, a wrong file on the server).
    @MainActor private static var wasted = 0
    static func wait(after wasted: Int) -> TimeInterval { min(86_400, 1800 * pow(2, Double(max(0, wasted - 1)))) }

    // At launch: an installed model loads and warms up; a missing one downloads in the background, trying again
    // after 30 minutes, never while Recall is paused or the network is metered or in Low Data Mode.
    @MainActor static func start(paused: @escaping @MainActor () -> Bool) {
        if Bundle.main.bundleIdentifier == "nl.athren.recall", timer == nil, !fetching, let m = manifest, let model = installed(m.sha256) { tidy(model) }
        if !paused() { Judge.warm() }
        self.paused = paused
        guard timer == nil, Updater.releases != nil, let m = manifest else { return }
        if installed(m.sha256) == nil { Task { @MainActor in await fetch(m) } }
    }

    @MainActor private static func fetch(_ m: Manifest) async {
        guard !fetching, installed(m.sha256) == nil else { return }
        fetching = true
        defer {
            fetching = false
            timer?.invalidate(); timer = nil
            if installed(m.sha256) == nil {
                let tick = Timer(timeInterval: wait(after: wasted), repeats: false) { _ in Task { @MainActor in await fetch(m) } }
                tick.tolerance = 120
                RunLoop.main.add(tick, forMode: .common)
                timer = tick
            }
        }
        guard let url = url(m.sha256), !paused(), !(await metered()) else { return }
        do {
            var request = URLRequest(url: url, timeoutInterval: 60)
            request.networkServiceType = .background
            let (zip, response) = try await URLSession.shared.download(for: request)
            defer { try? FileManager.default.removeItem(at: zip) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Updater.Problem("The model is not published yet.") }
            wasted += 1
            let scorer = try await Task.detached(priority: .utility) { () -> (any CandidateScorer)? in
                _ = try install(zip: zip, sha256: m.sha256)
                return ModelStore.serving()
            }.value
            guard let scorer else { throw Updater.Problem("The model did not load.") }
            Judge.scorer = scorer
            if !paused() { Judge.warm() }
            wasted = 0
            log.notice("model installed")
        } catch {
            log.notice("model skipped: \(error.localizedDescription, privacy: .public)")
        }
    }

    // The helper could not load the installed model three times in a row: put it aside and fetch it again, once a day at
    // most, so a Mac that cannot run the model at all does not download it over and over.
    @MainActor private static func repair(_ sha256: String) {
        let last = "RecallModelRepaired", now = Date().timeIntervalSince1970
        guard let m = manifest, m.sha256 == sha256, let folder = installed(sha256),
            now - UserDefaults.standard.double(forKey: last) > 86_400, setAside(folder) else { return }
        UserDefaults.standard.set(now, forKey: last)
        log.notice("model does not load, fetching it again")
        Judge.scorer = nil
        Task { await fetch(m) }
    }
    static func setAside(_ folder: URL) -> Bool {
        let aside = folder.deletingLastPathComponent().appendingPathComponent(".damaged", isDirectory: true)
        try? FileManager.default.removeItem(at: aside)
        return (try? FileManager.default.moveItem(at: folder, to: aside)) != nil
    }

    static func metered() async -> Bool { let network = await network(); return network.expensive || network.low }
    // `expensive`: a phone's hotspot. `low`: Low Data Mode.
    static func network() async -> (expensive: Bool, low: Bool) {
        await withCheckedContinuation { done in
            let monitor = NWPathMonitor()
            let once = OSAllocatedUnfairLock(initialState: false)
            monitor.pathUpdateHandler = { path in
                guard once.withLock({ (sent: inout Bool) -> Bool in defer { sent = true }; return !sent }) else { return }
                monitor.cancel()
                done.resume(returning: (path.isExpensive, path.isConstrained))
            }
            monitor.start(queue: .global(qos: .utility))
        }
    }
}
