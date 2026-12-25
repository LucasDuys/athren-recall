// Offline synthetic retrieval experiment. No installed history or agent process.
// The production resolver supplies the baseline. Optional candidate lists are
// scored separately using the same fixed model and thresholds.
import Foundation

private final class Recorder: CandidateScorer {
    let model: RerankScorer
    var candidates = [Int64]()
    var select: Double { model.select }
    var insert: Double { model.insert }
    var margin: Double { model.margin }
    var lone: Double { model.lone }
    init(_ model: RerankScorer) { self.model = model }
    func scores(_ sentence: String, _ candidates: [Entry], now: Int64) -> [Double] {
        self.candidates = candidates.map(\.id)
        return model.scores(sentence, candidates, now: now)
    }
}

@main private enum Shadow {
    struct Page: Decodable {
        let url: String
        let title: String
    }
    struct Trial: Decodable {
        let query: String
        let order: [Int]?
    }
    struct Input: Decodable {
        let pages: [Page]
        let trials: [Trial]
    }
    struct Outcome: Encodable {
        var seen, chosen, offered, automatic: [Int]
        var ms: Double
    }

    @MainActor static func main() async throws {
        guard let model = ModelStore.scorer() else { throw Failure("Use an isolated matching model store.") }
        let reporter = Recorder(model)
        Judge.scorer = reporter
        let input = try JSONDecoder().decode(Input.self, from: FileHandle.standardInput.readDataToEndOfFile())
        let memory = try Memory(path: ":memory:", key: String(repeating: "5d", count: 32))
        var prefs = Preferences()
        prefs.learning = false
        prefs.browser = true
        prefs = try memory.request("configure", ["preferences": try prefs.object()])
        // The production foreground endpoint intentionally timestamps live
        // samples. Use the actual browser importer for older observations.
        let now = Date().ms
        guard let home = ProcessInfo.processInfo.environment["RECALL_SYNTHETIC_HOME"],
              URL(fileURLWithPath: home).lastPathComponent.hasPrefix("recall-synthetic-")
        else { throw Failure("Use the synthetic replay driver.") }
        let report: ImportReport = try memory.request("sync", [
            "scope": "browser", "home": home, "snapshot": home + "/Synthetic.sqlite",
        ])
        guard report.added == input.pages.count && report.errors.isEmpty else { throw Failure("Incomplete synthetic import") }
        var entries = [String: Entry]()
        var before: Int64 = 0, beforeID: Int64 = 0
        while entries.count < input.pages.count {
            let page: [Entry] = try memory.request("list", ["filter": "web", "limit": 300, "before": before, "beforeId": beforeID])
            guard let last = page.last else { throw Failure("Missing synthetic visit") }
            for e in page {
                guard e.source == "browser", e.at < now, entries.updateValue(e, forKey: e.url) == nil
                else { throw Failure("Duplicate or future visit") }
            }
            before = last.at; beforeID = last.id
        }
        let pages = try input.pages.map { row in
            guard let entry = entries[row.url], entry.title == row.title else { throw Failure("History changed") }
            return entry
        }
        let indices = Dictionary(uniqueKeysWithValues: pages.enumerated().map { ($0.element.id, $0.offset) })
        guard !pages.isEmpty else { throw Failure("No pages") }
        _ = model.scores("Warm up", [pages[0]], now: now)
        var results = [Outcome]()
        for trial in input.trials {
            reporter.candidates = []
            let started = DispatchTime.now().uptimeNanoseconds
            let refs: [Reference]
            if let order = trial.order {
                guard order.count <= Judge.limit, Set(order).count == order.count, order.allSatisfy(pages.indices.contains)
                else { throw Failure("Invalid candidate set") }
                let (pick, scores) = Judge.pick(trial.query, order.map { pages[$0] }, now: now)
                guard scores.count == order.count, scores.allSatisfy(\.isFinite) else { throw Failure("Scoring failed") }
                refs = pick.map { [$0.forReview] } ?? []
            } else {
                refs = try await Resolve.gather(memory: memory, prefs: prefs, prompt: trial.query, project: "",
                                                trail: [], words: [], start: now, now: now).map(\.forReview)
            }
            let chosen = refs.filter(\.selected)
            let safe = chosen.compactMap { Draft.automatic($0, trail: [], start: now, crossProject: false, now: now) }
            let offers = safe.isEmpty ? Ghost.live(refs, draft: trial.query, safe: []) : []
            func ids(_ refs: [Reference]) -> [Int] { refs.compactMap { indices[$0.entry.id] } }
            results.append(Outcome(seen: reporter.candidates.compactMap { indices[$0] }, chosen: ids(chosen),
                                   offered: ids(offers), automatic: ids(safe),
                                   ms: Double(DispatchTime.now().uptimeNanoseconds - started) / 1e6))
        }
        FileHandle.standardOutput.write(try JSONEncoder().encode(results))
    }
}
