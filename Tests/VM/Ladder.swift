import AppKit
import Carbon

// Glance ladder (VM only): look at post.html and ops.html like a person, switch to a draft
// field, wait, type the request and count how often Recall appends both links on its own.
// Arguments (all optional): glances=0.8,1.2 orders=po,op rests=none,short,long,wander gaps=2,10,30,90 switch=keys,click repeat=1 prompt="..."
// A rest holds the pointer still on the post's text or the ops "Sidebar" label; wander reads across three spots per page.
// switch=keys+terminal (or click+terminal) clicks into a Terminal window before each page and after the last one,
// like opening each link from a coding agent's terminal. Terminal.app records no click target; +field clicks the
// draft window's Run button instead, like the recorded clicks in Ghostty. ops=agents swaps in a dashboard whose title never says "sidebar".
@main @MainActor enum Ladder {
    static var prompt = "make that sidebar move like the animation I just saw"
    static func main() async {
        _ = NSApplication.shared
        setvbuf(stdout, nil, _IOLBF, 0)
        do { try await run() } catch { print("Ladder:", error.localizedDescription); exit(1) }
    }
    static func wait(_ seconds: Double) async throws { try await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }
    static func check(_ pass: Bool, _ what: String) throws { if !pass { throw Failure(what) } }
    static func activate(_ pid: Int32) async throws {
        guard let app = NSRunningApplication(processIdentifier: pid), app.activate(options: []) else { throw Failure("Could not activate \(pid)") }
        try await wait(0.34)
        try check(app.isActive, "Window did not take focus.")
    }
    static func jump(_ n: Int, _ pid: Int32) throws {
        guard Foreground.current?.pid == pid else { throw Failure("Chrome lost focus.") }
        let key = CGKeyCode([kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3][n - 1])
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let signal = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)!
            signal.flags = .maskCommand
            signal.postToPid(pid)
        }
    }
    static func pointer(_ p: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    }
    // Move like a hand: several steps across the page, not a jump.
    static func glide(to p: CGPoint) async throws {
        let from = CGEvent(source: nil)?.location ?? p
        for i in 1...8 {
            let t = CGFloat(i) / 8
            pointer(CGPoint(x: from.x + (p.x - from.x) * t, y: from.y + (p.y - from.y) * t))
            try await wait(0.03)
        }
    }
    static func spot(_ pid: Int32, _ text: String) -> CGPoint? {
        guard let window = AX.node(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute) else { return nil }
        var queue = [window], i = 0
        while i < queue.count && i < 5000 {
            let e = queue[i]; i += 1
            if AX.string(e, kAXRoleAttribute) == "AXStaticText", AX.string(e, kAXValueAttribute).contains(text) {
                let r = AX.frame(e)
                if !r.isEmpty { return CGPoint(x: r.minX + min(30, r.width / 2), y: r.midY) }
            }
            if let kids = AX.value(e, kAXChildrenAttribute) as? [AXUIElement] { queue += kids }
        }
        return nil
    }

    static func tab(_ pid: Int32, _ title: String) -> CGPoint? {
        guard let window = AX.node(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute) else { return nil }
        var queue = [window], i = 0
        while i < queue.count && i < 5000 {
            let e = queue[i]; i += 1
            if ["AXRadioButton", "AXTab"].contains(AX.string(e, kAXRoleAttribute)), AX.string(e, kAXTitleAttribute).contains(title) {
                let r = AX.frame(e)
                if !r.isEmpty { return CGPoint(x: r.midX, y: r.midY) }
            }
            if let kids = AX.value(e, kAXChildrenAttribute) as? [AXUIElement] { queue += kids }
        }
        return nil
    }
    static func click(_ p: CGPoint) async throws {
        try await glide(to: p)
        try await wait(0.12)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
            try await wait(0.07)
        }
    }

    // Click into the terminal's window, then stay a moment.
    static func detour(_ pid: Int32, _ seconds: Double, at spot: CGPoint? = nil) async throws {
        try await activate(pid)
        let window = AX.node(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute).map(AX.frame) ?? .zero
        if let spot { try await click(spot) } else if !window.isEmpty { try await click(CGPoint(x: window.midX, y: window.midY)) }
        try await wait(seconds)
    }

    struct Level: Hashable { let glance: Double, order: String, rest: String, gap: Double, switching: String }

    static func run() async throws {
        precondition(Shots.folder != Shots.installedFolder)
        defer { Shots.removeAll() }
        try check(!Session.locked && AXIsProcessTrusted(), "Needs an unlocked session and Accessibility.")
        var options = [String: [String]]()
        for arg in CommandLine.arguments.dropFirst() {
            let kv = arg.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { options[kv[0]] = kv[1].split(separator: ",").map(String.init) }
        }
        if let words = options["prompt"]?.first { prompt = words }
        let glances = (options["glances"] ?? ["0.8", "1.2", "1.5", "2", "3"]).compactMap(Double.init)
        let orders = options["orders"] ?? ["po", "op"]
        let rests = options["rests"] ?? ["none", "short", "long"]
        let gaps = (options["gaps"] ?? ["2", "10", "30", "90"]).compactMap(Double.init).sorted()
        let switches = options["switch"] ?? ["keys"]
        let repeats = Int(options["repeat"]?.first ?? "1") ?? 1
        let restSeconds = ["none": 0.0, "short": 0.6, "long": 3.0]

        let fm = FileManager.default
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        let browser = Process(), field = Process(), server = Process()
        let prior = NSWorkspace.shared.frontmostApplication
        let port = Int.random(in: 52400..<58900)
        let base = "http://127.0.0.1:\(port)/"
        let second = options["ops"]?.first ?? "ops"
        let pages = ["start", "post", second].map { base + $0 + ".html" }
        for p in [browser, field, server] { p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice }
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = ["-m", "http.server", String(port), "--bind", "127.0.0.1", "--directory", cwd.appendingPathComponent("Tests/Desktop/Web").path]
        field.executableURL = cwd.appendingPathComponent(".work/Local Field.app/Contents/MacOS/Local Field")
        field.arguments = ["14400"]
        browser.executableURL = URL(fileURLWithPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
        browser.arguments = [
            "--user-data-dir=" + cwd.appendingPathComponent(".work/browser/testprofile").path, "--no-first-run", "--no-default-browser-check",
            "--disable-sync", "--disable-background-networking", "--disable-component-update", "--disable-extensions",
            "--window-size=790,510", "--window-position=80,80", "--new-window",
        ] + pages
        let db = try Memory(path: ":memory:", key: String(repeating: "d", count: 64))
        var p = Preferences()
        p.excluded_apps = NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier }
            .filter { !["com.google.Chrome", "com.apple.Terminal"].contains($0) }
        let terminal = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.Terminal" }?.processIdentifier
        p.semantics = false
        p.auto_insert = true // In process there is no key tap for Tab Tab.
        let _: Preferences = try db.request("configure", ["preferences": try p.object()])
        let workspace = try Workspace(db)
        let watcher = workspace.watcher
        let editor = DraftController(workspace)
        watcher.propose = { candidate, changed in
            if field.isRunning && candidate.app.pid == field.processIdentifier { editor.assist(candidate, changed: changed) }
        }
        defer {
            watcher.reset(restart: false)
            if let active = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                [browser.processIdentifier, field.processIdentifier].contains(active)
            {
                _ = prior?.activate(options: [])
            }
            for process in [browser, field, server] where process.isRunning { process.terminate() }
        }
        try server.run()
        try field.run()
        try await wait(0.4)
        try browser.run()
        let chrome = browser.processIdentifier, input = field.processIdentifier
        for _ in 0..<38 where NSRunningApplication(processIdentifier: chrome)?.isFinishedLaunching != true { try await wait(0.1) }
        try await wait(1.5)
        try await activate(chrome)
        watcher.testPIDs = Set([input, chrome] + [terminal].compactMap { $0 })
        try check(!switches.contains(where: { $0.hasSuffix("+terminal") }) || terminal != nil, "Open a Terminal window in the guest first.")
        watcher.start()
        // Warm Chrome's accessibility tree and find where a person would rest the pointer.
        for n in [1, 2, 3, 1] { try jump(n, chrome); try await wait(0.8) }
        try jump(2, chrome); try await wait(0.8)
        let onPost = spot(chrome, "Alpine marigold")
        try jump(3, chrome); try await wait(0.8)
        let onOps = spot(chrome, second == "ops" ? "Sidebar" : "Reports")
        let opsTour = (second == "ops" ? ["Ops fixture", "Sidebar", "Review changes"] : ["Agents fixture", "Reports", "Evals"]).compactMap { spot(chrome, $0) }
        try jump(2, chrome); try await wait(0.8)
        let postTour = [spot(chrome, "Animation fixture"), onPost, spot(chrome, "Activity timeline")].compactMap { $0 }
        let tabs = [tab(chrome, "Train timetable"), tab(chrome, "Animation for"), tab(chrome, second == "ops" ? "Tandem Ops" : "Agents")]
        print("Tabs \(tabs.map { $0.map { "\(Int($0.x)),\(Int($0.y))" } ?? "none" })")
        try check(!switches.contains("click") || !tabs.contains(where: { $0 == nil }), "Could not find the tabs.")
        print("Rest spots post \(onPost.map { "\(Int($0.x)),\(Int($0.y))" } ?? "none") ops \(onOps.map { "\(Int($0.x)),\(Int($0.y))" } ?? "none")")
        try check(onPost != nil && onOps != nil, "Could not find the rest spots.")
        let blank = CGPoint(x: 700, y: 520)  // inside the page, below the fixture card
        let park = CGPoint(x: 1500, y: 1000)  // outside Chrome and the field

        try await activate(input)
        let label: CGPoint? = {
            guard let window = AX.node(AXUIElementCreateApplication(input), kAXFocusedWindowAttribute) else { return nil }
            let kids = AX.value(window, kAXChildrenAttribute) as? [AXUIElement] ?? []
            return kids.first { AX.string($0, kAXRoleAttribute) == "AXButton" && AX.string($0, kAXTitleAttribute) == "Run" }
                .map(AX.frame).map { CGPoint(x: $0.midX, y: $0.midY) }
        }()
        try check(!switches.contains(where: { $0.hasSuffix("+field") }) || label != nil, "Could not find the draft window's Run button.")
        let inputAX = AXUIElementCreateApplication(input)
        guard let box = AX.node(inputAX, kAXFocusedUIElementAttribute) else { throw Failure("No draft field.") }
        func text() -> String { AX.value(box, kAXValueAttribute) as? String ?? "" }

        var results = [Level: [Int]]()  // links appended per run: 2 = both pages
        for round in 1...repeats {
            for switching in switches {
            for glance in glances {
                for order in orders {
                    for rest in rests {
                        func show(_ n: Int) async throws {
                            if switching.hasSuffix("+terminal"), let terminal { try await detour(terminal, 0.9); try await activate(chrome) }
                            if switching.hasSuffix("+field") { try await detour(input, 0.9, at: label); try await activate(chrome) }
                            if switching.hasPrefix("click"), let spot = tabs[n - 1] { try await click(spot) } else { try jump(n, chrome) }
                        }
                        // Fresh trail for each capture. Stored visits stay, as they would on a real Mac.
                        // Leave Chrome on the unrelated start page, then begin with a fresh trail.
                        editor.cancel()
                        try await activate(chrome)
                        try jump(1, chrome)
                        try await wait(0.4)
                        try await activate(input)
                        pointer(park)
                        watcher.reset(restart: true)
                        try await activate(chrome)
                        try await wait(1.2)
                        let sequence = order == "po" ? [2, 3] : [3, 2]
                        for tab in sequence {
                            try await show(tab)
                            let shown = Date()
                            let held = restSeconds[rest] ?? 0
                            if rest == "wander" {
                                for spot in tab == 2 ? postTour : opsTour {
                                    try await glide(to: spot)
                                    try await wait(0.5)
                                }
                            } else if held > 0, let target = tab == 2 ? onPost : onOps {
                                try await wait(0.15)
                                try await glide(to: target)
                                try await wait(held)
                                try await glide(to: blank)
                            }
                            let left = glance - Date().timeIntervalSince(shown)
                            if left > 0 { try await wait(left) }
                        }
                        if switching.hasSuffix("+terminal"), let terminal { try await detour(terminal, 2) }
                        if switching.hasSuffix("+field") { try await detour(input, 2, at: label) }
                        try await activate(input)
                        if rest != "none" { pointer(park) }
                        let left = Date()
                        for gap in gaps {
                            let due = gap - Date().timeIntervalSince(left)
                            if due > 0 { try await wait(due) }
                            guard Foreground.current?.pid == input else { throw Failure("Draft field lost focus.") }
                            _ = AXUIElementSetAttributeValue(box, kAXValueAttribute as CFString, "" as CFString)
                            try await wait(0.2)
                            editor.cancel()
                            _ = AXUIElementSetAttributeValue(box, kAXSelectedTextAttribute as CFString, prompt as CFString)
                            for _ in 0..<40 where !editor.canUndo { try await wait(0.1) }
                            for _ in 0..<30 where editor.busy { try await wait(0.1) }
                            try await wait(0.3)
                            let value = text()
                            let links = [pages[1], pages[2]].filter { value.contains($0) }.count
                            let wrong = value.contains(pages[0])
                            let score = wrong ? -1 : links
                            results[Level(glance: glance, order: order, rest: rest, gap: gap, switching: switching), default: []].append(score)
                            let refs = editor.references.map { r in
                                "\(["start", "post", "ops"][pages.firstIndex(of: r.entry.url) ?? 0])/\(r.entry.kind)/\(r.selected ? "on" : "off")/\(r.rank)/\(r.reason)"
                            }
                            print("run \(round) \(switching) glance \(glance) order \(order) rest \(rest) gap \(Int(gap)) -> links \(links)\(wrong ? " +start" : "") refs \(refs)")
                            if editor.canUndo { editor.undo(); try await wait(0.3) }
                            editor.cancel()
                        }
                        // The trail Recall held at the last checkpoint, for offline replay.
                        let trail = await watcher.recent(through: Date().ms)
                        let rows = trail.map { t in
                            "\(t.type)|\(["start", "post", "ops"].indices.first { pages[$0] == t.entry.url }.map { ["start", "post", "ops"][$0] } ?? t.entry.app)|\(t.duration)|\(Date().ms - t.end)|\(t.entry.text.prefix(40))"
                        }
                        print("trail \(rows)")
                    }
                }
            }
            }
        }
        _ = AXUIElementSetAttributeValue(box, kAXValueAttribute as CFString, "" as CFString)
        print("\nPick rate (both links appended, no distractor) per level")
        print("switch | glance | order | rest | gap | both")
        for level in results.keys.sorted(by: {
            ($0.switching, $0.glance, $0.order, $0.rest, $0.gap) < ($1.switching, $1.glance, $1.order, $1.rest, $1.gap)
        }) {
            let runs = results[level]!
            print("\(level.switching) | \(level.glance) | \(level.order) | \(level.rest) | \(Int(level.gap)) | \(runs.filter { $0 == 2 }.count)/\(runs.count)")
        }
        func rate(_ name: String, _ key: (Level) -> String) {
            var groups = [String: (Int, Int)]()
            for (level, runs) in results {
                let g = groups[key(level), default: (0, 0)]
                groups[key(level)] = (g.0 + runs.filter { $0 == 2 }.count, g.1 + runs.count)
            }
            print(name + ": " + groups.keys.sorted().map { "\($0) \(groups[$0]!.0)/\(groups[$0]!.1)" }.joined(separator: "  "))
        }
        rate("switch") { $0.switching }
        rate("glance") { String($0.glance) }
        rate("order") { $0.order }
        rate("rest") { $0.rest }
        rate("gap") { String(Int($0.gap)) }
        let all = results.values.flatMap { $0 }
        print("total both \(all.filter { $0 == 2 }.count)/\(all.count), distractor \(all.filter { $0 < 0 }.count)")
    }
}
