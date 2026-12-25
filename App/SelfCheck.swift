import SwiftUI

// An installed build can diagnose its local pipeline without opening someone's
// keychain, touching a real editor or asking for capture permissions.
@MainActor enum SelfCheck {
    // Opt-in packaged diagnostic. Uses only synthetic entries through the
    // shipping add and recall boundary. No access to a user's store.
    static func sourceMatrix() async throws {
        let padding = (0..<84).map { "w\($0)" }.joined(separator: " ")
        for (kind, app, cue, query) in [
            ("message", "WhatsApp", "", "Find the Sequoia message"),
            ("message", "WhatsApp", "button ", "Use the button from the Sequoia message"),
            ("mail", "Mail", "", "Find the Sequoia email"),
            ("prompt", "Codex", "", "Find the Sequoia prompt"),
        ] {
            var count = 0
            for background in [0, 2000] {
                for newer in [49, 50, 150] {
                    let memory = try Memory(path: ":memory:", key: String(repeating: "6", count: 64))
                    let start = Date().ms - 30_000
                    func insert(_ i: Int, _ body: String, page: Bool = false) throws -> Int64 {
                        let entry = Entry(at: start + Int64(i), kind: page ? "page" : kind, app: page ? "Chrome" : app,
                                          title: page ? "Docs" : "Inbox", text: body, url: page ? "https://example.test/\(i)" : "",
                                          source: !page && kind == "prompt" ? "recall" : "screen")
                        guard let id: Int64 = try memory.request("add", ["event": try entry.object()], as: Int64?.self) else {
                            throw Failure("A source fixture was refused.")
                        }
                        return id
                    }
                    let target = try insert(1, cue + "sequoia " + padding)
                    for i in 0..<newer { _ = try insert(i + 2, "tickets \(i)") }
                    for i in 0..<background { _ = try insert(i + 8000, "unrelated \(i)", page: true) }
                    var previous = 0
                    for overlap in [0, 78, 127, 128, 500, 1740, 2100, 5000] {
                        for i in previous..<overlap { _ = try insert(i + 200, kind + " " + cue + "sequoia \(i)", page: true) }
                        previous = overlap
                        let hits = try await memory.matches(query)
                        if hits.contains(where: { $0.event.id == target }) { count += 1 }
                    }
                }
            }
            print("Source lookup · \(cue)\(kind) · \(count)/48")
            guard count == 48 else { throw Failure("A source was lost under page pressure.") }
        }
    }

    static func run() async throws {
        Assets.register()
        var website = Entry(kind: "page", app: "Google Chrome", title: "Changes", url: "https://WWW.GitHub.com/demo/app", source: "screen")
        guard WebsiteMarks.name(for: website) == "github", WebsiteMarks.icons["github"] != nil,
            WebsiteMarks.icons["x"] != nil else { throw Failure("Bundled site marks are unavailable.") }
        website.url = "https://github.com.invalid/demo"
        guard WebsiteMarks.name(for: website) == nil else { throw Failure("Unknown site received an unrelated icon.") }
        website.url = "https://github.com/demo"; website.kind = "prompt"
        guard WebsiteMarks.name(for: website) == nil else { throw Failure("A URL replaced the native agent icon.") }
        print("Offline website icons · GitHub in Chrome, unknown host and native agent verified")
        let memory = try Memory(path: ":memory:", key: String(repeating: "6", count: 64))
        let model = try Workspace(memory)
        model.dashboardVisible = true
        model.setup = .welcome
        let box = NSRect(x: 0, y: 0, width: 1024, height: 654)
        let host = NSHostingView(rootView: Dashboard(model: model))
        let window = NSWindow(contentRect: box, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        func layout() async throws {
            try await Task.sleep(for: .milliseconds(75))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            guard host.frame.width == box.width, host.frame.height == box.height, !window.isVisible else {
                throw Failure("Check the layout at the minimum window size.")
            }
        }
        try await layout()
        print("Offline self-check \(Agents.version) · isolated data · hidden welcome layout 1024×654")
        for step in SetupStep.allCases {
            model.setup = step
            try await layout()
        }
        let empty: [Entry] = try await memory.read("list", ["filter": "all", "limit": 1])
        guard empty.isEmpty else { throw Failure("Setup changed local history.") }
        print("Onboarding · four steps and empty history verified")
        model.setup = nil
        model.show(.activity, filter: "all")
        await model.loaded()
        let now = Date().ms
        let noise = Entry(kind: "page", app: "Google Chrome", title: "Railway timetable", url: "https://example.org/rail", source: "screen")
        for (i, entry) in [PracticeExample.post, noise, PracticeExample.sidebar].enumerated() {
            var e = entry
            e.id = 0
            e.at = now - [3400, 2100, 1400][i]
            let target = Target(entry: e, start: e.at, end: e.at + (i == 1 ? 180 : 1000), type: .glance)
            model.watcher.enqueue(.glance) { target }
        }
        let trail = await model.watcher.recent(through: now)
        await model.loaded()
        guard trail.count == 3, model.rows.map(\.url) == trail.reversed().map(\.entry.url) else {
            throw Failure("The local visit order did not round-trip.")
        }
        try await layout()
        let query = "Make this move like that.  "
        let expected = [PracticeExample.sidebar.url, PracticeExample.post.url]
        func match(_ text: String, stamps: [SpokenWord] = []) async throws -> [Reference] {
            let refs = try await Resolve.gather(
                memory: memory, prefs: model.prefs, prompt: text, project: "", trail: trail, words: stamps, start: now, now: now)
            return refs.compactMap { Draft.automatic($0, trail: trail, start: now, crossProject: false, now: now) }
        }
        let refs = try await match(query)
        let timed = try await match(query, stamps: [.init(word: "this", start: 0.2, end: 0.4), .init(word: "that", start: 0.9, end: 1.2)])
        guard refs.map(\.entry.url) == expected, timed.map(\.entry.url) == expected,
            refs.map(\.label) == ["this", "that"], try await match("Why do calendars have leap years?").isEmpty,
            try await match(query + "No references.").isEmpty
        else {
            throw Failure("Motion, destination or abstention mismatch.")
        }
        try await memory.checkSources(refs.map(\.entry))
        let selected = CFRange(location: query.utf16.count, length: 0)
        let insertion = try DraftEdit(
            before: query, selection: selected, replaceAll: true, inserted: nil, current: query, active: selected,
            text: Draft.compose(query, refs))
        let undo = try DraftEdit(
            before: query, selection: selected, replaceAll: true, inserted: insertion.expected, current: insertion.expected, active: selected,
            text: query)
        guard insertion.expected.utf16.starts(with: query.utf16), expected.allSatisfy(insertion.expected.contains),
            !insertion.expected.contains(noise.url), undo.expected.utf16.elementsEqual(query.utf16)
        else {
            throw Failure("The draft did not round-trip.")
        }
        print("Verified 3 visits, text and timed cues, 2 correct roles, unrelated and opt-out abstention, exact draft and undo plan")
        if let app = Foreground(pid: 999111, bundle: "com.mitchellh.ghostty", name: "Ghostty") {
            let frames = Array("⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏")
            for i in 0..<120 {
                let at = now - 120 + Int64(i)
                let raw = "\(frames[i % frames.count]) \(i < 60 ? "Sidebar" : "Reports")"
                let e = Entry(at: at, kind: "focus", app: app.name, title: app.activityTitle(raw), source: "screen")
                model.watcher.enqueue(.glance) { Target(entry: e, start: at, end: at, type: .glance) }
            }
            _ = await model.watcher.recent(through: now)
            await model.loaded()
            guard model.rows.count == 5, model.rows.prefix(2).map(\.title) == ["Reports", "Sidebar"] else {
                throw Failure("Terminal animation produced extra visits or lost a task change.")
            }
            print("Terminal titles · 120 spinner frames, two tasks, two new visits")
        }
        let line = "Make this move like that."
        let hint = "› Ask Codex to do anything\n────\ngpt-5 default · ~/workspace"
        guard AX.agentLine(in: "❯\u{a0}" + line + "\n────\n⏵⏵ auto mode on (shift+tab to cycle)") == line,
            AX.agentLine(in: hint) == nil,
            AX.agentLine(in: hint, voiceStart: true) == "Ask Codex to do anything",
            AX.agentLine(in: "› " + line + "\nesc to interrupt") == nil,
            AX.agentLine(in: "$ " + line + "\nworkspace") == nil
        else { throw Failure("Client line detection failed.") }
        print("Terminal lines · Claude separator preserved, Codex hint requires review, busy and ordinary shells excluded")
        for destination in [Area.library, .memory, .activity] {
            model.show(destination)
            await model.loaded()
            guard model.displayed == destination, model.problem.isEmpty else { throw Failure("Navigation failed.") }
            try await layout()
        }
        var options: Preferences = try memory.request("preferences")
        guard !options.daily_review else { throw Failure("Daily review must start off.") }
        options.daily_review = true
        let _: Preferences = try memory.request("configure", ["preferences": try options.object()])
        let episode = ReviewEvent.fresh()
        for action in [ReviewEvent.Action.offer, .automatic, .attempt, .verified, .undo] {
            let event = ReviewEvent(episode: episode, channel: .typing, client: .codex, action: action, refs: 2, slots: 3)
            memory.enqueueReview(event.fields)
        }
        let review = try await ReviewDay.load(memory, on: Date())
        guard review.summary["automaticVerified"] == 1, review.summary["changedAfterAutomatic"] == 1,
              review.flagged.count == 1, review.events.count == 5 else { throw Failure("Daily review failed.") }
        options.daily_review = false
        let _: Preferences = try memory.request("configure", ["preferences": try options.object()])
        options.daily_review = true
        let _: Preferences = try memory.request("configure", ["preferences": try options.object()])
        let erased = try await ReviewDay.load(memory, on: Date())
        guard erased.events.isEmpty else { throw Failure("Daily review opt-out failed.") }
        print("Daily review · 5 actions, 1 confirmed automatic insert, 1 undo, 0 actions after opting out and back in")
        print("Passed. No system input, real speech, agents or permission grants were exercised.")
    }
}
