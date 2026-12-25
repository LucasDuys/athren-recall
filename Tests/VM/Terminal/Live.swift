import AppKit
import Carbon

// Terminal ladder, run inside the lab guest only (lab.sh run terminal).
// Real Ghostty and cmux windows run the real Claude Code and Codex CLIs
// against a loopback fixture model (Tests/VM/Terminal/guest.sh), so their
// prompt boxes draw without any login. The Recall code under test is the
// app's own: Watcher, InputTarget, DraftController and DestinationPlan.
//   box      the empty prompt box is recognised through Accessibility
//   append   a dictation-tool paste, then Recall appends two links (Ctrl+E, bracketed paste)
//   route    two sessions, a dictation from Chrome lands in the one named by project
//   send     auto-send: off by default, countdown, cancel by typing, Enter after an unchanged check
//   split-references   local chat review and Tab Tab on a named page in a split Codex fixture
//   typed    the post ~4 s, the Ops sidebar ~2.5 s, then a typed draft with a typo; the model reads it
@main @MainActor enum TerminalLive {
    static let guest = "/Users/admin/term/guest.sh"
    static let home = "/Users/admin/term/home"
    // A running application, so global key monitors (the countdown's cancel) receive events as in the app.
    static func main() {
        setvbuf(stdout, nil, _IONBF, 0)
        if CommandLine.arguments.dropFirst().first == "usage" {
            do { try sampleUsage(CommandLine.arguments.dropFirst(2)) } catch { exit(1) }
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { try await run() } catch {
                print("Terminal ladder:", error.localizedDescription)
                exit(1)
            }
            exit(0)
        }
        app.run()
    }
    static func wait(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }
    static func check(_ ok: Bool, _ what: String) throws { if !ok { throw Failure(what) } }
    @discardableResult static func shell(_ command: String) throws -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", command]
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        try check(p.terminationStatus == 0, "Guest command failed (\(p.terminationStatus)): \(command.prefix(52))")
        return String(decoding: data, as: UTF8.self)
    }
    // `hid`: through the system event stream, as a person or a dictation tool types. It resets
    // the idle clock and reaches global key monitors. Only ever while `pid` is in front, in the guest.
    static func post(_ code: Int, _ flags: CGEventFlags = [], to pid: pid_t, hid: Bool = false) {
        let source = CGEventSource(stateID: hid ? .hidSystemState : .privateState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down)!
            e.flags = flags
            if hid {
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                e.post(tap: .cghidEventTap)
            } else {
                e.postToPid(pid)
            }
        }
    }
    // Typed setup input (the shell command that starts a CLI), never Recall's own path.
    static func type(_ text: String, to pid: pid_t, hid: Bool = false, interval: Int = 12, observe: ((Int) -> Void)? = nil) async throws {
        let source = CGEventSource(stateID: hid ? .hidSystemState : .privateState)
        for (index, ch) in text.utf16.enumerated() {
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)!
                var c = ch
                e.keyboardSetUnicodeString(stringLength: 1, unicodeString: &c)
                // Plain keys: a system-state source would carry a modifier left from an earlier Command-V.
                e.flags = []
                if hid {
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { throw Failure("Lost the terminal while typing.") }
                    e.post(tap: .cghidEventTap)
                } else {
                    e.postToPid(pid)
                }
            }
            observe?(index + 1)
            if index + 1 != text.utf16.count || observe == nil { try await wait(hid ? interval : 6) }
        }
    }
    // What a dictation tool such as Wispr Flow does: its text on the clipboard, then Command-V.
    static func dictate(_ text: String, to pid: pid_t) async throws {
        let board = NSPasteboard.general
        board.clearContents(); board.setString(text, forType: .string)
        post(kVK_ANSI_V, .maskCommand, to: pid, hid: true)
        try await wait(250)
    }
    static func app(_ bundle: String) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first
    }
    static func activate(_ pid: pid_t) async throws {
        guard let app = NSRunningApplication(processIdentifier: pid) else { throw Failure("Process gone.") }
        for _ in 0..<20 {
            if app.isActive { return }
            _ = app.activate(options: [])
            try await wait(150)
        }
        throw Failure("Could not focus \(app.localizedName ?? "app").")
    }
    static func focused(_ pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        return AX.node(app, kAXFocusedUIElementAttribute)
    }
    static func windowTitle(_ pid: pid_t) -> String {
        AX.string(AX.node(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute), kAXTitleAttribute)
    }
    static func line(_ pid: pid_t) -> String? { AX.agentLine(focused(pid), whole: true) }
    static func tail(_ pid: pid_t) -> String { AX.visibleTail(focused(pid)) ?? "" }
    // cmux: what the ladder checks comes from a fresh read of the window image, as Recall's own checks do.
    static func look(_ pid: pid_t) async { if ScreenText.needed(focused(pid)) { await ScreenText.refresh(pid) } }
    // OCR (cmux) look-alikes, folded exactly as the app's own paste check folds them.
    static func flat(_ s: String) -> String { TerminalReceipt.flat(s) }

    // One terminal window running one CLI in ~/dev/<project>, waited on until its empty prompt draws.
    static let bundles = [
        "ghostty": "com.mitchellh.ghostty", "cmux": "com.cmuxterm.app", "terminal": "com.apple.Terminal", "iterm": "com.googlecode.iterm2",
        "warp": "dev.warp.Warp-Stable",
    ]
    static func open(_ terminal: String, _ client: String, _ project: String, named: Bool = false, split: Bool = false, narrow: Bool = false,
                     paneExit: URL? = nil, referencePane: Bool = false) async throws -> pid_t {
        let bundle = bundles[terminal] ?? terminal
        let pane = referencePane ? "ReferencePane.py" + (named ? " branded" : "") : "Pane.py" + (narrow ? " narrow" : "")
        let run = split ? "exec /usr/bin/python3 /Users/admin/term/" + pane : "/Users/admin/term/run.sh \(client)"
        let command = "cd \(home)/dev/\(project) && " + run + (named && client == "claude" ? " router" : "")
        if paneExit != nil { try check(terminal == "ghostty" && split, "Expected the split Ghostty fixture") }
        // Single-window terminals start clean; Ghostty and cmux add a process per session here.
        if terminal != "ghostty" { try await close(terminal) }
        let running = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundle).map(\.processIdentifier))
        if let paneExit {
            // These trials use only a synthetic pane, never guest.sh setup or a real CLI.
            let root = paneExit.deletingLastPathComponent().path
            let input = "cd \(root) && (\(run)); echo ended > \(paneExit.path); exit"
            try shell("HOME=\(root) /usr/bin/open -na /Applications/Ghostty.app --args --config-default-files=false "
                + "--config-file=\(root)/ghostty '--input=raw:\(input)\\n' </dev/null >/dev/null")
        } else {
            try shell("\(guest) open \(terminal) '\(command)'")
        }
        // Each Ghostty window is its own process here; take the new one.
        var pid: pid_t = 0
        for _ in 0..<120 where pid == 0 {
            try await wait(250)
            pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).map(\.processIdentifier).first { !running.contains($0) } ?? 0
        }
        try check(pid > 0, "\(terminal) did not start")
        var opened = false
        defer { if paneExit != nil && !opened { NSRunningApplication(processIdentifier: pid)?.terminate() } }
        try await activate(pid)
        if terminal != "ghostty" {
            // These open their own shell. Start the CLI there, as a person would.
            for _ in 0..<40 where focused(pid) == nil || AX.string(focused(pid), kAXRoleAttribute) != "AXTextArea" { try await wait(250) }
            try await wait(2500)
            try await activate(pid)
            // iTerm2 takes only real keyboard events, and its first key may only dismiss a notice.
            try await type(" " + command, to: pid, hid: true)
            post(kVK_Return, to: pid, hid: true)
            // Read the prompt through Accessibility, or from the window image where it shows no text.
            let empty = client == "codex" ? "Ask Codex to do anything" : ""
            for _ in 0..<60 {
                try await wait(400)
                // A browser launched alongside may take the front while the CLI starts.
                if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid { try await activate(pid) }
                await look(pid)
                if AX.agentLine(focused(pid), voiceStart: true) == empty { try await wait(500); return pid }
            }
            let ok = await ScreenText.refresh(pid)
            print("  last read \(ok) · front \(ScreenText.frontWindow(pid) != nil) · times \(ScreenText.timings.suffix(3).map(Int.init)) · marks \(ScreenText.debug.1.count)")
            print(ScreenText.assemble(ScreenText.debug.0, marks: ScreenText.debug.1))
            print("  AX tail:\n" + tail(pid).split(separator: "\n").suffix(12).joined(separator: "\n"))
            try shell("screencapture -x /tmp/fail-\(terminal)-\(client).png")
            throw Failure("\(client) in \(terminal) never showed an empty prompt")
        }
        let empty = client == "codex" ? "Ask Codex to do anything" : ""
        for _ in 0..<80 {
            try await wait(250)
            if split {
                if paneExit != nil {
                    if tail(pid).contains("› Ask a follow-up question") { opened = true; return pid }
                    continue
                }
                if let view = TerminalView(tail(pid), requested: true), view.pane != nil,
                   AX.agentLine(in: view.text, voiceStart: true, requested: true) == "Ask a follow-up question" { return pid }
                continue
            }
            if AX.agentLine(focused(pid), voiceStart: true) == empty { try await wait(700); return pid }
        }
        throw Failure("\(client) in \(terminal) never showed an empty prompt (role \(AX.string(focused(pid), kAXRoleAttribute)))")
    }
    static func close(_ terminal: String) async throws {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundles[terminal] ?? terminal)
        for app in running { app.forceTerminate() }
        // iTerm2 keeps its shells alive in a server process and restores them on the next launch.
        if terminal == "iterm" { try shell("pkill -f iTermServer; true") }
        // cmux restores the last workspaces and their screens on the next launch.
        if terminal == "cmux" { try shell("rm -f \"$HOME/Library/Application Support/cmux/\"session-com.cmuxterm.app*.json") }
        for _ in 0..<50 where running.contains(where: { !$0.isTerminated }) { try await wait(200) }
        try await wait(900)
    }

    @MainActor final class Browser {
        let process = Process(), server = Process()
        let pages: [String]
        private let staged: URL?
        init(also extra: [String] = [], proof: VisualProof? = nil) throws {
            let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            let port = Int.random(in: 52400..<58700)
            pages = ["start", "post", "ops"].map { "http://127.0.0.1:\(port)/\($0).html" }
            for p in [process, server] { p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice }
            server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            let web = cwd.appendingPathComponent("Tests/Desktop/Web")
            staged = try proof?.stage(web)
            server.arguments = ["-m", "http.server", String(port), "--bind", "127.0.0.1", "--directory",
                                (staged ?? web).path]
            process.executableURL = URL(fileURLWithPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
            process.arguments = [
                "--user-data-dir=" + cwd.appendingPathComponent(".work/browser/terminal").path, "--no-first-run",
                "--no-default-browser-check", "--disable-sync", "--disable-background-networking", "--disable-component-update",
                "--disable-extensions", "--window-size=790,510", "--window-position=980,80", "--new-window",
            ] + pages + extra
            try server.run()
            Thread.sleep(forTimeInterval: 0.4)
            try process.run()
        }
        var pid: pid_t { process.processIdentifier }
        // A second launch on the same profile hands the URL to this browser as a new, loading tab.
        func open(_ url: String) throws {
            let handoff = Process()
            handoff.executableURL = process.executableURL
            handoff.arguments = (process.arguments ?? []).filter { $0.hasPrefix("--user-data-dir=") } + [url]
            handoff.standardOutput = FileHandle.nullDevice; handoff.standardError = FileHandle.nullDevice
            try handoff.run()
            handoff.waitUntilExit()
        }
        // Look at the post, then the ops page, for a normal glance each.
        func glance(_ ms: [Int] = [1500, 1500, 1500], verify: Bool = false, keyboard: Bool = false) async throws {
            for _ in 0..<40 where NSRunningApplication(processIdentifier: pid)?.isFinishedLaunching != true { try await wait(100) }
            try await wait(900)
            try await activate(pid)
            for (index, (n, ms)) in zip([kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3], ms).enumerated() {
                post(n, .maskCommand, to: pid, hid: keyboard)
                try await wait(ms)
                if verify {
                    let window = AX.node(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute)
                    let url = Foreground.current.flatMap(ChromeTab.current) ?? AX.string(AX.webArea(window, focus: focused(pid)), "AXURL")
                    let prefix = ["Local test · Train timetable", "X · Animation for the activity timeline", "Tandem Ops · Sidebar"][index]
                    let selected = windowTitle(pid).hasPrefix(prefix)
                    try check(NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && (url.isEmpty ? selected : url == pages[index]),
                              "Could not verify the active Chrome tab \(index + 1) (URL \(url.count), title \(selected))")
                }
            }
        }
        // Wait for Chrome to exit: a new instance on the same profile would hand its tabs over and quit.
        func stop() {
            defer { if let staged { try? FileManager.default.removeItem(at: staged) } }
            for p in [process, server] where p.isRunning { p.terminate() }
            for _ in 0..<50 where process.isRunning { Thread.sleep(forTimeInterval: 0.1) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL); Thread.sleep(forTimeInterval: 0.5) }
        }
    }

    static func harness(_ prefs: Preferences) throws -> (Workspace, DraftController) {
        AX.limitWaits() // As the app does at launch.
        let db = try Memory(path: ":memory:", key: String(repeating: "d", count: 64))
        let _: Preferences = try db.request("configure", ["preferences": try prefs.object()])
        let workspace = try Workspace(db)
        let editor = DraftController(workspace)
        let ghost = Ghost(editor)
        editor.ghost = ghost
        workspace.watcher.edited = { [weak ghost] field in ghost?.edited(field) ?? false }
        workspace.watcher.propose = { [weak workspace] field, changed in
            if workspace?.watcher.testPIDs.contains(field.app.pid) == true { editor.assist(field, changed: changed) }
        }
        return (workspace, editor)
    }

    static var prefs: Preferences {
        var p = Preferences()
        p.semantics = false
        p.auto_insert = true // In process there is no key tap for Tab Tab.
        let keep = Set(["com.google.Chrome"] + bundles.values)
        p.excluded_apps = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier).filter { !keep.contains($0) }
        return p
    }

    static func run() async throws {
        try check(FileManager.default.currentDirectoryPath == "/Users/admin/lab"
            && FileManager.default.fileExists(atPath: "/Users/admin/.recall-lab-ready"), "Run in the disposable Recall VM only.")
        try check(!Session.locked && AXIsProcessTrusted(), "Needs an unlocked session and Accessibility.")
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "scroll" { return try await scroll(Array(args.dropFirst())) }
        if args.first == "replies" { return try await repliesBoxes(Array(args.dropFirst())) }
        if args.first == "dashboard" { return try await dashboard(Array(args.dropFirst())) }
        if args.first == "replay" { return try await replay(Array(args.dropFirst())) }
        if args == ["windows", "installed"] { return try await windowPrivacy(installed: true) }
        try check(app("nl.athren.recall") == nil, "Quit the guest copy of Recall before this test, or use replay.")
        if args.first == "signed-drafts" {
            try check(args.count == 2 || (args.count == 3 && args[2] == "codex"), "Use signed-drafts <SHA-256> [codex]")
            return try await signedDrafts(args[1], codex: args.count == 3)
        }
        if args == ["drafts"] { return try await promptDrafts() }
        if args.first == "claude-drafts" { return try await claudeDrafts(Array(args.dropFirst())) }
        if args == ["split-references"] { return try await splitReferences() }
        if args.first == "visits" { return try await visits(Array(args.dropFirst())) }
        if args.first == "settle" { return try await settle(Array(args.dropFirst())) }
        if args.first == "windows" { return try await windowPrivacy(installed: false) }
        try check(!args.contains { !["box", "append", "route", "send", "web", "ocr", "typed", "late-window", "fast", "paste", "claude", "codex", "chatgpt", "grok"].contains($0) && bundles[$0] == nil }, "Unknown test or client")
        try check(!args.contains("late-window") || args.contains("typed"), "Use late-window with typed.")
        var levels = args.filter { ["box", "append", "route", "send", "web", "ocr", "typed"].contains($0) }
        // `run terminal cmux`: the prompt read from the window image, appended to, and the send countdown.
        if levels.isEmpty && args == ["cmux"] { levels = ["box", "append", "send"] }
        let terminals = args.filter { bundles.keys.contains($0) }
        let clients = args.filter { ["claude", "codex"].contains($0) }
        try shell("\(guest) setup")
        defer { _ = try? shell("\(guest) stop") }
        try check(try shell("\(guest) ready").trimmingCharacters(in: .whitespacesAndNewlines) == "ready", "Local model endpoint unavailable")
        var failures = [String]()
        for level in levels.isEmpty ? ["box", "append", "route", "send"] : levels {
            // cmux shows no terminal text to Accessibility, so only its refusal is checked.
            if level == "web" {
                let sites = ["https://chatgpt.com/", "https://grok.com/"].filter { site in !args.contains { ["chatgpt", "grok"].contains($0) } || args.contains { site.contains($0 + ".com") } }
                for site in sites {
                    do { try await web(site); print("PASS web ·", site) } catch {
                        failures.append("web · " + site); print("FAIL web ·", site, "·", error.localizedDescription)
                    }
                }
                continue
            }
            // Warp ends its first run at an account sign-up, so it runs only when named.
            let all = ["ghostty", "cmux", "terminal", "iterm"]
            let defaults = ["box": all, "append": all, "send": ["ghostty", "cmux"]][level] ?? ["ghostty"]
            let pairs = (terminals.isEmpty ? defaults : terminals).flatMap { t in
                (level == "route" ? ["claude"] : clients.isEmpty ? ["claude", "codex"] : clients).map { (t, $0) }
            }
            for (terminal, client) in pairs {
                let name = level == "route" ? "route · Claude Code and Codex in \(terminal)" : "\(level) · \(client) in \(terminal)"
                do {
                    switch level {
                    case "box": try await box(terminal, client)
                    case "append": try await append(terminal, client)
                    case "route": try await route(terminal)
                    case "send": try await send(terminal, client)
                    case "ocr": try await ocr(client)
                    case "typed": try await typed(terminal, client)
                    default: throw Failure("Unknown level")
                    }
                    print("PASS", name)
                } catch {
                    failures.append(name)
                    print("FAIL", name, "·", error.localizedDescription)
                }
                try await close(terminal)
            }
        }
        try check(failures.isEmpty, "\(failures.count) failed: " + failures.joined(separator: ", "))
        print("Terminal ladder passed")
    }

    static var args: [String] { Array(CommandLine.arguments.dropFirst()) }
    static func box(_ terminal: String, _ client: String) async throws {
        let pid = try await open(terminal, client, "tandem-dashboard")
        await look(pid)
        let input = focused(pid)
        let title = windowTitle(pid)
        let window = AX.node(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute)
        let text = (AX.value(input, kAXValueAttribute) as? String)?.count ?? 0
        print("  role \(AX.string(input, kAXRoleAttribute)) · readable \(AX.visibleTail(input) != nil) · text \(text) · title names client \(InputTarget.terminalClient(title))",
              "· box \(AX.agentScreen(input)) · folder \(URL(string: AX.string(window, kAXDocumentAttribute))?.lastPathComponent ?? "-")")
        let target = InputTarget(prefs: prefs, enhance: false, automatic: true, dictation: true)
        if terminal == "cmux" {
            // No text through Accessibility: the prompt comes from the window image.
            try check(text == 0 && ScreenText.needed(input), "cmux now shows text to Accessibility")
        }
        if terminal == "cmux", args.contains("tree"), let window {
            // Where cmux names the workspace: selected rows and their texts, outside the terminal pane.
            var queue = [(window, 0)], seen = 0
            while !queue.isEmpty, seen < 400 {
                let (e, depth) = queue.removeFirst(); seen += 1
                let role = AX.string(e, kAXRoleAttribute)
                let label = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXIdentifierAttribute].map { AX.string(e, $0) }.filter { !$0.isEmpty }
                let selected = AX.value(e, kAXSelectedAttribute) as? Bool == true
                if !label.isEmpty || selected { print("  ax \(String(repeating: " ", count: depth))\(role)\(selected ? " selected" : "") \(label.map { String($0.prefix(50)) })") }
                queue += ((AX.value(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []).map { ($0, depth + 1) }
            }
        }
        try check(InputTarget.terminalClient(title) || AX.agentScreen(input), "prompt not recognised")
        guard let target else { throw Failure("no dictation target") }
        print("  dictation target · \(target.client) · start \(client == "codex" ? "placeholder" : "empty") · auto \(target.canAutoInsert) · route \(target.routeTitle ?? "-")")
        try check(target.routeTitle != nil && target.client == (client == "codex" ? "Codex CLI" : "Claude Code"), "not a destination")
    }

    // A browser, the app's watcher and draft controller, and one terminal session.
    @MainActor final class Scene {
        let browser: Browser, workspace: Workspace, editor: DraftController, pid: pid_t
        let panels: Panels  // the app's own pop-ups, drawn on the guest screen
        var watcher: Watcher { workspace.watcher }
        init(_ terminal: String, _ client: String, prefs: Preferences, watchFirst: Bool = true, typedBefore: String? = nil,
             glances: [Int] = [1500, 1500, 1500]) async throws {
            Shots.folder = URL(fileURLWithPath: "/Users/admin/lab/.work/shots/" + UUID().uuidString)
            Shots.removeAll()
            // `fast` launches Chrome just before the glance, as the signed-app replay does.
            let late = TerminalLive.args.contains("fast")
            let terminalPID = late ? try await open(terminal, client, "tandem-dashboard") : nil
            browser = try Browser()
            (workspace, editor) = try harness(prefs)
            panels = Panels(editor)
            if let terminalPID { pid = terminalPID } else {
                do { pid = try await open(terminal, client, "tandem-dashboard") } catch { browser.stop(); throw error }
            }
            watcher.testPIDs = [browser.pid, pid]
            if let typedBefore { try await dictate(typedBefore, to: pid); try await wait(400) }
            watcher.start()
            try await browser.glance(glances)
            if TerminalLive.args.contains("late-window") { watcher.unavailableWindow = pid }
            try await activate(pid)
            try await wait(500)
            watcher.unavailableWindow = nil
        }
        func stop() { watcher.reset(restart: false); editor.cancel(); browser.stop() }
        func inserted() async throws -> Bool {
            for _ in 0..<40 {
                await look(pid)
                if !editor.busy && flat(tail(pid)).contains(flat(Draft.header)) { return true }
                try await wait(200)
            }
            return false
        }
    }
    static func requests() throws -> Int {
        let observed = try shell("\(guest) observed").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let attempts = Int(observed), attempts >= 0 else { throw Failure("No provider counter") }
        return attempts
    }
    nonisolated static let sentence = "use that animation on the sidebar"

    // The usual flow: look at two pages, speak into a dictation tool in the terminal, Recall adds the links.
    static func append(_ terminal: String, _ client: String) async throws {
        let before = try requests()
        let scene = try await Scene(terminal, client, prefs: prefs)
        defer { scene.stop() }
        try await dictate(sentence, to: scene.pid)
        let inserted = try await scene.inserted()
        await look(scene.pid)
        let shown = line(scene.pid) ?? ""
        // A recognised URL can differ by a character; the page names must be there, the distractor not.
        let links = ["post.html", "ops.html"].filter { flat(shown).contains($0) }.count
        print("  surface \(scene.editor.surface) · selected \(scene.editor.selected.count) · in prompt \(inserted) · words kept \(shown.hasPrefix(sentence)) · links \(links)")
        if !shown.hasPrefix(sentence) || !inserted { print(tail(scene.pid).split(separator: "\n").suffix(14).joined(separator: "\n")) }
        try check(inserted, "references never reached the prompt")
        try check(shown.hasPrefix(sentence), "the dictated words changed")
        try check(links == 2 && !flat(shown).contains("start.html"), "wrong links in the prompt")
        if terminal == "cmux" {
            let t = ScreenText.timings.sorted()
            print("  screen reads \(t.count) · p50 \(Int(t[t.count / 2])) ms · p95 \(Int(t[min(t.count - 1, t.count * 95 / 100)])) ms (VM, no Neural Engine)")
        }
        try await checkImages(scene)
        // Off by default: no countdown, nothing submitted.
        try await wait(AutoSend.seconds * 1000 + 800)
        try check(scene.editor.surface != .sending && (try requests()) == before, "sent without being switched on")
    }

    static func checkImages(_ scene: Scene) async throws {
        // Wait for the CLI to turn a paste into a chip, not merely for the text block.
        var text = ""
        for _ in 0..<18 {
            await look(scene.pid)
            text = flat(line(scene.pid) ?? "")
            if text.contains("[Image#2]") { break }
            try await wait(120)
        }
        let paths = scene.editor.selected.compactMap(\.imageSource).map { Shots.file($0.id) }
        let sizes = paths.compactMap { url -> CGSize? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { return nil }
            return CGSize(width: image.width, height: image.height)
        }
        let chips = text.components(separatedBy: "[Image#").count - 1
        let pathsLeaked = text.contains(".jpg") || text.contains("/Users/admin/")
        print("  attachments \(chips) · source sizes \(sizes) · path in prompt \(pathsLeaked)")
        if chips != 2 {
            print("  readback characters \(text.count) · image labels \(text.components(separatedBy: "Image").count - 1)")
        }
        try check(sizes.count == 2 && sizes.allSatisfy { $0.width >= 600 && $0.height >= 400 }, "screenshots missing or not full size")
        try check(chips == 2 && text.contains("[Image#1]") && text.contains("[Image#2]") && !pathsLeaked, "expected two image chips in the draft")
    }

    // Typed by hand into Claude Code in Ghostty: both pages go in, nothing else.
    // The model installed from the release zip that lab.sh serves (Resources/Rerank.json), as the app does.
    static func typed(_ terminal: String, _ client: String) async throws {
        let store = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".work/model-store")
        guard let m = ModelStore.manifest else { throw Failure("Resources/Rerank.json missing") }
        if ModelStore.installed(m.sha256, in: store) == nil {
            _ = try ModelStore.install(zip: URL(fileURLWithPath: ".work/Rerank.zip"), sha256: m.sha256, in: store)
        }
        Judge.scorer = ModelStore.scorer(in: store)
        try check(Judge.scorer != nil, "the installed model did not load")
        let before = try requests()
        // `fast`: the signed-app matrix timing, one second per tab; `paste` adds the draft at once (its flow trial).
        let fast = args.contains("fast")
        let draft = fast ? sentence : "make that sidebar move like that animatoin i just saw"
        let scene = try await Scene(terminal, client, prefs: prefs, glances: fast ? [1000, 1000, 1000] : [1200, 4000, 2500])
        defer { scene.stop() }
        if args.contains("late-window") {
            try check(scene.watcher.withheldWindows > 0, "The terminal window was never withheld.")
            print("  Withheld the first terminal window until typing")
        }
        if args.contains("paste") { try await dictate(draft, to: scene.pid) } else { try await type(draft, to: scene.pid, hid: true, interval: fast ? 38 : 12) }
        let typedAt = DispatchTime.now().uptimeNanoseconds
        let inserted = try await scene.inserted()
        let ms = Double(DispatchTime.now().uptimeNanoseconds - typedAt) / 1e6
        await look(scene.pid)
        let shown = line(scene.pid) ?? ""
        let links = ["post.html", "ops.html"].filter { flat(shown).contains($0) }.count
        print("  surface \(scene.editor.surface) · selected \(scene.editor.selected.count) · in prompt \(inserted) after \(Int(ms)) ms",
              "· words kept \(shown.hasPrefix(draft)) · links \(links) · start page \(flat(shown).contains("start.html"))")
        if !inserted { print(tail(scene.pid).split(separator: "\n").suffix(14).joined(separator: "\n")) }
        try check(inserted && shown.hasPrefix(draft), "the typed draft got no references or changed")
        try check(links == 2 && !flat(shown).contains("start.html") && scene.editor.selected.count == 2, "not exactly the sidebar and the animation")
        try await checkImages(scene)
        try check(try requests() == before, "the typed draft was submitted")
    }

    // A logged-out web chat composer in the same isolated Chrome profile. No account, nothing sent.
    static func web(_ site: String) async throws {
        let browser = try Browser(also: [site])
        defer { browser.stop() }
        let (workspace, editor) = try harness(prefs)
        defer { workspace.watcher.reset(restart: false); editor.cancel() }
        workspace.watcher.testPIDs = [browser.pid]
        workspace.watcher.start()
        try await browser.glance()
        post(kVK_ANSI_4, .maskCommand, to: browser.pid)
        // Turn down the cookie banner and click into the page's own composer, as a person would.
        let pid = browser.pid
        var composer: CGRect?
        for _ in 0..<30 where composer == nil {
            try await wait(1000)
            if let reject = await Task.detached(operation: { Self.frame(in: pid, roles: ["AXButton"], words: ["reject"]) }).value {
                click(reject, pid: pid)
                try await wait(1200)
            }
            composer = await Task.detached { Self.frame(in: pid, roles: ["AXTextArea", "AXTextField"], words: ["prompt", "ask", "anything", "message"]) }.value
        }
        guard let composer else { throw Failure("no composer (sign-in wall or bot check)") }
        click(composer, pid: pid)
        try await wait(1200)
        // Chrome does not always announce a clicked field; coming back to it does (Finder, then Chrome).
        if let finder = app("com.apple.finder") { try await activate(finder.processIdentifier); try await activate(pid); try await wait(800) }
        let focusedAX = AX.node(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute)
        let host = URL(string: site)?.host ?? "site"
        print("  composer \(AX.string(focusedAX, kAXRoleAttribute)) · \(AX.string(focusedAX, kAXDescriptionAttribute).prefix(40))")
        try await dictate(sentence, to: pid)
        var value = ""
        for _ in 0..<40 where !value.contains(Draft.marker) {
            try await wait(250)
            value = AX.value(AX.node(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute), kAXValueAttribute) as? String ?? ""
        }
        // Let the insert finish (screenshots are pasted after the links), then look at what the page shows.
        for _ in 0..<60 where editor.busy { try await wait(100) }
        try await wait(1500)
        value = AX.value(AX.node(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute), kAXValueAttribute) as? String ?? ""
        try shell("screencapture -x /tmp/web-\(host)-after.png")
        print("  surface \(editor.surface) · selected \(editor.selected.count) · composer has references \(value.contains(Draft.marker))",
              "· words kept \(value.hasPrefix(sentence)) · links \(browser.pages.dropFirst().filter(value.contains).count) · shot /tmp/web-\(host)-after.png")
        try check(value.contains(Draft.marker) && value.hasPrefix(sentence), "references not inserted in the composer")
    }
    // The first page element of a role whose label has one of the words: its screen frame.
    nonisolated static func frame(in pid: pid_t, roles: Set<String>, words: [String]) -> CGRect? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        func children(_ e: AXUIElement) -> [AXUIElement] { (AX.value(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
        func label(_ e: AXUIElement) -> String {
            [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, "AXDOMIdentifier"].map { AX.string(e, $0) }.joined(separator: " ").lowercased()
        }
        var queue = [AX.node(app, kAXFocusedWindowAttribute)].compactMap { $0 }, inPage = [AXUIElement](), seen = 0
        while !queue.isEmpty, seen < 3000, inPage.isEmpty {
            let e = queue.removeFirst(); seen += 1
            if AX.string(e, kAXRoleAttribute) == "AXWebArea" { inPage = [e] } else { queue += children(e) }
        }
        seen = 0
        while !inPage.isEmpty, seen < 12000 {
            let e = inPage.removeFirst(); seen += 1
            if roles.contains(AX.string(e, kAXRoleAttribute)), words.contains(where: label(e).contains) {
                let f = AX.frame(e)
                if f.width > 4, f.height > 4 { return f }
            }
            inPage += children(e)
        }
        return nil
    }
    static func click(_ rect: CGRect, pid: pid_t) {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
        let point = CGPoint(x: rect.midX, y: rect.midY)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
                .post(tap: .cghidEventTap)
        }
    }

    // Notches of a mouse wheel over the middle of `rect`: above 0 is towards older text. Only while `pid` is in front.
    static func wheel(_ notches: Int, over rect: CGRect, pid: pid_t) async throws {
        for _ in 0..<abs(notches) {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let event = CGEvent(scrollWheelEvent2Source: CGEventSource(stateID: .hidSystemState), units: .line, wheelCount: 1,
                                      wheel1: notches > 0 ? 1 : -1, wheel2: 0, wheel3: 0)
            else { throw Failure("Could not scroll, \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "nothing") is in front") }
            event.location = CGPoint(x: rect.midX, y: rect.midY)
            event.post(tap: .cghidEventTap)
            try await wait(40)
        }
    }

    // Record what Vision reads from real cmux screens, for the unit tests, and how long it takes.
    static func ocr(_ client: String) async throws {
        let pid = try await open(args.first { bundles.keys.contains($0) } ?? "cmux", client, "tandem-dashboard")
        func dump(_ state: String) async throws {
            try await wait(700)
            let ok = await ScreenText.refresh(pid)
            print("  needed \(ScreenText.needed(focused(pid))) · pane \(AX.frame(focused(pid) ?? AXUIElementCreateApplication(pid)))")
            let (lines, marks) = ScreenText.debug
            print("  \(state) · read \(ok) · \(Int(ScreenText.timings.last ?? -1)) ms · lines \(lines.count) · marks \(marks.map { "\(Int($0.y))+\(Int($0.height))@\(Int($0.x))" })")
            print("  LINES \(client) \(state) \(String(decoding: try JSONEncoder().encode(lines), as: UTF8.self))")
            print("  MARKS \(client) \(state) \(String(decoding: try JSONEncoder().encode(marks), as: UTF8.self))")
            print(ScreenText.assemble(lines, marks: marks))
            if let image = ScreenText.debugImage, let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "/tmp/ocr-\(client)-\(state).png") as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, image, nil); CGImageDestinationFinalize(dest)
            }
            print("  line \(AX.agentLine(focused(pid)) ?? "nil") · start \(AX.agentLine(focused(pid), voiceStart: true) ?? "nil")")
        }
        try await dump("empty")
        try await type(sentence, to: pid); try await dump("short")
        try await type(" and keep the spacing from the dashboard we looked at earlier, the one with the dunes photo and the blue header", to: pid)
        try await dump("wrapped")
        for _ in 0..<160 { post(kVK_Delete, to: pid) }
        try await wait(300)
        for _ in 0..<160 { post(kVK_Delete, to: pid) }
        try await type("use taht animaton on the sidebr", to: pid); try await dump("typos")
        let t = ScreenText.timings.sorted()
        print("  timings ms p50 \(Int(t[t.count / 2])) p95 \(Int(t[min(t.count - 1, t.count * 95 / 100)])) n \(t.count)")
    }

    // Two sessions in one Ghostty: Claude Code in tandem-dashboard, Codex in recall-app.
    // A dictation from Chrome that names Claude and the project lands only in that window.
    static func route(_ terminal: String) async throws {
        let scene = try await Scene(terminal, "claude", prefs: prefs)
        defer { scene.stop() }
        let codex = try await open(terminal, "codex", "recall-app")
        scene.watcher.testPIDs.insert(codex)
        // Visit each session once, as he would, so both empty prompts are remembered.
        for pid in [scene.browser.pid, codex, scene.pid] {
            try await activate(pid)
            try await wait(1500)
        }
        let remembered = scene.watcher.destinations.options(prefs: prefs)
        print("  remembered \(remembered.map(\.label))")
        try check(remembered.count == 2, "both sessions should be destinations")
        try await activate(scene.browser.pid)
        try await wait(700)
        scene.editor.testDictation("In Claude, make the tandem dashboard sidebar slide like that animation")
        var landed = false
        for _ in 0..<40 where !landed {
            try await wait(250)
            landed = flat(tail(scene.pid)).contains(flat(Draft.marker))
        }
        let shown = line(scene.pid) ?? ""
        print("  front \(NSWorkspace.shared.frontmostApplication?.processIdentifier == scene.pid ? "Claude Code window" : "other") · surface \(scene.editor.surface)",
              "· in prompt \(landed) · links \(scene.browser.pages.dropFirst().filter { flat(shown).contains(flat($0)) }.count)")
        try check(landed && NSWorkspace.shared.frontmostApplication?.processIdentifier == scene.pid, "the dictation did not land in the Claude Code window")
        try check(shown.hasPrefix("In Claude, make the tandem dashboard sidebar"), "the dictation changed")
        try check(AX.agentLine(focused(codex), voiceStart: true) == "Ask Codex to do anything", "the Codex session changed")
    }

    // Auto-send, switched on for this CLI only.
    static func send(_ terminal: String, _ client: String) async throws {
        var on = prefs
        on.auto_send = [client == "codex" ? "terminal:codex" : "terminal:claude"]
        func countdown(_ scene: Scene) async throws {
            for _ in 0..<40 where scene.editor.surface != .sending { try await wait(100) }
            try check(scene.editor.surface == .sending, "no countdown after a verified insert (surface \(scene.editor.surface))")
        }
        // 1. Sent after the countdown, exactly once.
        do {
            let before = try requests()
            let scene = try await Scene(terminal, client, prefs: on)
            defer { scene.stop() }
            try await dictate(sentence, to: scene.pid)
            try check(try await scene.inserted(), "nothing inserted")
            try await countdown(scene)
            // The countdown pop-up is this process's own window: report where it is and capture it alone.
            let mine = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                .filter { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid() }
            for w in mine {
                let b = w[kCGWindowBounds as String] as? [String: CGFloat] ?? [:]
                print("  countdown window \(Int(b["X"] ?? -1)),\(Int(b["Y"] ?? -1)) \(Int(b["Width"] ?? 0))×\(Int(b["Height"] ?? 0)) on a \(Int(NSScreen.main?.frame.width ?? 0)) pt screen")
                if let id = w[kCGWindowNumber as String] as? Int { try shell("screencapture -x -o -l\(id) /tmp/countdown-\(client).png") }
            }
            try check(try requests() == before, "sent before the countdown ended")
            for _ in 0..<50 where (try requests()) == before { try await wait(100) }
            // The CLI works on the prompt first; its box returns empty when it is done.
            var empty = false
            for _ in 0..<12 where !empty {
                try await wait(500)
                await look(scene.pid)
                empty = AX.agentLine(focused(scene.pid), voiceStart: true) != nil
            }
            let after = try requests()
            let shown = flat(tail(scene.pid)).components(separatedBy: flat(sentence)).count - 1
            // The CLIs also ask the model for a session title, so count the prompt, not requests.
            print("  sent after \(AutoSend.seconds) s · model requests \(after - before) · prompt box empty \(empty) · draft left the prompt \(!(line(scene.pid) ?? "").contains(sentence)) · sentence in transcript \(shown)×")
            // The transcript scrolls out of a screen read's region; the empty prompt and the request prove the send.
            // After a turn Codex may show another hint in its box; the draft has left the prompt either way.
            let cleared = empty || !(line(scene.pid) ?? "").contains(sentence)
            try check(after > before && cleared && (shown >= 1 || ScreenText.needed(focused(scene.pid))), "expected the prompt submitted")
            try await close(terminal)
        }
        // 2. Escape during the countdown: nothing sent.
        do {
            let before = try requests()
            let scene = try await Scene(terminal, client, prefs: on)
            defer { scene.stop() }
            try await dictate(sentence, to: scene.pid)
            try check(try await scene.inserted(), "nothing inserted")
            try await countdown(scene)
            post(kVK_Escape, to: scene.pid, hid: true)
            try await wait(AutoSend.seconds * 1000 + 800)
            print("  Escape · surface \(scene.editor.surface) · requests \(try requests() - before)")
            try check(scene.editor.surface != .sending && (try requests()) == before, "Escape did not cancel")
            try await close(terminal)
        }
        // 3. The prompt changes without a key Recall can see: the re-check refuses.
        do {
            let before = try requests()
            let scene = try await Scene(terminal, client, prefs: on)
            defer { scene.stop() }
            try await dictate(sentence, to: scene.pid)
            try check(try await scene.inserted(), "nothing inserted")
            try await countdown(scene)
            try await type(" also", to: scene.pid)
            try await wait(AutoSend.seconds * 1000 + 800)
            print("  changed prompt · surface \(scene.editor.surface) · hint \(scene.editor.hint) · requests \(try requests() - before)")
            try check((try requests()) == before, "a changed prompt was sent")
            try await close(terminal)
        }
        // 4. A draft written before Recall watched the field is never sent.
        do {
            let before = try requests()
            let scene = try await Scene(terminal, client, prefs: on, typedBefore: sentence)
            defer { scene.stop() }
            try await wait(AutoSend.seconds * 1000 + 2500)
            print("  unseen draft · surface \(scene.editor.surface) · requests \(try requests() - before)")
            try check(scene.editor.surface != .sending && (try requests()) == before, "an unseen draft was sent")
        }
    }
}
