import AVFoundation
import Foundation

@main struct VoiceTests {
    static func main() async throws {
        let term = Entry(kind: "correction", title: "the box", text: "devbox", pinned: true)
        let raw = "Ethrin and the box at /tmp/Ethrin.ts \u{0060}Ethrin\u{0060} https://site.test/Ethrin EthrinProps"
        guard let edit = Vocabulary.correction(from: "Open Ethrin.", to: "Open Athren."),
            edit.title == "Ethrin", edit.text == "Athren",
            Vocabulary.correction(from: "use Ethrin.ts", to: "use Athren.ts") == nil,
            Vocabulary.correction(from: "please add a sidebar", to: "change the buttons") == nil
        else { throw Failure("Expected one spelling correction.") }
        var known = edit
        known.pinned = true
        guard Vocabulary.refine("Ethrin. Ethrin: Ethrin.ts Ethrin()", corrections: [known]) == "Athren. Athren: Ethrin.ts Ethrin()",
            Vocabulary.refine("Ethrin.", corrections: []) == "Ethrin."
        else { throw Failure("Code and deleted spellings must remain untouched.") }
        let refined = Vocabulary.refine(raw, corrections: [term, known])
        guard refined == "Athren and devbox at /tmp/Ethrin.ts \u{0060}Ethrin\u{0060} https://site.test/Ethrin EthrinProps" else {
            throw Failure("Vocabulary modified protected tokens. \(refined)")
        }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[1]))
        let (feed, sink) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        while file.framePosition < file.length {
            guard let chunk = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 3072) else {
                throw Failure("Missing test audio")
            }
            try file.read(into: chunk)
            if chunk.frameLength == 0 { break }
            sink.yield(chunk)
        }
        sink.finish()
        let start = Date()
        let sample = try await SpeechPipeline.transcribe(
            stream: feed, locale: Locale(identifier: "en_US"), hints: Vocabulary.developer, interim: { _ in })
        let keys = sample.words.filter { !Set(Pointing.tokens($0.word)).isDisjoint(with: ["this", "these", "here"]) }
        print("Voice pipeline", sample.text, "·", Date().ms - start.ms, "ms", keys)
        guard keys.count == 3, keys[0].start < keys[1].start, keys[1].start < keys[2].start else {
            throw Failure("Three increasing anchor times are required.")
        }
        let urls = ["https://x.com/demo/status/123", "https://app.tandem.example/tools", "https://ops.tandem.example/tasks"]
        let titles = ["Animation", "Private label on buttons", "Private spacing label"]
        let time = start.ms
        let trail: [Target] = [0, 1, 2].map { i in
            let at = time + [0, 1650, 3550][i]
            let e = Entry(
                id: Int64(i + 1), at: at, kind: i == 0 ? "post" : "click", app: "Chrome", title: titles[i], text: "Private visible cue",
                url: urls[i], source: "screen")
            return Target(
                entry: e, rect: CGRect(x: 20 + i * 50, y: 10, width: 60, height: 25), start: at, end: at + 1010, type: i == 1 ? .click : .hover)
        }
        let targets = Pointing.resolve(sample.text, timed: sample.words, start: time, trail: trail, now: time + 4750)
        let safe = targets.compactMap { Draft.automatic($0, trail: trail, start: time, crossProject: false, now: time + 4750) }
        let output = Draft.compose(sample.text, safe)
        // Page titles stay out of an automatic insert; the clicked element is named by its own label,
        // which the attached screenshot shows anyway.
        let titlesWithheld = !titles.dropFirst().contains(where: output.contains)
        guard safe.map(\.entry.url) == urls, output.hasPrefix(sample.text), titlesWithheld, output.contains("“Private visible cue”"),
            output.contains("60×25 pt")
        else {
            throw Failure("Voice and timed points did not form three minimal references.")
        }
        print("Speech to three separate source links with page titles withheld and elements named passed")
    }
}
