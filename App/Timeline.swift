import SwiftUI

// A continuous tangent keeps the sheet attached to the title at every window width.
// Filled even-odd, the band is everything outside the sheet: the dark strip and the navigation pocket.
private struct HeaderBand: Shape {
    func path(in rect: CGRect) -> Path {
        let start = rect.maxX - 532
        var p = Path()
        p.move(to: .init(x: 0, y: 27))
        p.addLine(to: .init(x: start, y: 27))
        p.addCurve(
            to: .init(x: start + 125, y: 87), control1: .init(x: start + 62, y: 27),
            control2: .init(x: start + 52, y: 87))
        p.addLine(to: .init(x: rect.maxX, y: 87))
        p.addLine(to: .init(x: rect.maxX, y: rect.maxY))
        p.addLine(to: .init(x: 0, y: rect.maxY))
        p.closeSubpath()
        p.addRect(rect)
        return p
    }
}

struct Shell<Content: View>: View {
    let model: Workspace
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceMotion) var reduce
    @State private var status = false
    var body: some View {
        VStack(spacing: 0) {
            header
            if model.displayed != .settings { toolbar }
            content().frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding([.horizontal, .bottom], 24)
                .padding(.top, model.displayed == .settings ? 19 : 0)
                .overlay(alignment: .bottom) {
                    if !model.message.isEmpty {
                        HStack(spacing: 12) {
                            Text(model.message).font(.ui(13, .medium)).padding(.leading, 7)
                            if model.canUndoEdit {
                                Button("Undo") { model.undoEdit() }.buttonStyle(AthrenButton(height: 29))
                                    .accessibilityLabel("Undo last memory edit")
                            }
                        }.foregroundStyle(Color.keyText)
                            .padding(.horizontal, 9).padding(.vertical, model.canUndoEdit ? 6 : 9)
                            .background(Color.keyFace, in: Capsule()).shadow(radius: 5, y: 3)
                            .padding(.bottom, 32).transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
        }
        .background {
            ZStack {
                NativeMaterial()
                HeaderBand().fill(Color.graphite, style: FillStyle(eoFill: true))
            }.ignoresSafeArea()
        }
        .animation(reduce ? nil : Motion.spring, value: model.message)
        .foregroundStyle(Color.ink).font(.ui()).tint(.steel)
        .frame(minWidth: 1024, minHeight: 654)
    }

    private var header: some View {
        HStack(spacing: 9) {
            AthrenMark().frame(width: 33, height: 33).offset(x: -1, y: -2)
            Text("Athren Recall").font(.ui(21, .medium)).tracking(-0.88)
            Button {
                model.checkAccess()
                model.checkBrowsers()
                status.toggle()
            } label: {
                HStack(spacing: 6) {
                    Circle().fill(model.captureColor)
                        .frame(width: 7, height: 7)
                    Text(model.captureStatus)
                    Rune("chevron.down", 9)
                }.font(.ui(12, .medium)).foregroundStyle(Color.sub).padding(.horizontal, 10).frame(height: 27)
                    .background(Color.well, in: Capsule())
            }.buttonStyle(TapStyle()).padding(.leading, 7).help("Capture and permissions")
                .popover(isPresented: $status, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 14) {
                        Button {
                            model.togglePause(); status = false
                        } label: {
                            HStack {
                                Rune(model.prefs.paused ? "play" : "pause", 14)
                                Text(model.prefs.paused ? "Resume capture" : "Pause capture")
                                Spacer()
                            }
                        }.buttonStyle(AthrenButton()).disabled(model.configuring)
                        if !model.notSaving.isEmpty {
                            Text(model.notSaving).font(.ui(13)).foregroundStyle(Color.sub).fixedSize(horizontal: false, vertical: true)
                        }
                        if model.needsAccess {
                            Text("Drafts and controls need Accessibility.").font(.ui(13)).foregroundStyle(Color.sub)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Set up Accessibility") {
                                status = false
                                model.repairAccess()
                            }.buttonStyle(AthrenButton(surface: .solid))
                        } else if model.trusted {
                            HStack(spacing: 9) {
                                Rune("shield-check", 15)
                                Text("Accessibility allowed")
                            }.font(.ui(13)).foregroundStyle(Color.sub)
                        }
                        if model.prefs.activity {
                            ForEach(model.browsers) { browser in
                                HStack {
                                    Text(browser.name + " tabs")
                                    Spacer()
                                    if let tab = model.latestTab(in: browser) {
                                        Button {
                                            status = false
                                            model.inspect(tab.id)
                                        } label: {
                                            HStack(spacing: 4) {
                                                Text(tab.date.formatted(date: .omitted, time: .standard)).monospacedDigit()
                                                Rune("chevron.right", 10)
                                            }.foregroundStyle(Color.steel)
                                        }.buttonStyle(TapStyle())
                                            .accessibilityLabel("Show last \(browser.name) tab at \(tab.date.formatted(date: .omitted, time: .standard))")
                                            .help("Show last captured tab in Activity")
                                    } else if browser.allowed {
                                        Text("Allowed").foregroundStyle(Color.moss)
                                    } else {
                                        Button("Allow") {
                                            status = false
                                            Task {
                                                // macOS asks once. After a no, its list is the only way.
                                                if await !MacAccess.askBrowser(browser) { _ = MacAccess.settings("Automation") }
                                                model.checkBrowsers()
                                            }
                                        }.buttonStyle(AthrenButton(height: 28))
                                            .accessibilityLabel("Allow \(browser.name) tabs")
                                    }
                                }.font(.ui(13))
                            }
                        }
                        Button("Review sources") {
                            status = false; model.show(.settings)
                        }.buttonStyle(.plain).foregroundStyle(Color.steel)
                    }.padding(16).frame(width: 238)
                }
            Spacer().frame(height: 48).contentShape(Rectangle()).gesture(WindowDragGesture())
            HeaderNavigation(selected: model.area) { model.show($0) }.allowsWindowActivationEvents(true)
        }.frame(height: 62).padding(.top, 26).padding(.leading, 32).padding(.trailing, 21)
    }

    private var toolbar: some View {
        HStack(spacing: 13) {
            if model.displayed == .activity {
                HStack(spacing: 8) {
                    IconAction("sidebar.left", model.tree.collapsed ? "Expand sidebar" : "Collapse sidebar", size: 32) {
                        model.toggleSidebar()
                    }.keyboardShortcut("s", modifiers: [.control, .command])
                    DayFilter(model: model)
                }.frame(width: ActivityRail.width - 4, alignment: .leading)
            } else {
                Switcher(
                    items: model.displayed.filters,
                    choice: Binding(
                        get: { model.area == model.displayed ? model.filter : model.displayedFilter },
                        set: { model.show(model.displayed, filter: $0) })
                ).fixedSize()
                Spacer(minLength: 0)
            }
            SearchBar(
                value: Binding(get: { model.query }, set: { model.query = $0 }),
                placeholder: "Search " + model.displayed.rawValue.lowercased()
            )
            .frame(minWidth: 162, maxWidth: model.displayed == .activity ? 360 : 272)
            if model.displayed == .activity {
                Spacer(minLength: 0)
                Switcher(
                    items: [Segment("sessions", "Sessions", "history"), Segment("list", "List", "list.bullet")],
                    choice: Binding(
                        get: { model.activityGrouped ? "sessions" : "list" },
                        set: { model.groupActivity($0 == "sessions") })
                ).fixedSize().allowsWindowActivationEvents(true)
            } else if model.displayed == .memory {
                let spelling = model.displayedFilter == "spellings"
                Button {
                    model.editing = Entry(kind: spelling ? "correction" : "preference")
                } label: {
                    HStack(spacing: 7) {
                        Rune("plus", 14); Text(spelling ? "Add spelling" : "Add memory")
                    }
                }.buttonStyle(AthrenButton(height: 35)).fixedSize().disabled(model.prefs.paused)
            }
            if !model.staged.isEmpty, let first = model.staged.first {
                HStack(spacing: 7) {
                    HStack(spacing: 8) {
                        Rune("line.3.horizontal", 13)
                        Text("Drag \(model.staged.count) to draft").font(.ui(13.5, .medium)).fixedSize()
                    }.frame(height: 34).contentShape(Rectangle())
                        .onDrag { model.drag(first) }
                        .help("Drag the selected references to your editor")
                    IconAction("x", "Clear selection", size: 25) { model.staged = [] }
                }.padding(.leading, 7).padding(.trailing, 4)
                    .background(Color.paper, in: RoundedRectangle(cornerRadius: 11))
                    .transition(.opacity)
            }
        }.padding(.horizontal, 31).frame(height: 71)
    }
}

extension Area {
    var icon: String {
        switch self {
        case .activity: return "activity"
        case .library: return "layers-2"
        case .memory: return "history"
        case .settings: return "settings-2"
        }
    }
}

struct HeaderNavigation: View {
    let selected: Area
    var choose: (Area) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorScheme) private var scheme
    @State private var hovered: Area?
    @State private var pressed: Area?
    @State private var release: Task<Void, Never>?
    private var target: Area { pressed ?? hovered ?? selected }
    private var down: Bool { pressed != nil && !reduce }
    private var keyMotion: Animation? {
        reduce ? nil : down ? .easeOut(duration: 0.055) : .spring(response: 0.27, dampingFraction: 0.66)
    }
    private let tabs: [Area] = [.activity, .library, .memory]

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                ForEach(tabs, id: \.self) { tab in
                    key(tab).blendMode(scheme == .light ? .difference : .normal)
                }
            }
            .background(alignment: .leading) {
                Capsule().fill(LinearGradient(colors: [Color(0x252525), Color(0x0B0B0B)], startPoint: .top, endPoint: .bottom))
                    .overlay { Capsule().strokeBorder(.white.opacity(scheme == .dark ? 0.21 : 0.09), lineWidth: 0.8) }
                    .shadow(color: .black.opacity(down ? 0.05 : 0.23), radius: down ? 0.3 : 1.6, y: down ? 0 : 1.5)
                    .frame(width: 108, height: 35)
                    .scaleEffect(x: down ? 0.935 : 1, y: down ? 0.885 : 1)
                    .offset(y: down ? 1.65 : 0)
                    .animation(keyMotion, value: down)
                    .offset(x: CGFloat(tabs.firstIndex(of: target) ?? 0) * 108)
                    .opacity(target == .settings ? 0 : 1)
                    .animation(reduce ? nil : Motion.leading, value: target)
            }
            .padding(3.5)
            .background(scheme == .light ? Color(0xF1F0EB) : Color(0x303136), in: Capsule())
            .compositingGroup()
            key(.settings)
                .background(Circle().fill(target == .settings ? Color(0x121212) : .clear))
                .overlay(Circle().strokeBorder(.white.opacity(scheme == .dark && target == .settings ? 0.25 : 0)))
                .scaleEffect(down && pressed == .settings ? 0.9 : 1)
                .animation(keyMotion, value: down)
                .animation(reduce ? nil : Motion.arrive(), value: target == .settings)
        }.onChange(of: selected) { hovered = nil }.onDisappear {
            release?.cancel(); pressed = nil
        }
    }

    private func depress(_ tab: Area, _ holding: Bool) {
        release?.cancel()
        if holding { pressed = tab; return }
        release = Task {
            do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
            if pressed == tab { pressed = nil }
        }
    }

    private func key(_ tab: Area) -> some View {
        Button {
            if pressed != tab { depress(tab, true) }
            depress(tab, false)
            if selected != tab {
                if !reduce && NSApp.isActive && NSApp.currentEvent?.type == .leftMouseUp {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                }
                choose(tab)
            }
        } label: {
            HStack(spacing: 7) {
                Rune(tab.icon, tab == .settings ? 18 : 16)
                if tab != .settings { Text(tab.rawValue).font(.ui(14, .medium)).tracking(-0.2) }
            }
            .foregroundStyle(Color.white)
            .frame(width: tab == .settings ? 38 : 108, height: tab == .settings ? 38 : 35)
            .contentShape(Rectangle())
        }.buttonStyle(
            HeaderPress(isDown: pressed == tab, motion: keyMotion) { hold in
                if hold || pressed == tab { depress(tab, hold) }
            }
        )
        .onHover { inside in
            if inside { hovered = tab } else if hovered == tab { hovered = nil }
        }
        .accessibilityLabel(tab.rawValue).accessibilityAddTraits(selected == tab ? .isSelected : [])
        .help(tab.rawValue)
    }
}

private struct HeaderPress: ButtonStyle {
    let isDown: Bool
    let motion: Animation?
    let change: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) var reduce
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(isDown && !reduce ? 0.92 : 1)
            .offset(y: isDown && !reduce ? 1.5 : 0)
            .opacity(isDown && reduce ? 0.69 : 1)
            .animation(motion, value: isDown)
            .onChange(of: configuration.isPressed) { _, value in change(value) }
    }
}

struct Catalog: View {
    let model: Workspace
    let openUnlinked: (Shots.Unlinked) -> Void
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        VStack(spacing: 0) {
            if model.displayed == .library {
                LibraryHeader(model: model)
            } else if model.displayed == .activity, model.displayedPeriod != nil || model.tree.collapsed || model.displayedFilter == "shared" {
                let period = model.displayedPeriod
                let name = Area.activity.filters.first(where: { $0.id == model.displayedFilter })?.label
                    ?? (model.displayedFilter == "shared" ? "Shared with agents" : "All")
                HStack(spacing: 8) {
                    Text(period?.title ?? "All activity").font(.ui(14, .medium)).lineLimit(1).truncationMode(.middle)
                    Rune("chevron.right", 9).foregroundStyle(Color.muted)
                    Text(name).font(.ui(13)).foregroundStyle(Color.sub).fixedSize()
                    if model.displayedPinned { Rune("bookmark", 13).foregroundStyle(Color.steel) }
                    Spacer(minLength: 0)
                    if let period {
                        Text(period.countLabel(visible: model.rows.count, more: model.more)).font(.ui(12)).foregroundStyle(Color.muted)
                            .monospacedDigit().fixedSize()
                    }
                }.padding(.horizontal, 22).frame(height: 44)
                Rectangle().fill(Color.rule).frame(height: 1)
            }
            ZStack {
                if model.displayed == .memory {
                    MemoryList(model: model).id(model.displayedFilter)
                } else if model.displayed == .activity, model.displayedFilter == "screenshots",
                          model.showsScreenshots, !model.unlinkedScreenshots.isEmpty {
                    VStack(spacing: 0) {
                        UnlinkedScreenshots(model: model, open: openUnlinked)
                        if !model.rows.isEmpty { Timeline(model: model) }
                    }
                } else if model.rows.isEmpty {
                    EmptyCatalog(model: model)
                } else if model.displayed == .library {
                    Deck(model: model)
                } else {
                    Timeline(model: model)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            if model.todayShots { model.resetScreenshotDay() }
        }.overlay(alignment: .top) {
            if model.hasNewActivity && model.displayed == .activity {
                Button(action: model.showLatest) {
                    HStack {
                        Rune("arrow.up", 12); Text(model.activityWaiting ? "Show latest" : "\(model.newActivityCount) new")
                    }
                }.buttonStyle(AthrenButton(surface: .solid, height: 30)).padding(.top, 12)
                    .transition(.opacity.combined(with: .offset(y: -5)))
            }
        }.animation(reduce ? nil : Motion.spring, value: model.hasNewActivity)
    }
}

struct EmptyCatalog: View {
    let model: Workspace
    private var blind: Bool {
        model.displayed == .activity && model.displayedFilter == "screenshots" && model.prefs.referenceImages && !model.loading && !CGPreflightScreenCaptureAccess()
    }
    var body: some View {
        VStack(spacing: 14) {
            if model.loading || model.importing {
                ProgressView().controlSize(.small)
            } else {
                Rune("layers-2", 32).foregroundStyle(Color.muted)
            }
            Text(
                blind
                    ? "Pictures of pages need Screen Recording"
                    : model.loading
                    ? "Loading"
                    : model.importing
                        ? "Indexing local sources"
                        : model.emptyText
            )
            .font(.ui(17, .semibold))
            if blind {
                Button("Allow") {
                    UserDefaults.standard.set(true, forKey: MacAccess.returning)
                    _ = MacAccess.askForScreenRecording()
                }.buttonStyle(AthrenButton(surface: .solid))
            } else if model.displayed == .activity && (model.activityPinned || model.filter != "all") {
                Button("Clear filters") { model.resetActivityFilters() }.buttonStyle(AthrenButton())
            } else if !model.query.isEmpty {
                Button("Clear search") { model.query = "" }.buttonStyle(AthrenButton())
            } else if model.hour != nil || model.day != nil {
                Button("All dates") { model.selectDay(nil) }.buttonStyle(AthrenButton())
            } else if !model.importing && !model.loading {
                Button("Manage sources") { model.show(.settings) }.buttonStyle(AthrenButton())
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct DayFilter: View {
    let model: Workspace
    @State private var show = false
    var body: some View {
        HStack(spacing: 4) {
            Button {
                show.toggle()
            } label: {
                HStack(spacing: 7) {
                    Rune("calendar", 15)
                    Text(model.todayShots ? "Today" : model.day?.formatted(.dateTime.month(.abbreviated).day().year()) ?? "All dates")
                        .font(.ui(13, .medium))
                    Rune("chevron.down", 10)
                }
            }.buttonStyle(AthrenButton(height: 32, inset: 11))
                .popover(isPresented: $show, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        DatePicker(
                            "Day",
                            selection: Binding(
                                get: { model.day ?? Date() },
                                set: {
                                    model.selectDay($0); show = false
                                }
                            ), in: ...Date(), displayedComponents: .date
                        )
                        .labelsHidden().datePickerStyle(.graphical)
                        HStack {
                            Button("All dates") {
                                model.selectDay(nil); show = false
                            }
                            Spacer()
                            Button("Today") {
                                model.selectDay(Date()); show = false
                            }
                        }.buttonStyle(AthrenButton(height: 30))
                    }.padding(16)
                }
            if model.day != nil { IconAction("xmark", "Show all dates", size: 25) { model.selectDay(nil) } }
        }
    }
}

// Measure the scroll viewport, not a row's appearance. In a non-lazy stack
// even the very last row appears when the window opens.
private struct HistoryPaging: ViewModifier {
    let model: Workspace
    let area: Area
    let sessions: Bool
    var window: Binding<HistoryWindow>?
    // A height-limited timeline can span more or less than a database page.
    // Other lists keep their normal near-the-end prefetch.
    let fill: Bool?
    @State private var nearEnd = false
    private struct Position: Equatable {
        let offset: Int
        let height: CGFloat
        let near: Bool
        let footer: HistoryWindow.Footer
    }
    func body(content: Content) -> some View {
        let track = area == .activity && window != nil
        let enabled =
            (fill ?? nearEnd) && !model.loading && model.displayed == area && model.area == area
            && model.problem.isEmpty && (sessions ? model.tree.more : model.more)
        content
            .onScrollGeometryChange(for: Position.self) { g in
                let height = g.containerSize.height
                let remaining = g.contentSize.height - g.visibleRect.maxY
                return Position(
                    offset: track ? Int(max(0, g.contentOffset.y + g.contentInsets.top).rounded()) : 0,
                    height: track ? height : 0,
                    near: height > 0 && g.contentSize.height > 0 && remaining < min(440, height * 0.8),
                    footer: track && !sessions ? .init(remaining: remaining) : .hidden)
            } action: { _, position in
                if track, position.height > 0 {
                    if !sessions { model.setActivityOffset(CGFloat(position.offset)) }
                    let next = HistoryWindow(offset: position.offset, height: position.height, footer: position.footer)
                    if window?.wrappedValue != next { window?.wrappedValue = next }
                }
                if nearEnd != position.near { nearEnd = position.near }
            }
            .task(id: enabled) {
                guard enabled else { return }
                // A filter change or bookmark restoration can move the viewport
                // before the next layout. Don't paginate that transient position.
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                guard fill ?? nearEnd, !model.loading, model.displayed == area, model.area == area else { return }
                if sessions { await model.loadEarlierSessions() } else { model.refresh(append: true) }
            }
    }
}

extension View {
    func historyPaging(_ model: Workspace, in area: Area, sessions: Bool = false, window: Binding<HistoryWindow>? = nil, fill: Bool? = nil)
        -> some View
    {
        modifier(HistoryPaging(model: model, area: area, sessions: sessions, window: window, fill: fill))
    }
}

// A regular stack keeps hover and accessibility independent of SwiftUI's
// lazy placement. Reserve the exact height of the rows beyond the viewport,
// and move the window in bands so a pixel of scrolling does no layout work.
struct HistoryWindow: Equatable {
    enum Footer {
        case hidden, visible, passed
        static let height: CGFloat = 34
        init(remaining: CGFloat) {
            self = remaining <= 0.5 ? .passed : remaining <= Self.height + 0.5 ? .visible : .hidden
        }
    }
    let start, end: CGFloat
    let height: CGFloat
    let footer: Footer
    init(offset: Int = 0, height: CGFloat = 720, footer: Footer = .hidden) {
        self.height = height
        self.footer = footer
        let band = 180
        let top = max(0, offset / band * band)
        start = CGFloat(max(0, top - band))
        end = CGFloat(top + (offset <= 1 ? 64 : 2 * band)) + height
    }
}

struct Timeline: View {
    let model: Workspace
    private var grouped: Bool { model.activityGrouped }

    struct Day: Identifiable {
        let id: Date
        let label: String
        var rows: ArraySlice<Entry>
    }
    private var days: [Day] {
        let calendar = Calendar.current
        var groups = [Day]()
        var rest = model.rows[...]
        while let first = rest.first {
            let date = first.date
            let items = rest.prefix { calendar.isDate($0.date, inSameDayAs: date) }
            let name =
                calendar.isDateInToday(date)
                ? "Today"
                : calendar.isDateInYesterday(date)
                    ? "Yesterday" : date.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
            groups.append(Day(id: calendar.startOfDay(for: date), label: name, rows: items))
            rest = rest.dropFirst(items.count)
        }
        return groups
    }

    // One stable child per row.
    enum Line: Identifiable {
        enum ID: Hashable { case date(Date), entry(Int64) }
        case header(Date, String)
        case session(SessionRow)
        case event(Entry)
        case picture(Entry)
        var height: CGFloat {
            switch self {
            case .header: return 50
            case .event: return 62
            case .picture: return 114
            case .session(let row):
                if row.leadAt != nil { return 34 }
                if row.entry.headline.isEmpty || row.entry.headline == row.entry.app { return 50 }
                #if RECALL_LARGE_TEXT_TEST
                    return 100
                #else
                    return row.entry.headline.utf8.count > 30 ? 92 : 72
                #endif
            }
        }
        var id: ID {
            switch self {
            case let .header(date, _): .date(date)
            case let .session(row): .entry(row.id)
            case let .event(item), let .picture(item): .entry(item.id)
            }
        }
    }

    var lines: [Line] {
        var result = [Line]()
        for day in days {
            result.append(.header(day.id, day.label))
            if model.displayedFilter == "screenshots" {
                result.append(contentsOf: day.rows.map(Line.picture))
            } else if grouped {
                let rows = SessionRow.rows(day.rows, periods: model.tree.periods)
                result.append(contentsOf: rows.map(Line.session))
            } else {
                result.append(contentsOf: day.rows.map(Line.event))
            }
        }
        return result
    }

    var body: some View { HistoryRows(model: model, lines: lines) }
}

private struct HistoryRows: View {
    typealias Line = Timeline.Line
    let model: Workspace
    let lines: [Line]
    let offsets: [CGFloat]
    @State private var scroll = ScrollPosition(idType: Line.ID.self)
    @State private var window = HistoryWindow()
    @State private var revealed: CGFloat = 0

    init(model: Workspace, lines: [Line]) {
        self.model = model
        self.lines = lines
        var offsets: [CGFloat] = [0]
        offsets.reserveCapacity(lines.count + 1)
        for line in lines { offsets.append(offsets[offsets.count - 1] + line.height) }
        self.offsets = offsets
    }
    private func index(at position: CGFloat) -> Int {
        var lo = 0, hi = lines.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if offsets[mid + 1] <= position { lo = mid + 1 }
            else { hi = mid }
        }
        return lo
    }

    private func cutoff(at height: CGFloat) -> Int {
        let count = index(at: height)
        // Keep a date heading with its first event on the following page.
        if count > 0, case .header = lines[count - 1] { return count - 1 }
        return count
    }

    private func showEarlier() {
        revealed = max(revealed, model.restoredOffset) + 2 * window.height
    }

    @ViewBuilder private func line(_ value: Line) -> some View {
        switch value {
        case let .header(date, label):
            HStack(spacing: 10) {
                Text(label).font(.ui(16, .medium)).tracking(-0.4)
                if Calendar.current.isDateInToday(date) || Calendar.current.isDateInYesterday(date) {
                    Text(date, format: .dateTime.month(.abbreviated).day()).font(.ui(13)).foregroundStyle(Color.muted)
                }
                Rectangle().fill(Color.rule).frame(height: 0.6)
            }.padding(.horizontal, 12).frame(height: 50).background(Color.paper)
        case let .session(row): SessionEntry(model: model, e: row.entry, leadAt: row.leadAt)
        case let .event(e): EventLine(model: model, e: e)
        case let .picture(e): EventLine(model: model, e: e, picture: true)
        }
    }

    var body: some View {
        // All sessions opens with one screen and two full scrolls of actions.
        // A further scroll through the button works as well as a press.
        let overview = model.activityGrouped && model.displayedPeriod == nil && model.displayedFilter == "all" && !model.displayedPinned
        let boundary = max(revealed, model.restoredOffset) + 3 * window.height
        let footer = HistoryWindow.Footer.height, bottom: CGFloat = 12
        let limited = overview && offsets[lines.count] + bottom > boundary + footer
        let count = limited ? cutoff(at: boundary - bottom - footer) : lines.count
        let top = min(count, index(at: window.start)), end = min(count, index(at: window.end) + 1)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Color.clear.frame(height: offsets[top]).accessibilityHidden(true)
                ForEach(lines[top..<end]) { item in
                    // The row height is known. Measure its controls once in the
                    // reserved space instead of sizing the stack around them.
                    Color.clear.frame(height: item.height).overlay(alignment: .leading) { line(item) }
                }
                Color.clear.frame(height: offsets[count] - offsets[end]).accessibilityHidden(true)
                if limited {
                    Color.clear.frame(height: boundary - bottom - offsets[count]).overlay(alignment: .bottom) {
                        if window.footer == .visible {
                            Button("Show earlier", action: showEarlier)
                                .buttonStyle(AthrenButton(height: footer)).disabled(model.loading)
                        }
                    }
                    Color.clear.frame(height: footer).accessibilityHidden(true)
                }
            }.padding(.horizontal, 13).padding(.bottom, bottom)
        }
        .scrollPosition($scroll)
        .historyPaging(model, in: .activity, window: $window, fill: overview ? !limited : nil)
        .onChange(of: window.footer) {
            if limited && window.footer == .passed { showEarlier() }
        }
        .onAppear { if model.restoredOffset > 1 { scroll.scrollTo(y: model.restoredOffset) } }
        .onChange(of: model.revision) {
            revealed = 0
            scroll.scrollTo(y: model.restoredOffset)
        }
        .onChange(of: model.tree.collapsed) {
            let offset = model.layoutOffset
            guard offset > 1 else { return }
            withTransaction(\.scrollContentOffsetAdjustmentBehavior, .disabled) { scroll.scrollTo(y: offset) }
        }
        .onKeyPress(.upArrow) { step(-1, count: count) }
        .onKeyPress(.downArrow) { step(1, count: count) }
        .focusable().focusEffectDisabled()
    }
    func step(_ delta: Int, count: Int) -> KeyPress.Result {
        guard let i = model.rows.firstIndex(where: { $0.id == model.selected?.id }), model.rows.indices.contains(i + delta) else {
            return .ignored
        }
        let next = model.rows[i + delta]
        guard let index = lines.firstIndex(where: { $0.id == .entry(next.id) }) else { return .ignored }
        model.selectVisit(next)
        if index >= count {
            showEarlier()
            scroll.scrollTo(y: max(0, offsets[index + 1] - window.height))
        } else if offsets[index] >= window.start && offsets[index + 1] <= window.end {
            scroll.scrollTo(id: Line.ID.entry(next.id))
        } else {
            scroll.scrollTo(y: offsets[index])
        }
        return .handled
    }
}

struct EventLine: View {
    // Room for one line: "14:44", or "10:44 PM" on a 12-hour Mac.
    static func clock(_ locale: Locale = .autoupdatingCurrent) -> CGFloat {
        Date(timeIntervalSinceReferenceDate: 0).formatted(Date.FormatStyle(locale: locale).hour().minute()).count > 5 ? 64 : 48
    }
    private static let time = clock()
    let model: Workspace
    let e: Entry
    var picture = false
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) var reduce

    var body: some View {
        let active = model.selected?.id == e.id
        Button {
            if NSEvent.modifierFlags.contains(.command) { model.stage(e) } else { model.selectVisit(e) }
        } label: {
            HStack(spacing: 5) {
                Text(e.date, format: .dateTime.hour().minute()).font(.ui(12)).monospacedDigit()
                    .foregroundStyle(active ? Color.ink : Color.muted).frame(width: Self.time, alignment: .leading)
                    .help(e.date.formatted(date: .complete, time: .standard))
                TimelineRow(e: e, active: active, compact: true, drag: { model.drag(e) })
                ScreenshotMark(model: model, entry: e, height: picture ? 96 : 46)
                if model.staged.contains(where: { $0.id == e.id }) {
                    Rune("check", 15).foregroundStyle(Color.moss)
                } else if hover || active {
                    Rune("chevron.right", 11).foregroundStyle(Color.muted).frame(width: 15)
                } else {
                    Color.clear.frame(width: 15, height: 1)
                }
            }.padding(.horizontal, 13).frame(height: picture ? 114 : 62).contentShape(Rectangle())
                .modifier(RecordHighlight(selected: active, hovered: hover, radius: 13))
        }.buttonStyle(TapStyle()).accessibilityAddTraits(active ? .isSelected : [])
            .allowsWindowActivationEvents(true)
            .onHover { hover = $0 }
            .contextMenu { ItemMenu(model: model, e: e) }
    }
}

struct TurnStatus: View {
    let status: String
    var detail = ""
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        let replied = status == "Reply received"
        let failed = status == "Failed"
        HStack(spacing: 5) {
            Image(systemName: replied ? "checkmark.circle.fill" : failed ? "exclamationmark.circle.fill" : "stop.circle")
                .symbolRenderingMode(.hierarchical)
                .symbolEffect(.bounce, options: .nonRepeating, value: reduce ? "" : status)
            if !detail.isEmpty { Text(detail) }
        }
        .font(.ui(13, .medium)).foregroundStyle(replied ? Color.moss : failed ? Color.danger : Color.sub)
        .help(status).accessibilityElement(children: .ignore).accessibilityLabel(Self.spoken(status, detail))
    }
    // The mark's colour says how it ended; the words have to as well.
    static func spoken(_ status: String, _ detail: String) -> String {
        detail.isEmpty ? status : detail.hasPrefix(status) ? detail : status + ", " + detail
    }
}

struct TimelineRow: View {
    let e: Entry
    let active: Bool
    var compact = false
    var drag: (() -> NSItemProvider)?
    private var byline: String {
        if e.kind == "focus" && e.app == e.title { return "App switch" }
        if e.kind == "post", let author = URL(string: e.url)?.pathComponents.dropFirst().first, author != "i" { return "@" + author + "  ·  X" }
        if e.source == "memory" {
            return [e.kind == "correction" ? e.title : e.kindName, e.rejected ? "Dismissed" : e.pinned ? "Remembered" : "Observed"]
                .joined(separator: "  ·  ")
        }
        let site = e.site
        let name = e.kind == "post" ? "X" : site.isEmpty || !e.project.isEmpty ? e.app : site
        let action = e.kind == "voice" || e.kind == "click" ? e.kindName : ""
        return [e.project.hasPrefix(name) || !site.isEmpty && !e.project.isEmpty ? "" : name, e.project, action].filter { !$0.isEmpty }.joined(
            separator: "  ·  ")
    }
    var body: some View {
        HStack(spacing: 11) {
            if let drag, !e.conversation {
                SourceBadge(e: e, size: compact ? 29 : 31).onDrag(drag).help("Drag this reference")
            } else {
                SourceBadge(e: e, size: compact ? 29 : 31)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(compact ? e.activitySubject : e.preview).font(.ui(14.5, e.isPrompt ? .medium : .regular)).tracking(-0.18).lineLimit(1).truncationMode(.tail)
                HStack(spacing: 6) {
                    if let status = e.turn {
                        TurnStatus(status: status, detail: e.title.components(separatedBy: " · ").dropFirst().first ?? "")
                    }
                    Text(byline).font(.ui(12.5)).foregroundStyle(Color.sub).lineLimit(1)
                    if e.shared { Rune("link", 13).foregroundStyle(Color.steel) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if e.pinned { Rune("bookmark", 13).foregroundStyle(Color.steel) }
            if !compact {
                Text(e.date, format: .dateTime.hour().minute()).font(.ui(12)).monospacedDigit().foregroundStyle(Color.muted)
                    .fixedSize().help(e.date.formatted(date: .complete, time: .standard))
            }
        }.padding(.horizontal, compact ? 0 : 12).frame(height: 58).contentShape(Rectangle())
    }
}
