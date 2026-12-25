import CoreGraphics
import Foundation
import ImageIO

// A fresh visual nonce per visit. Nothing in the URL, document text or accessible
// title reveals it. Complementary cyan/magenta pairs survive browser and CLI JPEGs.
struct VisualProof {
    let source = UInt32.random(in: 0...0x7f_ffff)
    let target = UInt32.random(in: 0x80_0000...0xff_ffff)
    static let bits = 24
    static let cells = bits * 2

    func stage(_ root: URL) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: root, to: directory)
        // slow.html carries the ops marker so a loaded frame decodes as "ops".
        for (page, value) in [("post", source), ("ops", target), ("slow", target)] {
            let path = directory.appendingPathComponent(page + ".html")
            var html = try String(contentsOf: path, encoding: .utf8)
            html += #"<div aria-hidden="true" style="position:fixed;bottom:14px;left:40px;display:flex;z-index:10000;pointer-events:none">"#
            for i in 0..<Self.bits {
                for invert in [false, true] {
                    let color = ((value & (1 << i) != 0) != invert) ? "#fc02fb" : "#01fafc"
                    html += "<div style='width:10px;height:24px;background:" + color + "'></div>"
                }
            }
            try (html + "</div>").write(to: path, atomically: true, encoding: .utf8)
        }
        return directory
    }

    static func decode(_ image: CGImage) -> UInt32? {
        let w = image.width, h = image.height
        guard (600...4096).contains(w), (400...4096).contains(h),
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        for y in stride(from: h - 4, to: h * 2 / 3, by: -3) {
            func bit(_ x: Int) -> Bool? {
                let p = (y * w + x) * 4
                guard data[p + 2] > 170 else { return nil }
                let diff = Int(data[p]) - Int(data[p + 1])
                return abs(diff) > 125 ? diff > 0 : nil
            }
            guard let start = (0..<w).first(where: { bit($0) != nil }),
                  let end = (0..<w).reversed().first(where: { bit($0) != nil }), end - start >= cells * 5 else { continue }
            func cell(_ i: Int) -> Bool? { bit(start + (2 * i + 1) * (end - start + 1) / (cells * 2)) }
            var value: UInt32 = 0, valid = true
            for i in 0..<bits {
                guard let first = cell(i * 2), cell(i * 2 + 1) == !first else { valid = false; break }
                if first { value |= 1 << i }
            }
            if valid { return value }
        }
        return nil
    }

    func label(_ image: CGImage) -> String {
        switch Self.decode(image) {
        case source: "post"
        case target: "ops"
        default: "unrecognised"
        }
    }

    func ordered(_ images: [CGImage], roles: [String]) -> Bool {
        roles.sorted() == ["ops", "post"] && images.count == 2 && images.map(label) == roles
    }
}
