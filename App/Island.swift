import AppKit
import SwiftUI

// Doug's island: Doug lives in the MacBook notch as a black wing he peeks out of, and
// everything Recall shows grows out of the notch as one black shape around him. Without a notch he hangs under the
// menu bar at top centre. Thrown to a side edge or the bottom, the island is a free black panel growing inward from
// him. Coordinates here are screen points with the origin at the screen's top left.

enum IslandHome: Equatable {
    case notch
    // How far along the edge, 0 to 1: top to bottom on the sides, left to right on the bottom.
    case left(CGFloat), right(CGFloat), bottom(CGFloat)

    static let key = "RecallIslandHome", alongKey = "RecallIslandAlong"
    var name: String {
        switch self {
        case .notch: "notch"
        case .left: "left"
        case .right: "right"
        case .bottom: "bottom"
        }
    }
    var along: CGFloat {
        switch self {
        case .notch: 0.5
        case .left(let a), .right(let a), .bottom(let a): a
        }
    }
    init(name: String, along: CGFloat = 0.5) {
        let a = min(1, max(0, along))
        switch name {
        case "left": self = .left(a)
        case "right": self = .right(a)
        case "bottom": self = .bottom(a)
        default: self = .notch
        }
    }
    static var saved: IslandHome {
        let d = UserDefaults.standard
        return IslandHome(name: d.string(forKey: key) ?? "notch", along: d.object(forKey: alongKey) as? CGFloat ?? 0.5)
    }
    func save() {
        UserDefaults.standard.set(name, forKey: Self.key)
        UserDefaults.standard.set(Double(along), forKey: Self.alongKey)
    }
}

// One screen as the island sees it.
struct IslandScreen: Equatable {
    var size: CGSize
    // Below the menu bar and clear of the macOS Dock.
    var visible: CGRect
    var notch: CGRect?

    init(size: CGSize, visible: CGRect, notch: CGRect? = nil) {
        self.size = size; self.visible = visible; self.notch = notch
    }
    init(_ screen: NSScreen) {
        let f = screen.frame, v = screen.visibleFrame
        self.init(size: f.size, visible: CGRect(x: v.minX - f.minX, y: f.maxY - v.maxY, width: v.width, height: v.height))
        // The camera housing: what the two auxiliary areas beside it leave of the top edge.
        if let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea, f.width - l.width - r.width > 1 {
            notch = CGRect(x: l.width, y: 0, width: f.width - l.width - r.width, height: max(l.height, r.height, screen.safeAreaInsets.top))
        }
    }
    // What the island hangs from: the notch, else a gap of no width at top centre on the menu bar's lower edge.
    var gap: CGRect { notch ?? CGRect(x: size.width / 2, y: visible.minY, width: 0, height: 0) }
}

enum IslandMode: Equatable { case rest, cue, working, ready, hover, choice, added, card, drafting, settings }

// What one state holds, in its own box: Doug, the rings, a row of words or keys beside him, the keys or button at
// the end of the ring row, and a body below (the hover card, settings).
struct IslandPlan: Equatable {
    var size = CGSize.zero
    var doug = CGPoint.zero
    var rings = [CGPoint]()
    var row: CGRect?
    var end: CGRect?
    var body: CGRect?

    mutating func shift(_ dx: CGFloat) {
        doug.x += dx
        rings = rings.map { CGPoint(x: $0.x + dx, y: $0.y) }
        row = row?.offsetBy(dx: dx, dy: 0); end = end?.offsetBy(dx: dx, dy: 0); body = body?.offsetBy(dx: dx, dy: 0)
    }
    // On the right edge the island grows leftwards: Doug stays at the edge.
    func mirrored() -> IslandPlan {
        let w = size.width
        func flip(_ r: CGRect?) -> CGRect? { r.map { CGRect(x: w - $0.maxX, y: $0.minY, width: $0.width, height: $0.height) } }
        return IslandPlan(size: size, doug: CGPoint(x: w - doug.x, y: doug.y), rings: rings.map { CGPoint(x: w - $0.x, y: $0.y) },
                          row: flip(row), end: flip(end), body: flip(body))
    }
    // Low on the screen it grows upwards: Doug and the rings stay under the pointer, the card opens above them.
    func raised() -> IslandPlan {
        let h = size.height
        func flip(_ r: CGRect?) -> CGRect? { r.map { CGRect(x: $0.minX, y: h - $0.maxY, width: $0.width, height: $0.height) } }
        return IslandPlan(size: size, doug: CGPoint(x: doug.x, y: h - doug.y), rings: rings.map { CGPoint(x: $0.x, y: h - $0.y) },
                          row: flip(row), end: flip(end), body: flip(body))
    }
}

struct IslandLayout: Equatable {
    var mode = IslandMode.rest
    // The black shape: hanging from the top edge (notch, menu bar) or a free panel; `shown` false while folded into Doug.
    var shape = CGRect.zero
    var radius: CGFloat = 10
    var attached = true
    var shown = true
    var mirrored = false
    var raised = false
    // Where the plan's box sits, and the plan.
    var origin = CGPoint.zero
    var plan = IslandPlan()
    // The rings' centres on the screen (in Added: where they were, before they flew).
    var rings = [CGPoint]()
    var doug = CGPoint.zero
    var dougSize: CGFloat = 30
    var dark = true
    var floating = false

    // Everything the window must cover for this state, with room for Doug's shadow.
    var extent: CGRect {
        var r = shown ? shape.insetBy(dx: -8, dy: -2) : .null
        r = r.union(CGRect(x: doug.x - dougSize / 2 - 24, y: doug.y - dougSize / 2 - 24, width: dougSize + 48, height: dougSize + 56))
        for p in rings { r = r.union(CGRect(x: p.x - 30, y: p.y - 30, width: 60, height: 60)) }
        return r
    }
}

enum Island {
    static let dougSize: CGFloat = 46, ringSize: CGFloat = 38, choiceRow: CGFloat = 40
    // At rest beside the notch: all of him, ear to ear (his drawing reaches 0.47 of his size to the left).
    static let peekSize: CGFloat = 28

    static func mode(_ s: DockState, hovered: Bool) -> IslandMode {
        if s.settings != nil { return .settings }
        guard s.open else { return .rest }
        if s.phase == "drafting" { return .drafting }
        if s.phase == "cue" { return .cue }
        if s.phase == "working" { return .working }
        if s.card?.done == true { return .added }
        if s.choice { return .choice }
        if !s.rings.isEmpty { return hovered ? .hover : .ready }
        return .card
    }

    // SwiftUI sets Inter about 4 % wider than NSFont measures it.
    static func measure(_ text: String, _ points: CGFloat, medium: Bool = false) -> CGFloat {
        let font = NSFont(name: medium ? "Inter-Regular_Medium" : "Inter-Regular", size: points) ?? .systemFont(ofSize: points)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width * 1.05)
    }
    static var keys: CGFloat { 2 * (measure("Tab", 12) + 14) + 4 }
    // The widest his words get: every message of ours fits, a long phrase of his ends in "…" and the island on the screen.
    static let longest: CGFloat = 500
    // A card's row: spinner or check, Tab Tab, its words, its button, its close.
    static func row(_ c: DockCard) -> CGFloat {
        var parts = [min(longest, measure(c.text, 14))]
        if c.working || c.done { parts.append(18) }
        if c.keys { parts.append(keys) }
        if !c.action.isEmpty { parts.append(measure(c.action, 14, medium: true) + 12) }
        if c.dismiss { parts.append(24) }
        return parts.reduce(0, +) + CGFloat(parts.count - 1) * 8
    }
    // The hover card's height for a given width: picture 16:10, title row, padding (RingCard).
    static func hoverCard(_ width: CGFloat) -> CGFloat { ceil(14 + (width - 28) / 1.6 + 10 + 20 + 14) }

    static func plan(_ mode: IslandMode, _ s: DockState) -> IslandPlan {
        var p = IslandPlan()
        func line(_ w: CGFloat, end: CGFloat = 20) {
            p.size = CGSize(width: 68 + w + end, height: 50)
            p.doug = CGPoint(x: 36, y: 25)
            p.row = CGRect(x: 68, y: 9, width: w, height: 32)
        }
        switch mode {
        case .rest:
            break
        case .cue, .working:
            line(min(longest, measure(s.words.isEmpty ? s.card?.text ?? "" : s.words, 14, medium: true)), end: 24)
        case .ready, .hover:
            // The offer's Tab Tab at the end of the rings; any other card (Review, Retry, Cancel) in full.
            let n = max(1, s.rings.count), card = s.card ?? DockCard()
            let end = card.keys ? keys : card.text.isEmpty && card.action.isEmpty ? 0 : row(card)
            let w = 92 + 48 * CGFloat(n - 1) + ringSize / 2 + 22 + end + 18
            p.size = CGSize(width: w, height: 60)
            p.doug = CGPoint(x: 36, y: 30)
            p.rings = (0..<s.rings.count).map { CGPoint(x: 92 + 48 * CGFloat($0), y: 30) }
            if end > 0 { p.end = CGRect(x: w - 18 - end, y: 14, width: end, height: 32) }
            if mode == .hover {
                let card = hoverCard(w - 4)
                p.body = CGRect(x: 2, y: 50, width: w - 4, height: card)
                p.size.height = 50 + card + 2
            }
        case .choice:
            let h = choiceRow * CGFloat(s.rings.count)
            p.size = CGSize(width: 520, height: h + 16)
            p.doug = CGPoint(x: 36, y: 8 + choiceRow / 2)
            p.body = CGRect(x: 66, y: 8, width: 520 - 66 - 12, height: h)
        case .added:
            // The check beside a happy Doug; Undo where the field can take it back.
            line(s.card.map { $0.action.isEmpty ? 24 : 18 + 8 + measure($0.action, 14, medium: true) + 12 } ?? 24)
        case .card:
            line(row(s.card ?? DockCard()))
        case .drafting:
            // A reply being written: the key he pressed, lit beside Doug thinking. It goes in by itself.
            line(28)
        case .settings:
            // Today is as tall as its rows (a header, one per app, the total), or its one line when not counted.
            var h: CGFloat = 372
            if s.settings?.tab == "today" {
                let rows = CGFloat((s.settings?.today?.count ?? -2) + 2)
                h = 70 + (rows > 0 ? rows * 27 + 30 : 20) + 14 + 42 + 20
            }
            p.size = CGSize(width: 420, height: h)
            p.doug = CGPoint(x: 46, y: 38)
            p.row = CGRect(x: 82, y: 24, width: 200, height: 28)
            p.body = CGRect(x: 22, y: 70, width: 376, height: h - 70 - 20)
        }
        return p
    }

    // Only Doug and the black shape take a click. The island's window is larger than what it draws (margins, Doug's
    // box, room for flights and the spring): a click anywhere else in it must reach the app below (19 Dec: cmux's
    // tabs under the resting wing).
    static func takesClick(_ L: IslandLayout, at p: CGPoint) -> Bool {
        let r = L.dougSize * 0.45
        if hypot(p.x - L.doug.x, p.y - L.doug.y) <= r { return true }
        return L.shown && IslandShape(rect: L.shape, radius: L.radius, attached: L.attached).path(in: .zero).contains(p)
    }

    // Where Doug rests on an edge, or (notch) the point a throw is measured against.
    static func point(_ home: IslandHome, on s: IslandScreen) -> CGPoint {
        let v = s.visible
        let y = min(max(v.minY + home.along * v.height, v.minY + 64), v.maxY - 70)
        switch home {
        case .notch: return CGPoint(x: s.gap.midX, y: s.gap.maxY + 8)
        case .left: return CGPoint(x: v.minX + 46, y: y)
        case .right: return CGPoint(x: v.maxX - 46, y: y)
        case .bottom: return CGPoint(x: min(max(v.minX + home.along * v.width, v.minX + 96), v.maxX - 96), y: v.maxY - 54)
        }
    }

    // Thrown, not dropped: where he would coast to decides his home. The notch pulls a little harder than the edges.
    static func home(releasedAt p: CGPoint, velocity: CGSize, on s: IslandScreen) -> IslandHome {
        let vx = min(4000, max(-4000, velocity.width)), vy = min(4000, max(-4000, velocity.height))
        let q = CGPoint(x: p.x + vx * 0.14, y: p.y + vy * 0.14), v = s.visible
        let down = (q.y - v.minY) / max(1, v.height), across = (q.x - v.minX) / max(1, v.width)
        let homes: [(IslandHome, CGFloat)] = [
            (.notch, 0.7), (IslandHome(name: "left", along: down), 1), (IslandHome(name: "right", along: down), 1),
            (IslandHome(name: "bottom", along: across), 1),
        ]
        func cost(_ h: (IslandHome, CGFloat)) -> CGFloat { let c = point(h.0, on: s); return hypot(c.x - q.x, c.y - q.y) * h.1 }
        return homes.min { cost($0) < cost($1) }!.0
    }

    // `avoid`: the prompt field (screen-local). An island off the notch that would cover it opens at the notch instead,
    // as the edge dock used to open on the opposite edge.
    static func layout(_ s: DockState, hovered: Bool, home: IslandHome, on screen: IslandScreen, held: Bool = false,
                       avoid: CGRect? = nil) -> IslandLayout {
        let mode = held ? .rest : mode(s, hovered: hovered)
        if let avoid, home != .notch, ![.rest, .settings].contains(mode),
           layout(s, hovered: hovered, home: home, on: screen).shape.intersects(avoid) {
            return layout(s, hovered: hovered, home: .notch, on: screen)
        }
        let gap = screen.gap
        var L = IslandLayout(mode: mode)
        if mode == .rest {
            if held {
                // While he is carried the island folds back into the notch.
                L.shape = gap; L.radius = 9
                L.doug = point(home, on: screen); L.dougSize = 66; L.dark = false; L.floating = true
            } else if home == .notch, screen.notch != nil {
                // A small wing on the notch's right; he leans out of it, all of him in view (the notch hides what is under it).
                L.shape = CGRect(x: gap.minX, y: gap.minY, width: gap.width + 32, height: gap.height)
                L.doug = CGPoint(x: gap.maxX + 15, y: gap.midY); L.dougSize = peekSize
            } else if home == .notch {
                L.shape = CGRect(x: gap.midX - 24, y: gap.minY, width: 48, height: 34); L.radius = 12
                L.doug = CGPoint(x: gap.midX, y: gap.minY + 17)
            } else {
                let p = point(home, on: screen)
                L.shape = CGRect(x: p.x - 20, y: p.y - 20, width: 40, height: 40); L.radius = 20
                L.attached = false; L.shown = false
                L.doug = p; L.dougSize = 60; L.dark = false; L.floating = true
            }
            return L
        }
        var plan = plan(mode, s)
        if home == .notch {
            // Never narrower than the notch it hangs from; what it holds stays in the middle.
            let extra = max(0, gap.width + 24 - plan.size.width)
            plan.size.width += extra
            plan.shift(extra / 2)
            let x0 = (gap.midX - plan.size.width / 2).rounded()
            L.shape = CGRect(x: x0, y: gap.minY, width: plan.size.width, height: gap.height + plan.size.height)
            L.radius = 26
            L.origin = CGPoint(x: x0, y: gap.maxY)
        } else {
            if case .right = home { plan = plan.mirrored(); L.mirrored = true }
            let p = point(home, on: screen), v = screen.visible.insetBy(dx: 12, dy: 12)
            if mode != .settings, p.y - plan.doug.y + plan.size.height > v.maxY { plan = plan.raised(); L.raised = true }
            let x = min(max(p.x - plan.doug.x, v.minX), v.maxX - plan.size.width)
            let y = min(max(p.y - plan.doug.y, v.minY), v.maxY - plan.size.height)
            L.shape = CGRect(x: x, y: y, width: plan.size.width, height: plan.size.height)
            L.radius = 24; L.attached = false
            L.origin = CGPoint(x: x, y: y)
        }
        L.plan = plan
        L.doug = CGPoint(x: L.origin.x + plan.doug.x, y: L.origin.y + plan.doug.y)
        L.dougSize = dougSize
        L.rings = plan.rings.map { CGPoint(x: L.origin.x + $0.x, y: L.origin.y + $0.y) }
        if mode == .added, !s.rings.isEmpty {
            // The references fly from where they were.
            var ready = s; ready.card?.done = false; ready.card?.keys = true
            L.rings = layout(ready, hovered: false, home: home, on: screen).rings
        }
        return L
    }
}

// The island: a black shape that hangs from the top edge with small inward curves where it meets it, or a free
// rounded panel. Its frame and corner animate, so content clipped to it never shows outside.
struct IslandShape: Shape {
    var rect: CGRect
    var radius: CGFloat
    var attached: Bool

    var animatableData: AnimatablePair<CGRect.AnimatableData, CGFloat> {
        get { AnimatablePair(rect.animatableData, radius) }
        set { rect.animatableData = newValue.first; radius = newValue.second }
    }

    func path(in _: CGRect) -> Path {
        guard rect.width > 0.5, rect.height > 0.5 else { return Path() }
        guard attached else {
            return Path(roundedRect: rect, cornerRadius: max(0, min(radius, rect.width / 2, rect.height / 2)), style: .continuous)
        }
        let k: CGFloat = 0.5523, top = rect.minY, bottom = rect.maxY, x0 = rect.minX, x1 = rect.maxX
        let f = min(6, rect.height / 2), r = max(0, min(radius, rect.height - f, rect.width / 2))
        var p = Path()
        p.move(to: CGPoint(x: x0 - f, y: top))
        p.addCurve(to: CGPoint(x: x0, y: top + f), control1: CGPoint(x: x0 - f + f * k, y: top), control2: CGPoint(x: x0, y: top + f - f * k))
        p.addLine(to: CGPoint(x: x0, y: bottom - r))
        p.addCurve(to: CGPoint(x: x0 + r, y: bottom), control1: CGPoint(x: x0, y: bottom - r + r * k), control2: CGPoint(x: x0 + r - r * k, y: bottom))
        p.addLine(to: CGPoint(x: x1 - r, y: bottom))
        p.addCurve(to: CGPoint(x: x1, y: bottom - r), control1: CGPoint(x: x1 - r + r * k, y: bottom), control2: CGPoint(x: x1, y: bottom - r + r * k))
        p.addLine(to: CGPoint(x: x1, y: top + f))
        p.addCurve(to: CGPoint(x: x1 + f, y: top), control1: CGPoint(x: x1, y: top + f - f * k), control2: CGPoint(x: x1 + f - f * k, y: top))
        p.closeSubpath()
        return p
    }
}

// The whole screen as one canvas (its window only covers the part in use). Takes the dock's state and actions,
// so the edge dock's cards (reply card, hover card) live here unchanged.
struct IslandView: View {
    let state: DockState
    let home: IslandHome
    let screen: IslandScreen
    @ObservedObject var hover: DockHover
    // The caret or field Doug looks at and the references fly into (screen-local).
    var gaze: CGPoint?
    // The prompt field (screen-local): an island off the notch that would cover it opens at the notch.
    var field: CGRect? = nil
    // A still frame for previews: every animation at its end.
    var still = false
    var act = DockActions()

    private struct Throw: Equatable { let from: CGPoint; let velocity: CGSize }
    @State private var held: CGPoint?
    // True while the drag gesture lives; it resets on its own when the gesture is cancelled without an end.
    @GestureState private var dragging = false
    @State private var grab = CGSize.zero
    @State private var thrown: Throw?
    @State private var dragSpeed: CGFloat = 0
    @State private var surprised = false
    @State private var landed = false
    @State private var reveal = 0.0
    // While Recall works he glances left and right, as if looking for it.
    @State private var glance: Double?
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var hoveredRing: DockRing? {
        guard let id = hover.id, state.settings == nil else { return nil }
        return state.rings.first { $0.id == id }
    }

    var body: some View {
        let L = Island.layout(state, hovered: hoveredRing != nil, home: home, on: screen, held: held != nil, avoid: field)
        let shape = IslandShape(rect: L.shape, radius: L.radius, attached: L.attached)
        let grow: Animation? = reduce ? nil : L.mode == .rest ? .spring(duration: 0.42, bounce: 0.06) : .spring(duration: 0.5, bounce: 0.12)
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                shape.fill(Color.black)
                    .opacity(L.shown ? 1 : 0)
                    .contentShape(shape)
                    // At rest a click anywhere on the wing is a click on Doug.
                    .onTapGesture { if L.mode == .rest { act.settings(true) } }
                content(L).clipShape(shape)
            }
            .animation(grow, value: L)

            rings(L)
            doug(L)
        }
        .frame(width: screen.size.width, height: screen.size.height, alignment: .topLeading)
        .coordinateSpace(.named(Self.space))
        .ignoresSafeArea()
        .foregroundStyle(Color.ink)
        .environment(\.colorScheme, .dark)
        .onChange(of: L.mode, initial: true) { old, mode in changed(from: old, to: mode, L) }
        .task(id: [.working, .drafting].contains(L.mode) && !still && !reduce) {
            glance = nil
            guard [.working, .drafting].contains(L.mode), !still, !reduce else { return }
            for i in 0... {
                do { try await Task.sleep(for: .milliseconds([300, 380, 380, 240][i % 4])) } catch { return }
                glance = i % 4 == 3 ? nil : [-20, 14, -20][i % 4]
            }
        }
        // A drag cancelled without an end (the window stopped taking the mouse): he lands where he was let go.
        .onChange(of: dragging) { _, live in
            guard !live, let at = held else { return }
            act.drop(at, .zero)
            held = nil
        }
        .onChange(of: hover.id) { old, id in
            guard id != nil, old == nil else { if id == nil { reveal = 0 }; return }
            if reduce || still { reveal = 1; return }
            withAnimation(.spring(duration: 0.22, bounce: 0).delay(0.14)) { reveal = 1 }
        }
    }
    static let space = "island"

    private func changed(from old: IslandMode, to mode: IslandMode, _ L: IslandLayout) {
        // He notices: a beat of surprise, then he drops and looks at the words he caught.
        if mode == .cue, old == .rest, !reduce {
            surprised = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { surprised = false }
        }
        if old == .added, mode != .added { landed = false }
        if mode == .added, old != .added || !landed {
            let flying = state.rings.filter(\.included).count
            landed = reduce || flying == 0 || gaze == nil
            if !landed {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.54 + 0.09 * Double(flying - 1)) { landed = true }
            }
        }
    }

    // MARK: Doug

    private func doug(_ L: IslandLayout) -> some View {
        let at = held ?? L.doug
        let mood: DougFigure.Mood = held != nil || surprised ? .surprised : L.mode == .added && (landed || still) ? .happy : .gaze
        let yaw = held != nil ? max(-24, min(24, dragSpeed * 0.03)) : look(L)
        let lean = held != nil ? max(-12, min(12, dragSpeed * 0.012)) : L.mode == .rest && L.attached && screen.notch != nil ? 7 : 0
        func axis(_ v: CGFloat, _ from: CGFloat, _ to: CGFloat) -> Animation? {
            guard !reduce, held == nil else { return nil }
            guard thrown != nil else { return .spring(duration: L.mode == .rest ? 0.46 : 0.5, bounce: 0.14) }
            // He keeps the throw's speed into the glide: the spring starts at it, relative to the distance left.
            let d = to - from
            return .interpolatingSpring(duration: 0.55, bounce: 0.14, initialVelocity: abs(d) < 1 ? 0 : Double(max(-40, min(40, v / d))))
        }
        let shadow = held != nil ? (0.3, 18.0, 16.0) : L.floating ? (0.28, 9.0, 7.0) : (0, 0, 0)
        let size = held != nil ? 66 : L.dougSize
        return ZStack {
            DougView(mood: mood, yaw: yaw, dark: L.dark && held == nil, still: still)
                .frame(width: size, height: size)
                // macOS sends clicks on fully transparent pixels to the window below: off the island a near-invisible
                // fill keeps his whole box under the pointer.
                .background(Circle().fill(Color.white.opacity(L.floating || held != nil ? 0.015 : 0)).padding(size * 0.06))
                .shadow(color: .black.opacity(shadow.0), radius: shadow.1, y: shadow.2)
                .rotationEffect(.degrees(yaw * 0.18 + lean))
                .contentShape(Circle())
                .gesture(drag(at))
                .simultaneousGesture(TapGesture().onEnded { act.settings(state.settings == nil) })
                .accessibilityElement()
                .accessibilityLabel(state.settings == nil ? "Recall settings" : "Close Recall settings")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { act.settings(state.settings == nil) }
        }
        .frame(width: 100, height: 100)
        .animation(reduce ? nil : .spring(duration: 0.45, bounce: 0.12), value: size)
        .offset(x: at.x - 50)
        .animation(axis(thrown?.velocity.width ?? 0, thrown?.from.x ?? 0, L.doug.x), value: at.x)
        .offset(y: at.y - 50)
        .animation(axis(thrown?.velocity.height ?? 0, thrown?.from.y ?? 0, L.doug.y), value: at.y)
    }

    // Press and carry him anywhere; let go and he glides to the home his throw points at.
    private func drag(_ at: CGPoint) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
            .updating($dragging) { _, live, _ in live = true }
            .onChanged { v in
                if held == nil {
                    grab = CGSize(width: at.x - v.startLocation.x, height: at.y - v.startLocation.y)
                    thrown = nil
                    act.held(true)
                }
                held = CGPoint(x: v.location.x + grab.width, y: v.location.y + grab.height)
                dragSpeed = v.velocity.width
            }
            .onEnded { v in
                guard let from = held else { return }
                act.drop(from, v.velocity)
                thrown = Throw(from: from, velocity: v.velocity)
                held = nil
                dragSpeed = 0
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { if held == nil { thrown = nil } }
            }
    }

    // Where he looks: the hovered ring, else the caret or prompt; at rest out of the notch or into the screen.
    private func look(_ L: IslandLayout) -> Double {
        if let glance, [.working, .drafting].contains(L.mode) { return glance }
        if let ring = hoveredRing, let i = state.rings.firstIndex(of: ring), L.rings.indices.contains(i) {
            return DougPose.yaw(from: L.doug, to: L.rings[i])
        }
        switch L.mode {
        case .rest:
            switch home {
            case .notch: return screen.notch == nil ? 0 : 14
            case .left: return 12
            case .right: return -12
            case .bottom: return 0
            }
        case .settings: return L.mirrored ? -12 : 12
        default: return gaze.map { DougPose.yaw(from: L.doug, to: $0) } ?? 0
        }
    }

    // MARK: Rings

    @ViewBuilder private func rings(_ L: IslandLayout) -> some View {
        if [.ready, .hover, .added].contains(L.mode) {
            let included = state.rings.filter(\.included).map(\.id)
            ForEach(Array(state.rings.enumerated()), id: \.element.id) { i, ring in
                if L.rings.indices.contains(i) {
                    let at = L.rings[i], delay = 0.07 + 0.045 * Double(i)
                    let flown = L.mode == .added && ring.included && gaze != nil
                    let k = Double(included.firstIndex(of: ring.id) ?? 0)
                    IslandRing(ring: ring, delay: delay, still: still, hovered: hoveredRing?.id == ring.id) { act.toggle(ring.id) }
                        .onHover { inside in
                            if inside { hover.id = ring.id; hover.changed?() } else if hover.id == ring.id { hover.id = nil; hover.changed?() }
                        }
                        .opacity(L.mode == .added && !flown ? 0 : hoveredRing == nil || hoveredRing?.id == ring.id ? 1 : 0.5)
                        .modifier(Fly(t: flown ? 1 : 0, from: at, to: gaze ?? at))
                        .animation(reduce ? nil : .timingCurve(0.2, 0.6, 0.25, 1, duration: 0.54).delay(0.09 * k), value: flown)
                        .position(at)
                        .animation(reduce ? nil : .spring(duration: 0.46, bounce: 0.14), value: at)
                        .transition(.asymmetric(
                            insertion: .modifier(active: Unfold(dx: L.doug.x - at.x, dy: L.doug.y - at.y, t: 0), identity: Unfold(dx: 0, dy: 0, t: 1))
                                .animation(reduce ? nil : .spring(duration: 0.46, bounce: 0.14).delay(delay)),
                            removal: .opacity.combined(with: .scale(scale: 0.6)).animation(reduce ? nil : .easeOut(duration: 0.14))))
                }
            }
        }
    }

    // MARK: Content

    private func place(_ r: CGRect, _ L: IslandLayout) -> CGPoint { CGPoint(x: L.origin.x + r.midX, y: L.origin.y + r.midY) }
    private var appear: AnyTransition {
        .asymmetric(insertion: .opacity.animation(reduce ? nil : .easeOut(duration: 0.12).delay(still || state.phase == "drafting" ? 0 : 0.18)),
                    removal: .opacity.animation(reduce ? nil : .easeOut(duration: 0.08)))
    }

    @ViewBuilder private func content(_ L: IslandLayout) -> some View {
        let p = L.plan
        ZStack(alignment: .topLeading) {
            Color.clear
            if let r = p.row {
                row(L).frame(width: r.width, height: r.height, alignment: L.mirrored ? .trailing : .leading)
                    .position(place(r, L)).transition(appear).id(L.mode == .working ? IslandMode.cue : L.mode)
            }
            if let r = p.end, let card = state.card {
                end(card).frame(width: r.width, height: r.height, alignment: L.mirrored ? .leading : .trailing)
                    .position(place(r, L)).transition(appear)
            }
            if let r = p.body {
                lower(L).frame(width: r.width, height: r.height, alignment: .topLeading)
                    .position(place(r, L)).transition(appear).id(L.mode)
            }
        }
        .frame(width: screen.size.width, height: screen.size.height, alignment: .topLeading)
    }

    @ViewBuilder private func row(_ L: IslandLayout) -> some View {
        switch L.mode {
        case .cue, .working:
            Words(text: state.words.isEmpty ? state.card?.text ?? "" : state.words, pointed: !state.words.isEmpty,
                  thinking: L.mode == .working && !still)
        case .added:
            HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)).foregroundStyle(Color.moss)
                    .scaleEffect(landed || still ? 1 : 0.4).opacity(landed || still ? 1 : 0)
                    .animation(reduce ? nil : .spring(duration: 0.3, bounce: 0.2), value: landed)
                if let action = state.card?.action, !action.isEmpty { button(action, act.apply) }
            }
        case .drafting:
            Text(state.words.isEmpty ? "⌥" : state.words).font(.ui(15, .medium)).foregroundStyle(Color.keyText)
                .frame(width: 28, height: 28).background(Color.steel, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .settings:
            HStack(spacing: 16) {
                tab("Recall", "recall")
                tab("Today", "today")
            }
        default:
            if let c = state.card { card(c) }
        }
    }

    private func card(_ c: DockCard) -> some View {
        HStack(spacing: 8) {
            if c.working {
                DockSpinner().frame(width: 18, height: 18)
            } else if c.done {
                Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Color.moss).frame(width: 18)
            }
            if c.keys { tabKeys(c.lit) }
            Text(c.text).font(.ui(14)).lineLimit(1).truncationMode(.tail).fixedSize(horizontal: false, vertical: true)
            if !c.action.isEmpty { button(c.action, act.apply) }
            if c.dismiss {
                Button(action: act.dismiss) { Rune("x", 12).foregroundStyle(Color.sub).frame(width: 24, height: 32) }
                    .buttonStyle(TapStyle()).accessibilityLabel("Dismiss")
            }
        }
    }

    @ViewBuilder private func end(_ c: DockCard) -> some View {
        if c.keys { tabKeys(c.lit) } else { card(c) }
    }

    private func tabKeys(_ lit: Int) -> some View {
        HStack(spacing: 4) {
            DockKey(label: "Tab", lit: lit >= 1)
            DockKey(label: "Tab", lit: lit >= 2)
        }
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.ui(14, .medium)).foregroundStyle(Color.steel).padding(.horizontal, 6).frame(minHeight: 32)
        }.buttonStyle(TapStyle())
    }

    @ViewBuilder private func lower(_ L: IslandLayout) -> some View {
        switch L.mode {
        case .hover:
            if let ring = hoveredRing { RingCard(ring: ring, reveal: still ? 1 : reveal, from: L.raised ? .bottom : .top) }
        case .choice:
            VStack(spacing: 0) { ForEach(state.rings) { ring in ChoiceRow(ring: ring) { act.toggle(ring.id) } } }
        case .settings:
            if let s = state.settings { IslandSettings(s: s, act: act) }
        default:
            EmptyView()
        }
    }

    private func tab(_ title: String, _ id: String) -> some View {
        let current = state.settings?.tab == id
        return Button { act.tab(id) } label: {
            Text(title).font(.ui(16, .medium)).foregroundStyle(current ? Color.ink : Color.muted)
        }
        .buttonStyle(TapStyle())
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}

// One of the posts he may mean: who, what it said, when he saw it. A click puts it in.
private struct ChoiceRow: View {
    let ring: DockRing
    let pick: () -> Void
    @State private var over = false
    var body: some View {
        let post = ring.post
        Button(action: pick) {
            HStack(spacing: 8) {
                if !post.who.isEmpty { Text(post.who).font(.ui(14, .medium)).foregroundStyle(Color.ink).lineLimit(1).fixedSize() }
                Text(post.said).font(.ui(14)).foregroundStyle(post.who.isEmpty ? Color.ink : Color.sub).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                Text(ring.label).font(.ui(13)).foregroundStyle(Color.muted).monospacedDigit().fixedSize()
            }
            .padding(.horizontal, 10).frame(height: Island.choiceRow)
            .background(Color.white.opacity(over ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(TapStyle())
        .onHover { over = $0 }
        .accessibilityLabel(ring.title + ", " + ring.label)
        .accessibilityHint("Add this post")
    }
}

// The words the draft points with, underlined as in the prompt; a light sweeps through them while Recall looks.
private struct Words: View {
    let text: String
    // The draft's own words get the prompt's underline; Recall's status does not.
    var pointed = true
    var thinking = false
    @State private var sweep = false
    var body: some View {
        let words = Text(text).font(.ui(14, .medium)).tracking(-0.1).lineLimit(1)
        words.foregroundStyle(thinking ? Color.ink.opacity(0.5) : Color.ink)
            .overlay {
                if thinking {
                    words.foregroundStyle(Color.ink)
                        .mask {
                            GeometryReader { g in
                                LinearGradient(colors: [.clear, .white, .clear], startPoint: .leading, endPoint: .trailing)
                                    .frame(width: 110).offset(x: sweep ? g.size.width : -110)
                            }
                        }
                        .onAppear { withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { sweep = true } }
                }
            }
            .padding(.bottom, 3)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.signal).frame(height: 2).opacity(pointed ? 1 : 0) }
    }
}

// A reference as a ring round its kind: the arc fills to how sure Recall is; a left-out one stays empty and dim.
private struct IslandRing: View {
    let ring: DockRing
    let delay: Double
    let still: Bool
    let hovered: Bool
    let toggle: () -> Void
    @State private var filled = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let fill = (filled || still) && ring.included ? max(0.02, ring.fit) : 0
        Button(action: toggle) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.13), lineWidth: 3)
                Circle().trim(from: 0, to: fill)
                    .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduce ? nil : .spring(duration: 0.6, bounce: 0), value: fill)
                DockIcon(icon: ring.icon).stroke(Color.ink, style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                    .frame(width: 17, height: 17)
            }
            .padding(1.5)
            .frame(width: Island.ringSize, height: Island.ringSize)
            .opacity(ring.included ? 1 : 0.42)
            .contentShape(Circle())
        }
        .buttonStyle(TapStyle())
        .animation(reduce ? nil : .easeOut(duration: 0.16), value: ring.included)
        .onAppear {
            guard !still, !filled else { return }
            if reduce { filled = true } else { withAnimation(.spring(duration: 0.6, bounce: 0).delay(delay + 0.06)) { filled = true } }
        }
        .accessibilityLabel(ring.title + ", " + ring.sure + (ring.included ? "" : ", left out"))
        .accessibilityHint(ring.included ? "Leave this source out" : "Include this source")
    }

    private var color: Color {
        switch ring.icon {
        case .motion: Color.signal
        case .page: Color.moss
        case .shot: Color.amber
        case .prompt: Color.steel
        }
    }
}

// A ring starts on Doug, small and clear, and springs out to its place.
private struct Unfold: ViewModifier {
    let dx: CGFloat, dy: CGFloat, t: CGFloat
    func body(content: Content) -> some View {
        content.scaleEffect(0.3 + 0.7 * t).opacity(Double(t)).offset(x: dx, y: dy)
    }
}

// A reference travelling in an arc into the prompt: it shrinks on the way and fades as it lands.
private struct Fly: ViewModifier, Animatable {
    var t: Double
    let from: CGPoint
    let to: CGPoint
    var animatableData: Double {
        get { t }
        set { t = newValue }
    }
    func body(content: Content) -> some View {
        let c = CGPoint(x: from.x * 0.55 + to.x * 0.45, y: min(from.y, to.y) - 10), u = 1 - t
        let x = u * u * from.x + 2 * u * t * c.x + t * t * to.x, y = u * u * from.y + 2 * u * t * c.y + t * t * to.y
        content.scaleEffect(1 - 0.66 * t).offset(x: x - from.x, y: y - from.y).opacity(t > 0.86 ? (1 - t) / 0.14 : 1)
    }
}

// Recall's settings in the island, opened by clicking Doug: how references are added, where Doug lives, the look and
// the sounds; Today counts what was offered, added and dismissed.
private struct IslandSettings: View {
    let s: DockSettings
    let act: DockActions

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if s.tab == "recall" {
                choice("Adding references", [("tab2", "Tab Tab"), ("auto", "On its own"), ("off", "Off")], s.adding, act.adding)
                choice("Doug", [("notch", "Notch"), ("left", "Left"), ("right", "Right"), ("bottom", "Bottom")], s.home, act.home)
                HStack(alignment: .top, spacing: 16) {
                    choice("Appearance", [("Light", "Light"), ("Dark", "Dark"), ("System", "System")], s.look, act.look)
                    choice("Sounds", [("on", "On"), ("off", "Off")], s.sounds, act.sounds)
                }
            } else {
                today(s.today)
            }
            Spacer(minLength: 0)
            Button { act.settings(false) } label: {
                Text("Done").font(.ui(14, .medium)).foregroundStyle(Color.keyText)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(Color.keyFace, in: Capsule())
            }.buttonStyle(TapStyle())
        }
        .font(.ui(13))
    }

    private func choice(_ label: String, _ options: [(String, String)], _ current: String, _ pick: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.ui(12)).foregroundStyle(Color.muted)
            HStack(spacing: 2) {
                ForEach(options, id: \.0) { value, title in
                    Button { pick(value) } label: {
                        Text(title).font(.ui(13)).foregroundStyle(current == value ? Color.ink : Color.sub)
                            .padding(.horizontal, 12).frame(minHeight: 34)
                            .background(current == value ? Color.white.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 9))
                    }.buttonStyle(TapStyle())
                        .accessibilityAddTraits(current == value ? .isSelected : [])
                }
            }
            .padding(3)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func today(_ rows: [DockToday]?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let rows {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 9) {
                    GridRow {
                        Text("Where").foregroundStyle(Color.muted)
                        Text("Offered").foregroundStyle(Color.muted).gridColumnAlignment(.trailing)
                        Text("Added").foregroundStyle(Color.muted).gridColumnAlignment(.trailing)
                        Text("Dismissed").foregroundStyle(Color.muted).gridColumnAlignment(.trailing)
                    }
                    ForEach(rows) { r in
                        GridRow {
                            Text(r.id)
                            Text("\(r.offered)").monospacedDigit()
                            Text("\(r.added)").monospacedDigit()
                            Text("\(r.dismissed)").monospacedDigit()
                        }
                    }
                    Divider().gridCellColumns(4)
                    GridRow {
                        Text("Total").font(.ui(13, .semibold))
                        Text("\(rows.map(\.offered).reduce(0, +))").font(.ui(13, .semibold)).monospacedDigit()
                        Text("\(rows.map(\.added).reduce(0, +))").font(.ui(13, .semibold)).monospacedDigit()
                        Text("\(rows.map(\.dismissed).reduce(0, +))").font(.ui(13, .semibold)).monospacedDigit()
                    }
                }
                Text("Counted on this Mac only.").font(.ui(12)).foregroundStyle(Color.muted).padding(.top, 12)
            } else {
                Text("Turn on Daily review in Settings to count today.").foregroundStyle(Color.sub)
            }
        }
    }
}
