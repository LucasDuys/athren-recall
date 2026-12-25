import AppKit
import ImageIO

extension TerminalLive {
    // slow.html paints a skeleton for 1.5 s, then its content and the visual
    // marker. A visit's last picture must show the loaded page, not the skeleton.
    static func settle(_ args: [String]) async throws {
        let rounds = args.first.flatMap(Int.init) ?? 3
        try check((1...6).contains(rounds), "Use settle [rounds 1–6].")
        try check(CGPreflightScreenCaptureAccess(), "The guest probe needs screen access.")
        let proof = VisualProof(), browser = try Browser(proof: proof)
        defer { browser.stop() }
        try await browser.glance([700, 500, 500], verify: true, keyboard: true)
        let (space, _) = try harness(prefs)
        let watcher = space.watcher
        watcher.testPIDs = [browser.pid]
        var frames = [Int64: [String]]()
        Shots.captured = { e, data in
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { frames[e.id, default: []].append("invalid"); return }
            frames[e.id, default: []].append(proof.label(image))
        }
        defer {
            watcher.reset(restart: false)
            Shots.captured = nil
            Shots.removeAll()
        }
        watcher.start()
        try await wait(800)
        let base = browser.pages[0].replacingOccurrences(of: "start.html", with: "slow.html")
        var settled = 0
        for round in 0..<rounds {
            let url = base + "?round=\(round)"
            try browser.open(url)
            try await wait(4000)
            _ = await watcher.recent(through: Date().ms)
            let saved: [Entry] = try await space.memory.read("list", ["filter": "web", "limit": 50])
            let visit = saved.filter { $0.url == url }
            let shown = visit.sorted { $0.at < $1.at }.flatMap { frames[$0.id] ?? [] }
            if shown.last == "ops" { settled += 1 }
            print("SETTLE", round, "entries", visit.map(\.id), "frames", shown.isEmpty ? "none" : shown.joined(separator: ","))
        }
        print("SETTLE", settled, "of", rounds, "kept the loaded page")
        try check(settled == rounds, "A visit kept a picture of the loading skeleton, or none.")
    }
}
