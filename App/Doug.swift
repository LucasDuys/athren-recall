import SwiftUI

// Doug, Athren's mascot, drawn from the outlines in DougPoses.swift. A gaze row turns his head through
// poses rendered at fixed yaws; surprised and happy are the two reactions.
struct DougPose {
    let hull: Path
    let body: [Path]
    let face: [Path]

    // The gaze row, left to right, and the yaw each pose was rendered at.
    static let row = ["gl0", "gl1", "gl2", "gl3", "g0", "g1", "g2", "g3", "g4"]
    static let rowYaw: [Double] = [-24, -18, -12, -5, -2, 5, 12, 18, 24]
    static let all: [String: DougPose] = DougPoses.raw.mapValues { DougPose(hull: path($0.hull), body: $0.body.map(path), face: $0.face.map(path)) }

    static func gaze(_ yaw: Double) -> String {
        row[rowYaw.indices.min { abs(rowYaw[$0] - yaw) < abs(rowYaw[$1] - yaw) }!]
    }
    // Where he looks, as a head yaw: toward a point, through a short perspective so a prompt below him is a clear turn.
    static func yaw(from doug: CGPoint, to point: CGPoint) -> Double {
        max(-24, min(24, atan2(point.x - doug.x, hypot(380, (point.y - doug.y) * 0.5)) * 180 / .pi))
    }

    // The path data uses M, L, C and Z with absolute coordinates only.
    static func path(_ d: String) -> Path {
        var path = Path(), numbers = [CGFloat](), command: Character = "M"
        func flush() {
            var i = 0
            func point() -> CGPoint { defer { i += 2 }; return CGPoint(x: numbers[i], y: numbers[i + 1]) }
            switch command {
            case "M": while i + 1 < numbers.count { i == 0 ? path.move(to: point()) : path.addLine(to: point()) }
            case "L": while i + 1 < numbers.count { path.addLine(to: point()) }
            case "C": while i + 5 < numbers.count { let a = point(), b = point(); path.addCurve(to: point(), control1: a, control2: b) }
            default: break
            }
            numbers.removeAll(keepingCapacity: true)
        }
        var token = ""
        func number() { if let v = Double(token) { numbers.append(CGFloat(v)) }; token = "" }
        for c in d {
            if c.isLetter {
                number(); flush(); command = c
                if c == "Z" || c == "z" { path.closeSubpath() }
            } else if c == " " || c == "," {
                number()
            } else if c == "-" && !token.isEmpty {
                number(); token = "-"
            } else {
                token.append(c)
            }
        }
        number(); flush()
        return path
    }
}

// One Doug: `size` is his whole 300-unit box in points. `dark` mixes the light-ground colours (0) into the
// island's (1). `yaw` and `eyes` (1 open, near 0 shut) animate; the pose follows the yaw.
struct DougFigure: View, Animatable {
    enum Mood { case gaze, surprised, happy }
    var mood = Mood.gaze
    var yaw = 0.0
    var eyes = 1.0
    var dark = 1.0

    var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { AnimatablePair(yaw, AnimatablePair(eyes, dark)) }
        set { yaw = newValue.first; eyes = newValue.second.first; dark = newValue.second.second }
    }

    static func mix(_ a: Int, _ b: Int, _ t: Double) -> Color {
        func c(_ x: Int, _ s: Int) -> Double { Double(x >> s & 255) / 255 }
        func m(_ s: Int) -> Double { c(a, s) + (c(b, s) - c(a, s)) * max(0, min(1, t)) }
        return Color(.sRGB, red: m(16), green: m(8), blue: m(0))
    }

    var body: some View {
        let name = mood == .surprised ? "surprised" : mood == .happy ? "happy" : DougPose.gaze(yaw)
        let pose = DougPose.all[name] ?? DougPose.all["g0"]!
        let bodyColor = Self.mix(0x2F5D7E, 0x79B8D8, dark), faceColor = Self.mix(0xF7F4EE, 0x121314, dark)
        let squash = mood == .gaze ? max(0.08, eyes) : 1
        Canvas { ctx, size in
            ctx.translateBy(x: size.width / 2, y: size.height / 2)
            ctx.scaleBy(x: size.width / 300, y: size.height / 300)
            // The happy pose's fourth body path is the open mouth: in the face colour it reads as a grin, not a shout.
            for (i, p) in pose.body.enumerated() { ctx.fill(p, with: .color(i == 3 ? faceColor : bodyColor)) }
            ctx.clip(to: pose.hull)
            for (i, p) in pose.face.enumerated() {
                guard i < 2, squash < 1 else { ctx.fill(p, with: .color(faceColor)); continue }
                // A blink squashes each eye toward its own middle.
                let c = CGPoint(x: p.boundingRect.midX, y: p.boundingRect.midY)
                let t = CGAffineTransform(translationX: 0, y: c.y).scaledBy(x: 1, y: squash).translatedBy(x: 0, y: -c.y)
                ctx.fill(p.applying(t), with: .color(faceColor))
            }
        }
        .accessibilityHidden(true)
    }
}

// Doug with his own blink every few seconds, and a soft pop when he turns happy.
struct DougView: View {
    var mood = DougFigure.Mood.gaze
    var yaw = 0.0
    var dark = true
    var still = false
    @State private var eyes = 1.0
    @State private var pop = 1.0
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        DougFigure(mood: mood, yaw: yaw, eyes: eyes, dark: dark ? 1 : 0)
            .animation(reduce ? nil : .spring(duration: 0.3, bounce: 0), value: yaw)
            .animation(reduce ? nil : .easeInOut(duration: 0.32), value: dark)
            .scaleEffect(pop)
            .onChange(of: mood) { _, mood in
                guard mood == .happy, !reduce, !still else { return }
                withAnimation(.spring(duration: 0.1, bounce: 0)) { pop = 1.12 } completion: {
                    withAnimation(.spring(duration: 0.38, bounce: 0.3)) { pop = 1 }
                }
            }
            .task(id: still || reduce) {
                guard !still, !reduce else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(.random(in: 2.6...5.8))) } catch { return }
                    withAnimation(.easeIn(duration: 0.07)) { eyes = 0.08 }
                    do { try await Task.sleep(for: .milliseconds(70)) } catch { return }
                    withAnimation(.easeOut(duration: 0.08)) { eyes = 1 }
                }
            }
    }
}
