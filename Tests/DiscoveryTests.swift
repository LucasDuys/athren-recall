import Foundation

@main
enum DiscoveryTests {
    @discardableResult
    static func git(_ root: URL, _ args: String...) throws -> String {
        let p = Process()
        let out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments =
            [
                "--no-lazy-fetch", "--no-replace-objects", "--no-optional-locks", "-c", "core.hooksPath=/dev/null", "-c",
                "core.fsmonitor=false",
                "-C", root.path,
            ] + args
        p.environment = [
            "PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_ALLOW_PROTOCOL": "",
            "GIT_TERMINAL_PROMPT": "0",
        ]
        p.standardOutput = out
        try p.run()
        let bytes = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        precondition(p.terminationStatus == 0)
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    static func fixture() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(".work/discovery-\(UUID().uuidString)/Fixture Library")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root.deletingLastPathComponent()) }
        do {
            _ = try Discovery.scan(repository: root)
            preconditionFailure("An ancestor repository must never be scanned.")
        } catch {}
        try git(root, "init", "-q", "-b", "main")
        try git(root, "config", "user.name", "Fixture")
        try git(root, "config", "user.email", "fixture@invalid.example")
        try git(root, "config", "remote.origin.url", "git@github.com:fixture-org/reusable-kit.git")
        func write(_ path: String, _ value: String) throws {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try value.write(to: url, atomically: true, encoding: .utf8)
        }
        let path = "src/components/ui/button.tsx"
        try write("package.json", #"{"version":"1.0.0","dependencies":{"react":"^19.0.1","other":"https://must-not-store.invalid/"}}"#)
        let versionOne = """
            import React from 'react'
            import Other from 'other'
            // A button with a press animation.
            export function Button() {
              const api_key = 'must-not-store'
              return null
            }
            """
        try write(path, versionOne)
        try write("src/components/ui/other-button.tsx", versionOne)
        for sub in ["fixtures", "mocks", "customers", "secrets", "generated", "tests", "private"] {
            try write("src/components/\(sub)/button.tsx", "export function Restricted\(sub)() { return 'must-not-store' }")
        }
        try write(
            "src/components/ui/oversized.tsx", "export function Large() { return 'must-not-store' }" + String(repeating: " ", count: 160_000))
        try fm.createSymbolicLink(
            atPath: root.appendingPathComponent("src/components/ui/link.tsx").path, withDestinationPath: "../private/button.tsx")
        try git(root, "add", "--all")
        try git(root, "commit", "-qm", "Published fixture")
        let first = try git(root, "rev-parse", "HEAD")
        try git(root, "update-ref", "refs/remotes/origin/main", first)
        try write(path, versionOne.replacingOccurrences(of: "a press animation", with: "an updated animation"))
        try fm.removeItem(at: root.appendingPathComponent("src/components/ui/other-button.tsx"))
        try git(root, "commit", "-qam", "New button")
        try write(path, "export function Pending() { return 'must-not-store' }")
        let old = try Discovery.scan(repository: root)
        precondition(old.count == 1 && old[0].path == path && old[0].symbol == "Button" && old[0].line == 4)
        precondition(old[0].link == "https://github.com/fixture-org/reusable-kit/blob/\(first)/\(path)#L4")
        precondition(old[0].preview == "export function Button() {" && old[0].dependencies == ["react ^19.0.1", "other"])
        precondition(old[0].version == "1.0.0" && old[0].summary.contains("press animation"))
        let raw = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
        precondition(!raw.contains("must-not-store"))
        try git(root, "update-ref", "refs/remotes/origin/main", "HEAD")
        let new = try Discovery.scan(repository: root)
        precondition(new.count == 1 && new[0].id == old[0].id && new[0].commit != first && new[0].summary.contains("updated animation"))
        try git(root, "config", "remote.origin.url", "https://must-not-store@github.com/fixture-org/reusable-kit.git")
        let local = try Discovery.scan(repository: root)
        precondition(local.first?.link.hasPrefix("file://") == true && !local[0].id.contains("must-not-store"))
        print("Discovery fixtures passed")
    }

    static func main() async throws {
        try fixture()
    }
}
