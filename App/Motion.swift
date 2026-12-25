import SwiftUI
import AppKit

enum Motion {
    static func arrive(_ time: Double = 0.16) -> Animation { .timingCurve(0.16, 1, 0.3, 1, duration: time) }
    static func exit(_ time: Double = 0.2) -> Animation { .timingCurve(0.4, 0, 1, 1, duration: time) }
    static let spring = Animation.spring(response: 0.34, dampingFraction: 0.86, blendDuration: 0)
    static let soft = Animation.spring(response: 0.50, dampingFraction: 0.85, blendDuration: 0)
    static let leading = Animation.spring(response: 0.26, dampingFraction: 0.8, blendDuration: 0)
    static let trailing = Animation.spring(response: 0.44, dampingFraction: 0.86, blendDuration: 0).delay(0.09)
}

@MainActor enum PressRing {
    static func install() -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            guard let window = event.window, let view = window.contentView,
                !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                let layer = view.layer
            else { return event }
            let point = view.convert(event.locationInWindow, from: nil)
            guard view.bounds.contains(point) else { return event }
            let ring = CAShapeLayer()
            ring.bounds = CGRect(x: 0, y: 0, width: 56, height: 56)
            ring.path = CGPath(ellipseIn: ring.bounds, transform: nil)
            ring.position = point
            ring.strokeColor = NSColor(srgbRed: 0.52, green: 0.52, blue: 0.55, alpha: 1).cgColor
            ring.fillColor = nil; ring.lineWidth = 1.5; ring.opacity = 0
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.25; scale.toValue = 1
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.7; fade.toValue = 0
            CATransaction.begin()
            CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
            layer.addSublayer(ring)
            for effect in [scale, fade] {
                effect.duration = 0.4
                effect.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.30, 1)
                ring.add(effect, forKey: effect.keyPath)
            }
            CATransaction.commit()
            return event
        }
    }
}

struct LiquidPick: View {
    let box: CGRect
    var vertical = false
    @State private var a: CGFloat
    @State private var b: CGFloat
    @Environment(\.accessibilityReduceMotion) var reduce

    init(box: CGRect, vertical: Bool = false) {
        self.box = box; self.vertical = vertical
        _a = State(initialValue: vertical ? box.minY : box.minX)
        _b = State(initialValue: vertical ? box.maxY : box.maxX)
    }
    var body: some View {
        RaisedFace(surface: .pale)
            .frame(width: vertical ? box.width : max(1, b - a), height: vertical ? max(1, b - a) : box.height)
            .offset(x: vertical ? box.minX : a, y: vertical ? a : box.minY)
            .onChange(of: box) { old, now in
                let forward = vertical ? now.midY > old.midY : now.midX > old.midX
                withAnimation(reduce ? nil : forward ? Motion.trailing : Motion.leading) { a = vertical ? now.minY : now.minX }
                withAnimation(reduce ? nil : forward ? Motion.leading : Motion.trailing) { b = vertical ? now.maxY : now.maxX }
            }.allowsHitTesting(false)
    }
}

struct RaisedFace: View {
    var surface: AthrenButton.Surface
    var depth: Double = 0
    var hover: Double = 0
    @Environment(\.colorScheme) var scheme
    var body: some View {
        let solid = surface == .solid
        let lifted = 1 - depth
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        if surface == .clear {
            shape.fill(Color.hover.opacity(hover))
        } else {
            shape.fill(solid ? Color.keyFace : Color.paper)
                .overlay(shape.fill(Color.ink.opacity(solid ? 0 : hover * 0.02)))
                .overlay(
                    shape.fill(
                        LinearGradient(
                            colors: [
                                .white.opacity((solid ? 0.042 : scheme == .dark ? 0.04 : 0) * lifted), .clear, .black.opacity(depth * 0.055),
                            ], startPoint: .top, endPoint: .bottom))
                )
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(colors: [.white.opacity(solid ? 0.12 : 0.06), .clear, .clear], startPoint: .top, endPoint: .bottom),
                        lineWidth: 1)
                )
                .overlay(shape.strokeBorder(.black.opacity(solid ? 0.18 : 0.065), lineWidth: 0.8))
                .compositingGroup()
                .shadow(color: .black.opacity(0.08 * lifted), radius: 0.5, y: 0.8 * lifted)
                .shadow(color: .black.opacity(0.04 * lifted), radius: 1.6, y: 1.5 * lifted)
                .shadow(color: .black.opacity((0.018 + hover * 0.02) * lifted), radius: 4.5, y: 4.5 * lifted)
        }
    }
}

struct SurfaceCard: ViewModifier {
    var active = false
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        content.background {
            shape.fill(Color.paper)
                .shadow(color: .black.opacity(0.04), radius: 1.5, y: 1)
                .shadow(color: .black.opacity(0.045), radius: 6, y: 4)
                .shadow(color: .black.opacity(active ? 0.055 : 0.02), radius: 14, y: 12)
        }
    }
}

struct TapStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) var reduce
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduce ? 0.97 : 1)
            .animation(reduce ? nil : Motion.arrive(configuration.isPressed ? 0.09 : 0.16), value: configuration.isPressed)
    }
}

// Athren's list entrance runs once per mounted page. Rows created by scrolling start settled.
struct Arrive: ViewModifier {
    var delay = 0.0
    var x: CGFloat = 0
    var y: CGFloat = 10
    @Environment(\.accessibilityReduceMotion) var reduce
    @State private var entered = false

    func body(content: Content) -> some View {
        let placed = entered || reduce
        content.opacity(placed ? 1 : 0).offset(x: placed ? 0 : x, y: placed ? 0 : y)
            .onAppear { withAnimation(Motion.soft.delay(delay)) { entered = true } }
    }
}

struct RowArrival: ViewModifier {
    let index: Int
    let visible: Bool
    @Environment(\.accessibilityReduceMotion) var reduce
    func body(content: Content) -> some View {
        if index < 9 && !reduce {
            let delay = 0.07 + 0.045 * Double(index)
            content
                .mask(alignment: .leading) {
                    Rectangle().scaleEffect(x: visible ? 1 : 0, anchor: .leading)
                }
                .offset(x: visible ? 0 : -8)
                .animation(Motion.arrive(0.4).delay(delay), value: visible)
                .opacity(visible ? 1 : 0)
                .animation(.easeOut(duration: 0.16).delay(delay), value: visible)
        } else {
            content
        }
    }
}
