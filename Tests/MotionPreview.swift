import AVFoundation
import SwiftUI

extension Preview {
    static func animate(_ draft: DraftController) async throws {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: ".work/point.aiff"))
        var levels = [Double]()
        let (feed, sink) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let count = AVAudioFrameCount(file.processingFormat.sampleRate / 30)
        while file.framePosition < file.length {
            guard let chunk = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) else { throw Failure("No samples") }
            try file.read(into: chunk)
            if chunk.frameLength == 0 { break }
            sink.yield(chunk)
            let n = Int(chunk.frameLength)
            let samples = chunk.floatChannelData![0]
            levels.append(min(1, sqrt((0..<n).reduce(0.0) { $0 + Double(samples[$1] * samples[$1]) } / Double(n)) * 9))
        }
        sink.finish()
        let spoken = try await SpeechPipeline.transcribe(
            stream: feed, locale: Locale(identifier: "en_US"), hints: Vocabulary.developer, interim: { _ in })
        let keys = spoken.words.filter { !Set(Pointing.tokens($0.word)).isDisjoint(with: ["this", "these", "here"]) }
        guard keys.count == 3 else { throw Failure("Expected three targets") }
        let now = Date().ms
        let trace = zip(keys, [3, 1, 2]).map { t, i in
            Target(
                entry: draft.model.rows[i], start: now + Int64(t.start * 1000) - 150, end: now + Int64(t.end * 1000) + 250,
                type: i == 1 ? .click : .glance)
        }
        draft.prompt = spoken.text
        draft.references = Pointing.resolve(spoken.text, timed: spoken.words, start: now, trail: trace, now: now + 5000)
        precondition(draft.selected.count == 3)
        let clip = Process(), inlet = Pipe()
        clip.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        clip.arguments = [
            "-v", "error", "-y", "-f", "image2pipe", "-framerate", "30", "-vcodec", "mjpeg", "-i", "pipe:0", "-i", ".work/point.aiff", "-vf",
            "scale=1200:810", "-c:v", "libx264", "-preset", "fast", "-crf", "17", "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags",
            "+faststart", "dist/Previews/Pointing.mp4",
        ]
        clip.standardInput = inlet
        try clip.run()
        let bounds = NSRect(x: 0, y: 0, width: 800, height: 540)
        let view = NSHostingView(rootView: Rehearsal(draft: draft, t: 0, levels: levels, spoken: spoken, keys: keys))
        view.frame = bounds
        let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua); window.contentView = view
        for i in 0..<(levels.count + 117) {
            view.rootView = Rehearsal(draft: draft, t: Double(i) / 30, levels: levels, spoken: spoken, keys: keys)
            try await Task.sleep(for: .milliseconds(4))
            try autoreleasepool {
                view.layoutSubtreeIfNeeded(); view.displayIfNeeded()
                guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { throw Failure("No frames") }
                view.cacheDisplay(in: bounds, to: rep)
                let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.94])!
                try inlet.fileHandleForWriting.write(contentsOf: jpeg)
            }
        }
        try inlet.fileHandleForWriting.close()
        clip.waitUntilExit()
        window.close()
        guard clip.terminationStatus == 0 else { throw Failure("Preview encoding failed") }
    }
}

struct Rehearsal: View {
    @ObservedObject var draft: DraftController
    let t: Double, levels: [Double], spoken: Transcript, keys: [SpokenWord]
    func progress(_ offset: Double, _ seconds: Double = 0.35) -> Double {
        let x = max(0, min(1, (t - offset) / seconds))
        return 1 - pow(1 - x, 4)
    }
    var body: some View {
        let start = Double(levels.count) / 30
        let end = progress(start + 0.20, 0.44)
        let on = progress(0)
        let h = Int(t * 30)
        let samples = (h - 23...h).map { i in levels.indices.contains(i) ? levels[i] : 0.0 }
        let current = spoken.words.filter { $0.start < t }.map(\.word).joined(separator: " ")
        ZStack {
            Backdrop()
            VStack(spacing: 18) {
                Text(current.isEmpty ? " " : current).font(.ui(23, .semibold)).tracking(-0.3)
                    .foregroundStyle(Color(0x152637)).lineSpacing(5).multilineTextAlignment(.center)
                    .frame(width: 500, height: 67).padding(.horizontal, 16).padding(.vertical, 4)
                    .background(Color.white.opacity(current.isEmpty ? 0 : 0.88), in: RoundedRectangle(cornerRadius: 19))
                HStack(spacing: 8) {
                    ForEach(Array(draft.selected.enumerated()), id: \.offset) { idx, ref in
                        let show = progress(keys[idx].start + 0.12)
                        HStack(spacing: 6) {
                            SourceBadge(e: ref.entry, size: 23)
                            Text(ref.label).font(.ui(13, .semibold))
                        }.foregroundStyle(Color(0x152637)).padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Color.white.opacity(0.94), in: Capsule()).shadow(color: .black.opacity(0.12), radius: 5, y: 2)
                            .offset(y: 10 * (1 - show)).opacity(show)
                    }
                }
                CapsuleBar {
                    Rune("x", 14)
                    Wave(volumes: samples)
                    Rune("check", 17).foregroundStyle(Color(0x1C3345)).frame(width: 27, height: 27).background(.white, in: Circle())
                }
            }.offset(y: 25 * (1 - on) - 30 * end).opacity(on * (1 - end))
            if t >= start {
                SourceReview(draft: draft)
                    .shadow(color: .black.opacity(0.24), radius: 25, y: 10)
                    .scaleEffect(0.95 + 0.05 * end).offset(y: 22 * (1 - end)).opacity(end)
            }
        }.frame(width: 800, height: 540).environment(\.colorScheme, .light)
    }
}
