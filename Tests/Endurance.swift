import AppKit
import Darwin

// Elapsed time in an isolated encrypted index. No access to other apps or the user's history.
@main @MainActor enum Endurance {
    static func main() async throws {
        guard CommandLine.arguments.count == 2, let seconds = Int(CommandLine.arguments[1]), (1...604800).contains(seconds)
        else { throw Failure("Give a duration in seconds, up to 7 days.") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("recall-soak-\(UUID())")
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: root) }
        let key = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let db = try Memory(path: root.appendingPathComponent("index").path, key: key + key)
        let model = try Workspace(db)
        let start = Date(), end = start.addingTimeInterval(Double(seconds))
        var previous = start, worst = 0.0, cycle = 0, count = 0
        print("elapsed_s,interval_s,bursts,events,max_burst_ms,maxrss_bytes,cpu_s,in_blocks,out_blocks,index_bytes")
        repeat {
            let time = Date()
            let base = time.ms - 4_000
            var expected = [String]()
            if cycle % 10 == 0 { model.watcher.reset(restart: false) }
            for i in 0..<12 {
                let stamp = base + Int64(i * 295)
                let post = i == 10, ops = i == 11
                let link =
                    post
                    ? "https://x.com/demo/status/\(400000000 + cycle)" : ops ? "https://ops.tandem.example/reports" : "https://example.org/page/\(i)"
                let e = Entry(
                    at: stamp, kind: post ? "post" : "page", app: "Google Chrome",
                    title: post ? "Animation source" : ops ? "Reports sidebar" : "Visiting a page", url: link, source: "screen")
                if post || ops { expected.append(link) }
                let target = Target(entry: e, start: stamp, end: stamp + 285, type: .glance)
                model.watcher.enqueue(.glance) { target }
                model.watcher.enqueue(.glance) { target }
            }
            let trail = await model.watcher.recent(through: time.ms)
            let refs = Pointing.resolve("Use that animation on the sidebar", start: time.ms, trail: trail, now: time.ms)
            let picked = refs.filter(\.selected)
            guard picked.map(\.entry.url) == expected else { throw Failure("Unexpected source pair at burst \(cycle)") }
            try await db.checkSources(picked.map(\.entry))
            let summary: Summary = try await db.read("summary")
            count += 12
            guard summary.total == count else { throw Failure("Expected \(count) events, got \(summary.total)") }
            let size = try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey]).reduce(0) { result, url in
                result + ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
            cycle += 1
            worst = max(worst, Date().timeIntervalSince(time) * 1000)
            var usage = rusage()
            guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw Failure("getrusage failed") }
            let cpu =
                Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
            print(
                String(
                    format: "%.3f,%.3f,%d,%d,%.3f,%lld,%.4f,%d,%d,%d", Date().timeIntervalSince(start), time.timeIntervalSince(previous), cycle,
                    count, worst, Int64(usage.ru_maxrss), cpu, usage.ru_inblock, usage.ru_oublock, size))
            fflush(stdout)
            previous = time
            if end.timeIntervalSinceNow > 0 { try await Task.sleep(for: .seconds(min(60, end.timeIntervalSinceNow))) }
        } while Date() < end
        print("PASS elapsed \(Int(Date().timeIntervalSince(start)))s, \(cycle) cycles, \(count) events")
    }
}
