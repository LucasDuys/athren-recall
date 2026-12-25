import SwiftUI

struct SessionPath: Hashable, Identifiable {
    let branch: Int64
    let filter: String
    var id: Self { self }
    var parent: Self { Self(branch: branch, filter: "all") }
    var isParent: Bool { filter == "all" }
    var railHeight: CGFloat { isParent && branch != 0 ? 64 : 37 }
}

struct ActivityRail: View {
    let model: Workspace
    @State private var switcher = false
    static let width: CGFloat = 232
    static let narrow: CGFloat = 42

    var body: some View {
        let compact = model.tree.collapsed
        VStack(alignment: .leading, spacing: 5) {
            if compact {
                IconAction("clock.arrow.circlepath", "Switch session", size: Self.narrow) {
                    switcher.toggle()
                }.popover(isPresented: $switcher, arrowEdge: .trailing) {
                    SessionList(model: model) { switcher = false }
                        .frame(width: 248, height: 384).padding(10)
                }
                ForEach(Area.activity.filters) { item in
                    let selected = item.id == model.filter
                    RailKey(icon: item.icon, label: item.id == "all" ? "Full timeline" : item.label, active: selected, compact: true) {
                        model.filterActivity(item.id, pinned: model.activityPinned)
                    }
                }
            } else {
                SessionList(model: model) {}
            }
            Rectangle().fill(Color.rule).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 8)
            RailKey(icon: "bookmark", label: "Pinned", active: model.activityPinned, compact: compact) {
                model.filterActivity(model.filter, pinned: !model.activityPinned)
            }
            if compact { Spacer(minLength: 0) }
            else { HourMap(model: model).padding(.horizontal, 10).padding(.top, 4) }
        }
        .padding(.top, 4).padding(.bottom, 12)
        .onChange(of: compact) { switcher = false }
        .onReceive(Shots.changed) { _ in
            if model.filter == "screenshots" { model.refresh(debounce: true) }
        }
    }
}

private struct SessionList: View {
    let model: Workspace
    let chosen: () -> Void
    @FocusState private var focus: SessionPath?
    @State private var window = HistoryWindow()
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private struct Slot: Identifiable {
        let id: SessionPath
        let top: CGFloat
    }

    var body: some View {
        let tree = model.tree
        var y: CGFloat = 0
        let slots = tree.paths.map { path in
            let slot = Slot(id: path, top: y)
            y += slot.id.railHeight + 3
            return slot
        }
        let periods = Dictionary(tree.periods.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        ScrollViewReader { reader in
            ScrollView {
                // Keep exact heights and scroll destinations for every loaded
                // session. Only visible rows and the keyboard branch need controls.
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(slots) { slot in
                        let path = slot.id
                        Color.clear.frame(height: path.railHeight).overlay(alignment: .leading) {
                            if voiceOver || (slot.top + path.railHeight >= window.start && slot.top <= window.end)
                                || tree.selected == path.branch || focus?.branch == path.branch {
                                SessionKey(model: model, path: path, period: periods[path.branch], focus: $focus, chosen: chosen)
                            }
                        }
                        .id(path)
                        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .return, .space]) { press in
                            if press.key == .return || press.key == .space {
                                if tree.selected != path.branch || model.filter != path.filter {
                                    model.filterActivity(path.filter, pinned: model.activityPinned, session: path.branch)
                                }
                                chosen()
                                return .handled
                            }
                            guard let next = tree.move(from: path, key: press.key) else { return .ignored }
                            reader.scrollTo(next)
                            focus = next
                            return .handled
                        }
                    }
                }.padding(.bottom, 3)
            }
            .historyPaging(model, in: .activity, sessions: true, window: $window)
            .scrollIndicators(.automatic)
            .onAppear {
                if tree.selected != 0 { reader.scrollTo(SessionPath(branch: tree.selected, filter: "all"), anchor: .center) }
            }
            .onChange(of: tree.selected) { _, id in
                let parent = SessionPath(branch: id, filter: "all")
                let child = SessionPath(branch: id, filter: Area.activity.filters.last?.id ?? "all")
                reader.scrollTo(tree.opened.contains(id) ? child : parent)
            }
        }
    }
}

// Keep the filter dependency local to the selected branch.
private struct SessionKey: View {
    let model: Workspace
    let path: SessionPath
    let period: WorkPeriod?
    let focus: FocusState<SessionPath?>.Binding
    let chosen: () -> Void

    var body: some View {
        let tree = model.tree
        let active = tree.selected == path.branch && model.filter == path.filter
        let segment = Area.activity.filters.first { $0.id == path.filter } ?? Segment("all", "All", "history")
        RailKey(
            icon: path.isParent ? "history" : segment.icon,
            label: path.isParent ? period?.title ?? "All activity" : segment.label,
            active: active, compact: false,
            entry: path.isParent ? period?.badge : nil,
            subtitle: path.isParent ? period?.context : nil,
            child: path.isParent ? nil : path.filter,
            hiddenSelection: path.isParent && !tree.opened.contains(path.branch) && tree.selected == path.branch && !active,
            expanded: path.isParent ? tree.opened.contains(path.branch) : nil,
            focus: focus, path: path,
            disclosure: { tree.toggle(path.branch) }
        ) {
            if !active { model.filterActivity(path.filter, pinned: model.activityPinned, session: path.branch) }
            chosen()
        }
    }
}

extension SessionTree {
    var paths: [SessionPath] {
        ([Int64(0)] + periods.map(\.id)).flatMap { id in
            Area.activity.filters.compactMap { item in
                item.id == "all" || opened.contains(id) ? SessionPath(branch: id, filter: item.id) : nil
            }
        }
    }
    func move(from path: SessionPath, key: KeyEquivalent) -> SessionPath? {
        let all = paths
        guard let i = all.firstIndex(of: path) else { return nil }
        switch key {
        case .upArrow: return all[max(0, i - 1)]
        case .downArrow: return all[min(all.count - 1, i + 1)]
        case .leftArrow:
            if path.isParent && opened.contains(path.branch) { toggle(path.branch) }
            return path.parent
        case .rightArrow:
            if path.isParent {
                if !opened.contains(path.branch) { toggle(path.branch); return path }
                if i + 1 < all.count { return all[i + 1] }
            }
            return path
        default: return nil
        }
    }
}

private struct RailKey: View {
    let icon: String
    let label: String
    let active: Bool
    let compact: Bool
    var entry: Entry?
    var subtitle: String?
    var child: String?
    var hiddenSelection = false
    var expanded: Bool?
    var focus: FocusState<SessionPath?>.Binding?
    var path: SessionPath?
    var disclosure: (() -> Void)?
    let select: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) var reduce

    private var button: some View {
        Button(action: select) {
            HStack(spacing: compact ? 0 : 9) {
                if let child {
                    BranchJoint(last: child == Area.activity.filters.last?.id)
                        .stroke(active ? Color.keyText.opacity(0.5) : Color.rule, lineWidth: 1)
                        .frame(width: 12, height: 40).padding(.leading, 7)
                }
                if let entry {
                    SourceBadge(e: entry, size: 19)
                        .padding(1).background(Color.paper, in: RoundedRectangle(cornerRadius: 6))
                } else {
                    Rune(icon, compact ? 17 : 15)
                }
                if !compact {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(label).font(.ui(subtitle == nil ? 14 : 13.5, active || child == nil ? .medium : .regular))
                            .lineLimit(subtitle == nil ? 1 : 2).multilineTextAlignment(.leading)
                        if let subtitle {
                            Text(subtitle).font(.ui(11.5)).monospacedDigit().lineLimit(1)
                                .foregroundStyle(active ? Color.keyText.opacity(0.75) : Color.muted)
                        }
                    }
                    Spacer(minLength: 0)
                    if hiddenSelection { Circle().fill(Color.steel).frame(width: 6, height: 6) }
                    if path == nil && active { Rune("check", 13) }
                }
            }
            .padding(.leading, compact ? 0 : 12).padding(.trailing, compact ? 0 : 6)
            .frame(maxWidth: .infinity).frame(height: path?.railHeight ?? 37)
            .contentShape(Rectangle())
        }
        .buttonStyle(TapStyle()).allowsWindowActivationEvents(true)
        .accessibilityLabel(label)
        .accessibilityValue([subtitle, hiddenSelection ? "Contains selected filter" : nil].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(active ? .isSelected : [])
        .help([label, subtitle].compactMap { $0 }.joined(separator: " · "))
    }

    var body: some View {
        HStack(spacing: 0) {
            if let focus, let path {
                button.focusable().focused(focus, equals: path).focusEffectDisabled()
            } else { button }
            if let expanded, let disclosure {
                let action = (expanded ? "Collapse " : "Expand ") + label
                Button(action: disclosure) {
                    Rune("chevron.right", 10)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .animation(reduce ? nil : Motion.arrive(0.16), value: expanded)
                        .frame(width: 30, height: path?.railHeight ?? 37).contentShape(Rectangle())
                }
                .buttonStyle(TapStyle()).allowsWindowActivationEvents(true)
                .accessibilityLabel(action).help(action)
            }
        }
        .foregroundStyle(active ? Color.keyText : hovered ? Color.ink : Color.sub)
        .overlay {
            if let path, focus?.wrappedValue == path, !active {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.steel, lineWidth: 1.5).allowsHitTesting(false)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(active ? Color.keyFace : hovered || hiddenSelection ? Color.hover : Color.clear)
                .allowsHitTesting(false)
        }.onHover { hovered = $0 }
    }
}

private struct BranchJoint: Shape {
    let last: Bool
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: 0, y: last ? rect.midY - 5 : rect.midY))
        if last {
            path.addQuadCurve(to: CGPoint(x: 5, y: rect.midY), control: CGPoint(x: 0, y: rect.midY))
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        if !last {
            path.move(to: CGPoint(x: 0, y: rect.midY))
            path.addLine(to: CGPoint(x: 0, y: rect.maxY))
        }
        return path
    }
}
