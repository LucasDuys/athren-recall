import SwiftUI

struct Dashboard: View {
    @Bindable var model: Workspace
    @Environment(\.accessibilityReduceMotion) var reduce

    var body: some View {
        Group {
            if model.suspended {
                VStack(spacing: 14) {
                    Image(systemName: "lock").font(.system(size: 21)).foregroundStyle(Color.muted).accessibilityHidden(true)
                    Text("Recall is locked").font(.ui(17, .medium))
                    Button("Check again") { model.watcher.checkSession() }.buttonStyle(AthrenButton())
                }.foregroundStyle(Color.ink).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { NativeMaterial().ignoresSafeArea() }
            } else if model.setup != nil || model.repairingAccess {
                SetupView(model: model).transition(.opacity.combined(with: .offset(x: -10)))
            } else {
                Shell(model: model) {
                    Group {
                        if model.displayed == .settings {
                            SettingsPane(model: model).clipShape(RoundedRectangle(cornerRadius: 12)).modifier(SurfaceCard())
                        } else {
                            BrowserContent(model: model)
                        }
                    }.animation(reduce ? nil : Motion.arrive(0.24), value: model.displayed)
                        .modifier(Arrive(delay: 0.055))
                }.transition(.opacity)
            }
        }
        .animation(reduce ? nil : Motion.spring, value: model.setup != nil || model.repairingAccess)
        .sheet(item: $model.editing) { entry in
            EntryEditor(model: model, item: entry)
        }
        .sheet(item: $model.pending) { entry in
            let share = model.pendingAction == "share"
            VStack(alignment: .leading, spacing: 18) {
                Text(share ? "Share this reference?" : "Forget this item?").font(.ui(22, .semibold))
                if share {
                    Text(
                        model.prefs.cross_project
                            ? "Available to connected agents across projects."
                            : model.prefs.everywhere
                                ? "Available to connected agents in its project."
                            : model.prefs.scope.isEmpty
                                ? "Choose an agent project folder in Settings first." : "Available to connected agents in \(model.prefs.scope)."
                    )
                    .foregroundStyle(Color.sub)
                    ScrollView {
                        Text([entry.title, String(entry.text.prefix(650)), entry.url].filter { !$0.isEmpty }.joined(separator: "\n"))
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    }.frame(maxHeight: 168).background(Color.wash, in: RoundedRectangle(cornerRadius: 10))
                } else {
                    Text(
                        entry.source == "library"
                            ? "This removes the component and its saved versions from Recall. Your Git files stay untouched."
                            : "This also removes derived memories and linked items. Athren Recall keeps the original file untouched."
                    )
                    .foregroundStyle(
                        Color.sub)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { model.pending = nil }.keyboardShortcut(.cancelAction).buttonStyle(AthrenButton())
                    if share && model.prefs.scope.isEmpty && !model.prefs.cross_project && !model.prefs.everywhere {
                        Button("Settings") {
                            model.pending = nil; model.showSettings("access")
                        }.buttonStyle(AthrenButton(surface: .solid))
                    } else {
                        Button(share ? "Share reference" : "Forget") {
                            model.change(model.pendingAction, entry); model.pending = nil
                        }.buttonStyle(AthrenButton(surface: share ? .solid : .remove))
                    }
                }
            }.font(.ui()).foregroundStyle(Color.ink).padding(25).frame(width: 474)
        }
        .alert(
            "Athren Recall",
            isPresented: Binding(get: { !model.problem.isEmpty && model.editing == nil }, set: { if !$0 { model.problem = "" } })
        ) {
            Button("OK") { model.problem = "" }
        } message: {
            Text(model.problem)
        }
    }
}

struct EntryEditor: View {
    let model: Workspace
    @State var item: Entry
    private var link: Bool { item.kind == "note" && item.id == 0 && item.title == "Link" }
    private var note: Bool { item.kind == "note" }
    private var correction: Bool { item.kind == "correction" }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(item.id > 0 ? "Edit " + (note ? "reference" : "memory") : link ? "Save link" : note ? "New note" : "New memory").font(
                .ui(21, .semibold))
            if item.id == 0 {
                if !note {
                    Picker("Category", selection: $item.kind) {
                        ForEach(["preference", "term", "person", "project", "decision", "convention", "rejection", "correction"], id: \.self) {
                            k in
                            Text(Entry(kind: k).memoryType).tag(k)
                        }
                    }.frame(width: 300)
                }
                if correction {
                    TextField("Heard as", text: $item.title).textFieldStyle(.roundedBorder)
                } else {
                    if note { TextField(link ? "https://" : "Link (optional)", text: $item.url).textFieldStyle(.roundedBorder) }
                    TextField("Project (optional)", text: $item.project).textFieldStyle(.roundedBorder)
                }
            } else if correction {
                Text("Heard as “\(item.title)”").foregroundStyle(Color.sub)
            }
            if correction {
                TextField("Use this spelling", text: $item.text).textFieldStyle(.roundedBorder)
            } else {
                TextEditor(text: $item.text).scrollContentBackground(.hidden).accessibilityLabel("Text")
                    .font(.ui(15)).frame(height: 106).padding(10)
                    .background(Color.wash, in: RoundedRectangle(cornerRadius: 10))
            }
            if !model.problem.isEmpty { Text(model.problem).font(.ui(13)).foregroundStyle(Color.danger) }
            HStack {
                Spacer()
                Button("Cancel") {
                    model.problem = ""; model.editing = nil
                }.buttonStyle(AthrenButton()).keyboardShortcut(.cancelAction)
                Button("Save") {
                    var saved = item
                    if saved.title.isEmpty { saved.title = note ? "Reference" : saved.kind.capitalized }
                    if !saved.url.isEmpty {
                        guard let url = URL(string: saved.url), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil
                        else { model.problem = "Enter an http or https link."; return }
                    }
                    saved.text = saved.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if saved.text.isEmpty && note { saved.text = saved.url }
                    model.problem = ""; model.save(saved, replacing: model.editing)
                }.buttonStyle(AthrenButton(surface: .solid))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(
                        item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (!note || item.url.isEmpty)
                            || (correction && item.title.isEmpty) || (link && item.url.isEmpty))
            }
        }.font(.ui()).foregroundStyle(Color.ink).padding(25).frame(width: 482)
            .disabled(model.saving).interactiveDismissDisabled(model.saving)
    }
}
