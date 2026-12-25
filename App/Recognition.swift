import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

enum Recognition {
    struct Line: Codable, Equatable, Sendable {
        var text: String
        var box: CGRect  // points, origin at the top left of the read region
    }

    // One cropped browser document (already JPEG) or the bottom of the
    // focused terminal pane. Never write these buffers to disk.
    enum Options: Codable {
        case document
        case terminal(size: CGSize, factor: Double)
        var valid: Bool {
            switch self {
            case .document: return true
            case let .terminal(size, factor):
                return (1...8192).contains(size.width) && (1...340).contains(size.height)
                    && [1, 0.85, 1.75, 2.5].contains(factor)
            }
        }
    }

    static let maxBytes = 8192 * 340 * 4
    private static let layout = CGImageAlphaInfo.premultipliedLast.rawValue

    static func pixels(_ image: CGImage) -> Data? {
        let w = image.width, h = image.height
        guard (1...340).contains(h), (1...8192).contains(w) else { return nil }
        var bytes = Data(count: w * h * 4)
        let drawn = bytes.withUnsafeMutableBytes { region -> Bool in
            guard let context = CGContext(data: region.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: layout) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? bytes : nil
    }

    static func decode(_ data: Data, _ options: Options) -> [Line] {
        guard options.valid, (1...maxBytes).contains(data.count) else { return [] }
        switch options {
        case .document:
            guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetType(src) == UTType.jpeg.identifier as CFString,
                let info = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
                w > 0, h > 0, w <= 6_000_000 / h,
                let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return [] }
            // Wider than what is kept (Shots.sharpWidth): already as large as it gets.
            return recognise(w > 1600 ? image : resample(image, factor: 1.5), size: CGSize(width: w, height: h), level: .fast)
        case let .terminal(size, factor):
            let w = Int(size.width), h = Int(size.height)
            guard data.count == w * h * 4, let provider = CGDataProvider(data: data as CFData),
                let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: layout),
                                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            else { return [] }
            return recognise(resample(image, factor: factor), size: size)
        }
    }

    static func resample(_ image: CGImage, factor: Double) -> CGImage {
        guard factor != 1 else { return image }
        let w = Int(Double(image.width) * factor), h = Int(Double(image.height) * factor)
        guard w > 0, h > 0, w <= 6_000_000 / h,
            let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage() ?? image
    }

    // Accurate recognition: 40-70 ms for a 1x read on Apple silicon (14 Dec). Fast reads
    // "animation" as "anifflation", which no prompt check can trust.
    static func recognise(_ image: CGImage, size: CGSize, level: VNRequestTextRecognitionLevel = .accurate) -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { o in
            guard let text = o.topCandidates(1).first?.string else { return nil }
            let b = o.boundingBox
            return Line(text: text, box: CGRect(x: b.minX * size.width, y: (1 - b.maxY) * size.height, width: b.width * size.width, height: b.height * size.height))
        }
    }
}
