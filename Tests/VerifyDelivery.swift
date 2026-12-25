import CryptoKit
import Foundation

// One update in a scratch folder, with the app's own updater: a copy of an older app, the feed and zip as an installed copy
// finds them, checksum, signer, swap. Nothing installed is touched. Compiled with App/Updater.swift by Scripts/upgrades.sh.
//   verify-delivery <older app> <folder with latest.json and the zip> <scratch folder> <new build> <SHA-256 of its program>
@main enum VerifyDelivery {
    struct Wrong: LocalizedError { let errorDescription: String? }
    static func main() {
        do { try run() } catch { print("failed:", error.localizedDescription); exit(1) }
    }
    static func check(_ ok: Bool, _ why: String) throws { if !ok { throw Wrong(errorDescription: why) } }
    static func run() throws {
        let args = CommandLine.arguments, fm = FileManager.default
        try check(args.count == 6, "five arguments")
        let previous = URL(fileURLWithPath: args[1]), drop = URL(fileURLWithPath: args[2]), root = URL(fileURLWithPath: args[3], isDirectory: true)
        try check(!fm.fileExists(atPath: root.path), "the scratch folder exists already")
        let installed = root.appendingPathComponent("Applications/Athren Recall.app")
        try fm.createDirectory(at: installed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: previous, to: installed)
        let prior = Updater.build(of: previous)
        let feed = try JSONDecoder().decode(Updater.Release.self, from: Data(contentsOf: drop.appendingPathComponent("latest.json")))
        try check(String(feed.build) == args[4] && feed.build > prior, "the feed says build \(feed.build)")
        try check(feed.url == Updater.releases?.appendingPathComponent("Athren-Recall-\(feed.build).zip"), "the feed points elsewhere")
        let staged = try Updater.stage(zip: drop.appendingPathComponent(feed.url.lastPathComponent), sha256: feed.sha256, newerThan: prior,
                                       requirement: Updater.requirement(of: installed), folder: root.appendingPathComponent("stage"))
        try Updater.install(staged, over: installed)
        _ = try Updater.requirement(of: installed)
        let binary = try Data(contentsOf: installed.appendingPathComponent("Contents/MacOS/Recall"))
        try check(SHA256.hash(data: binary).map { String(format: "%02x", $0) }.joined() == args[5], "another program than expected was installed")
        // Read from the file: Bundle caches by path.
        let info = NSDictionary(contentsOf: installed.appendingPathComponent("Contents/Info.plist"))
        try check(info?["CFBundleVersion"] as? String == args[4] && info?["CFBundleIdentifier"] as? String == "nl.athren.recall", "wrong Info.plist")
        try check(!fm.fileExists(atPath: staged.path), "the staged copy stayed behind")
        print("updated \(prior) to \(feed.build)")
    }
}
