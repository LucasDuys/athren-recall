import SwiftUI

enum LibraryAction: Int, CaseIterable, Identifiable {
    case note, link, project, memory
    var id: Int { rawValue }
    var name: String {
        switch self {
        case .note: "New note"
        case .link: "Save link"
        case .project: "Add Git folder"
        case .memory: "New memory"
        }
    }
    var icon: String {
        switch self {
        case .note: "pencil"
        case .link: "link"
        case .project: "folder"
        case .memory: "history"
        }
    }
    var width: Double {
        switch self {
        case .note: 114
        case .link: 111
        case .project: 147
        case .memory: 142
        }
    }
    @MainActor func perform(_ model: Workspace) {
        guard !model.prefs.paused && !model.configuring else { return }
        switch self {
        case .note: model.editing = Entry(kind: "note")
        case .link: model.editing = Entry(kind: "note", title: "Link")
        case .project: model.addRepository()
        case .memory: model.editing = Entry(kind: "preference")
        }
    }
}

// One travel clock keeps the droplets continuous when the user reverses mid-flight.
struct LiquidActions: View, Animatable {
    var phase: Double
    var hover: LibraryAction?
    var adding: () -> Void
    var select: (LibraryAction) -> Void
    var onHover: (LibraryAction?) -> Void
    @Environment(\.colorScheme) var scheme
    var animatableData: Double {
        get { phase }
        set { phase = newValue }
    }
    private func ease(_ x: Double) -> Double {
        let v = min(1, max(0, x))
        return v * v * (3 - 2 * v)
    }
    private func lift(_ i: Int) -> Double {
        let f = Double(i)
        let t = min(1, max(0, (phase - (3 - f) * 0.051) / (0.50 + f * 0.048)))
        let travel = 1 - pow(1 - t, 3.2) + 0.041 * sin(.pi * t) * sin(.pi * t)
        return (47 + 43 * f) * travel
    }
    private var base: LinearGradient {
        let light = LinearGradient(colors: [Color.white, Color(0xE0E2E6)], startPoint: .top, endPoint: .bottom)
        let dark = LinearGradient(colors: [Color(0x3B3B40), Color(0x1A1A1E)], startPoint: .top, endPoint: .bottom)
        return scheme == .dark ? light : dark
    }
    var body: some View {
        let p = min(1, max(0, phase))
        ZStack(alignment: .bottomTrailing) {
            if p > 0.001 {
                let stretch = lift(0)
                let connection = 1 - ease((stretch - 13) / 28)
                if connection > 0 {
                    Path { path in
                        let neck = 2.5 + 6.5 * connection
                        path.move(to: CGPoint(x: 4, y: 38))
                        path.addCurve(
                            to: CGPoint(x: 18 - neck, y: 38 - stretch), control1: CGPoint(x: 19, y: 23),
                            control2: CGPoint(x: 15, y: 42 - stretch))
                        path.addLine(to: CGPoint(x: 18 + neck, y: 38 - stretch))
                        path.addCurve(to: CGPoint(x: 32, y: 38), control1: CGPoint(x: 21, y: 42 - stretch), control2: CGPoint(x: 17, y: 23))
                        path.closeSubpath()
                    }.fill(base).frame(width: 36, height: 55).opacity(connection).allowsHitTesting(false)
                }
                ForEach(LibraryAction.allCases.reversed()) { item in
                    pill(item)
                }
            }
            Button(action: adding) {
                Circle().fill(base)
                    .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.7))
                    .overlay {
                        Rune("plus", 17).foregroundStyle(Color.keyText).rotationEffect(.degrees(135 * ease(p / 0.69)))
                    }
                    .frame(width: 36, height: 36)
                    .scaleEffect(x: 1 - 0.12 * sin(p * .pi), y: 1 + 0.1 * sin(p * .pi), anchor: .bottom)
                    .shadow(color: .black.opacity(0.12), radius: 3, y: 2)
                    .contentShape(Circle())
            }.buttonStyle(TapStyle()).help(p > 0.5 ? "Close actions" : "Add to Library")
                .accessibilityLabel(p > 0.5 ? "Close actions" : "Add to Library")
        }.frame(width: 164, height: 238, alignment: .bottomTrailing)
    }
    private func pill(_ item: LibraryAction) -> some View {
        let i = item.rawValue
        let travel = lift(i)
        let reveal = ease((phase - 0.29 - Double(3 - i) * 0.073) / 0.39)
        let label = ease((reveal - 0.43) / 0.56)
        let over = hover == item
        let size = 8 + 5.0 * sin(.pi * min(1, phase))
        let spring = sin(phase * .pi * 4.6) * (1 - phase) * reveal
        let width = size + (item.width - size) * reveal + 8 * spring
        let height = 16 + 20 * reveal + 3.5 * sin(phase * .pi * 2) * (1 - reveal)
        return Button {
            select(item)
        } label: {
            Capsule()
                .fill(base)
                .overlay(Capsule().fill(Color.paper).opacity((over ? 1 : 0.9) * reveal))
                .overlay(Capsule().strokeBorder(Color.ink.opacity(0.10 * reveal), lineWidth: 0.6))
                .overlay {
                    HStack(spacing: 8) {
                        Rune(item.icon, 15)
                        Text(item.name).font(.ui(13.5, .medium)).tracking(-0.15)
                    }.fixedSize().foregroundStyle(Color.ink).opacity(label)
                        .offset(x: 6 * (1 - label)).blur(radius: (1 - label) * 3)
                }
                .frame(width: width, height: height)
                .contentShape(Capsule())
                .shadow(color: .black.opacity(0.12 * reveal), radius: 5, y: 3)
                .shadow(color: .black.opacity(0.05 * reveal), radius: 1.5, y: 1)
        }.buttonStyle(TapStyle())
            .scaleEffect(over ? 1.045 : 1, anchor: .trailing)
            .brightness(over ? (scheme == .dark ? 0.12 : 0.01) : 0)
            .offset(x: (size / 2 - 18) * (1 - reveal), y: -travel + height * 0.5 - 18)
            .accessibilityLabel(item.name).accessibilityHidden(label < 0.8)
            .allowsHitTesting(label >= 0.8)
            .onHover { entered in if entered { onHover(item) } else if over { onHover(nil) } }
    }
}

struct LibraryActions: View {
    let model: Workspace
    @State private var open = false
    @State private var hovered: LibraryAction?
    @Environment(\.accessibilityReduceMotion) var reduce

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if open {
                Rectangle().fill(Color.paper.opacity(0.16)).contentShape(Rectangle())
                    .onTapGesture { display(false) }
                    .onExitCommand { display(false) }.accessibilityHidden(true)
            }
            LiquidActions(
                phase: open ? 1 : 0, hover: hovered, adding: { display(!open) },
                select: { action in
                    display(false); action.perform(model)
                },
                onHover: { action in withAnimation(reduce ? nil : Motion.spring) { hovered = action } }
            ).padding(.bottom, 11).padding(.trailing, 16)
                .disabled(model.prefs.paused || model.configuring)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .onChange(of: model.displayedFilter) { display(false) }
            .onChange(of: model.prefs.paused) { display(false) }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in display(false) }
    }
    private func display(_ value: Bool) {
        hovered = nil
        withAnimation(reduce ? nil : .linear(duration: value ? 0.48 : 0.34)) { open = value }
    }
}
