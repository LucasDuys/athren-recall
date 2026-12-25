import SwiftUI

// A session ends at the prompt. Earlier visible actions are context in time.
// The inspector alone shows which sources actually made it into that draft.
struct WorkSession: Identifiable {
    let lead: Entry
    let preceding: ArraySlice<Entry>
    var id: Int64 { lead.id }
    static let maximumSpan: Int64 = 20 * 60_000

    static func group(_ day: ArraySlice<Entry>, periods: [WorkPeriod] = []) -> [WorkSession] {
        var rest = day, result = [WorkSession]()
        var known = periods[...]
        while let lead = rest.popFirst() {
            while let first = known.first, (first.firstAt, first.firstId) > (lead.at, lead.id) { known = known.dropFirst() }
            let period = known.first.flatMap { $0.contains(lead) ? $0 : nil }
            let first = rest.startIndex
            var last = lead.at
            while let next = rest.first {
                if let period {
                    if !period.contains(next) { break }
                } else if next.isPrompt || last - next.at > 8 * 60_000 || lead.at - next.at > maximumSpan { break }
                last = next.at
                rest = rest.dropFirst()
            }
            result.append(WorkSession(lead: lead, preceding: day[first..<rest.startIndex]))
        }
        return result
    }
}

struct HourMap: View {
    let model: Workspace
    @State private var hovered: Int?
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) var reduce

    var body: some View {
        let values = model.summary.hours
        let peak = Double(max(1, values.max() ?? 1))
        let end = Date(timeIntervalSince1970: Double(model.summary.asOf) / 1000)
        let active = hovered.flatMap { values.indices.contains($0) ? $0 : nil } ?? values.indices.first { interval($0, end) == model.hour }
        let count = active.map { values[$0] } ?? values.reduce(0, +)
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 3) {
                if let active {
                    let range = interval(active, end)
                    Text(range.start, format: .dateTime.hour().minute())
                    Text("–")
                    Text(range.end, format: .dateTime.hour().minute())
                } else {
                    Text("Last 24 hours")
                }
                Spacer(minLength: 0)
                Text(count.formatted()).foregroundStyle(Color.muted).monospacedDigit()
                    .accessibilityLabel("\(count) events")
                    .contentTransition(.numericText()).animation(reduce ? nil : Motion.arrive(), value: count)
                if model.hour != nil {
                    IconAction("x", "Clear hour", size: 23) { model.selectHour(nil) }
                } else {
                    IconAction("arrow.clockwise", "Refresh sources", size: 23) { model.sync() }
                        .keyboardShortcut("r", modifiers: .command).disabled(model.importing || model.prefs.paused)
                }
            }.font(.ui(12, .medium)).foregroundStyle(Color.sub).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            HStack(spacing: 0) {
                ForEach(values.indices, id: \.self) { i in
                    let section = interval(i, end)
                    let ratio = sqrt(Double(values[i]) / peak)
                    let selected = active == i
                    Button {
                        model.selectHour(model.hour == section ? nil : section)
                    } label: {
                        Meter(height: shown || reduce ? ratio : 0, selected: selected, dim: active != nil && !selected)
                            .animation(reduce ? nil : Motion.arrive(0.43).delay(0.012 * Double(i)), value: shown)
                            .animation(reduce ? nil : Motion.spring, value: ratio)
                            .frame(maxWidth: .infinity).frame(height: 39).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(section.start.formatted(date: .abbreviated, time: .shortened) + " · \(values[i]) events")
                    .accessibilityAddTraits(model.hour == section ? .isSelected : [])
                    .onHover { if $0 { hovered = i } else if hovered == i { hovered = nil } }
                }
            }
        }.onAppear { shown = true }
    }
    private func interval(_ index: Int, _ end: Date) -> DateInterval {
        DateInterval(start: end.addingTimeInterval(Double(index - 24) * 3600), duration: 3600)
    }
}

private struct Meter: View, Animatable {
    var height: Double
    let selected: Bool
    let dim: Bool
    var animatableData: Double {
        get { height }
        set { height = newValue }
    }
    var body: some View {
        Canvas { canvas, size in
            let d = min(4.5, size.width * 0.7)
            let rows = max(1, Int((size.height / 6.45).rounded()))
            for i in 0..<rows {
                let box = CGRect(x: (size.width - d) / 2, y: size.height - d - CGFloat(i) * 6.45, width: d, height: d)
                let square = Path(roundedRect: box, cornerRadius: 1.15)
                let value = min(1, max(0, Double(rows) * height - Double(i)))
                canvas.fill(square, with: .color(Color.ink.opacity(selected ? 0.2 : 0.07)))
                if value > 0 {
                    canvas.fill(square, with: .color((selected ? Color.steel : Color.signal).opacity(value * (dim ? 0.48 : 1))))
                }
            }
        }
    }
}

// A length of time, e.g. "40 s", "6 min".
func duration(_ ms: Int64) -> String {
    let s = Int((Double(abs(ms)) / 1000).rounded())
    return s < 90 ? "\(s) s" : "\((s + 30) / 60) min"
}

// Signed time from a reference event, e.g. "−20 s", "+8 s", "−3 min".
func timeOffset(_ ms: Int64) -> String { (ms <= -500 ? "−" : ms >= 500 ? "+" : "") + duration(ms) }

// Keep each visit directly in the list, including a long expanded session.
// leadAt is the session's last event (its prompt) for the events before it, nil on that row.
struct SessionRow: Identifiable {
    let entry: Entry
    let leadAt: Int64?
    var id: Int64 { entry.id }

    static func rows(_ entries: ArraySlice<Entry>, periods: [WorkPeriod] = []) -> [SessionRow] {
        var visible = [SessionRow]()
        for session in WorkSession.group(entries, periods: periods) {
            visible.append(SessionRow(entry: session.lead, leadAt: nil))
            for item in session.preceding {
                visible.append(SessionRow(entry: item, leadAt: session.lead.at))
            }
        }
        return visible
    }
}

struct SessionEntry: View {
    let model: Workspace
    let e: Entry
    let leadAt: Int64?
    private var lead: Bool { leadAt == nil }
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) var reduce
    private var name: String {
        if e.kind == "post", let author = URL(string: e.url)?.pathComponents.dropFirst().first, author != "i" { return "@" + author }
        if e.isPrompt { return (e.kind == "voice" ? "Dictated in " : "Prompt in ") + e.app }
        if !e.project.isEmpty { return e.project }
        return e.site.isEmpty ? e.app : e.site
    }
    var body: some View {
        let active = model.selected?.id == e.id
        Button {
            if NSEvent.modifierFlags.contains(.command) { model.stage(e) } else { model.selectVisit(e) }
        } label: {
            HStack(alignment: lead ? .top : .center, spacing: 10) {
                if lead {
                    SourceBadge(e: e, size: 27).onDrag { model.drag(e) }.help("Drag this reference")
                } else {
                    HStack(spacing: 7) {
                        Rectangle().fill(Color.rule).frame(width: 1, height: 34)
                        SourceBadge(e: e, size: 20).onDrag { model.drag(e) }.help("Drag this reference")
                    }.padding(.leading, 13)
                }
                ScreenshotMark(model: model, entry: e, height: lead ? 28 : 26)
                if lead {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 7) {
                            Text(name).font(.ui(13.5, .medium)).lineLimit(1)
                            if e.isPrompt && !e.project.isEmpty {
                                Text("/").foregroundStyle(Color.muted)
                                Text(e.project).lineLimit(1).foregroundStyle(Color.sub)
                            }
                            if let status = e.turn {
                                TurnStatus(status: status, detail: e.title.components(separatedBy: " · ").dropFirst().first ?? "")
                            }
                            Spacer(minLength: 2)
                            indicator
                            time
                        }.font(.ui(13)).frame(height: 23)
                        if e.activitySubject != name {
                            Text(e.activitySubject).font(.ui(15)).lineSpacing(2.5).tracking(-0.2)
                                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } else {
                    Text(e.activitySubject).font(.ui(13.5)).lineLimit(1).foregroundStyle(active ? Color.ink : Color.sub)
                    Spacer(minLength: 1)
                    indicator
                    if name != e.preview {
                        Text(name).font(.ui(12)).foregroundStyle(Color.muted).lineLimit(1)
                            .frame(maxWidth: 105, alignment: .trailing)
                    }
                    // Each branch shows how long before the prompt it happened.
                    if let leadAt {
                        Text(timeOffset(e.at - leadAt)).font(.ui(12)).monospacedDigit().foregroundStyle(Color.muted)
                            .frame(minWidth: 42, alignment: .trailing).fixedSize()
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, lead ? 11 : 0)
            .frame(minHeight: 34).contentShape(Rectangle())
            .modifier(RecordHighlight(selected: active, hovered: hovered, radius: lead ? 14 : 9))
        }
        .buttonStyle(TapStyle()).accessibilityAddTraits(active ? .isSelected : [])
        .allowsWindowActivationEvents(true)
        .onHover { hovered = $0 }
        .contextMenu { ItemMenu(model: model, e: e) }
        .help(e.date.formatted(date: .abbreviated, time: .standard) + " · " + e.preview)
    }

    private var time: some View {
        Text(e.date, format: .dateTime.hour().minute()).font(.ui(12)).monospacedDigit()
            .foregroundStyle(Color.muted).fixedSize()
    }
    @ViewBuilder private var indicator: some View {
        if model.staged.contains(where: { $0.id == e.id }) {
            Rune("check", 13).foregroundStyle(Color.moss)
        } else if e.pinned {
            Rune("bookmark", 13).foregroundStyle(Color.steel)
        }
    }
}
