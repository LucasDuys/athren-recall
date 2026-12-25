import Foundation

// RECALL_MODELS=.work/model-store Scripts/check.sh --rerank [fixture.json]: the Swift tokenizer reproduces Hugging Face ids, Core ML scores
// match the trained model, and 40 candidates stay far under the 600 ms judge budget.
@main enum RerankTests {
    static func main() throws {
        func check(_ ok: Bool, _ why: String) { if !ok { print("FAIL", why); exit(1) } }
        // The model as ModelStore installed it (Scripts/check.sh --model-store fills .work/model-store).
        let began = DispatchTime.now().uptimeNanoseconds
        guard let m = ModelStore.manifest, let folder = ModelStore.installed(m.sha256), let scorer = ModelStore.scorer() else {
            print("FAIL no installed model under \(ModelStore.root.path)"); exit(1)
        }
        let load = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e6
        let tokens = RerankScorer.tokenizer(folder)!

        // Fixture rows: {a, b, ids} from Hugging Face, and optionally {q, cands, logits} from the trained torch model.
        // The small synthetic fixture ships with the test. Its IDs come from Hugging Face
        // tokenizers 1.0.0 with the model's original tokenizer and a 128-token pair limit.
        let path = CommandLine.arguments.dropFirst().first ?? "Tests/RerankPairs.json"
        let rows = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as! [[String: Any]]
        var pairs = 0, lists = 0, worst = 0.0
        for row in rows {
            if let a = row["a"] as? String, let b = row["b"] as? String, let want = row["ids"] as? [Int] {
                let got = tokens.pair(tokens.encode(a), tokens.encode(b), max: RerankScorer.length).map(Int.init)
                check(got == want, "token mismatch at pair \(pairs + 1)")
                pairs += 1
            }
            if let q = row["q"] as? String, let cands = row["cands"] as? [String], let want = row["logits"] as? [Double] {
                guard let got = scorer.logits(q, cands) else { throw Failure("Core ML inference failed") }
                for (g, w) in zip(got, want) { worst = max(worst, abs(g - w)) }
                check(got.count == want.count && zip(got, want).allSatisfy { abs($0 - $1) < 0.3 }, "logits differ at list \(lists + 1) (int8 weights allow 0.3)")
                lists += 1
            }
        }
        check(pairs > 100, "fixture has \(pairs) token pairs")

        let page = Entry(kind: "page", app: "Google Chrome", title: "How to fix flaky end-to-end tests – Testing Blog", url: "https://testing.googleblog.com/flaky")
        check(RerankScorer.candidate(page) == "How to fix flaky end-to-end tests – Testing Blog | testing.googleblog.com/flaky", "candidate text")
        check(RerankScorer.link("https://www.Example.com/a/b/?q=1#x") == "example.com/a/b", "link text")
        let seen = Entry(kind: "page", app: "Google Chrome", title: "Raft - Google Chrome",
                         text: "Skip to content · We use cookies here · How Raft elects a leader", url: "https://a.io/r")
        check(RerankScorer.candidate(seen) == "Raft | a.io/r | How Raft elects a leader · Skip to content",
              "a captured page: no browser name, no cookie banner, sentences first")
        let sentence = "Use the guide about tests that pass and fail at random I read yesterday."
        let window = (1..<Judge.limit).map { i in Entry(kind: "page", app: "Google Chrome", title: "Page \(i) about something else entirely", url: "https://example.com/\(i)") } + [page]
        let cold = DispatchTime.now().uptimeNanoseconds
        _ = scorer.scores(sentence, window, now: Date().ms)
        let firstCall = Double(DispatchTime.now().uptimeNanoseconds - cold) / 1e6
        let comparison = lists == 0 ? "no reference logits" : String(format: "%d score lists, max logit error %.3f", lists, worst)
        print(String(format: "rerank · %d token pairs, %@ · load %.0f ms, first call %.0f ms", pairs, comparison, load, firstCall))
        for count in [8, 16, 40, Judge.limit] {
            let pages = Array(window.suffix(count))
            var ms = [Double]()
            for _ in 0..<30 {
                let t = DispatchTime.now().uptimeNanoseconds
                let s = scorer.scores(sentence, pages, now: Date().ms)
                ms.append(Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6)
                check(s.count == count && s.last! > s.dropLast().max()!, "the named page must win among \(count) candidates")
            }
            ms.sort()
            check(ms[ms.count * 95 / 100] < 600, "\(count) candidates over budget")
            print(String(format: "%d candidates p50 %.1f ms p95 %.1f ms worst %.1f ms",
                         count, ms[ms.count / 2], ms[ms.count * 95 / 100], ms.last!))
        }
    }
}
