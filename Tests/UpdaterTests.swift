import Foundation

// Needs dist/Athren Recall.app from Scripts/build.sh. Works only in a temporary folder.
@main enum UpdaterTests {
    static func run(_ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: args[0]); p.arguments = Array(args.dropFirst())
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try! p.run(); p.waitUntilExit()
        precondition(p.terminationStatus == 0, args.joined(separator: " "))
    }
    static func zip(_ app: URL, _ to: URL) -> String {
        run(["/usr/bin/ditto", "-c", "-k", "--norsrc", "--keepParent", app.path, to.path])
        return SHA256Hex(to)
    }
    static func SHA256Hex(_ url: URL) -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/shasum"); p.arguments = ["-a", "256", url.path]; p.standardOutput = pipe
        try! p.run(); p.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: " ")[0].description
    }
    static func main() throws {
        let fm = FileManager.default
        let dist = URL(fileURLWithPath: "dist/Athren Recall.app")
        precondition(fm.fileExists(atPath: dist.path), "build the app first")
        let root = fm.temporaryDirectory.appendingPathComponent("recall-updater-\(getpid())")
        defer { try? fm.removeItem(at: root) }
        let installed = root.appendingPathComponent("Applications/Athren Recall.app")
        try fm.createDirectory(at: installed.deletingLastPathComponent(), withIntermediateDirectories: true)
        run(["/usr/bin/ditto", dist.path, installed.path])
        let requirement = try Updater.requirement(of: installed)
        let build = Updater.build(of: installed)
        let good = root.appendingPathComponent("good.zip")
        let sum = zip(dist, good)
        let folder = root.appendingPathComponent("stage")

        // Wrong checksum, same build, re-signed and edited copies are all refused.
        func refused(_ zip: URL, _ sha: String, newerThan: Int = build - 1) -> Bool {
            (try? Updater.stage(zip: zip, sha256: sha, newerThan: newerThan, requirement: requirement, folder: folder)) == nil
        }
        precondition(refused(good, String(repeating: "0", count: 64)), "checksum")
        precondition(refused(good, sum, newerThan: build), "not newer")
        let other = root.appendingPathComponent("other/Athren Recall.app")
        run(["/usr/bin/ditto", dist.path, other.path])
        run(["/usr/bin/codesign", "--force", "--sign", "-", other.path])
        let adhoc = root.appendingPathComponent("adhoc.zip")
        precondition(refused(adhoc, zip(other, adhoc)), "another signer")
        let edited = root.appendingPathComponent("edited/Athren Recall.app")
        run(["/usr/bin/ditto", dist.path, edited.path])
        try Data("x".utf8).write(to: edited.appendingPathComponent("Contents/Resources/ThirdParty.txt"))
        let tampered = root.appendingPathComponent("edited.zip")
        precondition(refused(tampered, zip(edited, tampered)), "edited after signing")

        // A good package replaces the installed copy, which still verifies afterwards.
        let staged = try Updater.stage(zip: good, sha256: sum, newerThan: build - 1, requirement: requirement, folder: folder)
        try Updater.install(staged, over: installed)
        precondition(fm.fileExists(atPath: installed.path) && !fm.fileExists(atPath: staged.path), "swapped")
        _ = try Updater.stage(zip: good, sha256: sum, newerThan: build - 1, requirement: try Updater.requirement(of: installed), folder: folder)
        precondition(!fm.fileExists(atPath: installed.deletingLastPathComponent().appendingPathComponent(".Athren Recall previous.app").path))
        // Whether the window comes back after an update.
        let background = ["Recall", "--background-update"]
        precondition(Updater.opensWindow(setup: true, complete: false, begun: true, arguments: background) && !Updater.opensWindow(setup: true, complete: true, begun: true, arguments: background)
            && !Updater.opensWindow(setup: false, complete: true, begun: false, arguments: ["Recall"]) && Updater.opensWindow(setup: true, complete: true, begun: false, arguments: ["Recall"]),
                     "an unfinished setup comes back after an update")
        precondition(!Updater.opensWindow(setup: true, complete: false, begun: false, arguments: background) && Updater.opensWindow(setup: true, complete: false, begun: false, arguments: ["Recall"]),
                     "a setup he never saw stands in front of his work after an update")
        print("Updater: checksum, newer build, signer and tamper checks refused; verified swap passed")
    }
}
