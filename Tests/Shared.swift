import Foundation

// What several test programs use. Scripts/env.sh compiles it into each.

// For a check that cannot run here and now. Exit code 75 says so: Scripts/gate.py then shows it as not run, never as passed or failed.
func notRun(_ why: String) -> Never {
    print("Not run: " + why)
    exit(75)
}

// A script that plays a command-line tool in a test, already written to `url`. macOS's malware scanner looks at a new
// program the first time it starts: 0.3 s on a quiet Mac, seconds on a busy one, 5 ms from then on. So it starts once
// here, before a test measures anything. The line added on top ends that start before the script does or logs a thing.
func standIn(_ url: URL) throws {
    let script = try String(contentsOf: url, encoding: .utf8), end = script.firstIndex(of: "\n") ?? script.endIndex
    try (script[..<end] + "\n[ \"${1-}\" = --warm ] && exit 0" + script[end...]).write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    let once = Process()
    once.executableURL = url
    once.arguments = ["--warm"]
    once.standardInput = FileHandle.nullDevice; once.standardOutput = FileHandle.nullDevice; once.standardError = FileHandle.nullDevice
    try once.run()
    once.waitUntilExit()
    guard once.terminationStatus == 0 else { throw CocoaError(.executableNotLoadable) }
}
