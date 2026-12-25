import CoreGraphics
import CoreText
import Foundation
import ImageIO

@main enum VisualClipTests {
    static func image(step: Int, noisy: Bool = false, opacity: CGFloat = 1, vertical: Bool = false) -> CGImage {
        let c = CGContext(
            data: nil, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 2560,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        if noisy {
            let bytes = c.data!.assumingMemoryBound(to: UInt8.self)
            var seed = UInt32(step + 1)
            for i in 0..<(640 * 480 * 4) {
                seed = seed &* 1664525 &+ 1013904223
                bytes[i] = UInt8(seed >> 24)
            }
        } else {
            c.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            c.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
            c.setFillColor(red: 47 / 255, green: 93 / 255, blue: 126 / 255, alpha: opacity)
            c.fill(vertical ? CGRect(x: 550, y: 30 + step * 27, width: 64, height: 102)
                            : CGRect(x: 20 + step * 36, y: 30, width: 160, height: 64))
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(
                    string: "Find the earlier animation",
                    attributes: [.init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 34, nil)]))
            for y in [250, 300] {
                c.textPosition = CGPoint(x: 40, y: y)
                CTLineDraw(line, c)
            }
        }
        return c.makeImage()!
    }

    static func main() throws {
        let display = CGRect(x: -1600, y: -400, width: 1600, height: 900)
        let window = CGRect(x: -1550, y: -390, width: 1600, height: 850)
        func row(_ number: Int, _ owner: Int = 24, layer: Int = 0, title: String = "Sample", frame: CGRect = window) -> [String: Any] {
            [
                kCGWindowNumber as String: NSNumber(value: number),
                kCGWindowOwnerPID as String: NSNumber(value: owner),
                kCGWindowBounds as String: frame.dictionaryRepresentation,
                kCGWindowLayer as String: NSNumber(value: layer), kCGWindowName as String: title,
            ]
        }
        let windows = [row(3, 5), row(2, layer: 1), row(4), row(1)]
        let active = VisualClip.Window.target(24, front: 24, list: windows)
        precondition(active?.id == 4 && active?.frame == window)
        precondition(VisualClip.Window.target(24, front: 5, list: windows) == nil)
        let strip = CGRect(x: 0, y: 0, width: 2560, height: 41)
        precondition(VisualClip.Window.target(24, front: 24, list: [row(7, frame: strip), row(4)])?.id == 4, "skip a toolbar strip")
        precondition(active != VisualClip.Window.target(24, front: 24, list: [row(1), row(4)]))
        precondition(active != VisualClip.Window.target(24, front: 24, list: [row(4, title: "Another tab")]))
        let crop = CGRect(x: -1514.9, y: -330.5, width: 420, height: 312)
        let region = try VisualClip.region(crop, window: window, display: display)
        precondition(region == CGRect(x: 86, y: 70, width: 419, height: 311))
        for bad in [
            crop.offsetBy(dx: -50, dy: 0), crop.offsetBy(dx: 1110, dy: 0), .infinite, .null,
            .zero, CGRect(x: -1400, y: -160, width: 1290, height: 200),
            CGRect(x: CGFloat.nan, y: 120, width: 80, height: 30),
        ] {
            precondition((try? VisualClip.region(bad, window: window, display: display)) == nil)
        }

        for scenario in ["slide", "static", "noise"] {
            var samples = VisualClip.Samples(size: CGSize(width: 320, height: 240))
            precondition((try? samples.finish()) == nil)
            for i in 0...12 {
                let frame = image(step: scenario == "static" ? 0 : i, noisy: scenario == "noise")
                try samples.append(frame, time: 20 + Double(i) / 8)
                precondition((try? samples.append(frame, time: 20 + Double(i) / 8)) == nil)
            }
            precondition((try? samples.append(image(step: 0), time: 22)) == nil)
            let clip = try samples.finish()
            precondition(clip.frames.count == 13 && clip.offsets == (0...12).map { Double($0) / 8 })
            let encoded = try JSONEncoder().encode(clip)
            let decoded = try JSONDecoder().decode(VisualClip.self, from: encoded)
            precondition(decoded.frames == clip.frames && decoded.summary == clip.summary)
            precondition(encoded.count < 850_000)
            for frame in clip.frames {
                let source = CGImageSourceCreateWithData(frame as CFData, nil)!
                precondition(CGImageSourceCreateImageAtIndex(source, 0, nil) != nil)
            }
            print(scenario, encoded.count, clip.summary)
            if scenario == "slide" {
                precondition(clip.summary.contains("right"))
                precondition(clip.summary.contains("#2F5D7E"))
                precondition(clip.summary.contains("Text boxes") && clip.summary.contains("Vertical text gap"))
            } else if scenario == "static" {
                precondition(clip.summary.contains("No significant movement"))
            }
            precondition(!clip.summary.contains("Find the earlier"))
            precondition(!clip.summary.contains("overshoot"))
        }
        let spring = [0, 3, 7, 10, 11, 10, 9, 8, 8, 8, 8, 8, 8]
        for (scenario, steps, positive) in [
            ("spring", spring, true), ("reverse", spring.map { 11 - $0 }, true), ("vertical", spring, true),
            ("brake", [0, 3, 7, 9, 10, 11, 11, 11, 11, 11, 11, 11, 11], false),
            ("unsettled", [0, 4, 9, 11, 10, 9, 8, 9, 10, 11, 10, 9, 8], false),
            ("flash", [0, 0, 0, 0, 11, 8, 8, 8, 8, 8, 8, 8, 8], false),
            ("fade", spring, false)
        ] {
            var samples = VisualClip.Samples(size: CGSize(width: 320, height: 240))
            for (i, step) in steps.enumerated() {
                let fading = scenario == "fade"
                try samples.append(image(step: fading ? 5 : step, opacity: fading ? CGFloat(step) / 11 : 1,
                                         vertical: scenario == "vertical"), time: Double(i) / 8)
            }
            let summary = try samples.finish().summary
            print(scenario, summary)
            if positive {
                let expected = scenario == "vertical" ? 40 : 54
                precondition((expected - 3...expected + 3).contains { summary.contains("≈\($0) pt at 0.50 s") })
            }
            if summary.contains("overshoots") != positive || summary.lowercased().contains("easing") {
                throw NSError(domain: "Unexpected motion evidence in " + scenario, code: 1)
            }
        }
    }
}
