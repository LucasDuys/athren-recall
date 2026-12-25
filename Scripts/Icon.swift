import AppKit
import SwiftUI

@main @MainActor enum Icon {
    static func main() throws {
        _ = NSApplication.shared
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for size in [16, 32, 128, 256, 512] {
            for factor in [1, 2] {
                let edge = size * factor
                let base = RoundedRectangle(cornerRadius: 184, style: .continuous)
                let tile = ZStack {
                    base.fill(
                        LinearGradient(colors: [.white, Color(0xF5F2EC), Color(0xDAD7D0)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                    .overlay(base.strokeBorder(.white.opacity(0.75), lineWidth: 6))
                    .overlay(base.inset(by: 8).strokeBorder(Color(0x758BA2).opacity(0.18), lineWidth: 2))
                    .shadow(color: Color.black.opacity(0.24), radius: 21, y: 16)
                    .frame(width: 834, height: 834)
                    AthrenMark().environment(\.colorScheme, .light).frame(width: 695, height: 695).offset(x: -23, y: -37)
                        .shadow(color: Color(0x201A1A).opacity(0.14), radius: 8, y: 12)
                }.frame(width: 1024, height: 1024)
                let renderer = ImageRenderer(content: tile)
                renderer.scale = CGFloat(edge) / 1024
                guard let image = renderer.cgImage,
                    let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                else {
                    throw Failure("Couldn’t render the app icon.")
                }
                let name = "icon_\(size)x\(size)" + (factor == 2 ? "@2x" : "") + ".png"
                try png.write(to: output.appendingPathComponent(name))
            }
        }
    }
}
