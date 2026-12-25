import AppKit
import AVFoundation
import SwiftUI

@main @MainActor enum Preview {
    static func main() async throws {
        _ = NSApplication.shared
        Assets.register()
        if CommandLine.arguments.contains("--actions") {
            try Interaction.encode(frames: 360, file: "Library-Actions") { ActionPreview(time: $0) }
            return
        }
        if CommandLine.arguments.contains("--interaction") { try Interaction.render(); return }
        if CommandLine.arguments.contains("--typing") { try await typing(); return }
        if CommandLine.arguments.contains("--popup") { try await popup(); return }
        let memory = try Memory(path: ":memory:", key: String(repeating: "9", count: 64))
        if CommandLine.arguments.contains("--daily-review") {
            var prefs = Preferences()
            prefs.daily_review = true; prefs.mcp = true; prefs.repositories = []
            let _: Preferences = try memory.request("configure", ["preferences": try prefs.object()])
            let model = try Workspace(memory)
            let compact = NSSize(width: 1024, height: 654)
            for i in 1...8 {
                let actions: [ReviewEvent.Action] = switch i {
                case 2: [.offer, .dismiss]
                case 4: [.offer, .openReview, .remove, .manual, .attempt, .verified]
                case 5: [.offer, .automatic, .attempt, .verified]
                case 6: [.offer, .automatic, .attempt, .verified, .undo]
                case 8: [.search, .fetch]
                default: [.offer, .tab, .attempt, .verified]
                }
                for action in actions {
                    let event = ReviewEvent(episode: Int64(i), channel: i == 8 ? .agent : .typing,
                                            client: i == 8 ? .claude : .codex, action: action,
                                            refs: i == 8 ? 1 : 2, slots: 1, ms: i * 31)
                    let _: Bool = try memory.request("reviewRecord", event.fields)
                }
            }
            model.dashboardVisible = true
            model.show(.settings)
            await model.loaded()
            model.requestedReview = true
            try await save(Dashboard(model: model), name: "DailyReview")
            model.requestedReview = true
            try await save(Dashboard(model: model), name: "DailyReviewDark", size: compact, dark: true)
            return
        }
        if CommandLine.arguments.contains("--about") { try await about(memory); return }
        let model = try Workspace(memory)
        model.dashboardVisible = true
        if CommandLine.arguments.contains("--setup-pictures") { try await setupPictures(memory); return }
        if CommandLine.arguments.contains("--setup") { try await setup(memory); return }
        let now = Date().ms
        let examples = [
            Entry(
                at: now - 1_000, kind: "voice", app: "Codex", title: "Codex",
                text:
                    "Use that animation on the sidebar. Keep the spacing from the Ops dashboard and match the spring on the button I just showed you.",
                project: "Tandem App"),
            Entry(
                at: now - 10_000, kind: "click", app: "Tandem", title: "Tandem App", text: "Sidebar · Reports",
                url: "https://app.tandem.example/reports", project: "Tandem App", source: "screen"),
            Entry(
                at: now - 19_000, kind: "page", app: "Google Chrome", title: "Operations dashboard · Components",
                url: "https://ops.tandem.example/components", project: "Tandem Ops", source: "screen"),
            Entry(
                at: now - 27_000, kind: "post", app: "Google Chrome", title: "A branching activity timeline with spring transitions",
                url: "https://x.com/floanimates/status/2130000000000000042", source: "screen"),
            Entry(
                at: now - 74_000, kind: "page", app: "Google Chrome", title: "Obsidian UI · Liquid tabs and controls",
                url: "https://www.obsidianui.dev/", source: "screen"),
            Entry(
                at: now - 193_000, kind: "prompt", app: "Claude Code", title: "Claude Code",
                text: "Where do we set the hover duration for the tabs?", project: "Tandem Ops"),
            Entry(
                at: now - 280_000, kind: "page", app: "Google Chrome", title: "Rune Icons · Interface essentials", url: "https://www.runeicons.com/",
                source: "screen"),
            Entry(
                at: now - 580_000, kind: "prompt", app: "Codex", title: "Reply received · 3m 4s",
                text: "Retrieve the ranking pattern from Fernworks and its tradeoffs.", project: "Fernworks"),
            Entry(at: now - 640_000, kind: "focus", app: "Terminal", title: "Fernworks / ranking", project: "Fernworks", source: "screen"),
            Entry(
                at: now - 810_000, kind: "prompt", app: "Codex", title: "Codex", text: "I prefer a single moving selection for the tabs.",
                project: "Tandem Ops"),
        ]
        var included = [Entry]()
        // Use the ordinary live ingestion window. Appending view-only rows
        // gives the sidebar and the timeline different session boundaries.
        for var e in examples.reversed() {
            e.at = now - (now - e.at) / 16
            if let r = try await memory.remember(e, references: e.kind == "voice" ? included : []) {
                if r.kind == "post" { let _: Bool = try memory.request("pin", ["id": r.id]) }
                if r.kind == "post" || r.kind == "click" {
                    var source = r
                    source.cue = r.kind == "post" ? "0.38 s · that animation" : "2.12 s · sidebar"
                    included.append(source)
                }
            }
        }
        model.show(.activity)
        await model.loaded()
        precondition(model.tree.periods.count >= 4 && model.rows.count == examples.count)
        let view = Shell(model: model) { BrowserContent(model: model) }
        try await save(view, name: "Activity")
        try await save(view, name: "Dark", dark: true)
        // Material, Reduce Transparency and Increase Contrast, whatever this Mac is set to.
        // Offscreen there is no desktop behind the window, so the material shows its base tint.
        try await save(view.environment(\._accessibilityReduceTransparency, false), name: "Material")
        try await save(view.environment(\._accessibilityReduceTransparency, true), name: "ReduceTransparency")
        try await save(view.environment(\._colorSchemeContrast, .increased), name: "IncreaseContrast")
        if let first = model.tree.periods.first {
            model.filterActivity("web", pinned: false, session: first.id)
            await model.loaded()
            try await save(view, name: "SessionWeb")
            model.toggleSidebar()
            try await save(view, name: "Narrow")
            model.toggleSidebar()
            model.filterActivity("all", pinned: false, session: 0)
            await model.loaded()
        }
        let draft = DraftController(model)
        draft.prompt = "Use that animation on the sidebar."
        let viewed = [3, 2].map { i in
            Target(entry: model.rows[i], start: now - Int64(i * 2200), end: now - Int64(i * 2200) + 1000, type: .glance)
        }
        draft.references = Pointing.resolve(draft.prompt, start: now, trail: viewed, now: now)
        precondition(draft.selected.count == 2)
        let card = ZStack {
            Backdrop(); SourceReview(draft: draft).shadow(color: .black.opacity(0.25), radius: 28, y: 14)
        }
        try await save(card, name: "Sources", size: NSSize(width: 800, height: 540))
        if CommandLine.arguments.contains("--motion") { try await animate(draft) }

    }

    // The setup screens at rest: light, dark, with Reduce Motion, in the smallest window, and what is read out.
    static func setupPictures(_ memory: Memory) async throws {
        for key in [SetupStep.finished, SetupStep.agreed, SetupStep.key, MacAccess.later] { UserDefaults.standard.removeObject(forKey: key) }
        let big = NSSize(width: 1170, height: 790), small = NSSize(width: 1024, height: 654)
        func screen(_ step: SetupStep, open: Bool = false, at moment: Double? = 99, trusted: Bool = false) async throws -> SetupView {
            let model = try Workspace(memory)
            model.readAccess = { trusted }
            model.trusted = trusted
            model.writer.detect = { DraftTools(codex: false, claude: true) }
            model.writer.status = { true }
            model.writer.atLimit = { false }
            await model.writer.look(.claude)
            model.setup = step
            return SetupView(model: model, choosing: open, practiced: step == .sample, moment: moment)
        }
        let shots: [(String, SetupStep, Bool)] = [
            ("1-behind-the-click", .welcome, true), ("1-Welcome", .welcome, false), ("2-Try", .sample, false),
            ("3-Ready", .prepare, false), ("3-behind-the-click", .prepare, true), ("4-Your-app", .app, false),
        ]
        for (name, step, open) in shots {
            // A new one each time: the sample goes on by itself.
            for (kind, size, dark) in [("", big, false), ("-smallest", small, false), ("-dark", big, true)] {
                try await save(try await screen(step, open: open, trusted: step == .app), name: "Setup62-" + name + kind, size: size, dark: dark, delay: 1300)
            }
        }
        for (name, step) in [("1-Welcome", SetupStep.welcome), ("3-Ready", .prepare)] {
            try await save(try await screen(step, at: nil).environment(\._accessibilityReduceMotion, true), name: "Setup62-" + name + "-reduced-motion", size: big, delay: 400)
        }
    }

    // Every state of the setup window, light and dark. Nothing of this Mac shows: no permission, login or app of his is read.
    static func setup(_ memory: Memory) async throws {
        LoginItem.status = { .notRegistered }
        var prefs: Preferences = try memory.request("preferences")
        prefs.repositories = []
        let _: Preferences = try memory.request("configure", ["preferences": try prefs.object()])
        func model(_ step: SetupStep?, trusted: Bool = true, codex: Bool = false, claude: Bool = true, out: Bool = false, full: Bool = false) async throws -> Workspace {
            let model = try Workspace(memory)
            model.readAccess = { trusted }
            model.trusted = trusted
            model.writer.detect = { DraftTools(codex: codex, claude: claude) }
            model.writer.status = { !out }
            model.writer.atLimit = { full }
            await model.writer.look(.claude)
            model.setup = step
            return model
        }
        let places = [("com.apple.MobileSMS", "Messages"), ("com.apple.Safari", "Gmail, LinkedIn or X"), ("com.apple.Terminal", "Claude Code")].compactMap { id, name in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { TryPlace(id: id, name: name, app: $0) }
        }
        let landed = try await model(.app)
        landed.firstReply()
        // The pictures are a new user's: he has given no answer yet, so none is marked.
        for key in [SetupStep.finished, SetupStep.agreed, SetupStep.key, MacAccess.later] { UserDefaults.standard.removeObject(forKey: key) }
        let repair = try await model(nil, trusted: false), broken = try await model(nil, trusted: false)
        repair.repairAccess(); broken.repairAccess()
        let views: [(String, SetupView)] = [
            ("1-Allow", SetupView(model: try await model(.welcome, trusted: false))),
            ("1-Allow-ChooseWhat", SetupView(model: try await model(.welcome, trusted: false), choosing: true)),
            ("1-Allow-SwitchOn", SetupView(model: try await model(.welcome, trusted: false), asked: true)),
            ("2-TryIt", SetupView(model: try await model(.sample))),
            ("2-TryIt-Reply", SetupView(model: try await model(.sample), practiced: true)),
            ("3-Ready", SetupView(model: try await model(.prepare))),
            ("4-YourApp", SetupView(model: try await model(.app), places: places)),
            ("4-YourApp-Reply", SetupView(model: landed, places: places)),
            ("Gate-NoWriter", SetupView(model: try await model(.app, claude: false))),
            ("Gate-OnlyCodex", SetupView(model: try await model(.app, codex: true, claude: false))),
            ("Gate-SignedOut", SetupView(model: try await model(.app, out: true))),
            ("Gate-Limit-Codex", SetupView(model: try await model(.app, codex: true, full: true))),
            ("Gate-Limit", SetupView(model: try await model(.app, full: true))),
            ("Gate-Accessibility", SetupView(model: try await model(.app, trusted: false))),
            ("Repair-Off", SetupView(model: repair, loss: .off)),
            ("Repair-AfterUpdate", SetupView(model: broken, loss: .update)),
        ]
        for (name, view) in views {
            for dark in [false, true] {
                try await save(view, name: "Setup-" + name + (dark ? "-dark" : ""), size: NSSize(width: 1050, height: 685), dark: dark, delay: 900)
            }
        }
        // The smallest window, and the visible part of a 13-inch Mac at its largest text.
        try await save(views[0].1, name: "Setup-1-Allow-smallest-window", size: NSSize(width: 1024, height: 654))
        try await save(views[1].1, name: "Setup-1-Allow-ChooseWhat-smallest-window", size: NSSize(width: 1024, height: 654))
        try await save(views[0].1, name: "Setup-1-Allow-small", size: NSSize(width: 1024, height: 600))
        try await save(views[5].1, name: "Setup-3-Ready-small", size: NSSize(width: 1024, height: 600))
    }

    // Settings → About you with a profile written from synthetic history. No Claude, no real home.
    static func about(_ memory: Memory) async throws {
        let model = try Workspace(memory)
        model.dashboardVisible = true
        Profile.of(memory).writer = ProfileWriter(home: FileManager.default.temporaryDirectory, name: "", cli: { nil })
        let text = "Name: Test Person\nEmail: test@fabrikam.example\n\nWorks at Fabrikam (fabrikam.example)."
        let _: Bool = try memory.request("setProfile", ["profile": ["text": text, "at": Date().ms]])
        model.show(.settings)
        await model.loaded()
        for dark in [false, true] {
            try await save(
                Shell(model: model) {
                    SettingsPane(model: model, group: "you").clipShape(RoundedRectangle(cornerRadius: 12)).modifier(SurfaceCard())
                }, name: dark ? "AboutYouDark" : "AboutYou", dark: dark)
        }
    }

    static func save<V: View>(_ view: V, name: String, size: NSSize = NSSize(width: 1170, height: 792), dark: Bool = false, delay: Int = 880)
        async throws
    {
        let data = try await render(view, size: size, dark: dark, delay: delay)
        let out = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("dist/Previews")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try data.write(to: out.appendingPathComponent(name + ".png"))
        print(name, Int(size.width), Int(size.height), data.count)
    }

    static func render<V: View>(_ view: V, size: NSSize, dark: Bool, delay: Int) async throws -> Data {
        let wrapped = view.environment(\.colorScheme, dark ? .dark : .light).frame(width: size.width, height: size.height)
        let host = NSHostingView(rootView: wrapped)
        let bounds = NSRect(origin: .zero, size: size)
        host.frame = bounds
        let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(delay))
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        // 2x whatever this Mac's displays are.
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { throw Failure("No display context") }
        rep.size = size
        host.cacheDisplay(in: bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { throw Failure("No display image") }
        return data
    }
}

// The pop-up in the top-right corner of a screen, in each state, light and dark, at 2x.
extension Preview {
    static let why = "Pointer on Reports sidebar 4 s · 20 s ago"
    static let popupRefs = [
        Reference(
            entry: Entry(
                id: 21, kind: "page", app: "Google Chrome", title: "Reports sidebar", url: "https://ops.tandem.example/components",
                project: "Tandem Ops", source: "screen"), label: "the sidebar", reason: why),
        Reference(
            entry: Entry(
                id: 22, kind: "post", app: "Google Chrome", title: "Timeline animation", url: "https://x.com/floanimates/status/1",
                source: "screen"), label: "that animation", reason: "You said “that animation” · last post you viewed"),
    ]

    static func popup() async throws {
        let states: [(String, ReceiptStatus, Bool, Bool)] = [
            ("Matching", .of(.processing, busy: true, adding: 0, tab: nil, hint: "", sendIn: 0), false, false),
            ("Found", ReceiptStatus(), false, false), ("FoundOpen", ReceiptStatus(), true, false),
            ("Added", ReceiptStatus(), false, true), ("AddedOpen", ReceiptStatus(), true, true),
            ("Tab", .of(.proposal, busy: false, adding: 0, tab: ["Reports sidebar"], hint: "", sendIn: 0), false, false),
            ("Sending", .of(.sending, busy: false, adding: 2, tab: nil, hint: "", sendIn: 3), false, true),
        ]
        for (look, dark) in [("Light", false), ("Dark", true)] {
            for (name, status, open, undo) in states {
                let face = ReceiptFace(
                    items: status.working ? [] : popupRefs, progress: open ? 1 : 0, undo: undo, destination: "Codex", status: status, top: true,
                    menu: {}, edit: {}, apply: {}, dismiss: {}, toggle: { _ in })
                try await save(
                    PopupCorner(dark: dark) { face.padding(.top, 22).padding(.trailing, 40) }, name: "Popup-\(name)-\(look)",
                    size: NSSize(width: 560, height: open ? 330 : 140), dark: dark, delay: 700)
            }
        }
        let added = ReceiptFace(
            items: popupRefs, progress: 1, undo: true, destination: "Codex", top: true, menu: {}, edit: {}, apply: {}, dismiss: {}, toggle: { _ in })
        try await save(
            PopupCorner(dark: false) { added.padding(.top, 22).padding(.trailing, 40) }.environment(\._colorSchemeContrast, .increased),
            name: "Popup-AddedOpen-IncreaseContrast", size: NSSize(width: 560, height: 330), delay: 700)
    }

    // A native, deterministic preview. Resolve synthetic glances first so neither
    // the two matches nor the disappearing suggestion are hand-picked for a frame.
    static func typing() async throws {
        let memory = try Memory(path: ":memory:", key: String(repeating: "6", count: 64))
        var prefs = Preferences()
        prefs.semantics = false
        let now = Date().ms
        var trail = [Target]()
        for (i, sample) in [PracticeExample.post, PracticeExample.sidebar].enumerated() {
            var item = sample
            item.id = 0; item.at = now - (i == 0 ? 5600 : 2100)
            guard let saved = try await memory.remember(item) else { throw Failure("Preview source refused") }
            trail.append(Target(entry: saved, start: item.at, end: item.at + 1000, type: .glance))
        }
        func matches(_ text: String) async throws -> [Reference] {
            try await Resolve.gather(memory: memory, prefs: prefs, prompt: text, project: "", trail: trail, words: [], start: now, now: now)
                .filter(\.selected)
        }
        let pair = try await matches(PracticeExample.prompt)
        let tweet = try await matches(TypingPreview.partial)
        guard pair.map(\.entry.url) == trail.map(\.entry.url), !tweet.isEmpty,
            try await matches(TypingPreview.expanded).isEmpty
        else { throw Failure("Expected two sources, then a short match superseded by an unrelated request") }
        try Interaction.encode(frames: 636, file: "Typing") { TypingPreview(time: $0, pair: pair, tweet: tweet) }
    }
}

struct TypingPreview: View {
    static let partial = "Find that tweet"
    static let expanded = partial + " from Martina about spaceships."
    let time: Double
    let pair, tweet: [Reference]

    var body: some View {
        let second = time >= 5.7
        let t = second ? time - 5.7 : time
        func phase(_ start: Double, _ duration: Double) -> Double {
            let x = min(1, max(0, (t - start) / duration))
            return x * x * (3 - 2 * x)
        }
        let query = second ? Self.expanded : PracticeExample.prompt
        let typed = max(0, Int((t - 0.3) / 0.065))
        let count = second ? min(typed, Self.partial.count) + max(0, Int((t - 1.925) / 0.065)) : typed
        let text = String(query.prefix(count))
        let revealed = phase(second ? 1.385 : 2.55, 0.15) - (second ? phase(1.99, 0.15) : 0)
        let visibility = phase(second ? 1.30 : 1.52, 0.085) - (second ? phase(2.41, 0.13) : 0)
        let accepted = !second && t >= 3.24
        let refs = second ? tweet : pair
        let status = ReceiptStatus.of(
            accepted ? .inserted : .proposal, busy: false, adding: refs.count,
            tab: accepted ? nil : Ghost.names(refs), hint: "", sendIn: 0)
        return PopupCorner(dark: second) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 8) {
                    SourceBadge(e: Entry(kind: "prompt", app: "Codex"), size: 20)
                    Text("Codex").font(.ui(15, .medium))
                }
                HStack(spacing: 1) {
                    Text(text).font(.ui(20))
                    Rectangle().fill(Color.steel).frame(width: 1.5, height: 23).opacity(accepted ? 0 : 1)
                }
                if accepted {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(Draft.header).font(.ui(14)).foregroundStyle(Color.sub)
                        ForEach(Array(refs.enumerated()), id: \.offset) { i, ref in
                            Text("\(i + 1). " + Draft.line(ref)).font(.ui(14)).foregroundStyle(Color.steel)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }.opacity(phase(3.24, 0.12))
                }
            }
            .padding(24).frame(width: 720, alignment: .leading)
            .modifier(SurfaceCard(active: true)).foregroundStyle(Color.ink)
            .frame(width: 864, height: 516)
            ReceiptFace(
                items: refs, progress: 0, cue: 1 - revealed, undo: accepted, destination: "Codex", status: status, top: true,
                menu: {}, edit: {}, apply: {}, dismiss: {}, toggle: { _ in })
                .opacity(visibility).padding(.top, 22).padding(.trailing, 40)
        }.frame(width: 864, height: 540).environment(\.colorScheme, second ? .dark : .light)
    }
}

// The top-right corner of a screen: desktop, menu bar, and the pop-up at its place.
struct PopupCorner<Content: View>: View {
    let dark: Bool
    @ViewBuilder var content: () -> Content
    var body: some View {
        ZStack(alignment: .topTrailing) {
            LinearGradient(
                colors: dark ? [Color(0x1B1D22), Color(0x101114)] : [Color(0xC9D3DD), Color(0xE6E3DC)], startPoint: .top, endPoint: .bottom)
            HStack(spacing: 14) {
                ForEach(["wifi", "battery.75", "magnifyingglass"], id: \.self) { Image(systemName: $0) }
                Text("Tue 15 Dec  10:42").font(.system(size: 13))
            }.foregroundStyle(dark ? Color.white.opacity(0.9) : Color.black.opacity(0.85)).padding(.horizontal, 14)
                .frame(maxWidth: .infinity, alignment: .trailing).frame(height: 24)
                .background(dark ? Color.black.opacity(0.55) : Color.white.opacity(0.62))
            content().padding(.top, 24)
        }
    }
}
