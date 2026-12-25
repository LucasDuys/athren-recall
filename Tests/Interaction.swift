import AVFoundation
import SwiftUI

// An isolated editor and an explicit display clock make the same controls render at every frame.
struct Interaction: View {
    var t: Double
    static let open = 1.84, remove = 3.48, restore = 4.88, fold = 6.08, undo = 7.65
    static let pointer = NSCursor.arrow.image
    static let initial = [
        Reference(
            entry: Entry(
                id: 1, kind: "post", app: "Google Chrome", title: "Activity timeline · Flo",
                url: "https://x.com/floanimates/status/2130000000000000042", source: "screen"), label: "that animation",
            reason: "You said 'animation' · 20 s ago"),
        Reference(
            entry: Entry(
                id: 2, kind: "page", app: "Google Chrome", title: "Sidebar · Tandem Ops", url: "https://ops.tandem.example/components",
                project: "Tandem Ops", source: "screen"), label: "the sidebar", reason: "Pointer on Reports sidebar 4 s · 8 s ago"),
    ]
    var references: [Reference] {
        var refs = Self.initial
        if t >= Self.remove + 0.085 && t < Self.restore + 0.085 { refs[1].selected = false }
        return refs
    }
    static let clicks = [open, remove, restore, fold, undo]
    func phase(_ start: Double, _ seconds: Double) -> Double {
        min(1, max(0, (t - start) / seconds))
    }
    func spring(_ start: Double, _ response: Double = 0.34, _ z: Double = 0.86) -> Double {
        let w = 2 * Double.pi / response
        let t = max(0, self.t - start)
        let wd = w * sqrt(1 - z * z)
        return 1 - exp(-w * z * t) * (cos(wd * t) + z * w / wd * sin(wd * t))
    }
    func ease(_ x: Double) -> Double { x * x * x * (10 + x * (6 * x - 15)) }
    func arrive(_ x: Double) -> Double { 1 - pow(1 - x, 4) }
    var hit: String {
        for (i, s) in Self.clicks.enumerated() where t > s && t < s + 0.255 {
            return ["menu", "record-2", "record-2", "menu", "apply"][i]
        }
        return ""
    }
    var cursor: CGPoint {
        let stops: [(Double, Double, Double, Double)] = [
            (0, 325, 145, 0), (0.80, 325, 145, 0),
            (1.66, 404, 411, 24), (2.09, 404, 411, 0),
            (3.24, 608, 358, -28), (3.68, 608, 358, 0),
            (4.11, 577, 394, -6), (4.36, 577, 394, 0),
            (4.76, 608, 358, 5), (5.16, 608, 358, 0),
            (5.91, 372, 414, -18), (6.34, 372, 414, 0),
            (7.4, 510, 415, -12), (7.94, 510, 415, 0),
            (8.55, 622, 465, -4), (9.5, 622, 465, 0),
        ]
        let j = stops.firstIndex(where: { $0.0 > t }) ?? (stops.count - 1)
        let a = stops[max(0, j - 1)], b = stops[j]
        let u = ease(phase(a.0, max(0.001, b.0 - a.0)))
        return CGPoint(x: a.1 + (b.1 - a.1) * u, y: a.2 + (b.2 - a.2) * u + sin(.pi * u) * b.3)
    }
    var body: some View {
        let press = Self.clicks.map { arrive(phase($0, 0.09)) - arrive(phase($0 + 0.09, 0.16)) }.max() ?? 0
        let q = "Use that animation on the sidebar."
        let present = spring(0.55) - spring(Self.undo + 0.09)
        let second = 1 - spring(Self.remove + 0.09) + spring(Self.restore + 0.09)
        let open = spring(Self.open + 0.078) - spring(Self.fold + 0.078)
        let paneWidth: CGFloat = 616
        let lines = Self.initial.map { Draft.line($0) }
        ZStack(alignment: .topLeading) {
            Backdrop()
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 2) {
                    Text(q).font(.ui(17)).tracking(-0.15)
                    Rectangle().fill(Color.steel).frame(width: 1.75, height: 19).opacity(0.6 + 0.4 * cos(t * 6))
                }.frame(height: 24)
                VStack(alignment: .leading, spacing: 6) {
                    Text(Draft.header).font(.ui(14)).foregroundStyle(Color.muted)
                    ForEach(0..<2, id: \.self) { i in
                        Text("\(i + 1). " + lines[i]).font(.ui(14)).foregroundStyle(Color.steel)
                            .opacity(i == 1 ? second : 1)
                            .offset(y: 6 * (1 - (i == 1 ? second : present)))
                    }
                }.lineLimit(1).padding(.top, 16)
                    .frame(height: max(0, present * (66 + 24 * second)), alignment: .top)
                    .opacity(present).clipped()
            }.padding(.horizontal, 24).padding(.vertical, 24)
                .frame(width: paneWidth, alignment: .leading)
                .modifier(SurfaceCard(active: true))
                .position(x: 432, y: 172 - 68 * open + present * 12)
            ReceiptFace(
                items: references, progress: open, undo: true, pressing: hit, depth: press, menu: {}, edit: {}, apply: {}, dismiss: {},
                toggle: { _ in }
            )
            .scaleEffect(x: 0.93 + 0.07 * present, y: 0.90 + 0.10 * present, anchor: .bottom)
            .opacity(present)
            .frame(width: 864, height: 441, alignment: .bottom)
            .offset(y: 12 * (1 - present))
            if let click = Self.clicks.last(where: { $0 <= t && t - $0 < 0.4 }) {
                let u = arrive(phase(click, 0.4))
                Circle().stroke(Color(0x85858D).opacity((1 - u) * 0.7), lineWidth: 1.5)
                    .frame(width: 14 + 42 * u, height: 14 + 42 * u).position(cursor)
            }
            Image(nsImage: Self.pointer).resizable()
                .frame(width: Self.pointer.size.width * 1.35, height: Self.pointer.size.height * 1.35)
                .shadow(color: .black.opacity(0.17), radius: 1.2, y: 1)
                .scaleEffect(1 - 0.11 * press, anchor: .topLeading)
                .offset(x: cursor.x - NSCursor.arrow.hotSpot.x * 1.35, y: cursor.y - NSCursor.arrow.hotSpot.y * 1.35)
                .opacity(spring(0.65))
        }.frame(width: 864, height: 540).foregroundStyle(Color.ink).environment(\.colorScheme, .light)
    }

    @MainActor static func render() throws {
        let rate = 48000, frames = 540
        var samples = [Float](repeating: 0, count: rate * frames / 60)
        for click in clicks {
            for down in [true, false] {
                let start = Int((click + (down ? 0 : 0.09)) * Double(rate))
                let hz = Double.pi * 2 * (down ? 510 : 740)
                for i in 0..<4200 {
                    let t = Double(i) / Double(rate)
                    let tick = exp(-430 * t) * (sin(t * hz * 5) + 0.4 * sin(t * hz * 6.92))
                    let body = exp(-165 * t) * (sin(t * hz) + 0.41 * sin(t * hz * 2.7))
                    samples[start + i] += Float((tick * 0.41 + body * 0.52) * (down ? 0.21 : 0.105))
                }
            }
        }
        let audio = URL(fileURLWithPath: ".work/clicks.f32")
        try samples.withUnsafeBytes { try Data($0).write(to: audio) }
        try encode(frames: frames, file: "Insert", audio: audio) { time in Interaction(t: time) }
    }

    @MainActor static func encode<V: View>(frames: Int, file: String, audio: URL? = nil, @ViewBuilder picture: (Double) -> V) throws {
        let dir = URL(fileURLWithPath: "dist/Previews")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ff = Process(), inlet = Pipe()
        ff.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        ff.arguments =
            [
                "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "bgra", "-s", "1728x1080", "-framerate", "60", "-i", "pipe:0",
            ] + (audio.map { ["-f", "f32le", "-ar", "48000", "-ac", "1", "-i", $0.path] } ?? []) + [
                "-c:v", "libx264", "-preset", "veryfast", "-crf", "15", "-pix_fmt", "yuv420p",
                "-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart", dir.appendingPathComponent(file + ".mp4").path,
            ]
        ff.standardInput = inlet
        try ff.run()
        let w = 1728, h = 1080
        guard
            let context = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { throw Failure("Failed to allocate frames.") }
        for i in 0..<frames {
            try autoreleasepool {
                let renderer = ImageRenderer(content: picture(Double(i) / 60))
                renderer.scale = 2
                renderer.render(rasterizationScale: 2) { _, draw in
                    context.saveGState(); context.scaleBy(x: 2, y: 2); draw(context); context.restoreGState()
                }
                if file == "Insert", [90, 162, 240, 456].contains(i), let cg = context.makeImage() {
                    try NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(
                        to: dir.appendingPathComponent("Insert\(i).png"))
                }
                try inlet.fileHandleForWriting.write(contentsOf: Data(bytesNoCopy: context.data!, count: w * h * 4, deallocator: .none))
            }
        }
        try inlet.fileHandleForWriting.close()
        ff.waitUntilExit()
        guard ff.terminationStatus == 0 else { throw Failure("Failed to encode clip.") }
    }
}

struct ActionPreview: View {
    let time: Double
    var body: some View {
        let t = time.truncatingRemainder(dividingBy: 3)
        let opening = min(1, max(0, (t - 0.22) / 0.48))
        let closing = min(1, max(0, (t - 2.19) / 0.34))
        let pointed: LibraryAction? = (1.17...1.77).contains(t) ? .link : nil
        ZStack {
            Color.sheet
            LiquidActions(phase: opening - closing, hover: pointed, adding: {}, select: { _ in }, onHover: { _ in })
                .scaleEffect(1.7)
                .offset(x: 12, y: 3)
        }.frame(width: 864, height: 540)
            .environment(\.colorScheme, time < 3 ? .light : .dark)
    }
}
