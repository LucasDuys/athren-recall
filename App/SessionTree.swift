import Foundation
import Observation

struct WorkPeriod: Identifiable, Decodable, Equatable {
    let firstAt: Int64
    let firstId: Int64
    let lastAt: Int64
    let lastId: Int64
    let count: Int
    let name: String
    let app: String
    let kind: String
    let origin: String
    var project: String?
    var badge: Entry { Entry(id: lastId, at: lastAt, kind: kind, app: app, url: origin) }
    var date: Date { Date(timeIntervalSince1970: Double(lastAt) / 1000) }
    // A new visit can extend the head without changing the branch.
    var id: Int64 { firstId }
    // Keep what happened and where it happened separate. A project can
    // contain dozens of unrelated sessions with the very same app icon.
    var title: String {
        let subject = Entry.activitySubject(name, kind: kind, app: app)
        if !subject.isEmpty && subject != app { return subject }
        switch kind {
        case "message": return "Messages in \(app)"
        case "mail": return "Email in \(app)"
        case "selection": return "Selection in \(app)"
        default: return app.isEmpty ? "Activity" : app
        }
    }
    var context: String {
        let place = [project ?? "", badge.site, app].first { !$0.isEmpty && $0 != title && !title.hasSuffix("in " + $0) }
        return place.map { time + "  ·  " + $0 } ?? time
    }
    var time: String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
    // When the session ended and how long it ran, e.g. "16:18  ·  6 min".
    var span: String { lastAt - firstAt < 500 ? time : time + "  ·  " + duration(lastAt - firstAt) }
    func contains(_ item: Entry) -> Bool {
        (item.at, item.id) >= (firstAt, firstId) && (item.at, item.id) <= (lastAt, lastId)
    }
    func countLabel(visible: Int, more: Bool) -> String {
        if visible >= count { return count == 1 ? "1 event" : "\(count) events" }
        return more ? "\(count) in session" : "\(visible) of \(count)"
    }
}

// One tree is shared by the full rail and compact switcher. A disclosure
// changes only visible branches. Filtering is owned by Workspace.
@MainActor @Observable final class SessionTree {
    private static let key = "RecallSidebarCollapsed"
    private static let page = 16
    private(set) var periods = [WorkPeriod]()
    private(set) var more = false
    private(set) var opened: Set<Int64> = [0]
    private(set) var selected: Int64 = 0
    private(set) var collapsed = false
    @ObservationIgnored private var preferences: UserDefaults?
    @ObservationIgnored private var requested = page
    @ObservationIgnored private var version = 0
    @ObservationIgnored private var loadedVersion = -1
    @ObservationIgnored private var updated = Date.distantPast
    var current: WorkPeriod? { selected == 0 ? nil : periods.first { $0.id == selected } }

    func restoreLayout(_ defaults: UserDefaults) {
        preferences = defaults
        collapsed = defaults.bool(forKey: Self.key)
    }
    func toggleLayout() {
        collapsed.toggle()
        preferences?.set(collapsed, forKey: Self.key)
    }
    func clear() {
        invalidate()
        periods = []; requested = Self.page; more = false
        selected = 0; opened = [0]
    }
    func invalidate() { version &+= 1 }
    // Older branches have their own cursor. Paging the rail must not cancel
    // or re-read the timeline, change its selection or move the inspector.
    func loadEarlier(_ db: Memory, range: DateInterval?) async throws {
        guard more, let end = periods.last else { return }
        let pending = version
        let batch: [WorkPeriod] = try await db.read("workSessions", [
            "after": range?.start.ms ?? 0, "before": end.firstAt, "beforeId": end.firstId, "limit": Self.page + 1,
        ])
        try Task.checkCancellation()
        guard version == pending, periods.last == end else { return }
        periods.append(contentsOf: batch.prefix(Self.page))
        requested = max(requested, periods.count)
        more = batch.count > Self.page
    }
    func toggle(_ id: Int64) {
        if !opened.insert(id).inserted { opened.remove(id) }
    }
    func select(_ id: Int64) {
        if selected != id { selected = id }
        // A no-op Set.insert still publishes a mutation to every row.
        if !opened.contains(id) { opened.insert(id) }
    }
    func load(_ db: Memory, range: DateInterval?) async throws {
        guard version != loadedVersion || Date().timeIntervalSince(updated) > 60 else { return }
        let pending = version, keep = current
        var items = [WorkPeriod]()
        var end = range?.end.ms ?? 0, cursor: Int64 = 0
        while items.count <= requested || (keep.map { ($0.firstAt, $0.id) < (end, cursor) } ?? false) {
            let batch: [WorkPeriod] = try await db.read("workSessions", [
                "after": range?.start.ms ?? 0, "before": end, "beforeId": cursor, "limit": Self.page + 1,
            ])
            try Task.checkCancellation()
            items.append(contentsOf: batch)
            guard let last = batch.last, batch.count > Self.page else { break }
            end = last.firstAt; cursor = last.firstId
        }
        // Its first item gone (forgotten, or read further), a session keeps its place by its last one.
        let retained = keep.flatMap { old in items.firstIndex { $0.id == old.id } ?? items.firstIndex { $0.lastId == old.lastId } }
        let limit = max(requested, (retained ?? -1) + 1)
        let next = Array(items.prefix(limit))
        if periods != next {
            periods = next
            opened.formIntersection(Set(next.map(\.id)).union([0]))
            if selected != 0 && retained == nil { selected = 0; opened.insert(0) }
            if let retained, items[retained].id != selected { selected = items[retained].id; opened.insert(selected) }
        }
        if more != (items.count > limit) { more = items.count > limit }
        updated = Date()
        loadedVersion = pending
    }
}
