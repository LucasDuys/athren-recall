import AppKit
import Carbon
import CryptoKit

@main @MainActor enum Live {
    static func main() async {
        _ = NSApplication.shared
        do { try await test() } catch { print("Desktop test:", error.localizedDescription); exit(1) }
    }
    static func wait(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }
    static func check(_ pass: Bool, _ what: String) throws { if !pass { throw Failure(what) } }
    static func activate(_ pid: Int32) async throws {
        guard let app = NSRunningApplication(processIdentifier: pid) else { throw Failure("The test process was not launched.") }
        guard app.activate(options: []) else { throw Failure("The test surface could not be activated.") }
        try await wait(340)
        try check(app.isActive, "The test window did not take focus.")
    }
    static func jump(_ n: Int, _ pid: Int32) throws {
        guard Foreground.current?.pid == pid, NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.google.Chrome" else {
            throw Failure("Skipped keyboard switch because the test profile lost focus.")
        }
        let key = CGKeyCode([kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6][n - 1])
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let signal = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)!
            signal.flags = .maskCommand
            signal.postToPid(pid)
        }
    }

    static func test() async throws {
        precondition(Shots.folder != Shots.installedFolder)
        defer { Shots.removeAll() }
        try check(!Session.locked && AXIsProcessTrusted(), "Needs an unlocked session and Accessibility.")
        let fm = FileManager.default
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        let home = cwd.appendingPathComponent(".work/browser/testprofile")
        let browser = Process(), field = Process(), server = Process()
        let prior = NSWorkspace.shared.frontmostApplication
        let dummyPort = Int.random(in: 52400..<58900)
        let base = "http://127.0.0.1:\(dummyPort)/"
        let pages = ["start", "post", "ops"].map { base + $0 + ".html" }
        for p in [browser, field, server] { p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice }
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = [
            "-m", "http.server", String(dummyPort), "--bind", "127.0.0.1", "--directory", cwd.appendingPathComponent("Tests/Desktop/Web").path,
        ]
        field.executableURL = cwd.appendingPathComponent(".work/Local Field.app/Contents/MacOS/Local Field")
        field.arguments = ["65"]
        browser.executableURL = URL(fileURLWithPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
        browser.arguments =
            [
                "--user-data-dir=" + home.path, "--no-first-run", "--no-default-browser-check", "--disable-sync",
                "--disable-background-networking", "--disable-component-update", "--disable-extensions", "--window-size=790,510",
                "--window-position=80,80", "--new-window",
            ] + pages + [base + "bounce.html", base + "editor.html", base + "editor.html"]
        let db = try Memory(path: ":memory:", key: String(repeating: "d", count: 64))
        var p = Preferences()
        p.excluded_apps = NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier }.filter { $0 != "com.google.Chrome" }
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
        try await wait(400)
        try check(server.isRunning, "Failed to prepare loopback pages.")
        try browser.run()
        let chrome = browser.processIdentifier, input = field.processIdentifier
        for _ in 0..<38 {
            if NSRunningApplication(processIdentifier: chrome)?.isFinishedLaunching == true { break }
            try await wait(100)
        }
        try await wait(580)
        try await activate(chrome)
        guard let browserApp = Foreground.current, browserApp.pid == chrome else { throw Failure("Test browser inactive.") }
        // These checks run before Watcher.observe requests Chromium's web tree.
        AXUIElementSetAttributeValue(browserApp.element, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        func twin(_ number: Int) async throws -> InputTarget {
            try jump(number, chrome)
            for _ in 0..<30 {
                try await wait(85)
                guard let front = Foreground.current, front.pid == chrome else { throw Failure("Lost test profile.") }
                if ChromeTab.current(front) == base + "editor.html",
                   let target = InputTarget(prefs: p, enhance: false), target.app.pid == chrome,
                   AX.string(target.field, kAXValueAttribute) == "Original draft" { return target }
            }
            let field = AX.node(browserApp.element, kAXFocusedUIElementAttribute)
            let right = ChromeTab.page(browserApp)?.url == base + "editor.html"
            throw Failure("Could not focus local twin \(number). Page \(right), role \(AX.string(field, kAXRoleAttribute)).")
        }
        let firstEditor = try await twin(5)
        let secondEditor = try await twin(6)
        try check(!firstEditor.sameEditor(as: secondEditor) && !firstEditor.sameField() && secondEditor.sameField(),
                  "Identical tabs shared an input destination.")
        let refused = try? await firstEditor.insert("Wrong tab sentinel", allowPaste: false, activate: false)
        try check(refused == nil && AX.string(secondEditor.field, kAXValueAttribute) == "Original draft",
                  "A stale input crossed to the identical tab.")
        let returned = try await twin(5)
        try check(firstEditor.sameEditor(as: returned) && firstEditor.sameField(), "Lost original tab after switching back.")
        print("Chrome · identical URL, title and draft isolated across tabs, stale write refused and original recovered")
        guard let app = Foreground.current, app.pid == chrome,
              let visit = AX.sample(app: app, prefs: p, at: nil, type: .glance),
              let area = AX.captureArea(visit.entry, app: app, prefs: p, tabID: visit.tabID)
        else { throw Failure("Could not verify the clip fixture.") }
        let region = CGRect(x: area.minX + 16, y: area.minY + 10, width: 218, height: 100)
        let safeClip = try await VisualClip.capture(rect: region, pid: chrome) {
            AX.captureArea(visit.entry, app: app, prefs: p, tabID: visit.tabID)?.contains(region) == true
        }
        try check(!safeClip.frames.isEmpty && safeClip.frames.count <= 13, "Clip capture missed the verified source.")
        var validations = 0, rejectedTwin = false
        let interrupted = try? await VisualClip.capture(rect: region, pid: chrome) {
            validations += 1
            if validations == 4 {
                try? jump(6, chrome)
                try? await wait(340)
            }
            let valid = AX.captureArea(visit.entry, app: app, prefs: p, tabID: visit.tabID)?.contains(region) == true
            if !valid, let page = ChromeTab.page(app), page.id != visit.tabID,
               page.url == visit.entry.url { rejectedTwin = true }
            return valid
        }
        try check(interrupted == nil && rejectedTwin && validations == 4, "A tab swap during capture escaped detection.")
        print("Clip · \(safeClip.frames.count) frames from a single tab, discarded at the first changed post-capture check")
        try jump(1, chrome)
        try await wait(320)
        print("Chrome scripting access", ChromeTab.access(chrome))
        var tabIDs: Set<String> = []
        let first = ChromeTab.current(Foreground.current!)
        print("First URL", first == pages[0])
        // Check the Automation-only path against the very same real tabs. No
        // system setting is changed and no title or URL leaves the fixture.
        func checkMetadata(_ index: Int) async throws {
            guard let app = Foreground.current, app.pid == chrome else { throw Failure("Lost the test browser.") }
            let prefs = p
            let selected = Task.detached { ChromeTab.selectedID(app, prefs: prefs) }
            guard let id = await selected.value else { throw Failure("No active tab ID") }
            try check(tabIDs.insert(id).inserted, "Repeated active tab ID")
            let hit = await Task.detached { ChromeTab.glance(app, prefs: prefs) }.value
            try check(hit?.entry.url == pages[index] && hit?.entry.text.isEmpty == true && hit?.entry.title.isEmpty == false,
                      "Automation-only metadata missed tab \(index)")
        }
        try await checkMetadata(0)
        watcher.testPIDs = [input, chrome]
        watcher.start()
        try await wait(600)
        try jump(2, chrome)
        try await wait(400)
        try await checkMetadata(1)
        try await wait(600)
        try jump(3, chrome)
        try await wait(400)
        try await checkMetadata(2)
        try await wait(550)
        print("Chrome Automation-only capture read all three active tabs without page text.")
        try await activate(input)
        let trail = await watcher.recent(through: Date().ms)
        let captured = trail.filter { $0.pid == chrome && $0.type == .glance }
        let order = captured.map { pages.firstIndex(of: $0.entry.url) ?? -1 }
        print("Foreground tab sequence", order, "durations ms", captured.map(\.duration))
        let now = Date().ms
        let query = "use that animation on the sidebar  "
        let refs = try await Resolve.gather(memory: db, prefs: p, prompt: query, project: "", trail: trail, words: [], start: now)
        print("Resolved", refs.map { ($0.label, $0.entry.kind, $0.selected, pages.firstIndex(of: $0.entry.url) ?? -1) })
        let safe = refs.compactMap { Draft.automatic($0, trail: trail, start: now, crossProject: false) }
        let text = Draft.compose(query, safe)
        try check(safe.count == 2 && !text.contains("Alpine marigold"), "Automatic delivery exposed a local excerpt or missed a link.")
        try check(Foreground.current?.pid == input, "The test field lost focus.")
        let inputAX = AXUIElementCreateApplication(input)
        let current = AX.node(inputAX, kAXFocusedUIElementAttribute)
        func actual() -> String { AX.value(current, kAXValueAttribute) as? String ?? "\u{0}" }
        print("Field", AX.string(current, kAXRoleAttribute))
        guard let target = InputTarget(prefs: p, enhance: false, automatic: true), target.app.pid == input, target.canAutoInsert else {
            throw Failure("No writable text target.")
        }
        let inserted = try await target.insert(text, allowPaste: false)
        print("Draft length", actual().utf16.count, "expected", text.utf16.count)
        try check(inserted && actual().utf16.elementsEqual(text.utf16), "The draft could not be verified.")
        try await target.undo()
        try check(actual().isEmpty, "Undo did not restore the blank test field.")
        print("Native field insertion and verified undo passed")
        let labels = captured.map(\.entry.text).joined(separator: " ")
        print("Visible excerpt", labels.contains("Alpine marigold"), "lengths", captured.map { $0.entry.text.count })
        try check(
            !["editablecanary", "hiddencanary", "offscreencheck"].contains(where: labels.contains),
            "An editable, hidden or offscreen label was retained.")
        try check(order == [0, 1, 2], "Incorrect tab sequence")
        try check(refs.filter(\.selected).map(\.entry.url) == [pages[1], pages[2]], "Incorrect source choices")
        try check(text.contains(pages[1]) && text.contains(pages[2]) && !text.contains(pages[0]), "Missing links or a distractor")
        print("Live tab, source, application switch and insert checks passed")
        guard let current, Foreground.current?.pid == input else { throw Failure("The test field lost focus before the typed draft.") }
        try check(
            AXUIElementSetAttributeValue(current, kAXSelectedTextAttribute as CFString, query as CFString) == .success,
            "Could not simulate completed dictation.")
        // Recall waits for a pause before inserting, and adds a saved screenshot to each reference.
        // A loaded VM can take longer: allow up to 2 s more for the insert to finish.
        try await wait(2000)
        for _ in 0..<20 where !editor.canUndo || editor.busy { try await wait(100) }
        print("Automatic surface", editor.surface, "matches", editor.selected.count, "undo", editor.canUndo)
        try check(
            editor.canUndo && editor.selected.count == 2 && actual().utf16.elementsEqual(editor.composed.utf16)
                && editor.composed.hasPrefix(query + "\n\n" + Draft.header),
            "Automatic draft and sources did not appear.")
        // Screenshots paste after the links; each adjustment waits for the editor to settle.
        func settle() async throws {
            for _ in 0..<50 where editor.busy { try await wait(100) }
            try await wait(120)
        }
        try await settle()
        let automatic = actual()
        try check(editor.selected.map(\.entry.url) == [pages[1], pages[2]], "The automatic source order changed.")
        for ref in editor.selected {
            let source = ref.imageWindow ?? ref.entry
            guard let data = Shots.data(source), let image = NSBitmapImageRep(data: data),
                  let height = captured.first(where: { $0.entry.id == source.id })?.rect.height else {
                throw Failure("A source lacked a bound browser screenshot.")
            }
            print("Document capture", image.pixelsWide, "×", image.pixelsHigh, "window height", Int(height))
            try check(image.pixelsHigh >= 350 && CGFloat(image.pixelsHigh) <= height - 40,
                      "Browser screenshot included window controls or cropped the page.")
        }
        try check(!editor.unverified, "The native editor did not retain the exact text after pasting images.")
        guard let panel = AX.node(inputAX, kAXFocusedWindowAttribute),
              let controls = AX.value(panel, kAXChildrenAttribute) as? [AXUIElement],
              let tray = controls.first(where: { AX.string($0, kAXTitleAttribute).hasPrefix("Clear images (") })
        else { throw Failure("No native image tray.") }
        func checkTray(_ refs: [Reference]) throws {
            let expected = refs.compactMap(\.imageSource).compactMap { Shots.data($0) }
                .compactMap { NSImage(data: $0)?.tiffRepresentation }.map { Data(SHA256.hash(data: $0)).base64EncodedString() }
            let title = AX.string(tray, kAXTitleAttribute)
            try check(title == "Clear images (\(refs.count))", "Native tray has the wrong count: \(title), expected \(refs.count).")
            try check(expected.count == refs.count && AX.string(tray, kAXHelpAttribute) == expected.joined(separator: ","),
                      "Native tray pixels or order changed.")
        }
        let pair = editor.selected
        try checkTray(pair)
        func removeImages(_ action: DraftController.TrayChange) async throws {
            try check(editor.surface == .review && editor.trayChange == action, "No attachment warning.")
            try check(Foreground.current?.pid == input, "The fixture lost focus before clearing its tray.")
            AXUIElementSetMessagingTimeout(tray, 1)
            let result = AXUIElementPerformAction(tray, kAXPressAction as CFString)
            for _ in 0..<20 where AX.string(tray, kAXTitleAttribute) != "Clear images (0)" { try await wait(50) }
            try check(AX.string(tray, kAXTitleAttribute) == "Clear images (0)",
                      "The destination could not clear its own images. AX \(result.rawValue)")
            try checkTray([])
            editor.confirmTrayCleared()
            try await settle()
        }
        let firstId = editor.selected[0].id
        editor.receiptFace.toggle(firstId)
        try await settle()
        try check(actual().utf16.elementsEqual(automatic.utf16), "Link removed while its earlier image remained attached.")
        try checkTray(pair)
        try await activate(chrome)
        editor.confirmTrayCleared()
        try await settle()
        try check(editor.trayChange == .update && !editor.hint.isEmpty && Foreground.current?.pid == chrome,
                  "Confirmation targeted another app or stole focus.")
        try await activate(input)
        try check(actual().utf16.elementsEqual(automatic.utf16), "Confirmation edited an unfocused field.")
        try checkTray(pair)
        try await removeImages(.update)
        let partial = actual()
        try check(
            partial.hasPrefix(query) && !partial.contains(pages[1]) && partial.contains(pages[2]),
            "Removing the first link changed the wrong source.")
        try checkTray([pair[1]])
        editor.review()
        editor.toggle(firstId)
        editor.commit()
        try await settle()
        try check(actual().utf16.elementsEqual(partial.utf16), "Review put a new first image after the second one.")
        try checkTray([pair[1]])
        try await removeImages(.update)
        try check(actual().utf16.elementsEqual(automatic.utf16), "Restoring the first link failed.")
        try checkTray(pair)
        editor.receiptFace.apply()
        try await settle()
        try check(actual().utf16.elementsEqual(automatic.utf16), "Undo left images behind.")
        try checkTray(pair)
        try await removeImages(.undo)
        try await wait(350)
        try check(actual().utf16.elementsEqual(query.utf16), "Undo must keep the original words.")
        try checkTray([])
        editor.cancel()
        print("Draft · 2 native images, protected remove, restore and Undo · exact tray pixels and order passed")
        // A links-only draft permits precise replacement without needing to
        // delete an opaque attachment from another app's tray.
        let ghost = Ghost(editor)
        editor.ghost = ghost
        watcher.edited = { [weak ghost] field in ghost?.edited(field) ?? false }
        try await activate(chrome)
        try jump(4, chrome)
        try await wait(920)
        try jump(3, chrome)
        try await wait(830)
        try await activate(input)
        Shots.removeAll()
        let typed = "Use this sidebar."
        try check(AXUIElementSetAttributeValue(current, kAXValueAttribute as CFString, "" as CFString) == .success, "Reset test editor")
        try await wait(400)
        func appendWords(_ new: String, to previous: String) throws {
            guard Foreground.current?.pid == input, let active = AX.node(inputAX, kAXFocusedUIElementAttribute),
                  CFEqual(current, active), let range = AX.range(active, kAXSelectedTextRangeAttribute),
                  range.location == previous.utf16.count, range.length == 0,
                  AXUIElementSetAttributeValue(active, kAXSelectedTextAttribute as CFString, new as CFString) == .success
            else { throw Failure("Insertion point moved before editing the verified draft.") }
        }
        func awaitLinks(_ sources: [String], _ words: String, allowTab: Bool = false) async throws {
            var tab = false
            for _ in 0..<90 {
                try await wait(60)
                try check(Foreground.current?.pid == input, "The fixture lost focus.")
                if editor.surface == .inserted && !editor.busy && editor.selected.map(\.entry.url) == sources {
                    try check(actual().utf16.starts(with: (words + "\n\n" + Draft.header).utf16)
                              && actual().components(separatedBy: Draft.header).count == 2 && actual() == editor.composed,
                              "Revision stacked a block or changed the words.")
                    print("Verified revision", sources.count, "links, simulated Tab", tab)
                    return
                }
                if allowTab, !tab, editor.surface == .proposal, editor.references.map(\.entry.url) == sources {
                    // This binary never installs the global event tap. Exercise
                    // its callback locally against the real focused field.
                    // The signed package suite alone verifies physical keys.
                    let placement = ghost.offer(editor.references, in: editor.target, suggestion: true)
                    try check(placement == .popup || placement == .inline, "The exact draft did not admit a suggestion")
                    for kind in [CGEventType.keyDown, .keyUp, .keyDown, .keyUp] {
                        try check(ghost.keys.handle(kind, key: GhostRules.tab, flags: [], repeating: false, target: input),
                                  "The suggestion did not accept Tab Tab")
                    }
                    tab = true
                }
            }
            throw Failure("Revision missed. Surface \(editor.surface), links \(editor.references.count), Tab \(tab).")
        }
        try appendWords(typed, to: "")
        try await awaitLinks([pages[2]], typed)
        // The animation is a new observation after the original insertion,
        // while the matching bounce belongs to an earlier visit.
        try await activate(chrome)
        try jump(2, chrome)
        try await wait(1050)
        try await activate(input)
        try await wait(170)
        Shots.removeAll()
        let add = " Also use the movement I just saw."
        try appendWords(add, to: typed)
        try await awaitLinks([pages[2], pages[1]], typed + add, allowTab: true)
        let replace = " Actually use the single bounce instead."
        try appendWords(replace, to: typed + add)
        try await awaitLinks([pages[2], base + "bounce.html"], typed + add + replace)
        try check(!actual().contains(pages[1]), "Replaced link remained in the draft.")
        editor.undo()
        try await wait(420)
        try check(actual() == typed + add + replace, "Undo lost an extension or a correction.")
        editor.cancel()
        print("Existing block, added motion, corrected motion and exact undo passed")
        // Only a previously focused, empty field in our synthetic app can
        // participate. A changed document must fail before the first write.
        guard Foreground.current?.pid == input else { throw Failure("Lost the fixture field.") }
        try check(AXUIElementSetAttributeValue(current, kAXValueAttribute as CFString, "" as CFString) == .success, "Could not clear the fixture")
        try await wait(480)
        guard let anchor = InputTarget(prefs: p, enhance: false, automatic: true, dictation: true),
              anchor.app.pid == input, let label = anchor.routeTitle else { throw Failure("Missing empty native draft.") }
        watcher.destinations.remember(anchor, title: label)
        try await activate(chrome)
        guard let origin = Foreground.current, origin.pid == chrome else { throw Failure("Lost the test browser.") }
        let empty = try await anchor.restoreEmptyEditor(from: origin, prefs: p)
        let restored = try await empty.insert(text, allowPaste: false, activate: false)
        try check(restored && actual().utf16.elementsEqual(text.utf16), "Chosen draft did not receive the exact prompt.")
        try await empty.undo()
        try check(actual().isEmpty, "Chosen draft did not undo.")
        try check(AXUIElementSetAttributeValue(current, kAXSelectedTextAttribute as CFString, "Existing fixture" as CFString) == .success,
                  "Could not prepare changed draft.")
        try await activate(chrome)
        let stale = try? await anchor.restoreEmptyEditor(from: origin, prefs: p)
        try check(stale == nil && actual() == "Existing fixture", "A changed field remained eligible.")
        try await activate(chrome)
        field.terminate()
        for _ in 0..<20 where field.isRunning { try await wait(40) }
        let gone = try? await anchor.restoreEmptyEditor(from: origin, prefs: p)
        try check(gone == nil && watcher.destinations.options(prefs: p).isEmpty, "Closed draft offered again.")
        print("Isolated browser to empty native draft, exact insertion and undo, changed and closed destination checks passed")
        try check(labels.contains("Alpine marigold"), "The foreground page excerpt was not available.")
    }
}
