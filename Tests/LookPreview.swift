import AppKit
import SwiftUI

// Pictures of every screen in every state, for looking at them: made-up people, sites and projects only. The window is
// never ordered in, so nothing reaches a display. Run with a home folder of its own (Tests/look.sh does).
@main @MainActor enum LookPreview {
    static let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LOOK_OUT"] ?? ".work/look", isDirectory: true)
    static let only = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("--") }
    #if RECALL_LARGE_TEXT_TEST
    static let tail = "-large"
    #else
    static let tail = ""
    #endif
    static let small = NSSize(width: 1024, height: 654), usual = NSSize(width: 1170, height: 790), wide = NSSize(width: 2560, height: 1300)

    static func main() async {
        guard Memory.home.path.contains("look-home") else { print("Needs its own home folder: Tests/look.sh"); exit(2) }
        NSApplication.shared.setActivationPolicy(.prohibited)
        Assets.register()
        do {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            if CommandLine.arguments.contains("--scroll") { try await LookScroll.run(); exit(0) }
            // "changed" is asked for by name: it shows one round of changes, on the old and on the new code.
            for (name, part) in parts where only.isEmpty ? name != "changed" : only.contains(name) { try await part() }
            exit(0)
        } catch { print("Failed: \(error.localizedDescription)"); exit(1) }
    }
    static let parts: [(String, () async throws -> Void)] = [
        ("activity", activity), ("inspector", inspector), ("library", library), ("memory", memories), ("settings", settings),
        ("states", states), ("sources", sources), ("island", island), ("hint", hint), ("review", review), ("editor", editor), ("shots", shots), ("changed", changed), ("contrast", contrast),
    ]

    // MARK: Drawing

    static func shot<V: View>(_ name: String, _ size: NSSize, wait: Int = 420, _ view: V, ready: (() -> Void)? = nil) async throws {
        try await shot(name, size, [false, true], wait: wait, view, ready: ready)
    }
    static func shot<V: View>(_ name: String, _ size: NSSize, _ looks: [Bool], wait: Int = 420, _ view: V,
                              ready: (() -> Void)? = nil) async throws {
        for dark in looks {
            let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light).frame(width: size.width, height: size.height))
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(wait))
            if let ready { ready(); host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(250)) }
            host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
            precondition(!window.isVisible, "The window must never be shown")
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            else { throw Failure("No bitmap") }
            rep.size = size
            host.cacheDisplay(in: host.bounds, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]) else { throw Failure("No picture") }
            let file = "\(name)-\(dark ? "dark" : "light")\(tail).png"
            try data.write(to: out.appendingPathComponent(file))
            print(file)
            window.close()
        }
    }

    // MARK: Made-up history

    static let now = Date().ms, minute: Int64 = 60_000, hour: Int64 = 3_600_000
    static func store(_ change: (inout Preferences) -> Void = { _ in }) throws -> Memory {
        let memory = try Memory(path: ":memory:", key: String(repeating: "7", count: 64))
        var prefs = Preferences()
        prefs.repositories = []
        change(&prefs)
        let _: Preferences = try memory.request("configure", ["preferences": try prefs.object()])
        Profile.of(memory).writer = ProfileWriter(home: Memory.home, name: "", cli: { nil })
        return memory
    }
    static func workspace(_ memory: Memory) throws -> Workspace {
        let model = try Workspace(memory, sessionAvailable: { true })
        model.trusted = true
        model.dashboardVisible = true
        return model
    }
    static let everyday: [Entry] = [
        Entry(at: 2, kind: "prompt", app: "Claude Code", title: "Claude Code", text: "Make the invoice table scroll under its header, like the page I just had open.", project: "Billing"),
        Entry(at: 3, kind: "page", app: "Google Chrome", title: "Sticky table headers explained", url: "https://css.example/sticky-table-headers", source: "screen"),
        Entry(at: 4, kind: "click", app: "Google Chrome", title: "Invoices", text: "Export", url: "https://app.fabrikam.example/invoices", project: "Billing", source: "screen"),
        Entry(at: 6, kind: "focus", app: "Ghostty", title: "billing / invoices.tsx", source: "screen"),
        Entry(at: 9, kind: "message", app: "WhatsApp", title: "Mira de Wit", text: "Mira: can you send the July numbers before four?\nMe: yes, after lunch", source: "screen"),
        Entry(at: 11, kind: "post", app: "Google Chrome", title: "A table that stays readable at 400 rows", text: "A table that stays readable at 400 rows, with the trick I used for the header.", url: "https://x.com/tabledesigns/status/2130000000000000001", source: "screen"),
        Entry(at: 47, kind: "mail", app: "Google Chrome", title: "Quote for the August order", text: "Hello, attached is the quote we spoke about. Could you confirm by Friday?", url: "https://mail.google.com/mail/u/0/#inbox/1", source: "screen"),
        Entry(at: 49, kind: "page", app: "Google Chrome", title: "Shipping costs per zone", url: "https://docs.fabrikam.example/shipping", source: "screen"),
        Entry(at: 95, kind: "voice", app: "Codex", title: "Codex", text: "Write a test for the case where the zone is empty.", project: "Shipping"),
        Entry(at: 96, kind: "selection", app: "Safari", title: "Zones", text: "Zone 4 covers islands and mountain villages.", url: "https://docs.fabrikam.example/zones", source: "screen"),
        Entry(at: 99, kind: "page", app: "Safari", title: "Zones and surcharges", url: "https://docs.fabrikam.example/zones", source: "screen"),
        Entry(at: 60 * 26, kind: "prompt", app: "Codex", title: "Reply received · 3m 4s", text: "Explain why the import counts the same row twice.", project: "Shipping"),
        Entry(at: 60 * 26 + 2, kind: "page", app: "Google Chrome", title: "Duplicate rows in imports", url: "https://github.com/fabrikam/shipping/issues/12", source: "screen"),
        Entry(at: 60 * 50, kind: "page", app: "Google Chrome", title: "Team calendar", url: "https://calendar.google.com/calendar/u/0/r/week", source: "screen"),
    ]
    static let lengthy: [Entry] = [
        Entry(at: 1, kind: "prompt", app: "Claude Code", title: "Claude Code", text: "Übernimm bitte die Rechtsschutzversicherungsgesellschaften-Übersicht aus dem Donaudampfschifffahrtsgesellschafts-Bericht und passe die Überschriften an die Unternehmenskommunikationsrichtlinien an, damit der Aufsichtsratsvorsitzende sie freigeben kann.", project: "Kundenbeziehungsmanagement-Weiterentwicklung"),
        Entry(at: 2, kind: "page", app: "Google Chrome", title: "Verkehrsinfrastrukturfinanzierungsgesellschaft mbH: Jahresabschlussprüfungsbericht 2025, Anhang 3, Vermögensgegenstände", url: "https://verkehrsinfrastrukturfinanzierungsgesellschaft-berichte.example/jahresabschluss/2025/anhang-3", source: "screen"),
        Entry(at: 3, kind: "click", app: "Google Chrome", title: "Einstellungen", text: "Benachrichtigungseinstellungen für Mehrbenutzerarbeitsbereiche zurücksetzen und erneut bestätigen", url: "https://app.fabrikam.example/einstellungen", source: "screen"),
        Entry(at: 4, kind: "post", app: "Google Chrome", title: "arbeidsongeschiktheidsverzekeringsmaatschappijen_overzicht_definitief_versie_12_kopie.xlsx - Google Sheets", url: "https://x.com/een_heel_lange_naam_die_doorloopt/status/2130000000000000009", source: "screen"),
        Entry(at: 5, kind: "page", app: "Google Chrome", title: "https://intern.fabrikam.example/a/b/c/d/e/f/g?token=none&view=everything&sort=desc&filter=open&page=1", url: "https://intern.fabrikam.example/a/b/c/d/e/f/g?view=everything&sort=desc&filter=open&page=1", source: "screen"),
        Entry(at: 40, kind: "message", app: "WhatsApp", title: "Gemeinschaftsunterkunftsverwaltung Nachbarschaftshilfegruppe Friedrichshain-Kreuzberg", text: "Anneliese: könntest du die Unterlagen mitbringen?", source: "screen"),
        Entry(at: 41, kind: "page", app: "Microsoft Edge", title: "Aansprakelijkheidsverzekering vergelijken voor zelfstandigen zonder personeel in de voedselvoorzieningsketen", url: "https://verzekeringen.example/aansprakelijkheid", source: "screen"),
    ]
    @discardableResult static func fill(_ memory: Memory, _ entries: [Entry]) async throws -> [Entry] {
        var saved = [Entry]()
        for var e in entries.sorted(by: { $0.at > $1.at }) {
            e.at = now - e.at * minute
            guard let item = try await memory.remember(e) else { print("refused:", e.title); continue }
            saved.append(item)
        }
        return saved
    }
    static func picture(_ hue: CGFloat = 0.55) -> Data {
        let image = NSImage(size: NSSize(width: 1440, height: 900), flipped: true) { r in
            NSColor.white.setFill(); r.fill()
            NSColor(white: 0.95, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: 1440, height: 90).fill(); NSRect(x: 0, y: 90, width: 300, height: 810).fill()
            NSColor(white: 0.8, alpha: 1).setFill()
            for i in 0..<16 { NSBezierPath(roundedRect: NSRect(x: 360, y: 150 + i * 42, width: 900 - i % 4 * 130, height: 18), xRadius: 9, yRadius: 9).fill() }
            NSColor(hue: hue, saturation: 0.6, brightness: 0.75, alpha: 1).setFill()
            NSBezierPath(roundedRect: NSRect(x: 360, y: 800, width: 260, height: 64), xRadius: 32, yRadius: 32).fill()
            return true
        }
        return NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .jpeg, properties: [.compressionFactor: 0.8])!
    }
    static func patterns(_ n: Int, long: Bool = false) -> [Pattern] {
        let kinds = [("Component", "Switch"), ("Feature", "Timeline"), ("Motion", "useLiquid"), ("Backend", "rrfFuse"), ("Interaction", "DropdownMenu"), ("Template", "retryQueue"), ("Component", "SaveButton")]
        return (0..<n).map { i in
            let (category, symbol) = kinds[i % kinds.count]
            return Pattern(
                id: "made-up-\(i)", project: long ? "kundenbeziehungsmanagement-weiterentwicklung" : ["billing", "shipping"][i % 2], category: category,
                title: long ? symbol + "MitAusfuehrlicherBenutzerkontensteuerungsbeschreibungUndFehlerbehandlung" : symbol,
                summary: long ? "Zeigt die Benachrichtigungseinstellungen für Mehrbenutzerarbeitsbereiche und behandelt Verbindungsabbrüche während der Datenübertragung." : "Keeps the choice in place while a list reloads.",
                path: long ? "packages/kundenbeziehungsmanagement/components/einstellungen/benachrichtigungen/\(i).tsx" : "components/\(symbol).tsx", symbol: symbol,
                commit: String(repeating: "9", count: 40), version: "2.1.0", link: "file:///made-up/\(i).tsx", preview: "export function \(symbol)() {\n  return null\n}",
                constraints: "", dependencies: ["react", "motion"], line: 12 + i, at: now - Int64(i) * hour)
        }
    }

    // MARK: Screens

    static func activity() async throws {
        let memory = try store()
        let saved = try await fill(memory, everyday)
        Shots.folder = FileManager.default.temporaryDirectory.appendingPathComponent("look-shots-" + UUID().uuidString)
        for e in saved where ["page", "post"].contains(e.kind) { Shots.remember(e, jpeg: picture()); Shots.keep([e]) }
        let model = try workspace(memory)
        model.show(.activity); await model.loaded()
        // Only the importer writes this origin: it adds the mark for an answer that came in.
        for i in model.rows.indices where model.rows[i].title.hasPrefix("Reply received") { model.rows[i].source = "codex" }
        try await shot("activity-usual", usual, Dashboard(model: model))
        try await shot("activity-min", small, Dashboard(model: model))
        try await shot("activity-wide", wide, [false], Dashboard(model: model))
        model.groupActivity(false)
        try await shot("activity-list", usual, Dashboard(model: model))
        model.groupActivity(true)
        if let first = model.tree.periods.first {
            model.filterActivity("all", pinned: false, session: first.id); model.tree.toggle(first.id); await model.loaded()
            try await shot("activity-session", usual, Dashboard(model: model))
        }
        model.toggleSidebar()
        try await shot("activity-narrow", small, Dashboard(model: model))
        model.toggleSidebar()
        model.show(.activity); model.resetActivityFilters(); await model.loaded()
        model.filterActivity("screenshots", pinned: false); await model.loaded()
        try await shot("activity-screenshots", usual, Dashboard(model: model))
        model.resetActivityFilters(); await model.loaded()
        model.staged = Array(model.rows.filter { !$0.conversation }.prefix(2))
        model.message = "Copied"
        try await shot("activity-staged", small, Dashboard(model: model))
        Shots.removeAll()

        let long = try store()
        try await fill(long, lengthy)
        let german = try workspace(long)
        german.show(.activity); await german.loaded()
        try await shot("activity-long", small, Dashboard(model: german))
        german.groupActivity(false)
        try await shot("activity-long-list", small, Dashboard(model: german))
        if let first = german.tree.periods.first {
            german.filterActivity("all", pinned: false, session: first.id); german.tree.toggle(first.id); await german.loaded()
            try await shot("activity-long-session", small, [false], Dashboard(model: german))
        }
    }

    static func inspector() async throws {
        let memory = try store()
        var saved = try await fill(memory, Array(everyday.dropFirst()))
        let sources = saved.filter { ["page", "post"].contains($0.kind) }.suffix(3).map { e in var e = e; e.cue = "0.38 s · the page I just had open"; return e }
        var lead = everyday[0]; lead.at = now - minute
        if let prompt = try await memory.remember(lead, references: Array(sources)) { saved.append(prompt) }
        try await fill(memory, lengthy.map { var e = $0; e.at += 200; return e })
        let model = try workspace(memory)
        model.show(.activity); await model.loaded()
        for kind in ["prompt", "message", "mail", "click", "selection", "focus", "voice"] {
            guard let e = saved.last(where: { $0.kind == kind }) else { continue }
            model.selectVisit(e)
            try await shot("inspector-\(kind)", small, kind == "prompt" ? [false, true] : [false], wait: 700, Dashboard(model: model))
        }
        if let e = model.rows.first(where: { $0.title.hasPrefix("Verkehrs") }) {
            model.selectVisit(e)
            try await shot("inspector-long", small, [false], wait: 700, Dashboard(model: model))
        }
        if let e = saved.last(where: { $0.kind == "page" }) {
            await model.change("reject", e).value; await model.loaded()
            let rejected: Entry? = try await memory.read("get", ["id": e.id], as: Entry?.self)
            if let rejected { model.selected = rejected }
            try await shot("inspector-rejected", small, [false], wait: 700, Dashboard(model: model))
        }
    }

    static func library() async throws {
        let empty = try store()
        let bare = try workspace(empty)
        bare.show(.library); await bare.loaded()
        try await shot("library-empty", small, Dashboard(model: bare))
        let memory = try store()
        let _: Int = try memory.request("patterns", ["root": "/made-up", "patterns": try patterns(21).object()])
        for e in try await fill(memory, everyday) where ["page", "post"].contains(e.kind) { let _: Bool = try memory.request("pin", ["id": e.id]) }
        let model = try workspace(memory)
        for (filter, name) in [("library", "all"), ("interfaces", "ui"), ("features", "features"), ("backend", "backend"), ("inspiration", "web")] {
            model.show(.library, filter: filter); await model.loaded()
            try await shot("library-\(name)", filter == "library" ? usual : small, filter == "library" ? [false, true] : [false], wait: 900, Dashboard(model: model))
        }
        model.show(.library); await model.loaded()
        model.staged = Array(model.rows.prefix(2))
        try await shot("library-staged", small, [false], wait: 900, Dashboard(model: model))
        try await shot("library-actions", NSSize(width: 200, height: 260), LiquidActions(phase: 1, adding: {}, select: { _ in }, onHover: { _ in }).padding(18).background(Color.paper))
        let long = try store()
        let _: Int = try long.request("patterns", ["root": "/made-up", "patterns": try patterns(9, long: true).object()])
        for e in try await fill(long, lengthy) where ["page", "post"].contains(e.kind) { let _: Bool = try long.request("pin", ["id": e.id]) }
        let german = try workspace(long)
        german.show(.library); await german.loaded()
        try await shot("library-long", small, wait: 900, Dashboard(model: german))
        german.show(.library, filter: "inspiration"); await german.loaded()
        try await shot("library-long-web", small, [false], wait: 900, Dashboard(model: german))
    }

    static func memories() async throws {
        let empty = try store()
        let bare = try workspace(empty)
        for (filter, name) in [("profile", "empty"), ("spellings", "empty-dictation"), ("rejected", "empty-dismissed")] {
            bare.show(.memory, filter: filter); await bare.loaded()
            try await shot("memory-\(name)", small, filter == "profile" ? [false, true] : [false], Dashboard(model: bare))
        }
        let memory = try store()
        for (kind, text) in [("preference", "I prefer keyboard shortcuts for frequent actions."), ("decision", "We ship on Tuesdays, never on Fridays."),
                             ("convention", "Table names are singular."), ("rejection", "No pop-ups on the invoice page."), ("person", "Mira de Wit runs the warehouse."),
                             ("preference", "Die Benachrichtigungseinstellungen für Mehrbenutzerarbeitsbereiche sollen immer zuerst mit dem Datenschutzbeauftragten abgestimmt werden, bevor sie freigeschaltet werden.")] {
            let _: Int64 = try await memory.read("saveMemory", ["event": try Entry(kind: kind, title: kind.capitalized, text: text, project: "Billing").object()])
        }
        for (heard, text) in [("fabric am", "Fabrikam"), ("mirror the wit", "Mira de Wit"), ("Donau Dampf Schiff Fahrts Gesellschaft", "Donaudampfschifffahrtsgesellschaft")] {
            let _: Int64 = try await memory.read("saveMemory", ["event": try Entry(kind: "correction", title: heard, text: text).object()])
        }
        for (i, text) in ["I prefer a single moving selection for the tabs.", "We decided to use one search index for the dashboard."].enumerated() {
            _ = try await memory.remember(Entry(at: now - Int64(12 - i) * 1000, kind: "prompt", app: "Codex", text: text, project: "Billing"))
        }
        let model = try workspace(memory)
        model.show(.memory); await model.loaded()
        try await shot("memory-usual", small, Dashboard(model: model))
        if let waiting = model.rows.first(where: { !$0.pinned }) {
            model.selected = waiting
            try await shot("memory-review", small, [false], Dashboard(model: model))
        }
        model.show(.memory, filter: "spellings"); await model.loaded()
        try await shot("memory-dictation", small, Dashboard(model: model))
        if let e = model.rows.first { await model.change("reject", e).value }
        model.show(.memory, filter: "rejected"); await model.loaded()
        try await shot("memory-dismissed", small, [false], Dashboard(model: model))
    }

    static let groups = ["sources", "prompt", "access", "you", "privacy", "review"]
    static func fake(_ names: [String]) throws {
        let bin = Memory.home.appendingPathComponent(".local/bin")
        try? FileManager.default.removeItem(at: bin)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for name in names {
            let file = bin.appendingPathComponent(name)
            try "#!/bin/sh\nexit 1\n".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
    }
    static func pane(_ model: Workspace, _ group: String) -> some View {
        Shell(model: model) { SettingsPane(model: model, group: group).clipShape(RoundedRectangle(cornerRadius: 12)).modifier(SurfaceCard()) }
    }
    static func settings() async throws {
        try fake(["claude", "codex"])
        let memory = try store {
            $0.library = true; $0.repositories = [Memory.home.path + "/dev/billing"]; $0.mcp = true; $0.everywhere = true; $0.agent_memory = true
            $0.excluded_domains = ["bank.example", "verkehrsinfrastrukturfinanzierungsgesellschaft-berichte.example"]; $0.excluded_apps = ["Passwords"]
            $0.auto_send = ["terminal:claude"]
        }
        let model = try workspace(memory)
        model.show(.settings); await model.loaded()
        for group in groups {
            let tall = NSSize(width: 1170, height: ["sources": 1900, "prompt": 1950, "access": 1100][group] ?? 790)
            try await shot("settings-\(group)", tall, wait: 700, pane(model, group))
        }
        for group in groups.prefix(4) { try await shot("settings-\(group)-min", small, [false], wait: 700, pane(model, group)) }
        try await shot("settings-wide", wide, [false], wait: 700, pane(model, "prompt"))
        try fake([])
        let bare = try workspace(try store { $0.replies = true; $0.activity = false; $0.assist = false })
        bare.trusted = false
        bare.show(.settings); await bare.loaded()
        for group in ["sources", "prompt", "access", "privacy"] {
            try await shot("settings-\(group)-bare", NSSize(width: 1024, height: group == "privacy" ? 654 : 1700), [false], wait: 700, pane(bare, group))
        }
    }

    static func states() async throws {
        let empty = try workspace(try store())
        empty.show(.activity); await empty.loaded()
        try await shot("state-empty", small, Dashboard(model: empty))
        for filter in ["prompts", "screenshots"] {
            empty.filterActivity(filter, pinned: false); await empty.loaded()
            try await shot("state-empty-\(filter)", small, [false], Dashboard(model: empty))
        }
        let off = try workspace(try store())
        off.trusted = false
        off.show(.activity); await off.loaded()
        try await shot("state-no-access", small, [false], Dashboard(model: off), ready: { off.trusted = false })
        let blind = try workspace(try store { $0.activity = false })
        blind.show(.activity); await blind.loaded()
        try await shot("state-activity-off", small, [false], Dashboard(model: blind))
        let paused = try workspace(try store { $0.paused = true })
        paused.show(.activity); await paused.loaded()
        try await shot("state-paused", small, [false], Dashboard(model: paused))
        paused.show(.library); await paused.loaded()
        try await shot("state-paused-library", small, [false], Dashboard(model: paused))
        paused.show(.memory); await paused.loaded()
        try await shot("state-paused-memory", small, [false], Dashboard(model: paused))
        let memory = try store()
        try await fill(memory, everyday)
        let model = try workspace(memory)
        model.show(.activity); await model.loaded()
        model.query = "nothing like this"
        try await Task.sleep(for: .milliseconds(200)); await model.loaded()
        try await shot("state-no-match", small, [false], Dashboard(model: model))
        model.query = ""; await model.loaded()
        model.selectDay(Date(timeIntervalSinceNow: -20 * 86_400)); await model.loaded()
        try await shot("state-empty-day", small, [false], Dashboard(model: model))
        model.selectDay(nil); await model.loaded()
        // As Settings > Agent access > Manage shared items > Review does.
        model.show(.settings); await model.loaded()
        if let e = model.rows.first(where: { $0.kind == "page" }) { let _: Bool = try await memory.read("share", ["id": e.id]) }
        model.show(.activity, filter: "shared"); await model.loaded()
        try await shot("state-manage-shared", small, [false], Dashboard(model: model))
        let locked = try Workspace(try store(), sessionAvailable: { false })
        locked.dashboardVisible = true
        locked.watcher.checkSession()
        try await Task.sleep(for: .milliseconds(100))
        try await shot("state-locked", small, [false], Dashboard(model: locked))
        print("locked:", locked.suspended)
        // The status menu is a pop-over: the same words at the same width (Timeline.swift, Shell.header).
    }

    static func references(_ long: Bool = false) -> [Reference] {
        let titles = long ? ["Verkehrsinfrastrukturfinanzierungsgesellschaft mbH: Jahresabschlussprüfungsbericht 2025", "arbeidsongeschiktheidsverzekeringsmaatschappijen_overzicht_definitief", "A table that stays readable at 400 rows"]
            : ["Sticky table headers explained", "Shipping costs per zone", "A table that stays readable at 400 rows"]
        let urls = long ? ["https://verkehrsinfrastrukturfinanzierungsgesellschaft-berichte.example/2025", "https://docs.google.com/spreadsheets/d/1", "https://x.com/tabledesigns/status/1"]
            : ["https://css.example/sticky", "https://docs.fabrikam.example/shipping", "https://x.com/tabledesigns/status/1"]
        return titles.enumerated().map { i, title in
            Reference(entry: Entry(id: Int64(21 + i), at: now - Int64(i + 1) * 4 * minute, kind: i == 2 ? "post" : "page", app: "Google Chrome", title: title, url: urls[i], source: "screen"),
                      label: i == 0 ? "the page I just had open" : "that table", reason: i == 0 ? "Pointer on the table header 4 s · 20 s ago" : "")
        }
    }
    static func sources() async throws {
        let memory = try store()
        try await fill(memory, everyday)
        let model = try workspace(memory)
        func card(_ change: (DraftController) -> Void) -> some View {
            let draft = DraftController(model)
            change(draft)
            return ZStack { Backdrop(); SourceReview(draft: draft) }
        }
        let size = NSSize(width: 620, height: 470)
        try await shot("sources", size, card { $0.prompt = "Use that table"; $0.references = references() })
        try await shot("sources-long", size, [false], card { $0.references = references(true); $0.hint = "Place the cursor at the end of the terminal prompt before inserting." })
        try await shot("sources-none", size, [false], card { $0.hint = "No confident reference. Your draft is unchanged." })
        try await shot("sources-search", size, [false], card { $0.searching = true; $0.options = [] })
        try await shot("sources-choose", NSSize(width: 420, height: 300), ZStack { Backdrop(); DestinationPicker(items: [
            DraftDestination(id: UUID(), app: "Codex", title: "Invoice table", project: "Billing", at: now),
            DraftDestination(id: UUID(), app: "Claude", title: "Rechtsschutzversicherungsgesellschaften-Übersicht überarbeiten", project: "Kundenbeziehungsmanagement-Weiterentwicklung", at: now),
        ], choose: { _ in }, recover: {}, cancel: {}) })
    }

    // Doug and the island on a drawn screen: the notch, everything he says there.
    static func island() async throws {
        func ring(_ r: Reference, _ fit: Double?) -> DockRing { var r = r; r.fit = fit; return DockRing(r) }
        let three = zip(references(), [0.91, 0.84, nil] as [Double?]).map { ring($0, $1) }
        let long = zip(references(true), [0.91, 0.55, nil] as [Double?]).map { ring($0, $1) }
        let quiet = ["Focus a reply box", "Needs Claude Code", "Check your Claude Code login", "Claude Code is at its usage limit", "Conversation changed", "Check the last draft",
                     "The prompt changed. Tap again", "Turn on visible text and prompt history", "Couldn’t read this conversation", "Claude Code and Codex are both at their limit", "Check your Claude Code and Codex logins and limits", "Your text holds a secret. Nothing was sent",
                     "Clear the prompt for another reply", "This post can’t be used"]
        var list: [(String, DockState, String?)] = [
            ("rest", DockState(), nil),
            ("cue", DockState(open: true, card: DockCard(text: "Match found", dismiss: false), phase: "cue", words: "that table"), nil),
            ("ready", DockState(open: true, rings: three, card: DockCard(text: "Add 3", keys: true, dismiss: false), phase: "ready"), nil),
            ("hover", DockState(open: true, rings: three, card: DockCard(text: "Add 3", keys: true, dismiss: false), phase: "ready"), three[0].id),
            ("hover-long", DockState(open: true, rings: long, card: DockCard(text: "Add 3", keys: true, dismiss: false), phase: "ready"), long[0].id),
            ("one", DockState(open: true, rings: [three[0]], card: DockCard(text: "Add " + Ghost.names(references())[0], keys: true, dismiss: false), phase: "ready"), nil),
            ("review", DockState(open: true, rings: [three[0]], card: DockCard(text: "Private message", action: "Review"), phase: "ready"), nil),
            ("check", DockState(open: true, rings: Array(three.prefix(2)), card: DockCard(text: "Check match", action: "Review"), phase: "ready"), nil),
            ("missing", DockState(open: true, rings: Array(three.prefix(2)), card: DockCard(text: "Pictures missing", action: "Retry"), phase: "ready"), nil),
            ("paste", DockState(open: true, rings: Array(three.prefix(2)), card: DockCard(text: "Check paste", action: "Done", dismiss: false), phase: "ready"), nil),
            ("sending", DockState(open: true, rings: Array(three.prefix(2)), card: DockCard(text: "Sending in 3 · Esc", action: "Cancel", dismiss: false), phase: "ready"), nil),
            ("added", DockState(open: true, rings: Array(three.prefix(2)), card: DockCard(text: "Added 2", done: true, action: "Undo", dismiss: false), phase: "ready"), nil),
            ("drafting", .drafting, nil),
            ("phrase", DockState(phrase: PhraseOffer(phrase: "we are high up on the concert budget, note what is left", rest: ", note what is left in a new session and keep the list of what is left", count: 6, share: 1), armed: false), nil),
            ("settings", DockState(open: true, settings: DockSettings(), phase: "settings"), nil),
            ("today", DockState(open: true, settings: DockSettings(tab: "today", today: [DockToday(id: "Claude Code", offered: 12, added: 7, dismissed: 1), DockToday(id: "Codex", offered: 4, added: 2, dismissed: 0)]), phase: "settings"), nil),
            ("today-none", DockState(open: true, settings: DockSettings(tab: "today", today: []), phase: "settings"), nil),
            ("today-off", DockState(open: true, settings: DockSettings(tab: "today"), phase: "settings"), nil),
        ]
        list += quiet.enumerated().map { ("quiet-\($0)", .quiet($1), nil) }
        for (name, state, hover) in list {
            for notch in name == "rest" || name == "ready" || name == "settings" ? [true, false] : [true] {
                let size = CGSize(width: 1512, height: 982)
                let screen = IslandScreen(size: size, visible: CGRect(x: 0, y: 32, width: 1512, height: 950), notch: notch ? CGRect(x: 663, y: 0, width: 185, height: 32) : nil)
                let hovering = DockHover(); hovering.id = hover
                let view = ZStack(alignment: .topLeading) {
                    Color(0xB9CCD6)
                    Rectangle().fill(Color(0xD3DEE4)).frame(height: 32)
                    IslandView(state: state, home: .notch, screen: screen, hover: hovering, gaze: CGPoint(x: 500, y: 800), still: true)
                    if notch { IslandShape(rect: CGRect(x: 663, y: 0, width: 185, height: 32), radius: 9, attached: true).fill(Color(0x2A2A2A)) }
                }.frame(width: size.width, height: size.height, alignment: .topLeading).offset(x: -(1512 - 640) / 2).frame(width: 640, height: 460, alignment: .topLeading).clipped()
                try await shot("island-\(name)\(notch ? "" : "-nonotch")", NSSize(width: 640, height: 460), [true], wait: 120, view)
            }
        }
        let draft = DraftController(try workspace(try store()))
        try await shot("toast", NSSize(width: 520, height: 110), [false], ZStack { Backdrop(); CapsuleBar {
            AthrenMark(singleColor: true).frame(width: 21, height: 21)
            Text("Place the cursor at the end of a supported agent draft.").lineLimit(2).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 430)
            Rune("x", 13)
        }.padding(16) })
        _ = draft
    }

    // What changed, drawn by the old code and by the new.
    static func changed() async throws {
        let off = try workspace(try store { $0.activity = false })
        off.show(.activity); await off.loaded()
        try await shot("changed-activity-off", small, Dashboard(model: off))
        let blind = try workspace(try store())
        blind.show(.activity); await blind.loaded()
        blind.trusted = false
        try await shot("changed-no-access", small, Dashboard(model: blind))
        let shared = try workspace(try store())
        shared.show(.settings); await shared.loaded()
        shared.show(.activity, filter: "shared"); await shared.loaded()
        try await shot("changed-shared", small, Dashboard(model: shared))
        try fake(["claude"])
        let model = try workspace(try store())
        model.show(.settings); await model.loaded()
        try await shot("changed-reply-key", NSSize(width: 1024, height: 900), wait: 700, pane(model, "prompt"))
        let lost = try workspace(try store { $0.activity = false })
        lost.show(.activity); await lost.loaded()
        lost.trusted = false
        try await shot("changed-activity-off-no-access", small, [false], Dashboard(model: lost))
        var old = references()[0]
        old.entry.at = now - 3 * 24 * hour; old.fit = 0.91
        let ring = DockRing(old)
        let long = String(repeating: "and then keep the list of what is left ", count: 6) + "going"
        let list: [(String, DockState, String?)] = [
            ("doug", DockState(open: true, settings: DockSettings(tab: DockSettings.first(nil)), phase: "settings"), nil),
            ("hover", DockState(open: true, rings: [ring], card: DockCard(text: "Add 1", keys: true, dismiss: false), phase: "ready"), ring.id),
            ("phrase", DockState(phrase: PhraseOffer(phrase: long, rest: long, count: 3, share: 1), armed: false), nil),
            ("control-key", .drafting(ReplyKey.named("control")), nil),
        ]
        let size = CGSize(width: 1512, height: 982)
        let screen = IslandScreen(size: size, visible: CGRect(x: 0, y: 32, width: 1512, height: 950), notch: CGRect(x: 663, y: 0, width: 185, height: 32))
        for (name, state, hover) in list {
            let hovering = DockHover(); hovering.id = hover
            let height: CGFloat = name == "doug" ? 420 : name == "hover" ? 330 : 110
            let view = ZStack(alignment: .topLeading) {
                Color(0xB9CCD6)
                Rectangle().fill(Color(0xD3DEE4)).frame(height: 32)
                IslandView(state: state, home: .notch, screen: screen, hover: hovering, gaze: CGPoint(x: 500, y: 800), still: true)
                IslandShape(rect: CGRect(x: 663, y: 0, width: 185, height: 32), radius: 9, attached: true).fill(Color(0x2A2A2A))
            }.frame(width: size.width, height: size.height, alignment: .topLeading).frame(width: size.width, height: height, alignment: .topLeading).clipped()
            // The island is black whatever the look.
            try await shot("changed-\(name)", NSSize(width: size.width, height: height), [true], wait: 200, view)
        }
    }

    static func luminance(_ c: NSColor) -> Double {
        func part(_ v: CGFloat) -> Double { let x = Double(v); return x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * part(c.redComponent) + 0.7152 * part(c.greenComponent) + 0.0722 * part(c.blueComponent)
    }
    static func ratio(_ a: NSColor, _ b: NSColor) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
    // Contrast as drawn: each text colour and each ground, read back from pixels.
    static func contrast() async throws {
        let inks: [(String, Color)] = [("ink", .ink), ("sub", .sub), ("muted", .muted), ("steel", .steel), ("moss", .moss), ("amber", .amber), ("danger", .danger)]
        let grounds: [(String, Color)] = [("paper", .paper), ("wash", .wash), ("sheet", .sheet), ("well", .well), ("hover", .hover)]
        for dark in [false, true] {
            func drawn(_ color: Color) -> NSColor {
                let host = NSHostingView(rootView: color.frame(width: 8, height: 8).environment(\.colorScheme, dark ? .dark : .light))
                host.frame = NSRect(x: 0, y: 0, width: 8, height: 8)
                let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                defer { window.close() }
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.contentView = host
                host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                host.cacheDisplay(in: host.bounds, to: rep)
                return rep.colorAt(x: 4, y: 4)!
            }
            for (name, ink) in inks {
                let row = grounds.map { ground, color in ground + String(format: " %.2f", ratio(drawn(ink), drawn(color))) }
                print("contrast", dark ? "dark " : "light", name, row.joined(separator: "  "))
            }
        }
    }

    // The grey text after the caret, in fields of both looks. Only its label is drawn: its panel is never shown.
    static func hint() async throws {
        for (name, back, ink) in [("white", 0xFFFFFF, 0x1A1A1A), ("paper", 0xFAF9F5, 0x1A1A1A), ("grey", 0x303030, 0xECECEC), ("black", 0x141414, 0xECECEC)] {
            let overlay = GhostOverlay()
            let text = Ghost.label(Ghost.names(Array(references(name == "grey").prefix(2))))
            let field = CGRect(x: 0, y: 0, width: 620, height: 40), caret = CGRect(x: 172, y: 11, width: 1, height: 19)
            guard let frame = overlay.place(text, caret: caret, field: field) else { continue }
            let box = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 56))
            box.wantsLayer = true
            let typed = NSTextField(labelWithString: "Style it like that table")
            typed.font = .systemFont(ofSize: 15); typed.textColor = NSColor(srgbRed: CGFloat(ink >> 16 & 255) / 255, green: CGFloat(ink >> 8 & 255) / 255, blue: CGFloat(ink & 255) / 255, alpha: 1)
            typed.frame = NSRect(x: 12, y: 18, width: 164, height: 19)
            overlay.label.removeFromSuperview()
            overlay.label.frame = frame.offsetBy(dx: 12, dy: 8)
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1280, pixelsHigh: 112, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = box.bounds.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor(srgbRed: CGFloat(back >> 16 & 255) / 255, green: CGFloat(back >> 8 & 255) / 255, blue: CGFloat(back & 255) / 255, alpha: 1).setFill()
            box.bounds.fill()
            NSGraphicsContext.restoreGraphicsState()
            box.addSubview(typed); box.addSubview(overlay.label)
            for view in [typed, overlay.label] {
                let part = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                part.size = view.bounds.size
                view.cacheDisplay(in: view.bounds, to: part)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                part.draw(in: view.frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                NSGraphicsContext.restoreGraphicsState()
            }
            precondition(!overlay.panel.isVisible)
            // The strongest pixel of the letters against the page around them.
            let ground = rep.colorAt(x: 1270, y: 100)!
            var best = 1.0
            for x in stride(from: Int(overlay.label.frame.minX * 2) + 2, to: min(1270, Int(overlay.label.frame.maxX * 2)), by: 1) {
                for y in 20..<92 { if let c = rep.colorAt(x: x, y: y) { best = max(best, ratio(c, ground)) } }
            }
            print("contrast hint on \(name)", String(format: "%.2f", best))
            try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("hint-\(name)\(tail).png"))
            print("hint-\(name)")
        }
    }

    static func review() async throws {
        let memory = try store { $0.daily_review = true; $0.mcp = true }
        for i in 1...9 {
            let actions: [ReviewEvent.Action] = switch i {
            case 2: [.offer, .dismiss]
            case 4: [.offer, .openReview, .remove, .manual, .attempt, .unverified]
            case 5: [.offer, .automatic, .attempt, .verified]
            case 6: [.offer, .automatic, .attempt, .verified, .undo]
            case 7: [.offer, .askClaude, .claudeTimeout]
            case 8: [.search, .fetch]
            default: [.offer, .tab, .attempt, .verified]
            }
            for action in actions {
                let event = ReviewEvent(episode: Int64(i), channel: i == 8 ? .agent : .typing, client: i == 8 ? .claude : .codex, action: action, refs: i == 8 ? 1 : 2, slots: 1, ms: i * 31)
                let _: Bool = try memory.request("reviewRecord", event.fields)
            }
        }
        let model = try workspace(memory)
        model.show(.settings); await model.loaded()
        try await shot("review", NSSize(width: 1170, height: 1000), wait: 900, pane(model, "review"))
        try await shot("review-min", small, [false], wait: 900, pane(model, "review"))
    }

    static func editor() async throws {
        let model = try workspace(try store())
        for (name, e) in [("memory", Entry(kind: "preference")), ("link", Entry(kind: "note", title: "Link")), ("note", Entry(kind: "note")), ("spelling", Entry(kind: "correction"))] {
            try await shot("editor-\(name)", NSSize(width: 482, height: 330), name == "memory" ? [false, true] : [false], EntryEditor(model: model, item: e).background(Color(nsColor: .windowBackgroundColor)))
        }
    }

    static func shots() async throws {
        Shots.folder = FileManager.default.temporaryDirectory.appendingPathComponent("look-shots-" + UUID().uuidString)
        defer { Shots.removeAll() }
        let memory = try store()
        let saved = try await fill(memory, everyday + lengthy.map { var e = $0; e.at += 300; return e })
        for (i, e) in saved.enumerated() where ["page", "post"].contains(e.kind) { Shots.remember(e, jpeg: picture(CGFloat(i % 7) / 7)); Shots.keep([e]) }
        try FileManager.default.createDirectory(at: Shots.folder, withIntermediateDirectories: true)
        for id: Int64 in [9001, 9002] {
            try picture(0.1).write(to: Shots.file(id))
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-Double(id - 9000) * 600)], ofItemAtPath: Shots.file(id).path)
        }
        let model = try workspace(memory)
        model.show(.activity); await model.loaded()
        model.filterActivity("screenshots", pinned: false); await model.loaded()
        try await shot("shots-list", small, wait: 700, Dashboard(model: model))
        if let e = saved.last(where: { $0.kind == "page" }) {
            try await shot("shots-viewer", small, wait: 700, ScreenshotViewer(model: model, shot: .visit(e), close: {}).padding(24).background(Color.sheet))
        }
        if let e = saved.first(where: { $0.title.hasPrefix("Verkehrs") }) {
            try await shot("shots-viewer-long", small, [false], wait: 700, ScreenshotViewer(model: model, shot: .visit(e), close: {}).padding(24).background(Color.sheet))
        }
    }
}
