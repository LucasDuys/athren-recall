import AVFoundation
import Foundation
import Speech

struct Transcript: Sendable {
    var text = ""
    var words = [SpokenWord]()
    mutating func append(_ segment: AttributedString) {
        let part = String(segment.characters)
        if let a = text.last, let b = part.first, !a.isWhitespace && (b.isLetter || b.isNumber) { text += " " }
        text += part
        for run in segment.runs {
            guard let t = run.audioTimeRange, t.start.seconds.isFinite, t.end.seconds.isFinite else { continue }
            let word = String(segment[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
            if !word.isEmpty { words.append(SpokenWord(word: word, start: t.start.seconds, end: t.end.seconds)) }
        }
    }
}

enum Vocabulary {
    static let developer = [
        "Athren", "Claude Code", "Codex", "GitHub", "SwiftUI", "React", "Rust", "SQLite", "pull request",
        "button.tsx", "Obsidian UI", "Grok", "Wispr Flow", "Athren Recall",
    ]
    static func correction(from original: String, to revised: String) -> Entry? {
        guard !original.isEmpty, original != revised else { return nil }
        let a = original.split(whereSeparator: \.isWhitespace), b = revised.split(whereSeparator: \.isWhitespace)
        guard a.count == b.count, let i = a.indices.first(where: { a[$0] != b[$0] }),
            a.dropFirst(i + 1).elementsEqual(b.dropFirst(i + 1))
        else { return nil }
        let punctuation = CharacterSet(charactersIn: "!?,.:;")
        let heard = a[i].trimmingCharacters(in: punctuation), fixed = b[i].trimmingCharacters(in: punctuation)
        guard heard != fixed, [heard, fixed].allSatisfy({ (2...32).contains($0.count) && $0.allSatisfy(\.isLetter) }) else { return nil }
        return Entry(kind: "correction", title: heard, text: fixed)
    }
    static func refine(_ input: String, corrections: [Entry]) -> String {
        let glossary = corrections.filter { $0.kind == "correction" && $0.pinned && !$0.rejected }
            .map { ($0.title, $0.text) }
        guard !glossary.isEmpty else { return input }
        // Only fix known dictation errors in prose. Preserve quoted code, links, identifiers and file paths.
        let protected = #"(\x60+[^\x60]*(?:\x60+|$)|https?://\S+|\S*(?:[_/\\]|[.:]\w|::|[()=<>{}@])\S*)"#
        guard let code = try? NSRegularExpression(pattern: protected) else { return input }
        let ns = input as NSString
        var output = "", cursor = 0
        func change(_ part: String) -> String {
            var result = part
            for (heard, fixed) in glossary where !heard.isEmpty && !fixed.isEmpty {
                let pattern = "(?i)(?<![\\p{L}\\p{N}_])" + NSRegularExpression.escapedPattern(for: heard) + "(?![\\p{L}\\p{N}_])"
                guard let expression = try? NSRegularExpression(pattern: pattern) else { continue }
                result = expression.stringByReplacingMatches(
                    in: result, range: NSRange(location: 0, length: (result as NSString).length),
                    withTemplate: NSRegularExpression.escapedTemplate(for: fixed))
            }
            return result
        }
        for match in code.matches(in: input, range: NSRange(location: 0, length: ns.length)) {
            output += change(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            output += ns.substring(with: match.range)
            cursor = NSMaxRange(match.range)
        }
        output += change(ns.substring(from: cursor))
        return output
    }
}

private final class Feed: @unchecked Sendable {
    let source: AVAudioPCMBuffer
    var read = false
    init(_ buffer: AVAudioPCMBuffer) { source = buffer }
}

enum SpeechPipeline {
    static func transcribe(
        stream: AsyncStream<AVAudioPCMBuffer>, locale: Locale, hints: [String],
        interim: @escaping @Sendable (String) -> Void
    ) async throws -> Transcript {
        if let installed = await DictationTranscriber.installedLocales.first(where: { $0.identifier == locale.identifier }) {
            let model = DictationTranscriber(locale: installed, preset: .timeIndexedLongDictation)
            let analyzer = SpeechAnalyzer(modules: [model])
            let context = AnalysisContext()
            context.contextualStrings = [.general: Array(hints.prefix(80))]
            try await analyzer.setContext(context)
            return try await listen(model, analyzer: analyzer, stream: stream) {
                var out = Transcript()
                for try await part in model.results {
                    if part.isFinal { out.append(part.text) } else { interim(out.text + String(part.text.characters)) }
                }
                return out
            }
        }
        guard SpeechTranscriber.isAvailable,
            let installed = await SpeechTranscriber.installedLocales.first(where: { $0.identifier == locale.identifier })
        else { throw Failure("Install the \(locale.identifier) dictation language in System Settings, or use your regular dictation tool.") }
        let model = SpeechTranscriber(locale: installed, preset: .timeIndexedProgressiveTranscription)
        return try await listen(model, analyzer: SpeechAnalyzer(modules: [model]), stream: stream) {
            var out = Transcript()
            for try await part in model.results {
                if part.isFinal { out.append(part.text) } else { interim(out.text + String(part.text.characters)) }
            }
            return out
        }
    }

    private static func listen(
        _ module: any SpeechModule, analyzer: SpeechAnalyzer, stream: AsyncStream<AVAudioPCMBuffer>,
        collect: @escaping @Sendable () async throws -> Transcript
    ) async throws -> Transcript {
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw Failure("No compatible on-device speech format.")
        }
        let (inputs, sink) = AsyncStream<AnalyzerInput>.makeStream()
        let results = Task { try await collect() }
        do {
            try await analyzer.start(inputSequence: inputs)
            var converter: AVAudioConverter?
            for await chunk in stream {
                try Task.checkCancellation()
                if chunk.format == format { sink.yield(AnalyzerInput(buffer: chunk)); continue }
                if converter == nil || converter?.inputFormat != chunk.format {
                    converter = AVAudioConverter(from: chunk.format, to: format)
                }
                let capacity = AVAudioFrameCount(ceil(Double(chunk.frameLength) * format.sampleRate / chunk.format.sampleRate)) + 128
                guard let converter, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
                    throw Failure("Can’t convert this microphone format.")
                }
                let feed = Feed(chunk)
                var error: NSError?
                let status = converter.convert(to: buffer, error: &error) { _, state in
                    if feed.read { state.pointee = .noDataNow; return nil }
                    feed.read = true
                    state.pointee = .haveData
                    return feed.source
                }
                if let error { throw error }
                if status == .error { throw Failure("Audio conversion failed.") }
                if buffer.frameLength > 0 { sink.yield(AnalyzerInput(buffer: buffer)) }
            }
            try Task.checkCancellation()
            sink.finish()
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            var output = try await results.value
            output.text = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !output.text.isEmpty else { throw Failure("No speech detected. Try again, or type.") }
            return output
        } catch {
            sink.finish(); results.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }
}

@MainActor final class Voice {
    private var engine: AVAudioEngine?
    private var feed: AsyncStream<AVAudioPCMBuffer>.Continuation?
    private var job: Task<Transcript, Error>?
    private(set) var began: Int64 = 0
    var live: Bool { engine != nil }
    var level: ((Double) -> Void)?
    var interim: ((String) -> Void)?
    var failure: ((String) -> Void)?
    // Headphones came or went: macOS has stopped the microphone. What was said until then counts.
    var stopped: (() -> Void)?
    private var change: (any NSObjectProtocol)?
    nonisolated static func onChange(of engine: AVAudioEngine, _ center: NotificationCenter = .default, _ act: @escaping @MainActor () -> Void) -> any NSObjectProtocol {
        center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { _ in MainActor.assumeIsolated { act() } }
    }
    private var session = UUID()

    func start(locale: String, hints: [String]) throws {
        cancel()
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw Failure("Allow microphone access in Settings to use dictation.")
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode, format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { throw Failure("Connect a microphone and try again.") }
        let (stream, sink) = AsyncStream<AVAudioPCMBuffer>.makeStream(bufferingPolicy: .bufferingOldest(120))
        let current = UUID()
        session = current
        input.installTap(onBus: 0, bufferSize: 3072, format: format) { [weak self] buffer, _ in
            guard buffer.frameLength > 0, let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else {
                return
            }
            copy.frameLength = buffer.frameLength
            let original = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
            let dest = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
            for i in original.indices {
                if let src = original[i].mData, let dst = dest[i].mData {
                    memcpy(dst, src, Int(min(original[i].mDataByteSize, dest[i].mDataByteSize)))
                }
            }
            if case .dropped = sink.yield(copy) {
                Task { @MainActor in
                    guard let self, self.session == current else { return }
                    self.cancel(); self.failure?("Speech processing fell behind. Try a shorter prompt.")
                }
            }
            if let samples = buffer.floatChannelData?[0] {
                var power: Float = 0
                for i in stride(from: 0, to: Int(buffer.frameLength), by: 8) { power += samples[i] * samples[i] }
                let peak = min(1, sqrt(Double(power) * 8 / Double(buffer.frameLength)) * 9)
                Task { @MainActor in if self?.session == current { self?.level?(peak) } }
            }
        }
        do { engine.prepare(); began = Date().ms; try engine.start() } catch { input.removeTap(onBus: 0); throw error }
        self.engine = engine; feed = sink
        change = Self.onChange(of: engine) { [weak self] in if self?.session == current { self?.stopped?() } }
        let publish: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor in if self?.session == current { self?.interim?(text) } }
        }
        let job = Task.detached(priority: .userInitiated) {
            try await SpeechPipeline.transcribe(stream: stream, locale: Locale(identifier: locale), hints: hints, interim: publish)
        }
        self.job = job
        Task { [weak self] in
            if case .failure(let error) = await job.result, let self, self.session == current, self.live {
                self.cancel(); self.failure?(error.localizedDescription)
            }
        }
    }
    private func stopInput() {
        if let change { NotificationCenter.default.removeObserver(change) }
        change = nil
        if let engine { engine.inputNode.removeTap(onBus: 0); engine.stop() }
        engine = nil; feed?.finish(); feed = nil
    }
    func end() async throws -> Transcript {
        guard let job else { throw Failure("Dictation didn’t start.") }
        let current = session
        stopInput()
        defer { if session == current { self.job = nil } }
        let value = try await job.value
        guard current == session else { throw CancellationError() }
        return value
    }
    func cancel() { session = UUID(); stopInput(); job?.cancel(); job = nil }
}
