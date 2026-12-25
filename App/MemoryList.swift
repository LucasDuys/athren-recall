import SwiftUI

extension Entry {
    var memoryType: String {
        switch kind {
        case "correction": "Dictation spelling"
        case "rejection": "Avoid"
        case "convention": "Code convention"
        default: kindName
        }
    }
}
private extension Entry {
    var memoryIcon: String {
        switch kind {
        case "correction": "mic"
        case "person": "person"
        case "decision": "checkmark.seal"
        case "convention": "chevron.left.forwardslash.chevron.right"
        case "term": "textformat"
        case "project": "folder"
        case "rejection": "minus.circle"
        case "preference": "slider.horizontal.3"
        default: logo
        }
    }
    // Saved by an agent through save_recall_memory, tagged with its client.
    var proposal: Bool { source == "memory" && parent == nil && ["Claude Code", "Codex", "Agent"].contains(app) }
    var origin: String {
        if let _ = parent { return app }
        if kind == "correction" { return "Recall dictation" }
        if proposal { return "Proposed by " + app }
        return source == "memory" ? "Added by you" : app
    }
}

struct MemoryList: View {
    let model: Workspace
    @Environment(\.accessibilityReduceMotion) var reduce

    private struct SectionData: Identifiable {
        let id: String
        let rows: [Entry]
    }
    private var groups: [SectionData] {
        let personal = model.displayedFilter == "profile"
        if !personal {
            return [
                SectionData(id: model.displayedFilter == "spellings" ? "Spelling in Recall dictation" : "Dismissed items", rows: model.rows)
            ]
        }
        let split = Dictionary(grouping: model.rows, by: \.pinned)
        return [
            SectionData(id: "For review", rows: split[false] ?? []),
            SectionData(id: "Remembered", rows: split[true] ?? []),
        ].filter { !$0.rows.isEmpty }
    }
    var body: some View {
        let sections = groups
        Group {
            if model.rows.isEmpty {
                empty
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        // Not lazy: lazy item phases and hover updates can re-queue each other forever.
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(sections) { group in
                                HStack(spacing: 10) {
                                    Text(group.id).font(.ui(16, .medium)).tracking(-0.45)
                                    Rectangle().fill(Color.rule).frame(height: 0.6)
                                }.padding(.horizontal, 12).frame(height: 45).id(group.id)
                                ForEach(group.rows) { item in
                                    MemoryLine(model: model, item: item)
                                        .transition(.opacity.combined(with: .offset(x: -6)))
                                }
                            }
                        }.padding(12)
                    }.historyPaging(model, in: .memory)
                        .focusable().focusEffectDisabled()
                        .onKeyPress(.upArrow) { step(-1, sections, reader) }
                        .onKeyPress(.downArrow) { step(1, sections, reader) }
                        .onChange(of: model.revision) {
                            if let first = sections.first { reader.scrollTo(first.id, anchor: .top) }
                        }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func step(_ delta: Int, _ sections: [SectionData], _ reader: ScrollViewProxy) -> KeyPress.Result {
        let rows = sections.flatMap(\.rows)
        guard let i = rows.firstIndex(where: { $0.id == model.selected?.id }), rows.indices.contains(i + delta) else { return .ignored }
        let next = rows[i + delta]
        model.selected = next
        reader.scrollTo(next.id)
        return .handled
    }

    @ViewBuilder private var empty: some View {
        if model.loading {
            ProgressView().controlSize(.small)
        } else if !model.query.isEmpty {
            VStack(spacing: 13) {
                Text("No matching items").font(.ui(17, .medium))
                Button("Clear search") { model.query = "" }.buttonStyle(AthrenButton())
            }
        } else if model.displayedFilter == "rejected" {
            Text("No dismissed items").foregroundStyle(Color.sub)
        } else if model.displayedFilter == "spellings" {
            Text("No spelling rules yet").foregroundStyle(Color.sub)
        } else {
            VStack(alignment: .leading, spacing: 17) {
                Text("What should Recall remember?").font(.ui(23, .medium)).tracking(-0.8)
                ForEach(["preference", "decision", "convention"], id: \.self) { kind in
                    let entry = Entry(kind: kind)
                    Button {
                        model.editing = entry
                    } label: {
                        HStack(spacing: 13) {
                            Rune(entry.memoryIcon, 17)
                            Text(entry.memoryType)
                            Spacer()
                            Rune("plus", 14)
                        }.frame(width: 290)
                    }.buttonStyle(AthrenButton(height: 42, inset: 15)).disabled(model.prefs.paused)
                }
                if !model.prefs.learning {
                    Button("Turn on learning in Settings") { model.show(.settings) }.buttonStyle(.plain).foregroundStyle(Color.steel)
                }
            }
        }
    }
}

private struct MemoryLine: View {
    let model: Workspace
    let item: Entry
    @State private var hovered = false
    var body: some View {
        let selected = item.id == model.selected?.id
        Button {
            model.selected = item
        } label: {
            HStack(spacing: 14) {
                Rune(item.memoryIcon, 17).foregroundStyle(Color.steel)
                    .frame(width: 35, height: 35).background(Color.wash, in: RoundedRectangle(cornerRadius: 11))
                if item.kind == "correction" {
                    HStack(spacing: 11) {
                        Text(item.title).foregroundStyle(Color.sub)
                        Rune("arrow-right", 13).foregroundStyle(Color.muted)
                        Text(item.text).font(.ui(15, .medium))
                    }.lineLimit(2)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.proposal ? item.title + " · " + item.preview : item.preview).font(.ui(15.5, .medium))
                            .tracking(-0.25).lineLimit(2)
                        Text([item.memoryType, item.project, item.origin].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                            .font(.ui(12.5)).foregroundStyle(Color.sub).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if item.kind == "correction" && !item.rejected {
                    Text(item.pinned ? "On" : "Off").font(.ui(12.5, .medium)).foregroundStyle(item.pinned ? Color.moss : Color.sub)
                } else {
                    Rune("chevron.right", 12).foregroundStyle(Color.muted).opacity(selected || hovered ? 1 : 0)
                }
            }.frame(maxWidth: .infinity, minHeight: item.kind == "correction" ? 43 : 54, alignment: .leading)
                .padding(.horizontal, 13).padding(.vertical, 8).contentShape(Rectangle())
                .modifier(RecordHighlight(selected: selected, hovered: hovered, radius: 13))
        }.buttonStyle(TapStyle()).onHover { hovered = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
            .contextMenu { ItemMenu(model: model, e: item) }
    }
}

struct MemoryDetail: View {
    let model: Workspace
    let item: Entry
    private var spelling: Bool { item.kind == "correction" }
    private var status: String {
        if item.rejected { return "Dismissed" }
        if !model.prefs.learning { return "Learning is off" }
        if model.prefs.paused { return "Recall is paused" }
        if spelling { return item.pinned ? "On for Recall dictation" : "Off for Recall dictation" }
        if !item.pinned { return "Waiting for your approval" }
        if item.kind == "rejection" { return "Saved as a choice to avoid" }
        return item.shared ? "Remembered · Shared with agents" : "Remembered on this Mac"
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Rune(item.memoryIcon, 17)
                Text(item.memoryType).font(.ui(15, .medium))
                Spacer()
                Menu {
                    ItemMenu(model: model, e: item)
                } label: {
                    Rune("ellipsis", 17).frame(width: 28, height: 30)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More options")
            }.padding(.horizontal, 21).frame(height: 56)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 21) {
                    if spelling {
                        VStack(alignment: .leading, spacing: 13) {
                            Text("When I say").font(.ui(13)).foregroundStyle(Color.sub)
                            Text(item.title).font(.ui(21, .medium)).tracking(-0.5).textSelection(.enabled)
                            Divider()
                            Text("Write").font(.ui(13)).foregroundStyle(Color.sub)
                            Text(item.text).font(.ui(21, .medium)).tracking(-0.5).textSelection(.enabled)
                        }.padding(18).background(Color.wash, in: RoundedRectangle(cornerRadius: 15))
                    } else {
                        if item.proposal { Text(item.title).font(.ui(15, .semibold)).textSelection(.enabled) }
                        Text(item.text).font(.ui(21, .medium)).tracking(-0.48).lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    HStack(spacing: 8) {
                        Rune(item.pinned && !item.rejected ? "checkmark.circle" : "circle.dashed", 15)
                        Text(status)
                    }.font(.ui(13.5, .medium)).foregroundStyle(Color.steel)
                    if !item.project.isEmpty {
                        HStack {
                            Rune("folder", 14); Text(item.project)
                        }.font(.ui(13.5))
                    }
                    if let id = item.parent {
                        Button {
                            model.inspect(id)
                        } label: {
                            HStack(spacing: 11) {
                                SourceBadge(e: item, size: 25)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("From \(item.origin)").font(.ui(14, .medium))
                                    Text(item.date, format: .dateTime.day().month().year().hour().minute()).font(.ui(12.5)).foregroundStyle(
                                        Color.sub)
                                }
                                Spacer()
                                Rune("arrow-up-right", 15)
                            }.contentShape(Rectangle())
                        }.buttonStyle(AthrenButton(height: 59)).accessibilityLabel("Open source prompt in Activity")
                    } else if !spelling {
                        Text(item.origin + "  ·  " + item.date.formatted(date: .abbreviated, time: .omitted)).font(.ui(13)).foregroundStyle(
                            Color.sub)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(21)
            }
            Divider()
            HStack(spacing: 9) {
                if item.rejected || item.pinned || spelling {
                    Button("Forget…") { model.confirm(item, op: "forget") }.buttonStyle(AthrenButton(surface: .clear))
                } else {
                    Button("Dismiss") { model.change("reject", item) }.buttonStyle(AthrenButton(surface: .clear))
                }
                Spacer()
                if item.rejected {
                    Button("Restore") { model.change("reject", item) }.buttonStyle(AthrenButton())
                } else {
                    Button("Edit") { model.editing = item }.buttonStyle(AthrenButton())
                    Button(spelling ? (item.pinned ? "Disable" : "Enable") : (item.pinned ? "Stop using" : "Remember")) {
                        model.change("pin", item)
                    }.buttonStyle(AthrenButton(surface: item.pinned ? .pale : .solid))
                }
            }.padding(.horizontal, 16).frame(height: 62)
        }
    }
}
