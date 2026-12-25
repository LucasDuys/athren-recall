import Foundation

// Scripts/check.sh --model-store. Needs the release zip from Scripts/model.sh (.work/release/models/Rerank-<sha>.zip).
// Works in temporary folders, then installs the model into .work/model-store for
// `RECALL_MODELS=.work/model-store Scripts/check.sh --describe` and `--rerank`.
@main enum ModelStoreTests {
    static func main() throws {
        func check(_ ok: Bool, _ why: String) { if !ok { print("FAIL", why); exit(1) } }
        let fm = FileManager.default
        guard let m = ModelStore.manifest else { print("FAIL Resources/Rerank.json missing or malformed"); exit(1) }
        let zip = URL(fileURLWithPath: ".work/release/models/Rerank-\(m.sha256).zip")
        check(fm.fileExists(atPath: zip.path), "package the model first: Scripts/model.sh")
        check(ModelStore.url(m.sha256)?.absoluteString.hasSuffix("/models/Rerank-\(m.sha256).zip") == true
            && ModelStore.url(m.sha256)?.host == Updater.feed?.host, "download URL on the release store")
        let tmp = fm.temporaryDirectory.appendingPathComponent("recall-model-store-\(getpid())")
        defer { try? fm.removeItem(at: tmp) }
        func leftovers(_ root: URL) -> [String] { (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] }

        // No model: the judge stays off.
        let empty = tmp.appendingPathComponent("empty")
        try fm.createDirectory(at: empty, withIntermediateDirectories: true)
        setenv("RECALL_MODELS", empty.path, 1)
        check(ModelStore.installed(m.sha256) == nil && ModelStore.scorer() == nil && Judge.scorer == nil, "missing model keeps the judge off")

        // A wrong hash, a cut-off download and a zip that is not a model are all refused and leave nothing behind.
        let root = tmp.appendingPathComponent("store")
        check((try? ModelStore.install(zip: zip, sha256: String(repeating: "0", count: 64), in: root)) == nil, "wrong hash refused")
        let data = try Data(contentsOf: zip)
        let partial = tmp.appendingPathComponent("partial.zip")
        try data.prefix(data.count / 2).write(to: partial)
        check((try? ModelStore.install(zip: partial, sha256: m.sha256, in: root)) == nil, "partial download refused")
        let stray = tmp.appendingPathComponent("stray")
        try fm.createDirectory(at: stray, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: stray.appendingPathComponent("Tokens.json"))
        let notModel = tmp.appendingPathComponent("not-model.zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", stray.path, notModel.path]
        try ditto.run(); ditto.waitUntilExit()
        let notSum = SHA256Hex(notModel)
        check((try? ModelStore.install(zip: notModel, sha256: notSum, in: root)) == nil, "zip without a model refused")
        check(leftovers(root).isEmpty, "refusals leave nothing: \(leftovers(root))")

        // The right package installs in one move, replaces an older model and loads.
        try fm.createDirectory(at: root.appendingPathComponent(String(repeating: "a", count: 64)), withIntermediateDirectories: true)
        let folder = try ModelStore.install(zip: zip, sha256: m.sha256, in: root)
        // macOS's compiled copies of an older model go at the next launch: Recall's own, nobody else's, and never the one of
        // the model in use, which is younger than the model.
        let caches = tmp.appendingPathComponent("Caches").resolvingSymlinksInPath(), now = "25F71"
        let own = caches.appendingPathComponent("RecallRank/com.apple.e5rt.e5bundlecache"), foreign = caches.appendingPathComponent("Fern/com.apple.e5rt.e5bundlecache")
        let day = 86_400.0, born = (try fm.attributesOfItem(atPath: folder.path)[.creationDate] as? Date) ?? Date()
        for (place, name, age) in [(own, now + "/before", day), (own, now + "/inuse", -60), (own, "24A5279h/any", -60), (own, "notes/any", day), (foreign, now + "/before", day)] {
            let copy = place.appendingPathComponent(name)
            try fm.createDirectory(at: copy, withIntermediateDirectories: true)
            try fm.setAttributes([.creationDate: born.addingTimeInterval(-age)], ofItemAtPath: copy.path)
        }
        for _ in 0..<2 { ModelStore.tidy(folder, copies: own, system: now) }
        check(leftovers(own).sorted() == [now, "notes"] && leftovers(own.appendingPathComponent(now)) == ["inuse"] && leftovers(foreign.appendingPathComponent(now)) == ["before"],
              "compiled copies after a new model: \(leftovers(own)) \(leftovers(own.appendingPathComponent(now)))")
        check(ModelStore.compiled().path.hasSuffix("/Library/Caches/RecallRank/com.apple.e5rt.e5bundlecache") && ModelStore.system.first?.isNumber == true, "the app's own place")
        check([1, 2, 3, 20].map(ModelStore.wait) == [1800, 3600, 7200, 86_400] && ModelStore.wait(after: 0) == 1800, "each wasted download doubles the wait, up to a day")
        check(leftovers(root) == [m.sha256] && ModelStore.installed(m.sha256, in: root) == folder, "installed alone: \(leftovers(root))")
        guard let scorer = ModelStore.scorer(in: root) else { print("FAIL installed model did not load"); exit(1) }
        let page = Entry(kind: "page", app: "Google Chrome", title: "A Friendly Introduction to Spring Physics", url: "https://example.com/springs")
        let other = Entry(kind: "page", app: "Google Chrome", title: "Openingstijden zwembad", url: "https://example.com/zwembad")
        let s = scorer.scores("use the spring physics article i read this morning", [page, other], now: Date().ms)
        check(s[0] > 0.5 && s[1] < 0.1, "installed model scores: \(s)")

        // Damaged files: put aside, so the store counts as empty, and gone after the next install.
        check(ModelStore.setAside(folder) && ModelStore.installed(m.sha256, in: root) == nil && leftovers(root) == [".damaged"], "a damaged model is put aside")
        _ = try ModelStore.install(zip: zip, sha256: m.sha256, in: root)
        check(leftovers(root) == [m.sha256], "and goes after the next install: \(leftovers(root))")

        // Leave an installed copy for the describe and rerank checks.
        let keep = URL(fileURLWithPath: ".work/model-store")
        if ModelStore.installed(m.sha256, in: keep) == nil { _ = try ModelStore.install(zip: zip, sha256: m.sha256, in: keep) }
        print("Model store: missing model keeps the judge off; wrong hash, partial download and non-model zip refused with nothing left;",
              "the release package installs, replaces an older model and loads (\(keep.path))")
    }

    static func SHA256Hex(_ url: URL) -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/shasum"); p.arguments = ["-a", "256", url.path]; p.standardOutput = pipe
        try! p.run(); p.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: " ")[0].description
    }
}
