import SwiftUI

struct SourceReview: View {
    @ObservedObject var draft: DraftController
    @State var expanded: String?
    @Environment(\.accessibilityReduceMotion) var reduce
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                AthrenMark().frame(width: 26, height: 26)
                Text(draft.swapping != nil ? "Replace source" : draft.searching ? "Find a reference" : "Sources").font(.ui(17, .semibold))
                if !draft.destination.isEmpty {
                    Rune("arrow-right", 12).foregroundStyle(Color.muted)
                    Text(draft.destination).font(.ui(14, .medium)).foregroundStyle(Color.sub)
                }
                Spacer()
                IconAction("x", "Close", size: 28) { draft.dismissReview() }.keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 18).frame(height: 54)

            Rectangle().fill(Color.rule).frame(height: 0.65)
            if let change = draft.trayChange {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Remove Recall’s images in \(draft.destination) first").font(.ui(16, .medium))
                    Text(change == .undo ? "Recall can undo the text. Only \(draft.destination) can remove its attachments." :
                        "Recall will reattach available images for the updated sources.")
                        .font(.ui(14)).foregroundStyle(Color.sub).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            } else if draft.searching {
                VStack(spacing: 10) {
                    if let id = draft.swapping, let item = draft.references.first(where: { $0.id == id }) {
                        Text(item.label.isEmpty ? item.title : "“" + item.label + "”").font(.ui(14, .medium)).lineLimit(1)
                    }
                    SearchBar(value: $draft.libraryQuery, placeholder: "Search activity and library", focusOnAppear: true).padding(
                        .horizontal, 14)
                    ScrollView {
                        // Not lazy: lazy item phases and hover updates can re-queue each other forever.
                        VStack(spacing: 0) {
                            ForEach(draft.options) { e in
                                Button {
                                    draft.attach(e)
                                } label: {
                                    TimelineRow(e: e, active: false).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                            if draft.options.isEmpty { Text("No matches").foregroundStyle(Color.muted).padding() }
                        }.padding(.horizontal, 12)
                    }.frame(height: 233)
                }.padding(.top, 13).task(id: draft.libraryQuery) { await draft.search(draft.libraryQuery) }
            } else {
                if draft.references.isEmpty {
                    Text("No sources selected").font(.ui(14)).foregroundStyle(Color.sub).frame(height: 52)
                }
                if !draft.references.isEmpty {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 6) {
                            Text("Selected").font(.ui(13, .medium))
                            Text("\(draft.selected.count) of \(Draft.maxReferences)").font(.ui(12)).foregroundStyle(Color.muted)
                                .monospacedDigit()
                            Spacer()
                            if draft.busy { ProgressView().controlSize(.mini) }
                        }
                        ScrollView {
                            VStack(spacing: 5) {
                                ForEach(draft.references) { ref in
                                    reference(ref).transition(.opacity.combined(with: .offset(y: reduce ? 0 : 7)))
                                }
                            }.padding(1)
                        }.frame(height: draft.references.contains(where: { $0.entry.conversation }) ? 219 :
                            min(219, CGFloat(draft.references.count) * 58 + (expanded == nil ? 0 : 112)))
                    }.padding(.horizontal, 18).padding(.vertical, 13)
                }
            }
            if !draft.hint.isEmpty {
                Text(draft.hint).font(.ui(13, .medium)).foregroundStyle(Color.danger).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.bottom, 12)
            }
            Rectangle().fill(Color.rule).frame(height: 0.7)
            if let change = draft.trayChange {
                HStack {
                    Button("Cancel") { draft.dismissReview() }.buttonStyle(AthrenButton(height: 33))
                    Spacer()
                    Button(change == .undo ? "Images cleared · Undo text" : "Images cleared · Update sources") {
                        draft.confirmTrayCleared()
                    }.buttonStyle(AthrenButton(surface: .solid, height: 35, inset: 14))
                }.padding(.horizontal, 18).frame(height: 64).background(Color.wash)
            } else {
                sourceActions
            }
        }.frame(width: 540)
            .foregroundStyle(Color.ink).font(.ui()).tint(.steel)
            .background(Color.paper)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(
                    contrast == .increased ? Color.muted : Color.ink.opacity(0.13), lineWidth: 1))
            .animation(reduce ? nil : .spring(duration: 0.38, bounce: 0.09), value: expanded)
            .animation(reduce ? nil : .spring(duration: 0.37, bounce: 0.1), value: draft.references.map(\.id))
    }

    private var sourceActions: some View {
        HStack(spacing: 9) {
            if draft.searching {
                Button("Back") { draft.sourcePicker() }.buttonStyle(AthrenButton(height: 33))
            } else {
                Button {
                    draft.sourcePicker()
                } label: {
                    HStack(spacing: 6) {
                        Rune("search", 14); Text("Find a reference")
                    }
                }.buttonStyle(AthrenButton(height: 33)).keyboardShortcut("f", modifiers: .command)
            }
            if draft.canUndo { Button("Undo") { draft.undo() }.buttonStyle(AthrenButton()) }
            Spacer()
            Button {
                draft.commit()
            } label: {
                HStack(spacing: 11) {
                    Text(draft.canUndo ? "Update sources" : draft.destination.isEmpty ? "Insert" : "Insert in " + draft.destination)
                    Text("⌘↩").font(.ui(13)).opacity(0.7)
                }
            }.buttonStyle(AthrenButton(surface: .solid, height: 35, inset: 14)).disabled(!draft.available || draft.searching)
                .keyboardShortcut(.return, modifiers: .command)
        }.padding(.horizontal, 18).frame(height: 64).background(Color.wash)
    }

    private func reference(_ ref: Reference) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Button {
                    draft.toggle(ref.id)
                } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: 5).fill(ref.selected ? Color.steel : Color.paper)
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.steel.opacity(0.3)))
                        if ref.selected { Rune("check", 13).foregroundStyle(Color.paper) }
                    }.frame(width: 18, height: 18)
                }.buttonStyle(.plain).accessibilityLabel(ref.selected ? "Remove source" : "Include source")
                SourceBadge(e: ref.entry, size: 27)
                Button {
                    expanded = expanded == ref.id ? nil : ref.id
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(ref.title).font(.ui(14, .semibold)).lineLimit(1)
                            Text(ref.reason.isEmpty ? ref.label : ref.reason).font(.ui(12, .medium))
                                .foregroundStyle(ref.uncertain ? Color.danger : Color.sub).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if !ref.entry.site.isEmpty { Text(ref.entry.site).font(.ui(12.5)).foregroundStyle(Color.sub).lineLimit(1) }
                        if !ref.entry.conversation { Rune("chevron-down", 14).rotationEffect(.degrees(expanded == ref.id ? 180 : 0)) }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(ref.entry.conversation).accessibilityLabel("Inspect " + ref.title)
            }.frame(height: 50)
            if expanded == ref.id || ref.entry.conversation {
                Text(Draft.line(ref)).textSelection(.enabled).font(.ui(13)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if !ref.alternatives.isEmpty {
                        Menu("Choose another target") {
                            ForEach(ref.alternatives) { option in
                                Button(String((option.entry.text.isEmpty ? option.entry.headline : option.entry.text).prefix(80))) {
                                    draft.choose(option, for: ref.id)
                                }
                            }
                        }.fixedSize()
                    }
                    Button("Replace…") { draft.sourcePicker(replacing: ref.id) }.buttonStyle(AthrenButton(height: 28))
                    if !ref.entry.url.isEmpty && !ref.entry.conversation {
                        Button("Open original") { draft.model.reopen(ref.entry) }.buttonStyle(AthrenButton(height: 28))
                    }
                }.padding(.bottom, 9)
            }
        }.padding(.horizontal, 11).background(ref.selected ? Color.tintFill : Color.wash, in: RoundedRectangle(cornerRadius: 10))
    }
}

struct Wave: View {
    let volumes: [Double]
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(volumes.indices, id: \.self) { i in
                let t = Double(i) / Double(max(1, volumes.count - 1))
                let amp = sin(.pi * t) * min(1.0, volumes[i] * 1.45)
                Capsule().fill(LinearGradient(colors: [Color(0xFFFFFF), Color(0x89C6ED)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 2.6, height: reduce ? 5 : 3 + amp * 19)
                    .opacity(0.45 + 0.55 * sin(.pi * t))
                    .animation(reduce ? nil : .easeOut(duration: 0.095), value: amp)
            }
        }.frame(height: 24).accessibilityHidden(true)
    }
}

struct CapsuleBar<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        HStack(spacing: 10) { content() }
            .font(.ui(13.5, .semibold)).foregroundStyle(.white).buttonStyle(.plain)
            .padding(.horizontal, 13).frame(height: 45)
            .glassEffect(.regular.tint(Color(0x131312).opacity(0.9)).interactive(), in: Capsule())
            .environment(\.colorScheme, .dark)
            .shadow(color: .black.opacity(0.12), radius: 5, y: 3)
            .fixedSize()
    }
}

struct DestinationPicker: View {
    let items: [DraftDestination]
    let choose: (UUID) -> Void
    let recover: () -> Void
    let cancel: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                AthrenMark().frame(width: 19, height: 19)
                Text("Choose an empty draft").font(.ui(14, .medium))
                Spacer()
                Button(action: cancel) { Rune("x", 13).frame(width: 24, height: 24) }
                    .accessibilityLabel("Discard dictation")
            }.padding(.horizontal, 6).padding(.bottom, 5)
            ForEach(items) { item in
                Button { choose(item.id) } label: {
                    HStack(spacing: 10) {
                        SourceBadge(e: Entry(kind: "prompt", app: item.app), size: 24)
                        Text(item.label).lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        Rune("chevron.right", 12).foregroundStyle(Color.sub)
                    }.padding(.horizontal, 10).frame(height: 48).contentShape(Rectangle())
                        .background(Color.well, in: RoundedRectangle(cornerRadius: 11))
                }.accessibilityLabel("Insert in \(item.label)").help(item.label)
            }
            Button("Insert in focused draft", action: recover)
                .foregroundStyle(Color.steel).padding(.horizontal, 9).frame(height: 30)
        }.buttonStyle(TapStyle()).font(.ui(13)).foregroundStyle(Color.ink)
            .padding(12).frame(width: 376).fixedSize(horizontal: false, vertical: true)
            .background(Color.sheet, in: RoundedRectangle(cornerRadius: 21, style: .continuous))
    }
}

struct Indicator: View {
    @ObservedObject var draft: DraftController
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        CapsuleBar {
            switch draft.surface {
            case .listening:
                Button {
                    draft.cancel()
                } label: {
                    Rune("x", 14)
                }.accessibilityLabel("Cancel recording")
                Wave(volumes: draft.volume)
                Button {
                    draft.release()
                } label: {
                    Rune("check", 17).foregroundStyle(Color(0x1C3345)).frame(width: 27, height: 27).background(.white, in: Circle())
                }.accessibilityLabel("Finish recording")
            case .toast:
                AthrenMark(singleColor: true).frame(width: 21, height: 21)
                if let word = draft.correction {
                    Button("Remember   \(word.title) → \(word.text)") { draft.remember(word) }
                        .buttonStyle(TapStyle()).disabled(draft.busy)
                } else {
                    Text(draft.hint).lineLimit(2).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 430)
                    if draft.recoverable {
                        Button("Insert here") { draft.recoverSpeech() }.buttonStyle(AthrenButton(height: 32))
                    }
                }
                Button {
                    draft.cancel()
                } label: {
                    Rune("x", 13)
                }.accessibilityLabel("Dismiss")
            default: EmptyView()
            }
        }.padding(16).fixedSize()
    }
}

struct BadgeStack: View {
    let items: [Entry]
    var body: some View {
        HStack(spacing: -7) {
            ForEach(Array(items.prefix(4).enumerated()), id: \.offset) { idx, item in
                SourceBadge(e: item, size: 21).padding(1).background(Color.paper, in: Circle()).overlay(
                    Circle().strokeBorder(Color(0x253340), lineWidth: 1.2)
                ).zIndex(Double(4 - idx))
            }
        }
    }
}
