import CoreGraphics
import Foundation

@main enum VisualProofTests {
    static func sample(_ nonce: UInt32, scale: Int = 1) -> CGImage {
        let w = 790 / scale, h = 510 / scale
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(gray: 0.9, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        for index in 0..<48 {
            let one = (nonce & (1 << (index / 2)) != 0) != (index % 2 == 1)
            ctx.setFillColor(red: one ? 0.9 : 0.1, green: one ? 0.1 : 0.9, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: (40 + 10 * index) / scale, y: 14 / scale, width: 10 / scale, height: 24 / scale))
        }
        return ctx.makeImage()!
    }
    static func main() {
        let proof = VisualProof(), post = sample(proof.source), ops = sample(proof.target)
        let order = ["post", "ops"]
        precondition(proof.ordered([post, ops], roles: order))
        precondition(proof.ordered([ops, post], roles: order.reversed()))
        let bad = [[ops, post], [post, post], [post, sample(proof.target, scale: 2)],
                   [post, sample(proof.target ^ 1)], [post]]
        for pair in bad { precondition(!proof.ordered(pair, roles: order)) }
        precondition(!proof.ordered([post, post], roles: ["post", "post"]))
        print("Image proof passed two orders and rejected swap, duplicate, shrink, stale, omission and duplicate role.")
    }
}
