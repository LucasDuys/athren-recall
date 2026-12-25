import AppKit
import ApplicationServices
import Carbon
import OSLog

// `lab.sh run terminal replies`: the typed reply in real text boxes of the guest, through Recall's own code (ReplyField,
// ReplyPlace). His text is typed first; the reply must go in once, after it, and the app's own Cmd+Z must take it back.
// Nothing is sent: no Return is ever posted. Also the thread read of a LinkedIn-like page whose last message is a shared
// post. Synthetic text only, disposable guest only.
extension TerminalLive {
    static func protectedClipboard() throws -> Int {
        let board = NSPasteboard.general, item = NSPasteboardItem()
        item.setString("fictional private item", forType: .string)
        item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        board.clearContents()
        try check(board.writeObjects([item]), "No protected fixture")
        return board.changeCount
    }

    static func repliesBoxes(_ args: [String]) async throws {
        let fm = FileManager.default
        // A busy app answers within a second or not at all: never wait the default 6 s per call.
        AX.limitWaits() // As the app does at launch.
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("recall-boxes-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let port = String(Int.random(in: 51800..<58500))
        let pages = root.appendingPathComponent("pages")
        try fm.copyItem(at: URL(fileURLWithPath: "/Users/admin/term/Boxes"), to: pages)
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = ["-m", "http.server", port, "--bind", "127.0.0.1", "--directory", pages.path]
        server.standardOutput = FileHandle.nullDevice; server.standardError = FileHandle.nullDevice
        try server.run()
        defer { server.terminate() }
        try await wait(400)
        var prefs = Preferences()
        prefs.replies = true
        var rows = [String](), failures = 0
        func report(_ name: String, _ ok: Bool, _ detail: String) {
            rows.append("\(ok ? "PASS" : "FAIL") \(name) · \(detail)")
            if !ok { failures += 1 }
            print(rows.last!)
        }
        // Some lab images do not expose a Safari web area. Only that skips; a page without focus still fails.
        func noPage(_ app: NSRunningApplication) -> Bool {
            var queue = (AX.value(AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute) as? [AXUIElement]) ?? [], i = 0
            let deadline = Date().addingTimeInterval(4)
            while i < min(queue.count, 4000), Date() < deadline {
                let e = queue[i]; i += 1
                if AX.string(e, kAXRoleAttribute) == "AXWebArea" { return false }
                queue += (AX.value(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
            }
            return true
        }
        // What the focused box exposes, names and lengths only.
        func exposure(_ e: AXUIElement) -> String {
            var settable: DarwinBoolean = false
            AXUIElementIsAttributeSettable(e, kAXSelectedTextAttribute as CFString, &settable)
            let value = AX.value(e, kAXValueAttribute)
            let count = (AX.value(e, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue
            return "\(AX.string(e, kAXRoleAttribute)) AXValue \(value.map { ($0 as? String).map { "str(\($0.count))" } ?? "other" } ?? "nil") "
                + "chars \(count.map(String.init) ?? "nil") selected-text write \(settable.boolValue ? "yes" : "no")"
                // What an empty write at the caret reports (it changes nothing): a box can say "not writable" and still succeed.
                + " (empty write \(AXUIElementSetAttributeValue(e, kAXSelectedTextAttribute as CFString, "" as CFString).rawValue))"
        }
        // Where ReplyField(prefs:) stops, flags only.
        func why() -> String {
            guard let app = Foreground.current else { return "no foreground" }
            guard let window = AX.node(app.element, kAXFocusedWindowAttribute) else { return "\(app.name): no focused window" }
            guard let input = AX.node(app.element, kAXFocusedUIElementAttribute) else { return "\(app.name): no focused element" }
            let role = AX.string(input, kAXRoleAttribute)
            var settable: DarwinBoolean = false
            AXUIElementIsAttributeSettable(input, kAXSelectedTextAttribute as CFString, &settable)
            var out = "\(app.name) focused \(role) editable \(AX.value(input, "AXEditable") as? Bool == true) settable \(settable.boolValue) secure \(AX.secure(input))"
            if app.browser {
                let page = AX.webArea(nil, focus: input)
                let url = AX.string(page, "AXURL")
                out += " webArea \(page != nil) url \(url.count) chars kind \(AX.browserKind(url, prefs).map { "\($0)" } ?? "nil") private \(recall_private_window(app.name + "\n" + AX.string(window, kAXTitleAttribute)))"
            }
            return out + " frame \(AX.frame(input).isEmpty ? "empty" : "ok")"
        }
        // A page that did not take focus: focus its first text box through Accessibility (guest only).
        func focusBox(_ app: NSRunningApplication) async throws {
            let ax = AXUIElementCreateApplication(app.processIdentifier)
            if let f = AX.node(ax, kAXFocusedUIElementAttribute), ["AXTextArea", "AXTextField"].contains(AX.string(f, kAXRoleAttribute))
                || AX.value(AX.node(ax, kAXFocusedUIElementAttribute), "AXEditable") as? Bool == true { return }
            guard let window = AX.node(ax, kAXFocusedWindowAttribute) ?? AX.node(ax, kAXMainWindowAttribute)
                ?? (AX.value(ax, kAXWindowsAttribute) as? [AXUIElement])?.first else { return }
            var queue = [window], i = 0
            let deadline = Date().addingTimeInterval(5)
            while i < min(queue.count, 2500), Date() < deadline {
                let e = queue[i]; i += 1
                let role = AX.string(e, kAXRoleAttribute)
                if role == "AXTextArea" || (AX.value(e, "AXEditable") as? Bool == true && role != "AXWebArea" && role != "AXGroup" || role == "AXGroup" && AX.value(e, "AXEditable") as? Bool == true && !AX.frame(e).isEmpty && AX.string(e, kAXDescriptionAttribute).contains("message")) {
                    AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                    try await wait(400)
                    // Still not focused (Safari): click into the box, guest only.
                    if AX.node(ax, kAXFocusedUIElementAttribute).map({ CFEqual($0, e) }) != true {
                        let f = AX.frame(e), point = CGPoint(x: f.maxX - 12, y: f.maxY - 10)
                        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
                        }
                        try await wait(400)
                    }
                    return
                }
                queue += (AX.value(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
            }
        }
        func front(_ bundle: String) async throws -> NSRunningApplication {
            for _ in 0..<60 {
                if let a = NSWorkspace.shared.frontmostApplication, a.bundleIdentifier == bundle { return a }
                try await wait(100)
            }
            throw Failure("\(bundle) did not come to the front")
        }
        // One box: his "tues?" there, the reply " works" put in by Recall, then Cmd+Z.
        func box(_ name: String, bundle: String, open: [String]) async throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = open
            try p.run(); p.waitUntilExit()
            let app = try await front(bundle)
            defer { app.terminate() }
            try await wait(1500)
            try await focusBox(app)
            if bundle == "com.apple.TextEdit" {
                post(kVK_DownArrow, .maskCommand, to: app.processIdentifier, hid: true)
                try await wait(300)
            }
            if bundle == "com.apple.Safari", noPage(app) {
                try await wait(2500)
                try await focusBox(app)
            }
            // An app that has just opened can be busy and give no answer: TextEdit does its last loading about 2.5 s after it opened, and
            // Recall takes a silent app for one without a box. Only after a silence it is asked again, 3 s at most. An answer without a
            // box is red at once.
            let asked = Date()
            var found: ReplyField?, silent = 0
            repeat {
                AX.askAgain() // As every tap does.
                let before = AX.silences
                found = ReplyField(prefs: prefs)
                if found != nil || AX.silences == before { break }
                silent += 1
                try await wait(100)
            } while bundle == "com.apple.TextEdit" && Date().timeIntervalSince(asked) < 3
            if silent > 0 { print("BUSY \(name) · no answer to \(silent) readings, \(found == nil ? "no box" : "its box") after \(Int(Date().timeIntervalSince(asked) * 1000)) ms") }
            guard let reply = found else {
                if bundle == "com.apple.Safari", noPage(app) { rows.append("SKIP \(name) · Safari exposes no web area in this guest"); return print(rows.last!) }
                return report(name, false, "no reply box found · \(why())")
            }
            let before = reply.value
            let shown = exposure(reply.field)
            guard before == "tues?" else { return report(name, false, "test input not read: \(before.map { "\($0.count) chars" } ?? "unreadable") · \(shown)") }
            let range = try await reply.write(" works")
            try await wait(300)
            let after = reply.value ?? ""
            let once = after.components(separatedBy: " works").count == 2 && after == before.map { $0 + " works" }
            // The app's own Cmd+Z; a browser may still be settling the edit, so one more try if nothing changed yet.
            try await wait(500)
            for _ in 0..<2 where reply.value == after {
                post(kVK_ANSI_Z, .maskCommand, to: app.processIdentifier, hid: true)
                try await wait(700)
            }
            let undone = reply.value == before
            let undoneChars = reply.value?.count ?? -1
            report(name, once && undone, "\(shown) · in once \(once) · range \(range != nil) · Cmd+Z restores his text \(undone) (\(after.count) → \(undoneChars) chars)")
            app.terminate()
            try await wait(800)
        }
        // How long he waits after a tap in every kind of box, with a writer as slow as Claude (2 s) and the setting on: after a
        // click, and after words of his own. `lab.sh run terminal replies instant` runs only this.
        func instant() async {
            let cli = #"""
                #!/bin/bash
                while IFS= read -r line; do
                  if [[ "$line" == *'"/clear"'* ]]; then echo '{"type":"result","subtype":"success","is_error":false,"result":""}'; continue; fi
                  echo ask >> "$0.calls"; sleep 2
                  echo '{"type":"result","subtype":"success","is_error":false,"result":"<reply>start with the live demo</reply>"}'
                done
                """#
            for (place, platform, page) in [("WhatsApp app", ReplyPlatform.whatsapp, ""), ("WhatsApp in Chrome", .whatsapp, "chat.html"), ("web chat", .chat, "chat.html"), ("LinkedIn chat", .linkedin, "linkedin.html"),
                                            ("LinkedIn comment", .linkedin, "linkedin-post.html"), ("X reply", .x, "linkedin-post.html"), ("Gmail", .email, "mail.html?paste")] {
                for (how, typed) in [("clicked", ""), ("words typed", "well"), ("back from another app", "")] + (page.isEmpty ? [("after Claude's rest", "")] : []) {
                    let name = "Instant, \(place), \(how)"
                    do {
                        let p = Process()
                        if page.isEmpty {
                            p.executableURL = URL(fileURLWithPath: "/Users/admin/lab/.work/Chat Box.app/Contents/MacOS/Reply Box")
                            p.arguments = ["whatsapp", "", "plain"]
                        } else {
                            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                            p.arguments = ["-na", "Google Chrome", "--args", "--user-data-dir=" + root.appendingPathComponent("chrome-instant").path, "--no-first-run",
                                           "--no-default-browser-check", "--force-renderer-accessibility", "--new-window", "--window-size=1500,900", "http://127.0.0.1:\(port)/" + page]
                        }
                        try p.run()
                        let app = try await front(page.isEmpty ? "net.whatsapp.recall.test" : "com.google.Chrome")
                        defer { app.terminate() }
                        try await wait(2500)
                        if !page.isEmpty { try await focusBox(app) }
                        func writer(_ kind: String) throws -> (ClaudeSession, URL) {
                            let url = root.appendingPathComponent(kind + "-" + UUID().uuidString)
                            try cli.write(to: url, atomically: true, encoding: .utf8)
                            try standIn(url)
                            return (ClaudeSession(cli: { url }, timeout: 8, settle: .zero, arguments: ReplyWriter.arguments, rests: false), url)
                        }
                        func calls(_ url: URL) -> Int { ((try? String(contentsOf: url.appendingPathExtension("calls"), encoding: .utf8)) ?? "").split(separator: "\n").count }
                        let (main, mainCLI) = try writer("tap"), (early, earlyCLI) = try writer("ahead")
                        defer { main.close(); early.close() }
                        var set = prefs; set.replies_ahead = true
                        let (model, _) = try harness(set)
                        let replies = Replies(model, session: main, aheadSession: early, focusedReply: { let r = ReplyField(prefs: $0); r?.platform = platform; return r })
                        replies.configure(set)
                        defer { var off = set; off.replies = false; replies.configure(off) }
                        guard let editor = ReplyField(prefs: set) else { throw Failure("no reply box · \(why())") }
                        let start = editor.value ?? ""
                        if how == "back from another app" {
                            guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { throw Failure("Finder is not running") }
                            try await activate(finder.processIdentifier); try await wait(800); try await activate(app.processIdentifier)
                        } else { click(CGRect(x: editor.frame.maxX - 20, y: editor.frame.midY, width: 2, height: 2), pid: app.processIdentifier) }
                        if !typed.isEmpty { try await wait(600); try await type(typed, to: app.processIdentifier, hid: true) }
                        // He looks at it for three and a half seconds.
                        try await wait(3500)
                        // Nothing is ready any more and he touches nothing: only the end of a rest starts a look (Replies.checkFront).
                        if how == "after Claude's rest" {
                            replies.ahead.drop("the lab"); try await wait(1500)
                            guard replies.ahead.drafts.isEmpty else { throw Failure("something else started a look") }
                            replies.ahead.lookOnce(at: Date()); try await wait(3500)
                        }
                        let own = editor.value ?? "", began = Date().ms
                        for down in [true, false] {
                            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_RightOption), keyDown: down)!
                            event.type = .flagsChanged
                            event.flags = down ? CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x40) : []
                            event.post(tap: .cghidEventTap)
                            try await wait(55)
                        }
                        let expected = own + (own.isEmpty ? "" : " ") + "start with the live demo"
                        for _ in 0..<700 where editor.value != expected { try await wait(10) }
                        let ms = Date().ms - began, exact = editor.value == expected
                        for _ in 0..<50 where replies.pending || replies.writing { try await wait(100) }
                        // Its own paste is no start of his.
                        let before = calls(earlyCLI)
                        try await wait(1500)
                        report(name, exact && own == start + typed && ms < 800 && calls(mainCLI) == 0 && calls(earlyCLI) == before,
                               "\(ms) ms · exact \(exact) · his words \(own == start + typed) · asked before \(before), at the tap \(calls(mainCLI)), after it \(calls(earlyCLI) - before) · \(replies.notice ?? "no warning")")
                    } catch { report(name, false, error.localizedDescription) }
                    try? await wait(900)
                }
            }
        }
        // The newest message is private: he is told, nothing is asked or put in. A voice note is answered as one. A WhatsApp
        // or a Slack that is busy for 0.2 s at the tap still gets its reply, every time. `lab.sh run terminal replies newest` runs only this.
        func newest() async throws {
            for (mode, says, puts) in [("secret", "Newest message is private", false), ("voice", "[voice message]", true)]
                + ["stalls", "stalls in Slack"].flatMap({ Array(repeating: ($0, "which part comes first?", true), count: args.contains("newest") ? 10 : 3) }) {
                let name = "WhatsApp newest message, \(mode)"
                do {
                    let p = Process()
                    // Recall looks a second time in an app it knows by its identifier. The Reply Box has none.
                    let slack = mode == "stalls in Slack"
                    p.executableURL = URL(fileURLWithPath: "/Users/admin/lab/.work/\(slack ? "Slack" : mode == "stalls" ? "Chat" : "Reply") Box.app/Contents/MacOS/Reply Box")
                    p.arguments = ["whatsapp", "", "plain", slack ? "stalls" : mode]
                    try p.run()
                    defer { if p.isRunning { p.terminate() } }
                    for _ in 0..<60 where Foreground.current?.pid != p.processIdentifier { try await wait(100) }
                    try await wait(400)
                    let cli = root.appendingPathComponent("newest-" + UUID().uuidString)
                    try #"""
                        #!/bin/bash
                        while IFS= read -r line; do
                          if [[ "$line" == *'"/clear"'* ]]; then echo '{"type":"result","subtype":"success","is_error":false,"result":""}'; continue; fi
                          echo "$line" >> "$0.calls"; sleep 0.75
                          echo '{"type":"result","subtype":"success","is_error":false,"result":"<reply>start with the live demo</reply>"}'
                        done
                        """#.write(to: cli, atomically: true, encoding: .utf8)
                    try standIn(cli)
                    let session = ClaudeSession(cli: { cli }, timeout: 4, settle: .zero, arguments: ReplyWriter.arguments, rests: false)
                    defer { session.close() }
                    let (model, _) = try harness(prefs)
                    let replies = Replies(model, session: session, focusedReply: { let r = ReplyField(prefs: $0); if !slack { r?.platform = .whatsapp }; return r })
                    replies.configure(prefs)
                    defer { var off = prefs; off.replies = false; replies.configure(off) }
                    guard let editor = ReplyField(prefs: prefs), editor.app.pid == p.processIdentifier else { throw Failure("Could not read the native composer.") }
                    let began = Date().ms
                    for down in [true, false] {
                        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_RightOption), keyDown: down)!
                        event.type = .flagsChanged
                        event.flags = down ? CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x40) : []
                        event.post(tap: .cghidEventTap)
                        try await wait(55)
                    }
                    var notice = ""
                    for _ in 0..<60 {
                        try await wait(100)
                        if let now = replies.notice { notice = now; break }
                        if !replies.pending, !replies.writing, editor.value == "start with the live demo" { break }
                    }
                    let asked = (try? String(contentsOf: cli.appendingPathExtension("calls"), encoding: .utf8)) ?? "", value = editor.value ?? "?"
                    let right = puts ? asked.contains(says) && value == "start with the live demo" && notice.isEmpty : asked.isEmpty && value.isEmpty && notice == says
                    report(name, right && !asked.contains("synthetic772"), "asked \(!asked.isEmpty) · put in \(value == "start with the live demo") · \(notice.isEmpty ? "no warning" : notice) · \(Date().ms - began) ms")
                } catch { report(name, false, error.localizedDescription) }
                try await wait(600)
            }
        }
        // Recall's new listener hears the key, by its own word: held a second, too long for a tap, the key only leaves one line in
        // Recall's log. A press in the same millisecond in which the listener is made does not reach it, and a release alone is no tap
        // (24 December: 4 of 8 times). One key, 0.1 s after the listener was made; no line within a second: red. How soon the line stood.
        func listening() async throws -> Int64 {
            try await wait(100)
            let began = Date()
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_RightOption), keyDown: down)!
                event.type = .flagsChanged
                event.flags = down ? CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x40) : []
                event.post(tap: .cghidEventTap)
                if down { try await wait(1000) }
            }
            let released = Date()
            while Date().timeIntervalSince(released) < 1 {
                try await wait(50)
                let store = try OSLogStore(scope: .currentProcessIdentifier)
                let lines = try store.getEntries(at: store.position(date: began), matching: NSPredicate(format: "subsystem == %@", "nl.athren.recall"))
                if lines.contains(where: { $0.date >= began && $0.composedMessage.hasPrefix("replies: no tap, the key was held") }) { return Int64(Date().timeIntervalSince(released) * 1000) }
            }
            throw Failure("Recall's listener did not hear a key held for a second")
        }
        // A click on a message took the keyboard out of WhatsApp's message box: the tap gives it back and writes there. With the
        // keyboard in the search box, or a picture over the message box, nothing is asked and nothing goes in. Nor when WhatsApp
        // hangs just then and cannot say where the keyboard is. `lab.sh run terminal replies away` runs only these, five times each.
        func away() async throws {
            let scenes = [("away", "", true), ("away-search", "", false), ("away-search", "hangs", false), ("away-covered", "", false)]
            for (mode, busy, puts) in args.contains("away") ? (0..<5).flatMap({ _ in scenes }) : scenes {
                let name = "WhatsApp without the keyboard, \(mode)\(busy.isEmpty ? "" : ", " + busy)"
                do {
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: "/Users/admin/lab/.work/Chat Box.app/Contents/MacOS/Reply Box")
                    p.arguments = ["whatsapp", "", "plain", mode] + (busy.isEmpty ? [] : [busy])
                    let diary = root.appendingPathComponent("diary-" + UUID().uuidString)
                    try Data().write(to: diary)
                    p.environment = ProcessInfo.processInfo.environment.merging(["RECALL_BOX_DIARY": diary.path]) { $1 }
                    try p.run()
                    defer { if p.isRunning { p.terminate() } }
                    for _ in 0..<60 where Foreground.current?.pid != p.processIdentifier { try await wait(100) }
                    try await wait(400)
                    guard let app = Foreground.current, app.pid == p.processIdentifier, let window = AX.node(app.element, kAXFocusedWindowAttribute) else { throw Failure("No chat window.") }
                    func box(_ e: AXUIElement, _ depth: Int = 0) -> AXUIElement? {
                        if AX.string(e, kAXIdentifierAttribute) == WhatsAppBox.box { return e }
                        return depth > 6 ? nil : (AX.value(e, kAXChildrenAttribute) as? [AXUIElement] ?? []).lazy.compactMap { box($0, depth + 1) }.first
                    }
                    let before = AX.node(app.element, kAXFocusedUIElementAttribute)
                    guard let field = box(window), before.map({ CFEqual($0, field) }) != true else { throw Failure("The message box has the keyboard already.") }
                    let cli = root.appendingPathComponent("away-" + UUID().uuidString)
                    try #"""
                        #!/bin/bash
                        while IFS= read -r line; do
                          if [[ "$line" == *'"/clear"'* ]]; then echo '{"type":"result","subtype":"success","is_error":false,"result":""}'; continue; fi
                          echo "$line" >> "$0.calls"; sleep 0.5
                          echo '{"type":"result","subtype":"success","is_error":false,"result":"<reply>start with the live demo</reply>"}'
                        done
                        """#.write(to: cli, atomically: true, encoding: .utf8)
                    try standIn(cli)
                    let session = ClaudeSession(cli: { cli }, timeout: 4, settle: .zero, arguments: ReplyWriter.arguments, rests: false)
                    defer { session.close() }
                    let (model, _) = try harness(prefs)
                    let replies = Replies(model, session: session)
                    replies.configure(prefs)
                    defer { var off = prefs; off.replies = false; replies.configure(off) }
                    let heard = try await listening()
                    try await wait(600) // The key was let go: a WhatsApp that hangs at that is over it before the tap.
                    try Data().write(to: diary)
                    // The system's own count of modifier keys, apart from WhatsApp and Recall, and how often an app gave no answer.
                    func pressed() -> UInt32 { CGEventSource.counterForEventType(.combinedSessionState, eventType: .flagsChanged) }
                    let presses = pressed(), silences = AX.silences
                    let began = Date().ms
                    for down in [true, false] {
                        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_RightOption), keyDown: down)!
                        event.type = .flagsChanged
                        event.flags = down ? CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x40) : []
                        event.post(tap: .cghidEventTap)
                        try await wait(55)
                    }
                    var notice = ""
                    for _ in 0..<60 {
                        try await wait(100)
                        if let now = replies.notice { notice = now; break }
                        // Only where a reply is due: its own question would count as one that met the hang.
                        if puts, !replies.pending, !replies.writing, AX.text(field) == "start with the live demo" { break }
                    }
                    // Read at once, when a hanging WhatsApp gives no answer and any other an empty box, and again when the hang is over.
                    let silent = AX.silences - silences // Before the scene asks anything itself here.
                    let first = AX.text(field)
                    if !puts { try await wait(600); AX.askAgain() }
                    let asked = (try? String(contentsOf: cli.appendingPathExtension("calls"), encoding: .utf8)) ?? "", value = AX.text(field) ?? "?"
                    let came = try String(contentsOf: diary, encoding: .utf8).split(separator: "\n").map(String.init)
                    let wrote = asked.contains("which part comes first?") && value == "start with the live demo" && notice.isEmpty
                        && Set(came) == ["down", "up", "keyboard", "text"]
                    // Any key pressed in that window, a Return too, gives the box another name (ReplyBox.swift).
                    let untouched = asked.isEmpty && value.isEmpty && (first ?? (busy.isEmpty ? "?" : "")).isEmpty && came == ["down", "up"]
                        && AX.string(field, kAXIdentifierAttribute) == WhatsAppBox.box
                    let stayed = !notice.isEmpty && (busy.isEmpty || silent > 0) && AX.node(app.element, kAXFocusedUIElementAttribute).map { CFEqual($0, field) } != true
                    let right = puts ? wrote : untouched && stayed
                    report(name, right, "asked \(!asked.isEmpty) · in the message box \(value == "start with the live demo") · \(notice.isEmpty ? "no warning" : notice) · \(Date().ms - began) ms"
                        + " · listener heard a held key, line after \(heard) ms · keys at the system +\(pressed() &- presses) · no answer \(silent) times · read at once \(first == nil ? "no answer" : first == "" ? "empty" : "text") · what reached WhatsApp: \(came.isEmpty ? "nothing" : came.joined(separator: " "))")
                } catch { report(name, false, error.localizedDescription) }
                try await wait(600)
            }
        }
        if args.contains("newest") {
            try await newest()
            return try check(failures == 0, "\(failures) of \(rows.count) failed")
        }
        if args.contains("away") {
            try await away()
            return try check(failures == 0, "\(failures) of \(rows.count) failed")
        }
        if args.contains("instant") {
            await instant()
            return try check(failures == 0, "\(failures) of \(rows.count) boxes are not instant")
        }
        // A box with no AXValue (count + AXStringForRange, write refused), plain and busy (Cmd+V handled 600 ms late):
        // the reply goes in once by paste after his text, his clipboard comes back, never pasted into the box.
        for mode in ["plain", "busy"] {
            let name = "Hidden box (\(mode))"
            do {
                let board = NSPasteboard.general
                board.clearContents(); board.setString("OLD CLIPBOARD 4471", forType: .string)
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/Users/admin/lab/.work/Reply Box.app/Contents/MacOS/Reply Box")
                p.arguments = [mode]
                try p.run()
                defer { p.terminate() }
                let app = try await front("nl.athren.recall.test.replybox")
                try await wait(800)
                guard let reply = ReplyField(prefs: prefs) else { report(name, false, "no reply box found · \(why())"); continue }
                let shown = exposure(reply.field)
                guard reply.value == "tues?" else { report(name, false, "his text not read (\(reply.value?.count ?? -1) chars) · \(shown)"); continue }
                let range = try await reply.write(" works")
                try await wait(1200)
                let after = reply.value ?? ""
                let clipboard = board.string(forType: .string) ?? ""
                let once = after == "tues? works", old = after.contains("OLD CLIPBOARD"), restored = clipboard == "OLD CLIPBOARD 4471"
                post(kVK_ANSI_Z, .maskCommand, to: app.processIdentifier, hid: true)
                try await wait(600)
                let undone = reply.value == "tues?"
                report(name, once && !old && restored && undone,
                       "\(shown) · in once \(once) · old clipboard in the box \(old) · his clipboard back \(restored) · range \(range != nil) · Cmd+Z \(undone)")
            } catch { report(name, false, error.localizedDescription) }
            try await wait(600)
        }
        // On a screen above the main one every y is negative: the text above the box, never what is under it.
        do {
            let name = "Window above the main screen", p = Process()
            p.executableURL = URL(fileURLWithPath: "/Users/admin/lab/.work/Reply Box.app/Contents/MacOS/Reply Box")
            p.arguments = ["above"]
            try p.run()
            defer { p.terminate() }
            for _ in 0..<60 where Foreground.current?.pid != p.processIdentifier { try await wait(100) }
            try await wait(800)
            guard let reply = ReplyField(prefs: prefs), reply.app.pid == p.processIdentifier else { throw Failure("no reply box found · \(why())") }
            reply.platform = .email
            reply.read()
            // macOS shows a window's title as a text above everything else. Nothing more may come along.
            let texts = reply.thread.map(\.text).filter { $0 != AX.string(reply.window, kAXTitleAttribute) }
            let up = reply.frame.maxY < 0, over = texts == ["Sam: are we still on for tuesday?"]
            let under = reply.below == ["Kai: another conversation, under the box"]
            let range = try await reply.write(" works")
            try await wait(300)
            report(name, up && over && under && range != nil && reply.value == "tues? works",
                   "above the screen \(up) · text above the box \(over)\(over ? "" : " \(texts)") · under it \(under) · in once \(reply.value == "tues? works") · range \(range != nil)")
        } catch { report("Window above the main screen", false, error.localizedDescription) }
        try await wait(600)
        let base = "http://127.0.0.1:\(port)/"
        do {
            // A new document can restore the previous trial or autocorrect the typed fixture.
            let file = root.appendingPathComponent("draft.txt")
            try "tues?".write(to: file, atomically: true, encoding: .utf8)
            try await box("TextEdit", bundle: "com.apple.TextEdit", open: ["-n", "-a", "TextEdit", file.path])
        }
        catch { report("TextEdit", false, error.localizedDescription) }
        for (name, page) in [("Chrome textarea", "textarea.html"), ("Chrome contenteditable", "editable.html")] {
            do { try await box(name, bundle: "com.google.Chrome", open: ["-na", "Google Chrome", "--args", "--user-data-dir=" + root.appendingPathComponent("chrome-\(page)").path,
                                                                           "--no-first-run", "--no-default-browser-check", "--force-renderer-accessibility", "--new-window", base + page]) }
            catch { report(name, false, error.localizedDescription) }
        }
        do { try await box("Safari textarea", bundle: "com.apple.Safari", open: ["-a", "Safari", "/Users/admin/term/Boxes/textarea.html"]) }
        catch { report("Safari textarea", false, error.localizedDescription) }

        // The actual draft path with a slow local writer. A second and third tap while it is
        // thinking must preserve the first request. No account, external model or send.
        func draft(_ editor: ReplyField, expects: [String], excludes: [String] = [], delayed: Bool = false, concealed: Bool = false, name: String = "LinkedIn repeat taps") async throws {
            let cli = root.appendingPathComponent("fake-" + UUID().uuidString)
            let script = #"""
                #!/bin/bash
                while IFS= read -r line; do
                  case "$line" in
                    *'"/clear"'*) answer="" ;;
                    *)
                      if [[ -s "$0.calls" ]]; then
                        touch "$(dirname "$0")/pages/changed"
                        answer="<reply>show the prototype first</reply>"
                      else
                        answer="<reply>start with the live demo</reply>"
                      fi
                      echo "$line" >> "$0.calls"
                      sleep 0.75
                      ;;
                  esac
                  printf '{"type":"result","subtype":"success","is_error":false,"result":"%s"}\n' "$answer"
                done
                """#
            try script.write(to: cli, atomically: true, encoding: .utf8)
            try standIn(cli)
            let session = ClaudeSession(cli: { cli }, timeout: 4, settle: .zero, arguments: ReplyWriter.arguments, rests: false)
            defer { session.close() }
            let (model, _) = try harness(prefs)
            try check(model.draftProvider == .claude, "The fixture must use its local fake writer.")
            var reads = 0
            let replies = Replies(model, session: session, focusedReply: { prefs in
                reads += 1
                if delayed && editor.platform == .linkedin && reads == 1 { return nil }
                let current = ReplyField(prefs: prefs)
                current?.platform = editor.platform
                return current
            })
            replies.configure(prefs)
            defer { var off = prefs; off.replies = false; replies.configure(off) }
            func tap() async throws {
                guard editor.stillFocused else { throw Failure("Lost the fixture before Right Option.") }
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_RightOption), keyDown: down)!
                    event.type = .flagsChanged
                    event.flags = down ? CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x40) : []
                    event.post(tap: .cghidEventTap)
                    try await wait(55)
                }
            }
            let taps = delayed && editor.platform == .whatsapp ? 1 : 3
            for _ in 0..<taps { try await tap() }
            for _ in 0..<90 where replies.pending || replies.writing { try await wait(100) }
            if editor.platform == .whatsapp { try await wait(300) }
            let calls = (try? String(contentsOf: cli.appendingPathExtension("calls"), encoding: .utf8)) ?? ""
            let count = calls.split(separator: "\n").count
            let clean = expects.allSatisfy(calls.contains) && !excludes.contains(where: calls.contains)
            if editor.platform == .email {
                let once = editor.value == "I would start with the live demo" && replies.placed?.range != nil
                let safe = AX.string(editor.window, kAXTitleAttribute) == editor.title
                report("Gmail repeat taps", reads == 1 && count == 1 && clean && once && safe && replies.notice == nil,
                       "requests \(count) · context \(clean) · inserted once \(once) · no paste or Return \(safe) · \(replies.notice ?? "no warning")")
                return
            }
            if editor.platform == .whatsapp {
                if let body = calls.split(separator: "\n").first.flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }),
                   let told = (body["message"] as? [String: Any])?["content"] as? String {
                    print("  told, made-up chat:\n" + told.split(separator: "\n").suffix(14).map { "    " + $0 }.joined(separator: "\n"))
                }
                let expected = (editor.typed.isEmpty ? "" : editor.typed + " ") + "start with the live demo"
                let events = AX.string(editor.field, kAXIdentifierAttribute) == (concealed ? "pastes-0-returns-0" : "pastes-1-returns-0")
                let once = editor.value == expected && events && replies.placed?.range != nil && replies.notice == nil
                report("WhatsApp \(concealed ? "private clipboard " : "")\(delayed ? "late chat" : editor.typed.isEmpty ? "empty" : "typed")",
                       reads == (delayed ? 2 : 1) && count == 1 && clean && once,
                       "reads \(reads) · requests \(count) · context \(clean) · expected events, no Return \(events) · exact draft \(editor.value == expected) · \(replies.notice ?? "no warning")")
                return
            }
            let once = editor.value?.trimmingCharacters(in: .whitespacesAndNewlines) == "start with the live demo"
            let ok = reads == (delayed ? 2 : 1) && count == 1 && clean && once
            report(name, ok, "reads \(reads) · requests \(count) · context \(clean) · inserted once \(once) · \(replies.notice ?? "no warning")")
            if delayed && ok {
                // This post fixture changes the comment when a redo reaches the writer, keeping the
                // same tab, title, editor, selection and text. The original draft must stay intact.
                let before = editor.value
                try await tap()
                for _ in 0..<90 where replies.pending || replies.writing { try await wait(100) }
                editor.read()
                let switched = editor.thread.contains { $0.text.contains("different room") }
                let kept = editor.value == before && editor.stillFocused
                report("LinkedIn conversation changed", switched && kept && replies.notice == "Conversation changed",
                       "new question \(switched) · original draft kept \(kept) · \(replies.notice ?? "no warning")")
            }
        }
        // A native composer with Catalyst labels and no selected-text write.
        for (start, late, concealed) in [("", false, false), ("i would", false, false), ("", true, false),
                                         ("", false, true), ("i would", false, true)] {
            do {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/Users/admin/lab/.work/Reply Box.app/Contents/MacOS/Reply Box")
                p.arguments = ["whatsapp", start] + (late ? ["late"] : [])
                try p.run()
                defer { if p.isRunning { p.terminate() } }
                for _ in 0..<60 where Foreground.current?.pid != p.processIdentifier { try await wait(100) }
                try await wait(400)
                guard let editor = ReplyField(prefs: prefs), editor.app.pid == p.processIdentifier,
                      editor.value == start, editor.typed == start else { throw Failure("Could not read the native composer.") }
                editor.platform = .whatsapp
                editor.read()
                let mine = "got the slides", theirs = "Pat 14:52: which part comes first?"
                // The private message between them leaves only a mark, in its place. It never goes to the writer.
                let expected: [ThreadLine] = late ? [] : [.init(mine: true, text: mine), .init(mine: false, text: ThreadLayout.mark), .init(mine: false, text: theirs)]
                try check(editor.thread == expected && editor.below.isEmpty, "Unexpected initial chat: \(editor.thread.map { "\($0.mine.map(String.init) ?? "?") \($0.text)" }).")
                let typed = "already typed the start of the reply"
                let board = NSPasteboard.general, ticket = concealed ? try protectedClipboard() : nil
                defer { if board.changeCount == ticket { board.clearContents() } }
                try await draft(editor, expects: ["Platform: WhatsApp", "Me: " + mine, "Them: " + theirs] + (start.isEmpty ? [] : [typed, start]),
                                excludes: ["sidebar only", "Kai", "synthetic772", "private input 884", ThreadLayout.mark] + (start.isEmpty ? [typed] : []),
                                delayed: late, concealed: concealed)
                if let ticket {
                    try check(board.changeCount == ticket && board.string(forType: .string) == "fictional private item",
                              "Native chat changed the protected clipboard")
                }
            } catch { report("WhatsApp \(start.isEmpty ? "empty" : "typed")", false, error.localizedDescription) }
        }
        try await newest()
        try await away()
        // "Prepare replies before I tap": a click into the box has the reply written, unseen; the tap only puts it in. A
        // start typed meanwhile, a private message in the chat or the setting off leaves everything to the tap. In WhatsApp
        // keys that come to rest do as a click, and a pause with words of his in the box leaves the reply without them ready.
        for (name, plain, on, typed) in [("ready", true, true, ""), ("typed since", true, true, "i would"), ("private message", false, true, ""), ("his message last", true, true, ""), ("setting off", true, false, ""),
                                         ("keys at rest", true, true, ""), ("a pause in his message", true, true, "")] {
            do {
                let p = Process(), rests = ["keys at rest", "a pause in his message"].contains(name)
                p.executableURL = URL(fileURLWithPath: "/Users/admin/lab/.work/\(rests ? "Chat" : "Reply") Box.app/Contents/MacOS/Reply Box")
                p.arguments = ["whatsapp", ""] + (plain ? ["plain"] : []) + (name == "his message last" ? ["mine"] : [])
                try p.run()
                defer { if p.isRunning { p.terminate() } }
                for _ in 0..<60 where Foreground.current?.pid != p.processIdentifier { try await wait(100) }
                try await wait(400)
                func fake(_ name: String) throws -> (ClaudeSession, URL) {
                    let cli = root.appendingPathComponent(name + "-" + UUID().uuidString)
                    try #"""
                        #!/bin/bash
                        while IFS= read -r line; do
                          if [[ "$line" == *'"/clear"'* ]]; then echo '{"type":"result","subtype":"success","is_error":false,"result":""}'; continue; fi
                          echo ask >> "$0.calls"; sleep 0.75
                          echo '{"type":"result","subtype":"success","is_error":false,"result":"<reply>start with the live demo</reply>"}'
                        done
                        """#.write(to: cli, atomically: true, encoding: .utf8)
                    try standIn(cli)
                    return (ClaudeSession(cli: { cli }, timeout: 4, settle: .zero, arguments: ReplyWriter.arguments, rests: false), cli)
                }
                func calls(_ cli: URL) -> Int { ((try? String(contentsOf: cli.appendingPathExtension("calls"), encoding: .utf8)) ?? "").split(separator: "\n").count }
                let (main, mainCLI) = try fake("tap"), (early, earlyCLI) = try fake("ahead")
                defer { main.close(); early.close() }
                var set = prefs; set.replies_ahead = on
                let (model, _) = try harness(set)
                let replies = Replies(model, session: main, aheadSession: early, focusedReply: { prefs in
                    let current = ReplyField(prefs: prefs)
                    current?.platform = .whatsapp
                    return current
                })
                replies.configure(set)
                defer { var off = set; off.replies = false; replies.configure(off) }
                guard let editor = ReplyField(prefs: set), editor.app.pid == p.processIdentifier else { throw Failure("Could not read the native composer.") }
                // Clicked in twice: one request.
                for _ in 0..<2 where name != "keys at rest" { click(editor.frame, pid: p.processIdentifier); try await wait(1800) }
                if rests {
                    try await type("ok", to: p.processIdentifier, hid: true)
                    try await wait(name == "keys at rest" ? 100 : 3000)
                    for _ in 0..<2 { post(kVK_Delete, to: p.processIdentifier, hid: true); try await wait(60) }
                    try await wait(3500)
                }
                let prepared = replies.ahead.draft?.outcome?.result != nil, silent = editor.value == "" && !replies.drafting && replies.notice == nil
                if !typed.isEmpty { try await type(typed, to: p.processIdentifier, hid: true); try await wait(300) }
                let began = Date().ms
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_RightOption), keyDown: down)!
                    event.type = .flagsChanged
                    event.flags = down ? CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x40) : []
                    event.post(tap: .cghidEventTap)
                    try await wait(55)
                }
                let expected = (typed.isEmpty ? "" : typed + " ") + "start with the live demo"
                for _ in 0..<400 where editor.value != expected { try await wait(10) }
                let ms = Date().ms - began, use = rests || ["ready", "his message last"].contains(name), asked = plain && on
                let exact = editor.value == expected
                for _ in 0..<50 where replies.pending || replies.writing { try await wait(100) }
                // Then he sends it, or empties the box. Counted once, by what became of it.
                var counts = [Int](), want = [Int]()
                if name == "ready" || name == "typed since" { want = [1, 0, 0]; post(kVK_Return, to: p.processIdentifier, hid: true) }
                if name == "setting off" {
                    want = [0, 0, 1]
                    post(kVK_ANSI_A, .maskCommand, to: p.processIdentifier, hid: true); try await wait(150)
                    post(kVK_Delete, to: p.processIdentifier, hid: true)
                }
                for _ in 0..<80 where !want.isEmpty && counts != want { try await wait(100); counts = replies.book.fates?["Reply Box"] ?? [] }
                // The one for the box without his words, or for the words he took back, stays. The one that went in does not.
                let left = replies.ahead.drafts.map(\.screen.text), kept = name == "typed since" ? [""] : name == "a pause in his message" ? ["ok"] : []
                report("Prepared reply, \(name)", counts == want && prepared == asked && silent && exact && calls(earlyCLI) == (!asked ? 0 : name == "a pause in his message" ? 2 : 1)
                       && calls(mainCLI) == (use ? 0 : 1) && (!use || ms < 500) && left == kept,
                       "prepared \(prepared) · nothing shown before the tap \(silent) · requests before \(calls(earlyCLI)), at the tap \(calls(mainCLI)) · exact draft \(exact) · counted \(counts) · kept \(left) · \(ms) ms · \(replies.notice ?? "no warning")")
            } catch { report("Prepared reply, \(name)", false, error.localizedDescription) }
        }
        // A chat longer than its window, and a wheel (22 Dec). Back at the newest message its reply was gone, and each stop on the
        // way asked for one. He scrolls, with the stops in milliseconds after each move, and taps at the newest message.
        for (name, above, moves, asks) in [("scrolled up and back down", 0, [(12, 3000), (-6, 2000), (-8, 3500)], 1),
                                           ("scrolled down to the newest", 8, [(-10, 3500)], 2)] {
            do {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/Users/admin/lab/.work/Chat Box.app/Contents/MacOS/Reply Box")
                p.arguments = ["whatsapp", "", "plain", "long", String(above)]
                try p.run()
                defer { if p.isRunning { p.terminate() } }
                for _ in 0..<60 where Foreground.current?.pid != p.processIdentifier { try await wait(100) }
                try await wait(400)
                func fake(_ name: String) throws -> (ClaudeSession, URL) {
                    let cli = root.appendingPathComponent(name + "-" + UUID().uuidString)
                    try #"""
                        #!/bin/bash
                        while IFS= read -r line; do
                          if [[ "$line" == *'"/clear"'* ]]; then echo '{"type":"result","subtype":"success","is_error":false,"result":""}'; continue; fi
                          printf '%s\n' "$line" >> "$0.calls"; sleep 0.75
                          echo '{"type":"result","subtype":"success","is_error":false,"result":"<reply>start with the live demo</reply>"}'
                        done
                        """#.write(to: cli, atomically: true, encoding: .utf8)
                    try standIn(cli)
                    return (ClaudeSession(cli: { cli }, timeout: 4, settle: .zero, arguments: ReplyWriter.arguments, rests: false), cli)
                }
                func calls(_ cli: URL) -> [Substring] { ((try? String(contentsOf: cli.appendingPathExtension("calls"), encoding: .utf8)) ?? "").split(separator: "\n") }
                let (main, mainCLI) = try fake("tap"), (early, earlyCLI) = try fake("ahead")
                defer { main.close(); early.close() }
                var set = prefs; set.replies_ahead = true
                let (model, _) = try harness(set)
                let replies = Replies(model, session: main, aheadSession: early, focusedReply: { let r = ReplyField(prefs: $0); r?.platform = .whatsapp; return r })
                replies.configure(set)
                defer { var off = set; off.replies = false; replies.configure(off) }
                guard let editor = ReplyField(prefs: set), editor.app.pid == p.processIdentifier else { throw Failure("Could not read the native composer.") }
                editor.platform = .whatsapp
                click(editor.frame, pid: p.processIdentifier)
                try await wait(2500)
                let first = calls(earlyCLI).count
                let chat = CGRect(x: editor.frame.minX, y: editor.frame.minY - 200, width: editor.frame.width, height: 60)
                editor.read(); var seen = [editor.thread.last?.text ?? ""]
                for (notches, stop) in moves { try await wheel(notches, over: chat, pid: p.processIdentifier); try await wait(stop); editor.read(); seen.append(editor.thread.last?.text ?? "") }
                // Each move showed other messages, and the newest is last now. Otherwise the scene proves nothing.
                let moved = zip(seen, seen.dropFirst()).allSatisfy { $0 != $1 } && seen.last?.contains("which part comes first") == true
                let before = calls(earlyCLI), began = Date().ms
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_RightOption), keyDown: down)!
                    event.type = .flagsChanged
                    event.flags = down ? CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x40) : []
                    event.post(tap: .cghidEventTap)
                    try await wait(55)
                }
                for _ in 0..<400 where editor.value != "start with the live demo" { try await wait(10) }
                let ms = Date().ms - began, exact = editor.value == "start with the live demo"
                for _ in 0..<50 where replies.pending || replies.writing { try await wait(100) }
                let newest = before.last?.contains("which part comes first") == true
                report("Prepared reply, \(name)", moved && exact && first == 1 && before.count == asks && newest && calls(mainCLI).isEmpty && ms < 500,
                       "\(ms) ms · each move showed other messages \(moved) · asked at first \(first), before the tap \(before.count) of \(asks), at it \(calls(mainCLI).count) · for the newest message \(newest) · exact draft \(exact) · \(replies.notice ?? "no warning")")
            } catch { report("Prepared reply, \(name)", false, error.localizedDescription) }
        }
        // A Gmail-like rich editor with a protected clipboard. No account or mail server.
        do {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-na", "Google Chrome", "--args", "--user-data-dir=" + root.appendingPathComponent("chrome-mail").path,
                           "--no-first-run", "--no-default-browser-check", "--force-renderer-accessibility", "--new-window", base + "mail.html"]
            try p.run(); p.waitUntilExit()
            let app = try await front("com.google.Chrome")
            defer { app.terminate() }
            try await wait(2500)
            try await focusBox(app)
            guard let reply = ReplyField(prefs: prefs), reply.typed == "I would" else { throw Failure("No typed email body") }
            reply.platform = .email
            let board = NSPasteboard.general, ticket = try protectedClipboard()
            defer { if board.changeCount == ticket { board.clearContents() } }
            try await draft(reply, expects: ["product walkthrough", "I would"])
            post(kVK_ANSI_Z, .maskCommand, to: app.processIdentifier, hid: true)
            try await wait(650)
            let kept = ticket == board.changeCount && board.string(forType: .string) == "fictional private item"
            report("Gmail undo", kept && reply.value == "I would", "private clipboard unchanged \(kept) · typed start restored \(reply.value == "I would")")
            guard let again = ReplyField(prefs: prefs), again.typed == "I would" else { throw Failure("Email caret lost on undo") }
            again.platform = .email
            let paragraphs = " check the deck 🍋.\n\nCan we review it on Friday?"
            let range = try await again.write(paragraphs)
            let exact = again.value == "I would" + paragraphs
            let visible = again.value == "I would check the deck 🍋.\nCan we review it on Friday?"
            let safe = ticket == board.changeCount && AX.string(again.window, kAXTitleAttribute) == reply.title
            post(kVK_ANSI_Z, .maskCommand, to: app.processIdentifier, hid: true)
            try await wait(650)
            report("Gmail paragraphs", safe && (exact || visible) && range != nil && again.value == "I would",
                   "intact \(safe) · exact \(exact) · folded \(visible) · range \(range != nil) · undo \(again.value == "I would")")
        } catch { report("Gmail private clipboard", false, error.localizedDescription) }
        try await wait(900)
        // The same mail with an ordinary clipboard: seen as landed at once, his clipboard back, and the range is what stands there.
        do {
            let name = "Gmail paragraphs, ordinary clipboard", p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-na", "Google Chrome", "--args", "--user-data-dir=" + root.appendingPathComponent("chrome-mail-paste").path,
                           "--no-first-run", "--no-default-browser-check", "--force-renderer-accessibility", "--new-window", base + "mail.html?paste"]
            try p.run(); p.waitUntilExit()
            let app = try await front("com.google.Chrome")
            defer { app.terminate() }
            try await wait(2500)
            try await focusBox(app)
            guard let reply = ReplyField(prefs: prefs), reply.typed == "I would" else { throw Failure("No typed email body") }
            reply.platform = .email
            let board = NSPasteboard.general
            board.clearContents(); board.setString("OLD CLIPBOARD 4471", forType: .string)
            let paragraphs = " check the deck 🍋.\n\nCan we review it on Friday?", began = Date().ms
            let range = try await reply.write(paragraphs)
            let ms = Date().ms - began, value = reply.value ?? ""
            let there = [paragraphs, paragraphs.replacingOccurrences(of: "\n\n", with: "\n")].contains { value == "I would" + $0 }
            let fits = range == NSRange(location: 7, length: (value as NSString).length - 7), back = board.string(forType: .string) == "OLD CLIPBOARD 4471"
            report(name, there && fits && back && ms < 1500, "in once \(there) · range of what stands there \(fits) · his clipboard back \(back) · \(ms) ms")
        } catch { report("Gmail paragraphs, ordinary clipboard", false, error.localizedDescription) }
        try await wait(900)
        // Someone else writes to him while Claude thinks: "(2)" before the page's title becomes "(3)".
        do {
            let name = "Counter in the page title", p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-na", "Google Chrome", "--args", "--user-data-dir=" + root.appendingPathComponent("chrome-counter").path, "--no-first-run",
                           "--no-default-browser-check", "--force-renderer-accessibility", "--new-window", "--window-size=1500,900", base + "chat.html?counter"]
            try p.run(); p.waitUntilExit()
            let app = try await front("com.google.Chrome")
            defer { app.terminate() }
            try await wait(2500)
            try await focusBox(app)
            guard let reply = ReplyField(prefs: prefs) else { throw Failure("no box · \(why())") }
            reply.platform = .chat
            reply.read()
            try await draft(reply, expects: ["Which part of the demo should come first?"], name: name)
            let title = AX.string(reply.window, kAXTitleAttribute)
            report(name + ", during the wait", reply.title.hasPrefix("(2)") && title.hasPrefix("(3)"), "the page counted on while it was written \(title.hasPrefix("(3)"))")
        } catch { report("Counter in the page title", false, error.localizedDescription) }
        try await wait(900)
        // The thread above a LinkedIn-like composer whose last message is a shared post.
        do {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-na", "Google Chrome", "--args", "--user-data-dir=" + root.appendingPathComponent("chrome-li").path, "--no-first-run",
                           "--no-default-browser-check", "--force-renderer-accessibility", "--new-window", "--window-size=1500,900", base + "linkedin.html"]
            try p.run(); p.waitUntilExit()
            let app = try await front("com.google.Chrome")
            try await wait(2500)
            try await focusBox(app)
            guard let reply = ReplyField(prefs: prefs) else { throw Failure("no composer found · \(why())") }
            reply.platform = .linkedin  // served from 127.0.0.1, not linkedin.com
            reply.read()
            let last = reply.thread.last
            let attributed = last?.text.hasPrefix("Hugo Brandt: [shared Ines Kraft's post:") == true && last?.text.contains("Lumo is out") == true
            let them = last?.mine == false
            let clean = !reply.thread.contains { $0.text.contains("Visit my website") || $0.text.contains("Operations lead") || $0.text.contains("Thanks Hugo") }
            let noneMine = !reply.thread.contains { $0.mine == true && ($0.text.contains("Lumo") || $0.text.contains("Ines")) }
            report("LinkedIn shared post", attributed && them && clean && noneMine,
                   "lines \(reply.thread.count) · last is Hugo's shared post \(attributed) · Them \(them) · no header/link/chips \(clean) · post never his \(noneMine)")
            // Synthetic fixture text: what the reader saw nearest the box, to see why the parser did not apply.
            if !(attributed && them && clean) {
                for piece in reply.seen.filter({ $0.frame.maxY <= reply.frame.minY + 4 }).suffix(30) {
                    let f = piece.frame
                    print("  piece \(piece.text.prefix(50).debugDescription) @\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))")
                }
                print("  box @\(Int(reply.frame.minX)),\(Int(reply.frame.minY)) \(Int(reply.frame.width))x\(Int(reply.frame.height))")
                for line in reply.thread { print("  line \(line.mine.map(String.init) ?? "?") \(line.text.prefix(90).debugDescription)") }
                for piece in reply.seen.prefix(8) { print("  first \(piece.text.prefix(50).debugDescription) @\(Int(piece.frame.minX)),\(Int(piece.frame.minY))") }
            }
            try await draft(reply, expects: ["Lumo is out", "Ines Kraft"], excludes: ["Last message preview"])
            app.terminate()
        } catch { report("LinkedIn shared post", false, error.localizedDescription) }
        // A feed comment nests the editor below the comment, inside the original article.
        do {
            try await wait(900)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-na", "Google Chrome", "--args", "--user-data-dir=" + root.appendingPathComponent("chrome-post").path,
                           "--no-first-run", "--no-default-browser-check", "--force-renderer-accessibility", "--new-window",
                           "--window-size=1280,920", base + "linkedin-post.html"]
            try p.run(); p.waitUntilExit()
            let app = try await front("com.google.Chrome")
            defer { app.terminate() }
            try await wait(2500)
            try await focusBox(app)
            guard let reply = ReplyField(prefs: prefs) else { throw Failure("no comment box · \(why())") }
            reply.platform = .linkedin
            reply.read()
            let lines = reply.thread.map(\.text).joined(separator: " ")
            let post = lines.contains("search a transcript"), question = lines.contains("Which part would you put")
            let clean = !lines.contains("different supplier") && !lines.contains("unrelated post") && !lines.contains("price list")
            report("LinkedIn reply to a comment", post && question && clean, "post \(post), question \(question), isolated article \(clean)")
            let board = NSPasteboard.general, ticket = try protectedClipboard()
            defer { if board.changeCount == ticket { board.clearContents() } }
            try await draft(reply, expects: ["search a transcript", "Which part would you put"], excludes: ["different supplier", "unrelated post", "price list"], delayed: true)
            report("LinkedIn private clipboard", board.changeCount == ticket, "protected item untouched \(board.changeCount == ticket)")
        } catch { report("LinkedIn post", false, error.localizedDescription) }
        await instant()
        let skipped = rows.filter { $0.hasPrefix("SKIP") }.count
        print("replies boxes: \(rows.count - failures - skipped)/\(rows.count - skipped) passed" + (skipped > 0 ? ", \(skipped) skipped" : ""))
        try check(failures == 0, "\(failures) box(es) failed")
    }
}
