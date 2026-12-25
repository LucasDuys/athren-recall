import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers
import Vision

struct VisualClip: Codable, Sendable {
    let frames: [Data]
    let offsets: [Double]
    let summary: String

    private enum Problem: String, LocalizedError {
        case permission = "Enable Screen Recording for Athren Recall to save visual references."
        case changed = "The active window changed. Point at the original window and try again."
        case region = "Choose a smaller area inside one window on one display."
        case image = "Couldn’t save this animation. Try a smaller area."
        var errorDescription: String? { rawValue }
    }

    struct Window: Equatable {
        let id: CGWindowID
        let frame: CGRect
        let name: String?

        static func target(_ pid: pid_t, front: pid_t?, list: [[String: Any]]) -> Window? {
            // Full-screen Chrome keeps thin toolbar strips (41 to 158 pt tall) in front of its page window.
            func frame(_ row: [String: Any]) -> CGRect? {
                (row[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
            }
            guard pid > 0, front == pid,
                let row = list.first(where: {
                    $0[kCGWindowLayer as String] as? Int == 0 && $0[kCGWindowOwnerPID as String] as? pid_t == pid
                        && (frame($0).map { $0.width >= 200 && $0.height >= 200 } ?? false)
                }),
                let id = row[kCGWindowNumber as String] as? CGWindowID,
                let frame = frame(row)
            else { return nil }
            return Window(id: id, frame: frame, name: row[kCGWindowName as String] as? String)
        }

        // The window list gives a browser's window its new name a moment after its tab changed. Which page it shows is checked
        // apart: address, title and tab around every frame, and the words in it. Elsewhere the name is part of the check.
        func still(_ now: Window?, page: Bool) -> Bool {
            now.map { $0.id == id && $0.frame == frame && (page || $0.name == name) } ?? false
        }

        @MainActor static func active(_ pid: pid_t) -> Window? {
            let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            return target(
                pid, front: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                list: rows as? [[String: Any]] ?? [])
        }
    }

    // AX uses global points. ScreenCaptureKit expects display-local points. Round inward.
    static func region(_ rect: CGRect, window: CGRect, display: CGRect) throws -> CGRect {
        guard rect.size.width > 0, rect.size.height > 0, rect.width <= 1280, rect.height <= 960,
            rect.origin.x.isFinite, rect.origin.y.isFinite, window.contains(rect),
            display.contains(rect), rect.width * rect.height < display.width * display.height * 0.8
        else { throw Problem.region }
        let r = rect.offsetBy(dx: -display.minX, dy: -display.minY)
        let x = ceil(r.minX), y = ceil(r.minY)
        guard floor(r.maxX) - x >= 4, floor(r.maxY) - y >= 4 else { throw Problem.region }
        return CGRect(x: x, y: y, width: floor(r.maxX) - x, height: floor(r.maxY) - y)
    }

    static func capture(rect: CGRect, pid: pid_t, current: @MainActor () async -> Bool) async throws -> VisualClip {
        try Task.checkCancellation()
        guard CGPreflightScreenCaptureAccess() else { throw Problem.permission }
        guard let active = await Window.active(pid) else { throw Problem.changed }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard
            let window = content.windows.first(where: {
                $0.windowID == active.id && $0.owningApplication?.processID == pid && $0.isOnScreen && $0.windowLayer == 0
                    && $0.frame == active.frame
            })
        else { throw Problem.changed }
        guard let display = content.displays.first(where: { $0.frame.contains(rect) }) else { throw Problem.region }
        let crop = try region(rect, window: window.frame, display: display.frame)
        let filter = SCContentFilter(display: display, including: [window])
        filter.includeMenuBar = false
        let format = SCScreenshotConfiguration()
        format.includeChildWindows = false
        format.showsCursor = false
        format.ignoreShadows = true
        format.sourceRect = crop
        format.dynamicRange = .sdr
        let scale = min(2, 640 / crop.width, 480 / crop.height)
        format.width = Int(crop.width * scale)
        format.height = Int(crop.height * scale)

        func checkSource() async throws {
            try Task.checkCancellation()
            guard CGPreflightScreenCaptureAccess(), await current(), await Window.active(pid) == active,
                  CGDisplayBounds(display.displayID) == display.frame else { throw Problem.changed }
        }
        var samples = Samples(size: crop.size)
        let start = ProcessInfo.processInfo.systemUptime
        for i in 0...12 {
            let wait = start + Double(i) / 8 - ProcessInfo.processInfo.systemUptime
            if wait < -0.125 { continue }
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
            // A tab can switch away and back within a clip without changing
            // the window ID or title. Discard the whole sequence on any mismatch.
            try await checkSource()
            let result = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: format)
            let time = ProcessInfo.processInfo.systemUptime
            try await checkSource()
            guard let image = result.sdrImage, image.width == format.width, image.height == format.height
            else { throw Problem.image }
            try autoreleasepool { try samples.append(image, time: time) }
        }
        try Task.checkCancellation()
        let clip = try samples.finish()
        try Task.checkCancellation()
        return clip
    }

    struct Samples {
        let size: CGSize
        private var frames = [Data]()
        private var offsets = [Double]()
        private var start: Double?
        // Only during an explicitly requested clip. At most 13 × 16 KiB.
        private var grids = [[UInt8]]()
        private var details = [String]()
        private var peak = 0
        private var peakTime = 0.0
        private var firstCenter: CGPoint?
        private var lastCenter: CGPoint?

        init(size: CGSize) { self.size = size }

        private func jpeg(_ image: CGImage) throws -> Data {
            for (limit, quality) in [(640, 0.83), (640, 0.52), (400, 0.42), (240, 0.32)] {
                let data = NSMutableData()
                guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
                else { throw Problem.image }
                let options: [CFString: Any] = [
                    kCGImageDestinationLossyCompressionQuality: quality,
                    kCGImageDestinationImageMaxPixelSize: limit,
                ]
                CGImageDestinationAddImage(dest, image, options as CFDictionary)
                guard CGImageDestinationFinalize(dest) else { throw Problem.image }
                if data.length <= 43_000 { return data as Data }
            }
            throw Problem.image
        }

        static func grid(_ image: CGImage) throws -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 64 * 64 * 4)
            try bytes.withUnsafeMutableBytes { raw in
                guard
                    let context = CGContext(
                        data: raw.baseAddress, width: 64, height: 64, bitsPerComponent: 8,
                        bytesPerRow: 256, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                else { throw Problem.image }
                context.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64))
            }
            return bytes
        }

        private func palette(_ pixels: [UInt8]) -> String {
            var histogram = [Int: Int]()
            for i in stride(from: 0, to: pixels.count, by: 4) {
                let rgb = Int(pixels[i]) << 16 | Int(pixels[i + 1]) << 8 | Int(pixels[i + 2])
                histogram[rgb, default: 0] += 1
            }
            return histogram.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
                .prefix(3).map { String(format: "#%06X", $0.key) }.joined(separator: " ")
        }

        private func textMetrics(_ image: CGImage) -> [String] {
            let request = VNDetectTextRectanglesRequest()
            guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil,
                let observations = request.results, !observations.isEmpty
            else { return [] }
            let boxes = observations.map(\.boundingBox).sorted { $0.minY < $1.minY }
            let heights = boxes.map(\.height).sorted()
            var result = ["Text boxes ≈\(Int((heights[heights.count / 2] * size.height).rounded())) pt high"]
            let gaps = zip(boxes, boxes.dropFirst()).compactMap { a, b -> CGFloat? in
                guard a.maxX > b.minX, b.maxX > a.minX, b.minY > a.maxY else { return nil }
                return (b.minY - a.maxY) * size.height
            }.sorted()
            if !gaps.isEmpty { result.append("Vertical text gap ≈\(Int(gaps[gaps.count / 2].rounded())) pt") }
            return result
        }

        mutating func append(_ image: CGImage, time: Double) throws {
            guard time.isFinite else { throw Problem.image }
            if start == nil { start = time }
            let t = time - (start ?? time)
            guard t.isFinite, t > (offsets.last ?? -1), frames.count < 13 else { throw Problem.image }
            let pixels = try Self.grid(image)
            if let previous = grids.last {
                var count = 0, x = 0, y = 0
                for i in stride(from: 0, to: pixels.count, by: 4) {
                    if (i...i + 2).contains(where: { abs(Int(pixels[$0]) - Int(previous[$0])) > 24 }) {
                        count += 1
                        x += (i / 4) % 64
                        y += i / 256
                    }
                }
                if count > peak { peak = count; peakTime = t }
                if count >= 4 {
                    let center = CGPoint(x: CGFloat(x) / CGFloat(count), y: CGFloat(y) / CGFloat(count))
                    if firstCenter == nil { firstCenter = center }
                    lastCenter = center
                }
            } else {
                details.append(palette(pixels))
            }
            frames.append(try jpeg(image))
            grids.append(pixels)
            offsets.append(t)
        }

        // Estimate translation only for a distinct object moving against a
        // stable background. A peak in pixel changes alone can just be a fade.
        // Report a sampled excursion, never an inferred spring or easing curve.
        private func excursion() -> String? {
            guard grids.count >= 6, let first = grids.first else { return nil }
            let moving = stride(from: 0, to: first.count, by: 4).filter { i in
                grids.dropFirst().contains { grid in
                    (i...i + 2).contains { abs(Int(grid[$0]) - Int(first[$0])) > 32 }
                }
            }
            guard (32...2800).contains(moving.count) else { return nil }
            func color(_ grid: [UInt8], _ i: Int) -> Int {
                (Int(grid[i] >> 4) << 8) | (Int(grid[i + 1] >> 4) << 4) | Int(grid[i + 2] >> 4)
            }
            var counts = [Int: Int]()
            for grid in grids {
                for i in moving { counts[color(grid, i), default: 0] += 1 }
            }
            guard let background = counts.max(by: { $0.value < $1.value }),
                  background.value * 2 > moving.count * grids.count else { return nil }
            var path = [CGPoint](), initialArea = 0
            for grid in grids {
                var area = 0, x = 0, y = 0
                for i in moving where color(grid, i) != background.key {
                    let px = (i / 4) % 64, py = i / 256
                    guard px > 0, py > 0, px < 63, py < 63 else { return nil }
                    x += px; y += py; area += 1
                }
                if path.isEmpty { initialArea = area }
                guard area >= 16, abs(area - initialArea) * 5 <= initialArea else { return nil }
                path.append(CGPoint(x: CGFloat(x) / CGFloat(area), y: CGFloat(y) / CGFloat(area)))
            }
            guard let a = path.first, let b = path.last, let duration = offsets.last else { return nil }
            let dx = b.x - a.x, dy = b.y - a.y, distance = hypot(dx, dy)
            guard distance >= 8, path.suffix(3).allSatisfy({ hypot($0.x - b.x, $0.y - b.y) <= 1 }),
                  duration - offsets[offsets.count - 3] >= 0.18 else { return nil }
            let progress = path.map { (($0.x - a.x) * dx + ($0.y - a.y) * dy) / distance }
            guard path.allSatisfy({ abs(($0.x - a.x) * dy - ($0.y - a.y) * dx) <= distance * 1.5 }),
                  let top = progress.max(), let index = progress.firstIndex(of: top),
                  top >= distance + 2, top <= distance * 1.6,
                  progress.prefix(index).contains(where: { $0 > 1 && $0 < distance - 1 }),
                  progress.dropFirst(index + 1).contains(where: { $0 > distance + 0.5 && $0 < top - 0.5 })
            else { return nil }
            let points = hypot(dx * size.width, dy * size.height) / 64
            return String(format: "Motion overshoots by ≈%.0f pt at %.2f s, then settles", points * (top - distance) / distance, offsets[index])
        }

        func finish() throws -> VisualClip {
            guard frames.count >= 2, let duration = offsets.last, duration >= 0.5, duration <= 2.5,
                let data = frames.last, let source = CGImageSourceCreateWithData(data as CFData, nil),
                let last = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { throw Problem.image }
            var summary = [String(format: "%.2f s · %.0f × %.0f pt", duration, size.width, size.height)] + details
            if peak >= 4 {
                summary.append(String(format: "Peak change %.1f%% at %.2f s", Double(peak) * 100 / 4096, peakTime))
                if let motion = excursion() { summary.append(motion) }
                if let a = firstCenter, let b = lastCenter {
                    let dx = (b.x - a.x) * size.width / 64, dy = (b.y - a.y) * size.height / 64
                    if max(abs(dx), abs(dy)) >= 4 {
                        let direction = abs(dx) > abs(dy) ? (dx > 0 ? "right" : "left") : (dy > 0 ? "down" : "up")
                        summary.append("Change center moved \(direction) ≈\(Int(max(abs(dx),abs(dy)).rounded())) pt")
                    }
                }
            } else {
                summary.append("No significant movement sampled")
            }
            summary += textMetrics(last)
            return VisualClip(frames: frames, offsets: offsets, summary: summary.joined(separator: " · "))
        }
    }
}
