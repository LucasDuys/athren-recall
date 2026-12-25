import AppKit
import CryptoKit
import Security
import os

// Installs newer builds from the release channel. A build is accepted only when its zip
// matches the published SHA-256 and its code satisfies this app's own designated
// requirement (same identifier and signing certificate), so privacy grants carry over.
enum Updater {
    // Where builds and the ranking model are published: RecallReleases in App/Info.plist, the one place a fork changes
    // it (Scripts/release.sh reads it too). Empty: no update checks and no model download. Tests run without the
    // bundle and read the repository's plist.
    static let releases: URL? = {
        let value = Bundle.main.infoDictionary?["RecallReleases"] as? String
            ?? NSDictionary(contentsOfFile: "App/Info.plist")?["RecallReleases"] as? String
        return value.flatMap { $0.isEmpty ? nil : URL(string: $0) }
    }()
    static var feed: URL? { releases?.appendingPathComponent("latest.json") }
    private static let log = Logger(subsystem: "nl.athren.recall", category: "update")

    struct Release: Decodable {
        let build: Int
        let url: URL
        let sha256: String
    }
    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func build(of app: URL) -> Int {
        Int(Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    }

    static func requirement(of app: URL) throws -> SecRequirement {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
            SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement
        else { throw Problem("This copy of Athren Recall has no usable signature.") }
        return requirement
    }

    // Unpack the zip next to `folder` and return the verified app inside it.
    static func stage(zip: URL, sha256: String, newerThan build: Int, requirement: SecRequirement, folder: URL) throws -> URL {
        let digest = SHA256.hash(data: try Data(contentsOf: zip, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
        guard digest == sha256.lowercased() else { throw Problem("The download does not match the published checksum.") }
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zip.path, folder.path]
        try unzip.run()
        unzip.waitUntilExit()
        let app = folder.appendingPathComponent("Athren Recall.app")
        guard unzip.terminationStatus == 0, FileManager.default.fileExists(atPath: app.path) else {
            throw Problem("The download is not an Athren Recall package.")
        }
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
            SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
        else { throw Problem("The download is not signed like this copy of Athren Recall.") }
        guard Bundle(url: app)?.bundleIdentifier == "nl.athren.recall", self.build(of: app) > build else {
            throw Problem("The download is not a newer Athren Recall.")
        }
        return app
    }

    // Swap the verified app into place. The previous copy is restored if the move fails.
    static func install(_ staged: URL, over installed: URL) throws {
        let fm = FileManager.default
        let previous = installed.deletingLastPathComponent().appendingPathComponent(".Athren Recall previous.app")
        try? fm.removeItem(at: previous)
        try fm.moveItem(at: installed, to: previous)
        do {
            try fm.moveItem(at: staged, to: installed)
        } catch {
            try? fm.moveItem(at: previous, to: installed)
            throw error
        }
        try? fm.removeItem(at: previous)
    }

    @MainActor private static var timer: Timer?
    @MainActor private static var staged: URL?

    // Check now and every four hours. Install only after two idle minutes with no draft open.
    @MainActor static func start(busy: @escaping @MainActor () -> Bool) {
        let me = Bundle.main.bundleURL
        guard timer == nil, feed != nil, me.pathExtension == "app", !me.path.contains("/dist/"), !me.path.contains("/.work/") else { return }
        let tick = Timer(timeInterval: 600, repeats: true) { _ in Task { @MainActor in await step(busy: busy) } }
        tick.tolerance = 60
        RunLoop.main.add(tick, forMode: .common)
        timer = tick
        Task { @MainActor in await step(busy: busy) }
    }

    // At launch: an update that came by itself opens no window, unless it interrupted a setup that was not finished. `begun`:
    // he has seen this setup. Build 60 kept no step, and who looked at its guide again counts there as not finished.
    static func opensWindow(setup: Bool, complete: Bool, begun: Bool, arguments: [String]) -> Bool {
        setup && (!complete && begun || !arguments.contains("--background-update"))
    }

    @MainActor private static var checked = Date.distantPast
    @MainActor private static func step(busy: @MainActor () -> Bool) async {
        let me = Bundle.main.bundleURL
        do {
            if staged == nil, let feed, Date().timeIntervalSince(checked) >= 4 * 3600 {
                checked = Date()
                var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
                request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { return }
                let release = try JSONDecoder().decode(Release.self, from: data)
                let current = build(of: me)
                guard release.build > current, release.url.scheme == "https" else { return }
                let (zip, _) = try await URLSession.shared.download(from: release.url)
                let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("nl.athren.recall/update", isDirectory: true)
                let requirement = try requirement(of: me)
                staged = try await Task.detached {
                    try stage(zip: zip, sha256: release.sha256, newerThan: current, requirement: requirement, folder: folder)
                }.value
                try? FileManager.default.removeItem(at: zip)
                log.notice("build \(release.build) ready")
            }
            guard let next = staged else { return }
            let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .init(rawValue: UInt32.max)!)
            guard idle >= 120, !busy() else { return }
            let incoming = build(of: next)  // Bundle caches by path, so read the build before the swap
            try install(next, over: me)
            staged = nil
            log.notice("installed build \(incoming), relaunching")
            relaunch(me)
        } catch {
            staged = nil
            log.notice("update skipped: \(error.localizedDescription, privacy: .public)")
        }
    }

    // Open the new copy once this process has exited.
    @MainActor private static func relaunch(_ app: URL) {
        let wait = Process()
        wait.executableURL = URL(fileURLWithPath: "/bin/sh")
        wait.arguments = [
            "-c", "while /bin/kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do /bin/sleep 0.2; done; "
                + "/usr/bin/open -g \"$0\" --args --background-update",
            app.path,
        ]
        try? wait.run()
        NSApp.terminate(nil)
    }
}
