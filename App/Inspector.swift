import SwiftUI

struct ItemMenu: View {
    let model: Workspace
    let e: Entry
    var body: some View {
        if !e.rejected {
            if e.source == "memory" {
                Button(e.kind == "correction" ? (e.pinned ? "Disable" : "Enable") : (e.pinned ? "Stop using" : "Remember")) {
                    model.change("pin", e)
                }
            } else {
                if e.kind != "revision" { Button(e.pinned ? "Unpin" : "Pin") { model.change("pin", e) } }
                if !e.conversation {
                    Button(model.staged.contains(where: { $0.id == e.id }) ? "Deselect" : "Select reference") { model.stage(e) }
                }
            }
            if e.isPrompt { Button("Copy prompt") { model.copy(e.text) } }
            if !e.conversation { Button("Copy reference") { model.copy(Draft.line(Reference(entry: e))) } }
            if !e.url.isEmpty && !e.conversation {
                Button("Open original") { model.reopen(e) }
                Button("Copy link") { model.copy(e.url) }
            }
            if e.source == "memory" || e.kind == "note" {
                Button("Edit") { model.editing = e }
            }
            Divider()
            if !e.conversation && (e.source != "memory" || e.pinned) && !["mail", "clip", "rejection", "correction", "revision"].contains(e.kind) {
                Button(e.shared ? "Stop sharing with agents" : "Share with agents…") {
                    if e.shared { model.change("share", e) } else { model.confirm(e, op: "share") }
                }
            }
        }
        if e.kind == "revision", let parent = e.parent {
            Button("View current version") { model.inspect(parent) }
        } else {
            Button(e.rejected ? "Restore" : "Dismiss") { model.change("reject", e) }
            Button("Forget…", role: .destructive) { model.confirm(e, op: "forget") }
        }
    }
}

struct Inspector: View {
    let model: Workspace
    let e: Entry
    let showScreenshot: (Entry) -> Void
    @State var attached = [Entry]()
    @State var near = [Entry]()
    @State private var partialMessage: Int64?
    @State var detail: Pattern?
    @State private var versions = [Entry]()
    @State private var showVersions = false
    @State var clip: VisualClip?
    @State var full = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    var date: String { e.date.formatted(.dateTime.day().month(.wide).year().hour().minute()) }
    var isMemory: Bool { e.source == "memory" }
    private var sample: Entry {
        var source = e
        if e.kind == "revision", let detail { source.kind = detail.category.lowercased() }
        return source
    }
    private var versionChoices: some View {
        VStack(spacing: 3) {
            ForEach(versions) { version in
                Button {
                    showVersions = false
                    model.selected = version
                } label: {
                    HStack(spacing: 7) {
                        Rune(version.id == e.id ? "checkmark" : "history", 13)
                        Text(version.earlierCommit.map { "Earlier · " + $0.prefix(8) } ?? "Current")
                            .monospacedDigit().lineLimit(1)
                        Spacer()
                        Text(version.date, format: .dateTime.month(.abbreviated).day().year()).foregroundStyle(Color.sub)
                    }.padding(.horizontal, 10).frame(height: 32).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .background(version.id == e.id ? Color.wash : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityAddTraits(version.id == e.id ? .isSelected : [])
            }
        }.font(.ui(12.5, .medium))
    }
    var title: String {
        if e.isPrompt { return e.title == "Unverified draft" ? e.title : e.kind == "voice" ? "Voice prompt" : "Prompt" }
        if e.kind == "click" { return e.text }
        return e.title.isEmpty ? e.kindName : e.title
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                SourceBadge(e: e, size: 30)
                Text(e.source == "library" ? e.project : e.kind == "post" ? "X" : e.app == "Recall" ? "Athren Recall" : e.app).font(
                    .ui(15, .semibold)
                ).lineLimit(1)
                Spacer(minLength: 4)
                if !e.rejected {
                    if e.kind != "revision" {
                        IconAction(e.pinned ? "bookmark.fill" : "bookmark", e.pinned ? "Unpin" : "Pin") {
                            model.change("pin", e)
                        }
                    }
                    if !e.conversation { IconAction("copy", "Copy reference") { model.copy(Draft.line(Reference(entry: e))) } }
                }
                Menu {
                    ItemMenu(model: model, e: e)
                } label: {
                    Rune("ellipsis", 17).frame(width: 28, height: 30).contentShape(Rectangle())
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More options")
            }.padding(.horizontal, 21).frame(height: 56)
            Rectangle().fill(Color.rule).frame(height: 0.75)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Text(e.date, format: .dateTime.month(.abbreviated).day().hour().minute().second()).font(.ui(12.5)).monospacedDigit()
                                .foregroundStyle(Color.muted)
                            if e.isPrompt { Text(e.kind == "voice" ? "Dictated" : "Prompt").font(.ui(12.5)).foregroundStyle(Color.sub) }
                            if versions.count > 1 {
                                Spacer(minLength: 0)
                                Button {
                                    withAnimation(reduce ? nil : Motion.arrive(0.18)) { showVersions.toggle() }
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(e.kind == "revision" ? "Earlier version" : "Versions (\(versions.count))")
                                        Rune("chevron.down", 12).rotationEffect(.degrees(showVersions ? 180 : 0))
                                    }.font(.ui(12.5, .medium)).foregroundStyle(Color.steel).frame(minHeight: 26).contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityValue(showVersions ? "Expanded" : "Collapsed")
                            }
                        }.help(date)
                        if showVersions && versions.count > 1 { versionChoices.transition(.opacity) }
                        if let status = e.turn { TurnStatus(status: status, detail: e.title).modifier(Arrive(x: 4, y: 0)) }
                        if (!e.isPrompt || title == "Unverified draft") && !(model.displayed == .library && e.webSource) {
                            Text(title).font(.ui(21, .medium)).tracking(-0.45).lineSpacing(1.5).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !e.project.isEmpty && e.source != "library" {
                            HStack(spacing: 6) {
                                Rune("folder", 14); Text(e.project).lineLimit(1)
                            }
                            .foregroundStyle(Color.steel).font(.ui(13, .medium))
                        }
                    }
                    if e.kind == "message" {
                        HStack(spacing: 6) {
                            Rune("lock", 13)
                            Text(e.text.isEmpty ? "Visit only · message text unavailable" :
                                partialMessage == e.id ? "Partial view · some messages unavailable" : "Visible excerpt · time viewed")
                        }.font(.ui(13, .medium)).foregroundStyle(Color.sub)
                    }
                    if e.source == "library" {
                        PatternPlayer(entry: sample).onDrag { model.drag(e) }
                    } else if model.displayed == .library && e.webSource {
                        SavedPageSample(entry: e, clip: model.prefs.visuals && !model.prefs.paused && model.prefs.activity ? clip : nil)
                            .background(Color.wash, in: RoundedRectangle(cornerRadius: 15))
                    }
                    if model.displayed == .activity {
                        ScreenshotButton(model: model, entry: e, show: showScreenshot)
                    }
                    if let detail {
                        PatternDetail(pattern: detail)
                    } else if e.source != "library" && e.kind != "click" && !e.text.isEmpty && e.text != title
                        && !(model.displayed == .library && e.webSource && (e.text == e.url || e.cardTitle == e.text || e.parent != nil))
                    {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(highlight(full ? e.text : String(e.text.prefix(600))))
                                .lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            if e.text.count > 600 {
                                Button(full ? "Show less" : "Read more") { full.toggle() }.buttonStyle(.plain).foregroundStyle(Color.steel)
                            }
                        }.font(.ui(e.isPrompt ? 16.5 : 15)).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let clip, e.kind == "clip" { ClipPlayer(clip: clip) }
                    if let detail, let root = detail.root, model.repositories.contains(root), e.kind != "revision" {
                        Button("Show in Finder") {
                            let folder = URL(fileURLWithPath: root).resolvingSymlinksInPath()
                            let file = folder.appendingPathComponent(detail.path).standardizedFileURL.resolvingSymlinksInPath()
                            guard file.path.hasPrefix(folder.path + "/"), FileManager.default.fileExists(atPath: file.path)
                            else { model.notice("The file is unavailable in this checkout."); return }
                            NSWorkspace.shared.activateFileViewerSelecting([file])
                        }.buttonStyle(AthrenButton())
                    }
                    if let parent = e.parent, e.kind != "revision" {
                        Button {
                            model.inspect(parent)
                        } label: {
                            HStack {
                                Rune("arrow-up-right"); Text("View source prompt")
                            }
                        }.buttonStyle(AthrenButton())
                    }
                    if !attached.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(attached) { item in
                                SourceLink(model: model, entry: item, showScreenshot: showScreenshot).onDrag { model.drag(item) }
                            }
                        }.transition(.opacity.combined(with: .offset(y: 5)))
                    }
                    let others = near.filter { $0.id != e.id && !attached.map(\.id).contains($0.id) }
                    if !others.isEmpty {
                        Rectangle().fill(Color.rule).frame(height: 0.8).padding(.vertical, 4)
                        HStack(spacing: 8) {
                            Text("Nearby actions").font(.ui(14, .medium))
                            Text("\(others.count)").font(.ui(13)).foregroundStyle(Color.sub)
                            Spacer()

                            Rune("hand.draw", 15).frame(width: 26, height: 28).contentShape(Rectangle())
                                .foregroundStyle(Color.sub).accessibilityLabel("Drag nearby actions")
                                .help("Drag a sequence of up to four nearby actions")
                                .onDrag {
                                    let sequence = ([e] + others).filter { !$0.rejected && !$0.personal }.sorted {
                                        abs($0.at - e.at) < abs($1.at - e.at)
                                    }.prefix(Draft.maxReferences).sorted { $0.at < $1.at }
                                    return model.drag(sequence)
                                }
                        }
                        do {
                            VStack(spacing: 5) {
                                ForEach(others) { item in
                                    Button {
                                        model.inspect(item.id)
                                    } label: {
                                        HStack(spacing: 9) {
                                            SourceBadge(e: item, size: 24)
                                            Text(item.preview).font(.ui(13.5)).lineLimit(1)
                                            Spacer(minLength: 0)
                                            // Nearby means 75 s before to 40 s after this event.
                                            Text(timeOffset(item.at - e.at)).font(.ui(12)).monospacedDigit().foregroundStyle(Color.muted)
                                        }.frame(height: 31).contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                        .help(item.date.formatted(date: .omitted, time: .standard))
                                }
                            }.transition(.opacity.combined(with: .offset(y: -5)))
                        }
                    }
                    if e.shared {
                        HStack {
                            Rune("link", 15); Text("Shared with agents")
                        }.foregroundStyle(Color.steel)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(21)
            }
            if model.displayed == .library || e.rejected || !e.url.isEmpty && !e.conversation {
                Rectangle().fill(Color.rule).frame(height: 0.75)
                HStack(spacing: 8) {
                    if e.rejected {
                        Button("Restore") { model.change("reject", e) }.buttonStyle(AthrenButton())
                    } else if !e.url.isEmpty && !e.conversation {
                        Button {
                            model.reopen(e)
                        } label: {
                            HStack(spacing: 8) {
                                Rune("arrow-up-right", 14)
                                Text("Open original")
                            }
                        }.buttonStyle(AthrenButton(height: 35)).fixedSize(horizontal: true, vertical: false)
                        Spacer()
                        Text(e.url).lineLimit(1).truncationMode(.middle).font(.ui(12.5))
                            .foregroundStyle(Color.sub).textSelection(.enabled).help(e.url)
                    } else if e.kind == "note" {
                        Button("Edit note") { model.editing = e }.buttonStyle(AthrenButton(height: 35))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, model.displayed == .library ? 45 : 0).padding(.horizontal, 21).frame(height: 61)
            }
        }.background(Color.paper)
            .task(id: "\(e.id)-\(model.prefs.visuals)-\(model.prefs.activity)-\(model.prefs.paused)-\(model.prefs.library)") {
                do {
                    if e.webSource { clip = nil }
                    if e.kind == "message", !e.text.isEmpty {
                        let data: [String: Bool]? = try await model.memory.read("details", ["id": e.id])
                        try Task.checkCancellation()
                        partialMessage = data?["partial"] == true ? e.id : nil
                    }
                    if e.isPrompt { attached = try await model.memory.read("attached", ["id": e.id]) }
                    if e.source == "library" {
                        detail = try await model.memory.read("details", ["id": e.id])
                        let available: [Entry] = try await model.memory.read("versions", ["id": e.id])
                        try Task.checkCancellation()
                        versions = available
                        if available.isEmpty && e.kind == "revision" { model.selected = model.rows.first { $0.id == e.parent } }
                    }
                    if e.kind == "clip" { clip = try await model.memory.read("details", ["id": e.id]) }
                    if model.displayed == .library && e.webSource && model.prefs.visuals && model.prefs.activity && !model.prefs.paused {
                        let fetched: VisualClip? = try await model.memory.read("webClip", ["id": e.id])
                        try Task.checkCancellation()
                        clip = fetched
                    }
                    try Task.checkCancellation()
                    if e.source != "library" && !isMemory {
                        // Keep the selected visit and its actual references immediate.
                        // A second selection cancels this view's secondary rows.
                        try await Task.sleep(for: .milliseconds(130))
                        let nearby: [Entry] = try await model.memory.read("neighbors", ["id": e.id])
                        try Task.checkCancellation()
                        if model.selected?.id == e.id { near = nearby }
                    }
                } catch { if !Task.isCancelled && model.selected?.id == e.id { model.problem = error.localizedDescription } }
            }
    }
    private func highlight(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        for link in attached {
            let phrase = link.phrase
            if !phrase.isEmpty, let range = result.range(of: phrase, options: .caseInsensitive) {
                result[range].backgroundColor = Color.tintFill
                result[range].foregroundColor = Color.steel
            }
        }
        return result
    }
}

private struct SourceLink: View {
    let model: Workspace
    let entry: Entry
    let showScreenshot: (Entry) -> Void
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(reduce ? nil : Motion.spring) { expanded.toggle() }
                } label: {
                    HStack(spacing: 10) {
                        SourceBadge(e: entry, size: 25)
                        VStack(alignment: .leading, spacing: 4) {
                            if !entry.phrase.isEmpty {
                                HStack(spacing: 8) {
                                    Text("“" + entry.phrase + "”").font(.ui(14, .medium)).foregroundStyle(Color.steel)
                                    if let time = entry.cueSeconds {
                                        Text(time.formatted(.number.precision(.fractionLength(2))) + " s").font(.ui(12)).monospacedDigit()
                                            .foregroundStyle(Color.muted)
                                    }
                                }.lineLimit(1)
                            }
                            Text(entry.preview).font(.ui(13)).lineLimit(2).multilineTextAlignment(.leading).fixedSize(
                                horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        if !expanded { ScreenshotMark(model: model, entry: entry, height: 32) }
                        Rune("chevron-down", 12).rotationEffect(.degrees(expanded ? 180 : 0))
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityValue(expanded ? "Expanded" : "Collapsed")
            }
            if expanded {
                ScreenshotButton(model: model, entry: entry, show: showScreenshot)
                if !entry.url.isEmpty {
                    Button {
                        model.reopen(entry)
                    } label: {
                        HStack(spacing: 7) {
                            Text(entry.url).font(.ui(12.5)).lineLimit(1).truncationMode(.middle); Rune("arrow-up-right", 13)
                        }.foregroundStyle(Color.steel)
                    }.buttonStyle(.plain)
                }
                HStack {
                    Text(entry.date, format: .dateTime.hour().minute().second()).font(.ui(12)).foregroundStyle(Color.sub)
                    Spacer()
                    Button("Inspect") { model.inspect(entry.id) }.buttonStyle(AthrenButton(height: 29, inset: 9))
                }
            }
        }.padding(12).background(Color.wash, in: RoundedRectangle(cornerRadius: 13))
    }
}

struct PatternDetail: View {
    let pattern: Pattern
    @State private var showCode = false
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !pattern.preview.isEmpty {
                Button {
                    withAnimation(reduce ? nil : Motion.spring) { showCode.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Rune("chevron.left.forwardslash.chevron.right", 15)
                        Text(showCode ? "Hide code" : "Show code")
                        Spacer()
                        Rune("chevron.down", 11).rotationEffect(.degrees(showCode ? 180 : 0))
                    }
                }.buttonStyle(AthrenButton(height: 34))
                if showCode {
                    Text(verbatim: pattern.preview).font(.digits(12.5)).lineSpacing(3)
                        .foregroundStyle(Color(0xEBECE9)).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14).background(Color(0x20201F), in: RoundedRectangle(cornerRadius: 12))
                }
            }
            if !pattern.constraints.isEmpty {
                Text(pattern.constraints).lineSpacing(3)
            } else if !pattern.summary.isEmpty && pattern.summary != pattern.path && !pattern.summary.contains("{") {
                Text(pattern.summary).lineSpacing(3)
            }
            Text(pattern.path + " · L" + String(pattern.line)).textSelection(.enabled).font(.digits(12.5)).foregroundStyle(Color.steel)
            let revision = String(pattern.commit.prefix(8))
            Text([pattern.version == revision ? "" : pattern.version, revision].filter { !$0.isEmpty }.joined(separator: " · ")).font(
                .ui(13, .medium))
            if !pattern.dependencies.isEmpty { Text(pattern.dependencies.joined(separator: "   ")).font(.ui(12)).foregroundStyle(Color.sub) }
        }.fixedSize(horizontal: false, vertical: true)
    }
}

struct ClipPlayer: View {
    let clip: VisualClip
    @State var index = 0
    @State var playing = false
    var body: some View {
        if clip.frames.indices.contains(index), let frame = NSImage(data: clip.frames[index]) {
            VStack(spacing: 10) {
                Image(nsImage: frame).resizable().scaledToFit().frame(maxHeight: 190).clipShape(RoundedRectangle(cornerRadius: 10))
                if clip.frames.count > 1 {
                    HStack {
                        IconAction(playing ? "pause" : "play", playing ? "Pause" : "Play") { playing.toggle() }
                        Slider(
                            value: Binding(
                                get: { Double(index) },
                                set: {
                                    index = Int($0); playing = false
                                }), in: 0...Double(max(1, clip.frames.count - 1)), step: 1
                        ).accessibilityLabel("Frame")
                        Text("\(index+1) / \(clip.frames.count)").font(.ui(12)).monospacedDigit()
                    }
                }
            }.task(id: playing) {
                if !playing || clip.frames.count < 2 { return }
                if index == clip.frames.count - 1 { index = 0 }
                while index < clip.frames.count - 1 && index + 1 < clip.offsets.count {
                    let wait = max(0.025, clip.offsets[index + 1] - clip.offsets[index])
                    do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                    index += 1
                }
                playing = false
            }
        }
    }
}
