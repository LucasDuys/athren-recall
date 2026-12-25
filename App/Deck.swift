import SwiftUI

struct LibraryHeader: View {
    let model: Workspace
    var body: some View {
        HStack(spacing: 12) {
            Menu {
                Button("All projects") { model.filterLibrary("") }
                if !model.libraryProjects.isEmpty { Divider() }
                ForEach(model.libraryProjects, id: \.self) { project in
                    Button(project) { model.filterLibrary(project) }
                }
            } label: {
                HStack(spacing: 7) {
                    Rune("folder", 15)
                    Text(model.libraryProject.isEmpty ? "All projects" : model.libraryProject).font(.ui(14, .medium)).lineLimit(1)
                    Rune("chevron.down", 10)
                }
            }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .foregroundStyle(Color.ink).frame(maxWidth: 320, alignment: .leading)
                .accessibilityLabel("Filter by project").accessibilityValue(
                    model.libraryProject.isEmpty ? "All projects" : model.libraryProject)
            Spacer()
            IconAction("arrow.clockwise", "Refresh sources", size: 26) { model.sync() }.disabled(model.importing || model.prefs.paused)
                .keyboardShortcut("r", modifiers: .command)
        }.padding(.horizontal, 22).frame(height: 55)
    }
}

struct Deck: View {
    let model: Workspace
    @Environment(\.accessibilityReduceMotion) var reduce
    @State private var entered = false
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Not lazy: lazy item phases and hover updates can re-queue each other forever.
                VStack(spacing: 5) {
                    ForEach(model.rows.enumerated(), id: \.element.id) { i, item in
                        LibraryRow(model: model, e: item)
                            .modifier(RowArrival(index: i, visible: entered))
                            .transition(.opacity.combined(with: .offset(x: -10, y: 3)))
                            .contextMenu { ItemMenu(model: model, e: item) }
                    }
                }.padding(.horizontal, 13).padding(.bottom, 14)
                    .animation(reduce ? nil : Motion.spring, value: model.displayedFilter)
            }.historyPaging(model, in: .library)
                .onAppear { entered = true }
                .onChange(of: model.revision, initial: true) {
                    if let id = model.selected?.libraryRowID ?? model.rows.first?.id {
                        proxy.scrollTo(id, anchor: model.rows.first?.id == id ? .top : .center)
                    }
                }
                .onKeyPress(.upArrow) { step(-1, proxy) }
                .onKeyPress(.downArrow) { step(1, proxy) }
                .focusable().focusEffectDisabled()
        }
    }

    private func step(_ delta: Int, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        guard let i = model.rows.firstIndex(where: { $0.id == model.selected?.libraryRowID }), model.rows.indices.contains(i + delta) else {
            return .ignored
        }
        model.selected = model.rows[i + delta]; proxy.scrollTo(model.rows[i + delta].id)
        return .handled
    }
}

private struct LibraryRow: View {
    let model: Workspace
    let e: Entry
    @Environment(\.accessibilityReduceMotion) var reduce
    @Environment(\.colorScheme) var scheme
    @State private var hovered = false
    @State private var frame: NSImage?
    private var active: Bool { model.selected?.libraryRowID == e.id }
    private var chosen: Bool { model.staged.contains(where: { $0.id == e.id }) }
    private var pattern: Bool { e.source == "library" }
    private var headline: String {
        if e.webSource { return e.cardTitle }
        return e.title.isEmpty || e.title == "Reference" ? e.preview : e.title
    }
    private var context: String {
        if pattern {
            let line = String(e.patternFields.summary.prefix(220))
            return line.contains("/") || line.contains("{") || line.contains("=>") ? "" : line
        }
        if e.kind == "post", let url = URL(string: e.url), let handle = url.pathComponents.dropFirst().first, handle != "i" {
            let title = "@" + handle + " on X"
            return title == headline ? "Post " + url.lastPathComponent + "  ·  " + e.date.formatted(date: .abbreviated, time: .omitted) : title
        }
        if e.kind == "clip" { return e.app }
        if !e.site.isEmpty { return e.site }
        return e.date.formatted(date: .abbreviated, time: .shortened)
    }
    var body: some View {
        HStack(spacing: 9) {
            Button {
                if NSEvent.modifierFlags.contains(.command) { model.stage(e) } else { model.selected = e }
            } label: {
                HStack(spacing: 15) {
                    ZStack {
                        if pattern {
                            PatternTile(entry: e, hovered: hovered && !reduce)
                                .frame(width: 149, height: 74).background(Color.wash)
                                .foregroundStyle(Color.ink).environment(\.colorScheme, scheme)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .allowsHitTesting(false)
                        } else if let frame, e.kind == "clip" || model.prefs.visuals && model.prefs.activity && !model.prefs.paused {
                            Image(nsImage: frame).resizable().scaledToFit().frame(width: 149, height: 74)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        } else if e.webSource {
                            WebThumbnail(entry: e, active: hovered && !reduce)
                                .frame(width: 149, height: 74).background(Color.wash)
                                .foregroundStyle(Color.ink).environment(\.colorScheme, scheme)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous)).accessibilityHidden(true)
                        } else {
                            SourceBadge(e: e, size: 30).frame(width: 36)
                        }
                    }.contentShape(Rectangle()).onDrag { model.drag(e) }.help("Drag this reference")
                    VStack(alignment: .leading, spacing: 5) {
                        if e.webSource && frame == nil {
                            HStack(spacing: 7) {
                                Text(e.attribution).font(.ui(13.5, .medium)).lineLimit(1)
                                Text(e.date, format: .dateTime.day().month(.abbreviated)).font(.ui(12)).foregroundStyle(Color.muted)
                            }
                        } else if pattern {
                            Text([e.project, e.kindName].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                                .font(.ui(12)).foregroundStyle(Color.sub).lineLimit(1)
                        }
                        Text(headline).font(.ui(15, .medium)).tracking(-0.2).lineLimit(pattern ? 1 : 2)
                        if (!e.webSource || frame != nil) && !context.isEmpty && context != headline {
                            Text(context).font(.ui(12.5)).foregroundStyle(Color.sub).lineLimit(pattern ? 2 : 1)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if e.pinned { Rune("bookmark.fill", 13).foregroundStyle(Color.steel) }
                }.frame(minHeight: 52).contentShape(Rectangle())
            }.buttonStyle(TapStyle()).accessibilityAddTraits(active ? .isSelected : []).allowsWindowActivationEvents(true)
            Button {
                model.stage(e)
            } label: {
                Rune(chosen ? "check" : "circle", chosen ? 14 : 16)
                    .foregroundStyle(chosen ? Color.keyText : Color.sub)
                    .frame(width: 27, height: 27)
                    .background(chosen ? Color.keyFace : active ? Color.paper : Color.wash, in: Circle())
            }.buttonStyle(TapStyle()).accessibilityLabel(chosen ? "Deselect" : "Select reference").help(
                chosen ? "Deselect" : "Select to drag together")
        }.padding(.leading, 10).padding(.trailing, 13).padding(.vertical, 9)
            .modifier(RecordHighlight(selected: active, hovered: hovered, radius: 14))
            .onHover { hovered = $0 }
            .task(id: "\(e.id)-\(model.inspectorRevision)-\(model.prefs.visuals)-\(model.prefs.activity)-\(model.prefs.paused)") {
                frame = nil
                if e.webSource && model.prefs.visuals && model.prefs.activity && !model.prefs.paused {
                    guard let bytes: Data = try? await model.memory.read("webClip", ["id": e.id, "cover": true], as: Data?.self),
                        !Task.isCancelled
                    else { return }
                    frame = NSImage(data: bytes)
                    return
                }
                guard e.kind == "clip" else { return }
                guard let clip: VisualClip = try? await model.memory.read("details", ["id": e.id]), !clip.frames.isEmpty, !Task.isCancelled
                else { return }
                frame = NSImage(data: clip.frames[clip.frames.count / 2])
            }
    }
}

struct BrowserContent: View {
    let model: Workspace
    @State private var screenshot: Screenshot?
    @Environment(\.accessibilityReduceMotion) var reduce
    @Environment(\.colorSchemeContrast) var contrast
    var body: some View {
        GeometryReader { geo in
            let activity = model.displayed == .activity
            let rail = model.tree.collapsed ? ActivityRail.narrow : ActivityRail.width
            let available = geo.size.width - rail - 32
            let detail = activity ? min(geo.size.width * 0.374, available * 0.48) : geo.size.width * 0.404
            let r = RoundedRectangle(cornerRadius: 18, style: .continuous)
            HStack(spacing: 16) {
                if activity {
                    ActivityRail(model: model).frame(width: rail)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: -7)), removal: .opacity))
                }
                Catalog(model: model) { screenshot = .unlinked($0) }.frame(maxWidth: .infinity)
                    .background(Color.paper, in: r).clipShape(r).overlay { edge(r) }
                if let item = model.selected {
                    ZStack {
                        Group {
                            if model.displayed == .memory && item.source == "memory" {
                                MemoryDetail(model: model, item: item)
                            } else {
                                Inspector(model: model, e: item) { screenshot = .visit($0) }
                            }
                        }.id(model.inspectorRevision).id(item.id)
                            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 8)), removal: .opacity))
                    }
                    .animation(reduce || activity ? nil : Motion.arrive(0.19), value: item.id)
                    .frame(width: min(553, max(348, detail)))
                    .background(Color.paper, in: r).clipShape(r).overlay { edge(r) }
                }
            }.overlay(alignment: .bottomTrailing) {
                if model.displayed == .library { LibraryActions(model: model) }
            }
            .disabled(screenshot != nil).accessibilityHidden(screenshot != nil)
            .overlay {
                if let shot = screenshot, model.showsScreenshots {
                    ScreenshotViewer(model: model, shot: shot) { screenshot = nil }
                }
            }
            .onChange(of: model.selected) { screenshot = nil }
            .onChange(of: model.inspectorRevision) { screenshot = nil }
            .onChange(of: model.displayed) { screenshot = nil }
            .onChange(of: model.displayedFilter) { screenshot = nil }
            .onChange(of: model.showsScreenshots) { screenshot = nil }
        }
    }
    // Increase Contrast draws the card edges that paper on sheet only hints at.
    @ViewBuilder private func edge(_ r: RoundedRectangle) -> some View {
        if contrast == .increased { r.strokeBorder(Color.muted, lineWidth: 1).allowsHitTesting(false) }
    }
}
struct PatternPlayer: View {
    let entry: Entry
    @State private var cycle = 0
    @State private var moved = false
    @Environment(\.accessibilityReduceMotion) var reduce

    var body: some View {
        let plays = entry.kind == "motion"
        Button {
            if plays && !reduce { cycle &+= 1 } else { moved.toggle() }
        } label: {
            ZStack {
                Color.wash
                PatternTile(entry: entry, hovered: moved)
                    .frame(width: 149, height: 74).scaleEffect(1.63)
                    .foregroundStyle(Color.ink).offset(y: -5)
            }
            .frame(height: 164)
            .overlay(alignment: .bottomLeading) {
                Text(entry.sampleLabel).font(.ui(11.5, .medium)).foregroundStyle(Color.sub).padding(.leading, 12).padding(.bottom, 9)
            }
            .overlay(alignment: .bottomTrailing) {
                Rune(plays ? "arrow.clockwise" : "hand.tap", 13)
                    .frame(width: 26, height: 26).background(Color.paper, in: Circle()).padding(8)
            }
            .clipShape(RoundedRectangle(cornerRadius: 13))
            .contentShape(Rectangle())
        }.buttonStyle(TapStyle())
            .accessibilityLabel(plays ? "Replay motion preview" : "Try " + entry.title)
            .help(plays ? "Replay a native example" : "Switch example state")
            .task(id: cycle) {
                guard plays, !reduce else { return }
                moved = false
                do {
                    try await Task.sleep(for: .milliseconds(cycle == 0 ? 260 : 135))
                    moved = true
                    try await Task.sleep(for: .milliseconds(990))
                    moved = false
                } catch { return }
            }
            .transaction { if reduce { $0.disablesAnimations = true } }
    }
}

private struct PatternTile: View {
    let entry: Entry
    let hovered: Bool
    private var symbol: String { entry.patternSymbol }
    private var hasButton: Bool { entry.title.lowercased().contains("button") }
    var body: some View {
        Group {
            if symbol == "useLiquid" || symbol.hasPrefix(".m-liquid") || symbol == ".pill-slider" || symbol == ".tile-fill" {
                TabSample(active: hovered)
            } else if symbol == "Roll" || symbol == ".roll" {
                Text(hovered ? "1,024" : "992").font(.digits(30)).monospacedDigit()
                    .contentTransition(.numericText(countsDown: !hovered))
                    .animation(Motion.spring, value: hovered)
            } else if symbol == "::view-transition-group(*)" {
                ZStack {
                    ForEach(0..<3) { i in
                        RoundedRectangle(cornerRadius: 9).fill(i == 2 ? Color.steel : Color.paper)
                            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.rule.opacity(0.6)))
                            .overlay { if i == 2 { AthrenMark(singleColor: true).foregroundStyle(Color.white).frame(width: 28) } }
                            .frame(width: 77, height: 50).shadow(color: .black.opacity(0.12), radius: 3, y: 2)
                            .rotationEffect(.degrees(Double(i - 1) * (hovered ? 14 : 6)))
                            .offset(x: CGFloat(i - 1) * (hovered ? 28 : 7), y: CGFloat(1 - i) * 3)
                            .animation(Motion.spring.delay(0.045 * Double(i)), value: hovered)
                    }
                }
            } else if symbol == ".m-ring" {
                ZStack {
                    Circle().stroke(Color.steel.opacity(0.5), lineWidth: 1).frame(width: 57, height: 57)
                        .scaleEffect(hovered ? 1.28 : 0.65).opacity(hovered ? 0.1 : 1)
                    Circle().fill(Color.steel.opacity(0.16)).frame(width: 42, height: 42).scaleEffect(hovered ? 1.25 : 0.62)
                    Image(systemName: "cursorarrow").font(.system(size: 20)).offset(x: 6, y: 8)
                }.animation(Motion.spring, value: hovered)
            } else if hasButton || symbol == ".m-press" {
                HStack(spacing: 7) {
                    Rune("plus", 14); Text("Add").font(.ui(14, .medium))
                }
                .foregroundStyle(Color.keyText).frame(width: 87, height: 33)
                .background { RaisedFace(surface: .solid, depth: hovered ? 1 : 0) }
                .offset(y: hovered ? 2 : 0).scaleEffect(hovered ? 0.96 : 1).animation(Motion.arrive(hovered ? 0.09 : 0.16), value: hovered)
            } else if [".m-in", "Tiles"].contains(symbol) {
                VStack(spacing: 6) {
                    ForEach(0..<3) { i in
                        HStack(spacing: 8) {
                            Circle().fill(Color.steel.opacity(0.48)).frame(width: 8, height: 8)
                            Capsule().fill(Color.steel.opacity(0.25)).frame(width: [79, 56, 71][i], height: 6)
                            Spacer()
                        }.padding(.horizontal, 8).frame(width: 115, height: 15).background(Color.paper, in: RoundedRectangle(cornerRadius: 5))
                            .offset(x: hovered ? 6 : -4).animation(Motion.spring.delay(Double(i) * 0.045), value: hovered)
                    }
                }
            } else {
                ControlSample(entry: entry, active: hovered)
            }
        }.accessibilityHidden(true)
    }
}
