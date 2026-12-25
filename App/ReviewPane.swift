import SwiftUI
import UniformTypeIdentifiers

struct ReviewSwitch: View {
    let model: Workspace
    var compact = false
    @State private var removing = false

    var body: some View {
        Toggle(isOn: Binding(get: { model.prefs.daily_review }, set: { enabled in
            if enabled { model.set { $0.daily_review = true } }
            else { removing = true }
        })) {
            VStack(alignment: .leading, spacing: 3) {
                Text(compact ? "Daily review on this Mac" : "Record decisions on this Mac").font(.ui(14, .medium))
                Text(compact ? "Counts choices and agent lookups without saving what you type."
                    : "Keeps counts, timing and source positions for up to \(min(30, model.prefs.days)) \(model.prefs.days == 1 ? "day" : "days"). Prompts, images and search terms stay out.")
                    .font(.ui(12.5)).foregroundStyle(Color.sub).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.toggleStyle(.switch).controlSize(.small).disabled(model.configuring)
            .alert("Turn off daily review?", isPresented: $removing) {
                Button("Cancel", role: .cancel) {}
                Button("Turn off and delete", role: .destructive) { model.set { $0.daily_review = false } }
            } message: { Text("All saved review counts will be removed. Activity and saved references stay in place.") }
    }
}

struct ReviewPane: View {
    let model: Workspace
    @State private var date = Date()
    @State private var report: ReviewDay?
    @State private var error = ""
    @State private var refresh = UUID()
    @State private var reset = false
    @State private var exporting = false
    @State private var loadedDays: Int?
    @State private var flaggedOnly = false
    @State private var expanded: Int64?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Request: Equatable {
        let date: Date
        let enabled: Bool
        let token: UUID
        let days: Int
    }

    var body: some View {
        let enabled = model.prefs.daily_review
        let request = Request(date: date, enabled: enabled && !model.suspended && !model.clearing, token: refresh, days: model.prefs.days)
        let day = report.flatMap { value in
            request.enabled && loadedDays == request.days && Calendar.current.isDate(date, inSameDayAs: value.date) ? value : nil
        }
        // One scroll owner lets AppKit recycle decisions without dropping
        // earlier rows, resetting disclosure state or paging by hand.
        List {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 8) {
                    Text("Daily review").font(.ui(20, .semibold)).tracking(-0.4)
                    Spacer()
                    if enabled {
                        if let day, !day.events.isEmpty {
                            Button(exporting ? "Preparing…" : "Save day…") { save(day) }
                                .buttonStyle(AthrenButton(height: 30)).disabled(exporting || model.configuring)
                        }
                        DatePicker("Day", selection: $date, in: ...Date(), displayedComponents: .date).labelsHidden().fixedSize()
                        Button { refresh = UUID() } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(AthrenButton(height: 30, inset: 9)).accessibilityLabel("Refresh daily review")
                        Button(role: .destructive) { reset = true } label: { Image(systemName: "trash") }
                            .buttonStyle(AthrenButton(surface: .clear, height: 30, inset: 9))
                            .disabled(exporting).accessibilityLabel("Clear reviews").help("Clear all daily reviews")
                    }
                }
                ReviewSwitch(model: model)
                if enabled {
                    if model.prefs.paused { Text("Recording paused").font(.ui(13)).foregroundStyle(Color.sub) }
                    if !error.isEmpty { Text(error).font(.ui(13)).foregroundStyle(Color.danger) }
                    if let day { results(day) }
                }
            }
            .padding(.top, 24).padding(.bottom, 8)
            .frame(maxWidth: 785, alignment: .leading)
            .frame(maxWidth: .infinity)
            .listRowInsets(EdgeInsets(top: 0, leading: 22, bottom: 0, trailing: 22))
            .listRowSeparator(.hidden)
            if let day {
                ForEach(flaggedOnly ? day.flagged : day.groups, id: \.first?.episode) { group in
                    decision(group)
                        .frame(maxWidth: 785, alignment: .leading)
                        .frame(maxWidth: .infinity)
                        .listRowInsets(EdgeInsets(top: 0, leading: 22, bottom: 0, trailing: 22))
                        .listRowSeparator(.hidden)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .task(id: request) {
            error = ""
            if day == nil { report = nil; flaggedOnly = false; expanded = nil }
            guard request.enabled else { return }
            do {
                let day = try await ReviewDay.load(model.memory, on: date)
                try Task.checkCancellation()
                loadedDays = request.days
                if day.flagged.isEmpty { flaggedOnly = false }
                report = day
            } catch is CancellationError {} catch {
                report = nil
                self.error = "Unable to load daily review. Try refreshing."
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh = UUID() }
        .alert("Delete all daily reviews?", isPresented: $reset) {
            Button("Cancel", role: .cancel) {}
            Button("Delete reviews", role: .destructive) {
                Task {
                    do {
                        let _: Bool = try await model.memory.read("reviewReset")
                        report = nil; refresh = UUID()
                    } catch { self.error = "Couldn't clear the review. Please try again." }
                }
            }
        } message: { Text("Recording remains on. Your history and references stay in place.") }
    }

    private func save(_ day: ReviewDay) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Recall-\(ReviewDay.format.string(from: day.date)).json"
        panel.message = "This creates an unencrypted file with counts and anonymous actions for the selected day."
        guard panel.runModal() == .OK, let url = panel.url, model.prefs.daily_review, !model.suspended, !model.clearing else { return }
        let token = refresh
        exporting = true
        Task {
            defer { exporting = false }
            do {
                let data = try await Task.detached(priority: .utility) { try day.json(detail: true) }.value
                guard token == refresh, model.prefs.daily_review, !model.suspended, !model.clearing, !model.configuring else {
                    error = "Review changed. Save it again."
                    return
                }
                try data.write(to: url, options: .atomic)
            } catch { self.error = "Couldn't save the review. Choose another location." }
        }
    }

    @ViewBuilder private func results(_ day: ReviewDay) -> some View {
        let c = day.summary
        if day.groups.isEmpty {
            Text("No decisions recorded on this day.").font(.ui(14)).foregroundStyle(Color.sub)
        } else {
            HStack(spacing: 12) {
                number("Offers", c["offer"])
                number("Tab Tab presses", c["tab"])
                number("Manual picks", c["manual"])
                number("Auto attempts", c["automatic"])
            }.padding(16).background(Color.wash, in: RoundedRectangle(cornerRadius: 13))
            VStack(spacing: 9) {
                if let attempts = c["attempt"] { line("Verified on first attempt", "\(c["verified", default: 0]) / \(attempts)") }
                if let retry = c["retry"] { line("Verified after Retry", "\(c["retryVerified", default: 0]) / \(retry)") }
                if let auto = c["automatic"] {
                    line("Automatic inserts verified", "\(c["automaticVerified", default: 0]) / \(auto)")
                    line("Changed or undone after automatic insert", "\(c["changedAfterAutomatic", default: 0])")
                }
                if c["offer"] != nil || c["undo"] != nil || c["dismiss"] != nil {
                    line("Dismissed · Undone", "\(c["dismiss", default: 0]) · \(c["undo", default: 0])")
                    line("Removed · Replaced", "\(c["remove", default: 0]) · \(c["swap", default: 0])")
                }
                if let ms = c["p95VerifiedMs"] { line("Time to verification · p95", "\(ms) ms") }
                if let asked = c["askClaude"] {
                    line("Asked Claude · Answered · Timed out · Refused",
                         "\(asked) · \(c["claudeAnswered", default: 0]) · \(c["claudeTimeout", default: 0]) · \(c["claudeRefused", default: 0])")
                }
            }.padding(.horizontal, 4)
            let mcp = ["search", "fetch", "searchDenied", "fetchDenied", "save", "saveDenied"].contains { c[$0] != nil }
            let hook = c["provided"] != nil || c["skipped"] != nil || c["alreadyPresent"] != nil || c["hookError"] != nil
            if mcp || hook {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Agent activity").font(.ui(16, .semibold)).padding(.bottom, 3)
                    if mcp {
                        line("Searches · Fetches", "\(c["search", default: 0]) · \(c["fetch", default: 0])")
                        if let searches = c["search"] { line("Searches followed by a fetch", "\(c["searchesWithFetch", default: 0]) / \(searches)") }
                        line("Empty searches · Refused calls", "\(c["emptySearches", default: 0]) · \(c["searchDenied", default: 0] + c["fetchDenied", default: 0] + c["saveDenied", default: 0])")
                        if c["save"] != nil || c["saveDenied"] != nil { line("Memories proposed", "\(c["save", default: 0])") }
                    }
                    if hook {
                        line("Submit hook · Supplied · Skipped · Failed", "\(c["provided", default: 0]) · \(c["skipped", default: 0] + c["alreadyPresent", default: 0]) · \(c["hookError", default: 0])")
                    }
                }.padding(.horizontal, 4)
            }
            HStack {
                Text("Decisions").font(.ui(16, .semibold))
                Spacer()
                if !day.flagged.isEmpty {
                    Picker("Decisions", selection: $flaggedOnly) {
                        Text("All \(day.groups.count)").tag(false)
                        Text("To review \(day.flagged.count)").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                }
            }
        }
    }

    private func decision(_ group: [ReviewEvent]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let first = group.first {
                let open = expanded == first.episode
                Divider()
                Button {
                    withAnimation(reduceMotion ? nil : Motion.arrive()) { expanded = open ? nil : first.episode }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "chevron.right").font(.ui(11, .semibold)).rotationEffect(.degrees(open ? 90 : 0))
                        Text(Date(timeIntervalSince1970: Double(first.at) / 1000), style: .time)
                            .monospacedDigit()
                        Text(first.origin).lineLimit(1)
                        Spacer()
                        Text(group.last?.label ?? "")
                    }.font(.ui(13.5, .medium))
                }.buttonStyle(AthrenButton(surface: open ? .solid : .clear, height: 34, inset: 9))
                    .accessibilityValue(open ? "Expanded" : "Collapsed")
                if open {
                    ForEach(group, id: \.seq) { event in
                        line(event.label, event.detail).padding(.horizontal, 12).padding(.vertical, 4)
                    }
                }
            }
        }.padding(.bottom, 3)
    }

    private func number(_ label: String, _ value: Int?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(value ?? 0)").font(.ui(24, .semibold)).monospacedDigit()
            Text(label).font(.ui(12.5)).foregroundStyle(Color.sub)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func line(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(Color.sub)
            Spacer()
            Text(value).monospacedDigit()
        }.font(.ui(13.5))
    }
}

private extension ReviewEvent {
    var origin: String {
        switch channel {
        case .agent: return client == .other ? "MCP" : client.name + " · MCP"
        case .hook: return "Submit hook"
        case .voice: return "Dictation"
        case .setup: return "Setup"
        default: return client.name
        }
    }

    var detail: String {
        var parts = [String]()
        if refs > 0 { parts.append("\(refs) " + (refs == 1 ? "source" : "sources")) }
        if slots != 0 {
            let positions = (0..<16).compactMap { slots & (1 << $0) != 0 ? String($0 + 1) : nil }
            parts.append("№ " + positions.joined(separator: ", "))
        }
        if ms > 0 { parts.append("\(ms) ms") }
        return parts.joined(separator: " · ")
    }

    var label: String {
        switch action {
        case .offer: return "Offered"
        case .tab: return "Accepted with Tab Tab"
        case .manual: return "Manual selection"
        case .automatic: return "Automatic attempt"
        case .attempt: return "Insertion attempted"
        case .verified: return "Verified in draft"
        case .unverified: return "Unverified"
        case .failed: return "Insert failed"
        case .retry: return "Retry"
        case .retryVerified: return "Retry verified"
        case .retryUnverified: return "Retry unverified"
        case .undo: return "Undone"
        case .dismiss: return "Dismissed"
        case .edit: return "Continued typing"
        case .timeout: return "Expired"
        case .choose: return "Selected"
        case .remove: return "Removed"
        case .swap: return "Replaced"
        case .add: return "Added a source"
        case .routeAuto: return "Routed automatically"
        case .routeManual: return "Destination chosen"
        case .routeChoice: return "Destination offered"
        case .noMatch: return "No match"
        case .openReview: return "Opened sources"
        case .askClaude: return "Asked Claude"
        case .claudeAnswered: return refs == 0 ? "Claude found nothing" : "Claude answered"
        case .claudeTimeout: return "Claude timed out"
        case .claudeRefused: return "Claude unavailable"
        case .search: return refs == 0 ? "No results" : "Searched"
        case .fetch: return "Evidence returned"
        case .save: return "Memory proposed"
        case .searchDenied, .fetchDenied, .saveDenied: return "Tool refused"
        case .provided: return "Hook supplied context"
        case .skipped: return "Hook skipped"
        case .alreadyPresent: return "Already attached"
        case .hookError: return "Hook failed"
        case .started: return "Started setup"
        case .practiced: return "Tried sample"
        case .completed: return "Finished setup"
        }
    }
}
