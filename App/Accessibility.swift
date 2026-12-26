import AppKit
import ApplicationServices
import Carbon
import os

// Focus checks and background reference ranking share the last saved configuration.
// Live apps match by bundle ID only. Past activity may have just the display name.
enum AppRecognition {
    private struct Rules {
        var agents = Set<String>()
        var browsers = Set<String>()
        var history = Set<String>()
    }
    private static let rules = OSAllocatedUnfairLock(initialState: Rules())

    static func apply(_ prefs: Preferences) {
        let agents = Set(prefs.custom_agents.keys)
        let browsers = Set(prefs.custom_browsers.keys).subtracting(agents)
        var history = Set(agents.map { $0.lowercased() })
        for label in prefs.custom_agents.values {
            let name = Foreground.cleanName(label).lowercased()
            history.insert(name)
            // Older registrations may have used Finder's visible extension.
            if name.hasSuffix(".app"), name.count > 4 { history.insert(String(name.dropLast(4))) }
        }
        rules.withLock { [history] in $0 = Rules(agents: agents, browsers: browsers, history: history) }
    }
    static func agent(_ id: String) -> Bool { rules.withLock { $0.agents.contains(id) } }
    static func browser(_ id: String) -> Bool { rules.withLock { $0.browsers.contains(id) } }
    static func agentHistory(_ app: String) -> Bool { rules.withLock { $0.history.contains(app.lowercased()) } }
}


struct Foreground: Equatable, Sendable {
    let pid: pid_t
    let bundle: String
    let name: String
    init?(_ app: NSRunningApplication?) {
        guard let app, let bundle = app.bundleIdentifier, let name = app.localizedName, app.activationPolicy == .regular else { return nil }
        self.init(pid: app.processIdentifier, bundle: bundle, name: Self.cleanName(name))
    }
    static func cleanName(_ name: String) -> String {
        // WhatsApp's Mac app names itself with a leading left-to-right mark: keep the name, not the invisible marks.
        let plain = String(String.UnicodeScalarView(name.unicodeScalars.filter { $0.properties.generalCategory != .format }))
        return plain.trimmingCharacters(in: .whitespaces)
    }
    static func registrationName(_ bundle: Bundle, runningName: String?) -> String {
        let names = [runningName, bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
                     bundle.object(forInfoDictionaryKey: "CFBundleName") as? String,
                     bundle.bundleURL.deletingPathExtension().lastPathComponent]
        return names.compactMap { $0.map(cleanName) }.first { !$0.isEmpty } ?? ""
    }
    init?(pid: pid_t, bundle: String, name: String) {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier, !bundle.isEmpty, !name.isEmpty,
            !["com.apple.loginwindow", "com.apple.ScreenSaver.Engine", "nl.athren.recall"].contains(bundle),
            // Wispr Flow's dictation pop-up comes to the front without the user opening anything.
            !bundle.hasPrefix("com.electron.wispr-flow"), !bundle.hasPrefix("com.wisprflow."), !name.lowercased().contains("wispr flow")
        else { return nil }
        self.pid = pid; self.bundle = bundle; self.name = name
    }
    static var current: Foreground? { Foreground(NSWorkspace.shared.frontmostApplication) }
    static let chromium = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "com.brave.Browser", "com.microsoft.edgemac",
        "com.vivaldi.Vivaldi", "org.chromium.Chromium",
    ]
    var chrome: Bool { Self.chromium.contains(bundle) }
    var browser: Bool { builtInBrowser || AppRecognition.browser(bundle) }
    var builtInBrowser: Bool {
        chrome
            || [
                "com.apple.Safari", "com.apple.SafariTechnologyPreview", "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition",
                "company.thebrowser.Browser", "company.thebrowser.dia", "com.openai.atlas", "com.kagi.kagimacOS", "org.torproject.torbrowser",
                "com.duckduckgo.macos.browser", "com.operasoftware.Opera",
            ].contains(bundle) || name.lowercased().contains("browser")
            || ["chrome", "firefox", "safari", "vivaldi", "microsoft edge", "orion", "arc", "zen", "opera", "brave", "dia", "waterfox"]
                .contains(name.lowercased())
    }
    var messaging: Bool {
        let bundle = bundle.lowercased(), name = name.lowercased()
        return [
            "net.whatsapp.", "com.apple.mobilesms", "com.apple.ichat", "org.telegram.", "ru.keepcoder.telegram",
            "org.whispersystems.signal", "com.tinyspeck.slack", "com.hnc.discord", "com.microsoft.teams",
            "com.facebook.archon", "com.tencent.xinwechat", "com.viber.", "jp.naver.line", "com.beeper.",
        ].contains(where: bundle.hasPrefix)
            || [
                "whatsapp", "telegram", "messages", "messenger", "signal", "slack", "discord", "microsoft teams", "wechat", "imessage",
                "viber", "beeper", "google chat",
            ].contains(where: name.contains)
    }
    // Terminals by bundle, then by name. One that shows Accessibility no text is read from its window image.
    static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "dev.warp.Warp", "dev.warp.Warp-Preview", "com.mitchellh.ghostty",
        "com.cmuxterm.app", "net.kovidgoyal.kitty", "org.alacritty", "io.alacritty", "com.github.wez.wezterm", "co.zeit.hyper",
        "com.raphaelamorim.rio", "org.tabby", "com.termius-dmg.mac",
    ]
    var terminal: Bool { Self.terminals.contains(bundle) || Self.terminal(named: name) }
    static func terminal(named name: String) -> Bool {
        ["terminal", "ghostty", "cmux", "iterm", "warp", "wezterm", "alacritty", "kitty", "hyper", "tabby"].contains(where: name.lowercased().contains)
    }
    // CLI tools repaint a leading spinner in the terminal title several times a second:
    // Braille dots, or Claude Code's ◐◓◑◒ and ✳. Keep the task and directory intact.
    func activityTitle(_ raw: String) -> String {
        guard terminal, let first = raw.unicodeScalars.first,
            (0x2800...0x28ff).contains(first.value) || first.properties.generalCategory == .otherSymbol,
            raw.dropFirst().first?.isWhitespace == true
        else { return raw }
        return String(raw.dropFirst().drop(while: \.isWhitespace))
    }
    var mail: Bool { ["com.apple.mail", "com.microsoft.Outlook", "com.readdle.smartemail-Mac"].contains(bundle) }
    // Coding agents run here and can open a file path. Web and desktop chats send it to a cloud model.
    var localFiles: Bool {
        !browser && !AppRecognition.agent(bundle)
            && !["com.openai.chat", "com.anthropic.claudefordesktop"].contains(bundle) && name.lowercased() != "grok"
    }
    // Live windows have a bundle ID. History entries usually have only the display name.
    static func isT3Code(_ app: String) -> Bool {
        ["com.t3tools.t3code", "t3 code", "t3 code (beta)"].contains(app.lowercased())
    }
    var agent: Bool { builtInAgent || AppRecognition.agent(bundle) }
    var builtInAgent: Bool {
        #if RECALL_DESKTOP_TEST
            if bundle == "nl.athren.recall.test.field" { return true }
        #endif
        return ["com.openai.codex", "com.openai.chat", "com.anthropic.claudefordesktop", "com.anysphere.sand", "com.todesktop.230313mzl4w4u92"]
            .contains(bundle)
            || Self.isT3Code(bundle) || Self.isT3Code(name)
            || ["codex", "claude", "claude code", "chatgpt", "grok", "grok bot", "cursor", "opencode"].contains(name.lowercased())
    }
    var isFront: Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
    var element: AXUIElement {
        let v = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(v, 0.12)
        return v
    }
    private func enabled(_ p: Preferences) -> Bool {
        bundle.lowercased() != "org.torproject.torbrowser" && !p.excluded_apps.contains(where: {
            $0.caseInsensitiveCompare(name) == .orderedSame || $0.caseInsensitiveCompare(bundle) == .orderedSame
        })
    }
    func allowed(_ p: Preferences) -> Bool { enabled(p) }
    func canObserve(_ p: Preferences) -> Bool { enabled(p) }
    func visit(at time: Int64, prefs: Preferences, trusted: Bool) -> Entry? {
        // Workspace can identify an app, but cannot distinguish private browser windows.
        guard prefs.activity, !prefs.paused, enabled(prefs), !browser, !trusted || (messaging && (!prefs.visible_text || !isFront)) else {
            return nil
        }
        return Entry(at: time, kind: "focus", app: name, title: name, source: "screen")
    }
}

enum ChromeTab {
    typealias Descriptor = NSAppleEventDescriptor
    static func access(_ pid: pid_t, ask: Bool = false) -> Bool {
        let target = Descriptor(processIdentifier: pid)
        return AEDeterminePermissionToAutomateTarget(target.aeDesc, AEEventClass(kAECoreSuite), AEEventID(kAEGetData), ask) == noErr
    }
    private static func spec(_ want: OSType, _ form: OSType, _ key: Descriptor, _ parent: Descriptor) -> Descriptor? {
        let record = Descriptor.record()
        record.setDescriptor(Descriptor(typeCode: want), forKeyword: AEKeyword(keyAEDesiredClass))
        record.setDescriptor(Descriptor(enumCode: form), forKeyword: AEKeyword(keyAEKeyForm))
        record.setDescriptor(key, forKeyword: AEKeyword(keyAEKeyData))
        record.setDescriptor(parent, forKeyword: AEKeyword(keyAEContainer))
        return record.coerce(toDescriptorType: DescType(typeObjectSpecifier))
    }
    static func current(_ app: Foreground) -> String? {
        snapshot(app, includeTitle: false)?.url
    }

    // Match both the foreground address and the selected tab. Two tabs with
    // identical titles or addresses can show different documents.
    private static func identity(_ read: (OSType) -> Descriptor?) -> (url: String, id: String)? {
        if let properties = read(0x70414c4c), // 'pALL' on the selected tab only
           let id = properties.forKeyword(0x49442020)?.stringValue, !id.isEmpty,
           let url = properties.forKeyword(0x55524c20)?.stringValue, !url.isEmpty {
            return (url, id)
        }
        // Some Chromium derivatives only expose individual fields.
        guard let id = read(0x49442020)?.stringValue, !id.isEmpty,
            let url = read(0x55524c20)?.stringValue, !url.isEmpty,
            read(0x49442020)?.stringValue == id else { return nil }
        return (url, id)
    }

    static func page(_ app: Foreground) -> (url: String, id: String)? {
        frontTab(app, inspect: identity)
    }

    static func matches(_ page: (url: String, id: String)?, url: String, tabID: String?) -> Bool {
        guard let page, let tabID, !tabID.isEmpty, !url.isEmpty else { return false }
        return page.id == tabID && page.url == url
    }

    // Keep the AX read between fresh checks of window mode, tab and URL.
    // Chromium exposes both identifiers in one active-tab property record.
    static func sample(_ app: Foreground, inspect: (String, String) -> Target?) -> Target? {
        frontTab(app) { read in
            guard let before = identity(read), let target = inspect(before.url, before.id),
                  let after = identity(read), before == after else { return nil }
            return target
        }
    }

    // Automation and Accessibility are separate grants. With only Automation,
    // use public tab metadata, never page text, input fields or private services.
    static func glance(_ app: Foreground, prefs: Preferences) -> Target? {
        guard app.chrome, app.allowed(prefs), prefs.activity, !prefs.paused, !Session.locked,
            let page = snapshot(app, includeTitle: true), app.isFront, !Session.locked
        else { return nil }
        return metadata(app, prefs: prefs, title: page.title, url: page.url)
    }

    static func metadata(_ app: Foreground, prefs: Preferences, title: String, url: String) -> Target? {
        guard app.chrome, app.allowed(prefs), prefs.activity, !prefs.paused, !title.isEmpty,
              let kind = AX.browserKind(url, prefs)
        else { return nil }
        let now = Date().ms
        let item = Entry(
            at: now, kind: kind, app: app.name, title: app.activityTitle(title), url: url,
            source: "screen")
        return Target(entry: item, rect: .zero, pid: app.pid, start: now, end: now, type: .glance)
    }

    // A keyboard or accessibility shortcut can switch tabs without resetting
    // the session idle clock. Compare only the ephemeral tab ID in that case.
    static func selectedID(_ app: Foreground, prefs: Preferences) -> String? {
        guard prefs.activity, !prefs.paused, app.allowed(prefs), Session.available else { return nil }
        return frontTab(app) { read in
            guard let id = read(0x49442020)?.stringValue, !id.isEmpty else { return nil } // 'ID  ' in Chromium's scripting dictionary
            return id
        }
    }

    private static func snapshot(_ app: Foreground, includeTitle: Bool) -> (url: String, title: String)? {
        frontTab(app) { read in
            guard let url = read(0x55524c20)?.stringValue, app.isFront else { return nil }
            if !includeTitle { return (url, "") }
            guard let name = read(0x706e616d)?.stringValue, read(0x55524c20)?.stringValue == url else { return nil }
            return (url, name)
        }
    }

    private static func frontTab<Value>(
        _ app: Foreground, inspect: ((OSType) -> Descriptor?) -> Value?
    ) -> Value? {
        guard app.chrome, app.isFront, access(app.pid),
            let front = spec(OSType(cWindow), OSType(formAbsolutePosition), Descriptor(int32: 1), .null())
        else { return nil }
        func property(_ key: OSType, _ object: Descriptor) -> Descriptor? {
            spec(OSType(cProperty), OSType(formPropertyID), Descriptor(typeCode: key), object)
        }
        func read(_ key: OSType, _ object: Descriptor) -> Descriptor? {
            guard let obj = property(key, object) else { return nil }
            let event = Descriptor(
                eventClass: AEEventClass(kAECoreSuite), eventID: AEEventID(kAEGetData),
                targetDescriptor: Descriptor(processIdentifier: app.pid), returnID: AEReturnID(kAutoGenerateReturnID),
                transactionID: AETransactionID(kAnyTransactionID))
            event.setParam(obj, forKeyword: AEKeyword(keyDirectObject))
            let reply = try? event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 0.14)
            return reply?.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))
        }
        // "Front window" can change between Apple events. Bind reads to one
        // normal window by ID, including during idle tab probes. Chrome's
        // window mode is fixed when the window is created.
        guard let key = read(0x49442020, front), let id = key.stringValue, !id.isEmpty,
            let window = spec(OSType(cWindow), OSType(formUniqueID), key, .null()),
            read(0x6d6f6465, window)?.stringValue == "normal", let tab = property(0x61635461, window),
            let value = inspect({ read($0, tab) }), read(0x49442020, front)?.stringValue == id,
            app.isFront, !Session.locked
        else { return nil }
        return value
    }
}

// Codex can draw Command Center and two conversations in one terminal AX field.
// The inactive conversation also has a chevron and a model name. Codex marks
// focus with shortcut hints or a ruled box. Never pass other columns to a writer.
struct TerminalView {
    struct Pane: Hashable {
        let dividers: [Int]
        let index: Int

        func movedRail(to next: Pane?) -> Bool {
            guard let next, dividers.count == 2, next.dividers.count == 2,
                  (1...2).contains(index), index == next.index else { return false }
            return dividers[0] != next.dividers[0] && dividers[1] == next.dividers[1]
        }
    }
    let text: String
    let pane: Pane?

    init?(_ tail: String, requested: Bool, review: Bool = false) {
        let rows = tail.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        // Claude Code's box is as wide as the terminal: a "│" in its transcript or status line divides nothing.
        let all = rows.map(String.init)
        guard !Self.covered(all) else { return nil }
        if Self.claudeBox(all) != nil {
            text = tail
            pane = nil
            return
        }
        func columns(_ row: Substring) -> [Substring] { row.split(separator: "│", omittingEmptySubsequences: false) }
        guard let last = rows.lastIndex(where: { !$0.allSatisfy(\.isWhitespace) }), last > 1,
              rows[last].contains("│") || rows[last - 1].contains("│") else {
            // During a redraw the footer can arrive separately. A prompt
            // beside a divider is never safe to read as one conversation.
            guard !rows.contains(where: { row in
                row.contains("│") && columns(row).contains { part in
                    let marker = part.first { !$0.isWhitespace }
                    return marker == "›" || marker == "❯"
                }
            }) else { return nil }
            text = tail
            pane = nil
            return
        }
        // A divided terminal allows an explicit draft or local reference review.
        // Recompute the same layout on every read, including the paste receipt.
        guard requested || review else { return nil }
        let hints = columns(rows[last]), status = columns(rows[last - 1])
        guard (2...3).contains(status.count), (2...status.count).contains(hints.count) else { return nil }
        let active = hints.indices.filter { Self.hint(String(hints[$0])) }
        let control = hints[0].trimmingCharacters(in: .whitespaces)
        guard !control.hasPrefix("? help · esc back") else { return nil }
        let rail = control == "⌃x a focus Command Center"
        let first = status.count == 3 || rail ? 1 : 0
        guard active.count <= 1, !status.contains(where: { Self.hint(String($0)) }) else { return nil }
        // A terminal aligns by display cells. Use a thread-local UTF-8 locale
        // for wcwidth even when the app was launched in the C locale.
        guard let locale = newlocale(LC_CTYPE_MASK, "en_US.UTF-8", nil) else { return nil }
        let previous = uselocale(locale)
        defer { uselocale(previous); freelocale(locale) }
        func cells(_ part: Substring) -> Int {
            part.reduce(0) { total, character in
                if character.isASCII { return total + 1 }
                let scalars = character.unicodeScalars
                let width = scalars.contains("\u{FE0F}") ? 2 : scalars.map { Int(wcwidth(wchar_t($0.value))) }.max() ?? 1
                return total + max(1, width)
            }
        }
        let widths = status.dropLast().map(cells)
        // The focused pane can have a taller footer. Ghostty then omits
        // the trailing blank pane (and its divider) from the hint row.
        // Read no conversation text from that row.
        guard zip(hints.dropLast(), widths).allSatisfy({ cells($0) == $1 }) else { return nil }
        func aligned(_ row: Int) -> [Substring]? {
            guard row >= 0 else { return nil }
            let parts = columns(rows[row])
            guard parts.count == status.count, zip(parts, widths).allSatisfy({ cells($0) == $1 }) else { return nil }
            return parts
        }
        // The two panes can wrap their model and folder labels independently.
        // Walk only the aligned status rows. Neither the other pane nor a
        // wrapped folder name belongs in the conversation.
        func modelLine(_ column: Int) -> Int? {
            for n in 1...3 {
                guard let row = aligned(last - n), !row.contains(where: { Self.hint(String($0)) }) else { return nil }
                let part = row[column]
                if Self.model(String(part)) { return last - n }
                guard part.hasPrefix("  "), !part.contains(where: { "›❯─━".contains($0) }),
                      !part.localizedCaseInsensitiveContains("interrupt"), !part.localizedCaseInsensitiveContains("cancel")
                else { return nil }
            }
            return nil
        }
        func rule(_ row: Substring) -> Bool {
            let bar = row.trimmingCharacters(in: .whitespaces)
            return bar.count >= 8 && bar.allSatisfy { "─━".contains($0) }
        }
        let index: Int, modelRow: Int
        if let key = active.first {
            guard key >= first, !hints.contains(where: { Self.warning(String($0)) }),
                  let line = modelLine(key) else { return nil }
            let clipped = hints.count < status.count
            if clipped && (key != hints.count - 1 || cells(hints[key]) > widths[key]) { return nil }
            // During a switch the shortcuts can be a frame behind the box.
            // A ruled composer in another pane contradicts that shortcut.
            for other in first..<status.count where other != key {
                if let n = modelLine(other) {
                    if let row = aligned(n - 1), rule(row[other]) { return nil }
                } else if clipped || line < last - 1 { return nil }
            }
            index = key
            modelRow = line
        } else {
            // After typing, the shortcuts can shrink to a warning or vanish.
            // Require a complete footer, no open rail menu, and exactly one
            // ruled prompt. Even offset boxes in two panes are ambiguous.
            guard requested, hints.count == status.count, first == 0 || rail else { return nil }
            var box: (Int, Int)?
            for column in first..<status.count {
                guard let line = modelLine(column), let bottom = aligned(line - 1) else { return nil }
                if rule(bottom[column]) {
                    guard box == nil, hints[column].allSatisfy(\.isWhitespace) || Self.warning(String(hints[column])) else { return nil }
                    box = (column, line)
                } else if !hints[column].allSatisfy(\.isWhitespace) { return nil }
            }
            guard let box else { return nil }
            (index, modelRow) = box
            var prompt = modelRow - 2
            while let row = aligned(prompt), row[index].hasPrefix("  "), !rule(row[index]),
                  !row[index].trimmingCharacters(in: .whitespaces).hasPrefix("›"), modelRow - prompt < 14 {
                prompt -= 1
            }
            guard let line = aligned(prompt), line[index].trimmingCharacters(in: .whitespaces).hasPrefix("› "),
                  let top = aligned(prompt - 1), rule(top[index]) else { return nil }
        }
        var lines = [String(hints[index])]
        for row in stride(from: modelRow, through: 0, by: -1) {
            // A partial first row, embedded table or shifted divider ends the
            // context. Never guess which side unaligned text belonged to.
            guard let parts = aligned(row) else { break }
            lines.append(String(parts[index]))
        }
        guard lines.count >= 3 else { return nil }
        pane = Pane(dividers: widths, index: index)
        text = lines.reversed().joined(separator: "\n")
    }

    // A full-width rule, also with a name in it: Claude Code puts a /rename session name or the
    // background agent being viewed into its top rule ("──── recall-probe ─").
    static func rule(_ row: String) -> Bool {
        let row = row.trimmingCharacters(in: .whitespaces)
        let bar: (Character) -> Bool = { "─━".contains($0) }
        return row.prefix(2).allSatisfy(bar) && row.last.map(bar) == true && row.filter(bar).count >= 8 && !row.contains("│")
    }
    // The line between two panes, one above the other (tmux, zellij), also with a name in it or where more panes meet.
    static func divider(_ row: String) -> Bool {
        let bar: (Character) -> Bool = { "─━═┬┴┼├┤┳┻╋".contains($0) }
        return row.first.map(bar) == true && row.trimmingCharacters(in: .whitespaces).last.map(bar) == true && row.filter(bar).count >= 8
    }
    // Claude Code's prompt, from its chevron to the rule that closes it: at the left edge, straight under the other rule.
    // Its box alone names it, however long the draft and however many rows (status line, background agents) follow.
    // Claude Code draws no line below it. One there starts another pane, which may have the keyboard.
    static func claudeBox(_ rows: [String]) -> ClosedRange<Int>? {
        guard let top = rows.lastIndex(where: { $0.first == "❯" }), top > 0, rows[top].dropFirst().first?.isWhitespace != false,
              rows[top - 1].first.map({ "─━".contains($0) }) == true, rule(rows[top - 1]),
              let end = rows.indices.first(where: { $0 > top && rule(rows[$0]) }),
              rows[(top + 1)..<end].allSatisfy({ $0.hasPrefix("  ") || $0.allSatisfy(\.isWhitespace) }),
              !rows[(end + 1)...].contains(where: divider) else { return nil }
        return top...end
    }
    // Claude Code draws its caret as a cell of its own: a space after whatever he typed, dictated, pasted or dropped, and
    // the first letter of its own suggestion. So a space at the end of the box is his text, or an empty box.
    static func caretAfter(_ rows: [String], _ box: ClosedRange<Int>) -> Bool {
        rows[box.lowerBound..<box.upperBound].last { !$0.isEmpty }?.last == " "
    }
    // `text` without its spaces: a wrap and a caret are drawn as such.
    static func claudePrompt(_ tail: String) -> (empty: Bool, caret: Bool, text: String)? {
        let rows = tail.split(whereSeparator: \.isNewline).map(String.init)
        guard let box = claudeBox(rows) else { return nil }
        let text = rows[box.lowerBound..<box.upperBound].joined().dropFirst()
        return (text.allSatisfy(\.isWhitespace), caretAfter(rows, box), text.filter { !$0.isWhitespace })
    }
    // Something else stands below Claude Code's box and may have the keyboard: another pane, or a shell after Claude Code
    // ended and left its last frame. What it draws there itself is indented. One row at the edge can be tmux's own bar.
    static func covered(_ rows: [String]) -> Bool {
        guard let mark = rows.lastIndex(where: { $0.first == "❯" }), mark > 0, divider(rows[mark - 1]),
              let end = rows.indices.first(where: { $0 > mark && divider(rows[$0]) }) else { return false }
        return rows[(end + 1)...].contains(where: divider) || loose(rows[(end + 1)...]).count > 1
    }
    private static func loose(_ rows: ArraySlice<String>) -> [String] { rows.filter { $0.first?.isWhitespace == false } }
    // Text alone cannot always tell. Claude Code marks the window title while it has the keyboard (✳ or a turning ◐).
    // Without that mark a line above its box can be another pane, not an old frame in the scrollback, and a last row at
    // the edge can be a shell's prompt, unless it is tmux's bar.
    static func beside(_ tail: String, title: String) -> Bool {
        guard !title.unicodeScalars.contains(where: { "✳✻◐◑◒◓".unicodeScalars.contains($0) || (0x2801...0x28FF).contains($0.value) }) else { return false }
        let rows = tail.split(whereSeparator: \.isNewline).map(String.init)
        guard let box = claudeBox(rows) else { return false }
        if rows[..<(box.lowerBound - 1)].contains(where: divider) { return true }
        guard let last = loose(rows[(box.upperBound + 1)...]).first else { return false }
        return !last.hasPrefix("[") && !["tmux", "zellij"].contains(where: title.lowercased().contains)
    }
    static func model(_ row: String) -> Bool {
        let label = row.trimmingCharacters(in: .whitespaces).lowercased()
        return label.hasPrefix("gpt-") || label.hasPrefix("codex · ") || label.hasPrefix("⚡ gpt-")
    }
    static func queueHint(_ label: String) -> Bool {
        guard label.hasPrefix("tab to queue") else { return false }
        var parts = label.components(separatedBy: " · ")[...]
        guard let queue = parts.popFirst(), queue == "tab to queue" || queue == "tab to queue message" else { return false }
        if parts.first == "⌃/ for side" { parts = parts.dropFirst() }
        if parts.first == "esc to interrupt" { parts = parts.dropFirst() }
        return parts.isEmpty || sideHint(parts.joined(separator: " · "))
    }
    private static func sideHint(_ label: String) -> Bool {
        label.hasPrefix("side ") && (label.contains(" from main") || label.contains(" from parent"))
            && (label.contains(" to switch") || label.contains(" to cycle"))
    }
    static func hint(_ row: String) -> Bool {
        let label = row.trimmingCharacters(in: .whitespaces).lowercased()
        return queueHint(label) || sideHint(label) ||
            ["← for agents", "? for shortcuts", "⌃/ to switch", "⌃/ for side"].contains(where: label.hasPrefix)
    }
    static func warning(_ row: String) -> Bool {
        guard row.contains("⚠") else { return false }
        let words = row.lowercased().split(whereSeparator: \.isWhitespace)
        guard words.count >= 2, words[0] == "⚠", let count = Int(words[1]), count > 0 else { return false }
        let rest = Array(words.dropFirst(2))
        return rest.isEmpty || rest == ["·", "f2"] || rest == [count == 1 ? "warning" : "warnings", "·", "f2", "to", "view"]
    }
}

enum AX {
    static func trust() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }
    // How long one question to another app may take, for every element without a limit of its own. macOS's own limit is
    // seconds, also on the main thread: Doug, the pop-up and right Option would stand still with an app that hangs.
    static func limitWaits() { AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25) }
    // What a pause in his typing asks has less time: it comes back at the next pause. One question of 80 ms, where build 60
    // asked three of 35 ms.
    static let patience: Float = 0.08
    static func hurried<T>(_ work: () -> T) -> T {
        let own = Thread.current.threadDictionary, before = own["nl.athren.recall.hurry"]
        own["nl.athren.recall.hurry"] = true
        defer { own["nl.athren.recall.hurry"] = before }
        return work()
    }
    private static func ask(_ e: AXUIElement, _ question: () -> AXError) -> AXError {
        guard Thread.current.threadDictionary["nl.athren.recall.hurry"] != nil else { return question() }
        AXUIElementSetMessagingTimeout(e, patience)
        defer { AXUIElementSetMessagingTimeout(e, 0) } // As every other element again.
        return question()
    }
    // How often an app stayed silent, counted per thread. Some apps refuse at once what they do not have: that is an answer.
    static var silences: Int { Thread.current.threadDictionary["nl.athren.recall.silences"] as? Int ?? 0 }
    private static func silent() { Thread.current.threadDictionary["nl.athren.recall.silences"] = silences + 1 }
    // An app that was silent once is not asked anything else for a moment, on the same thread: one pause in typing or one
    // check waits for it once, not at every question. What was not asked counts as silence too.
    nonisolated(unsafe) static var pauseAfterSilence: TimeInterval = 0.3
    private final class Hung { let pid: pid_t, until: TimeInterval; init(_ pid: pid_t, _ until: TimeInterval) { self.pid = pid; self.until = until } }
    static func hung(_ e: AXUIElement) -> Bool {
        guard let last = Thread.current.threadDictionary["nl.athren.recall.hung"] as? Hung, ProcessInfo.processInfo.systemUptime < last.until else { return false }
        var pid: pid_t = 0
        guard AXUIElementGetPid(e, &pid) == .success, pid == last.pid else { return false }
        silent()
        return true
    }
    // Something he does himself is never refused for a silence before it: a short stall is over when it is asked again.
    static func askAgain() { Thread.current.threadDictionary["nl.athren.recall.hung"] = nil }
    static func value(_ e: AXUIElement?, _ k: String) -> CFTypeRef? {
        guard let e, !hung(e) else { return nil }
        var object: CFTypeRef?
        let start = ProcessInfo.processInfo.systemUptime
        let status = ask(e) { AXUIElementCopyAttributeValue(e, k as CFString, &object) }
        let end = ProcessInfo.processInfo.systemUptime
        // Below `patience`, above the limit of one element in a page or chat (45 ms).
        if status == .cannotComplete, end - start >= 0.075 {
            silent()
            var pid: pid_t = 0
            // Pauses, taps and checks run on the main thread. A page read elsewhere skips what is slow and goes on.
            if Thread.isMainThread, AXUIElementGetPid(e, &pid) == .success { Thread.current.threadDictionary["nl.athren.recall.hung"] = Hung(pid, end + pauseAfterSilence) }
        }
        guard status == .success else { return nil }
        return object
    }
    // A check before a paste holds only when the app answered all of it: silence looks like "nothing selected", "no password
    // field" or "no document".
    static func answered(_ check: () -> Bool) -> Bool {
        askAgain()
        let before = silences
        return check() && silences == before
    }
    // A text box's whole text from whatever it exposes. Most boxes give AXValue. UIKit and Catalyst boxes (WhatsApp's
    // composer, 19 Dec) leave AXValue nil and give a character count, 0 meaning verified empty, and AXStringForRange.
    // nil: the box shows no text through Accessibility, so nothing about it can be verified.
    static func text(_ e: AXUIElement?) -> String? {
        guard let e else { return nil }
        return text(value: value(e, kAXValueAttribute), count: (value(e, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue) { n in
            var r = CFRange(location: 0, length: n)
            guard let box = AXValueCreate(.cfRange, &r) else { return nil }
            var out: CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(e, kAXStringForRangeParameterizedAttribute as CFString, box, &out) == .success
            else { return nil }
            return out as? String
        }
    }
    static func text(value: AnyObject?, count: Int?, range: (Int) -> String?) -> String? {
        if let s = value as? String { return s }
        guard let n = count, n >= 0 else { return nil }
        // A count of 0 is only trusted when the box has no first character either (a lagging count would hide his text).
        if n == 0 { return (range(1) ?? "").isEmpty ? "" : nil }
        // The count is in UTF-16 units, as the range is: a read that ends inside an emoji is no read.
        guard let s = range(n), (s as NSString).length == n,
              !(s.utf16.last.map { UTF16.isLeadSurrogate($0) } ?? false), s.unicodeScalars.last != "\u{FFFD}" else { return nil }
        return s
    }
    // The words of a line of text: its value, else its title, else its description (WhatsApp's bubbles keep theirs there).
    static func words(_ e: AXUIElement?) -> String {
        for key in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
            let s = string(e, key)
            if !s.isEmpty { return s }
        }
        return ""
    }
    static func string(_ e: AXUIElement?, _ k: String) -> String {
        stringValue(value(e, k))
    }
    private static func stringValue(_ x: CFTypeRef?) -> String {
        if let u = x as? URL { return u.absoluteString }
        return (x as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
    static func node(_ e: AXUIElement?, _ k: String) -> AXUIElement? {
        guard let x = value(e, k), CFGetTypeID(x) == AXUIElementGetTypeID() else { return nil }
        return (x as! AXUIElement)
    }
    static func range(_ element: AXUIElement?, _ key: String) -> CFRange? {
        guard let v = value(element, key), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        guard AXValueGetValue(v as! AXValue, .cfRange, &r), r.location >= 0, r.length >= 0, r.location < Int.max - r.length else { return nil }
        return r
    }

    // Only a recognized foreground agent is eligible. Never read terminal AXValue or scrollback.
    static func agentLine(_ input: AXUIElement?, voiceStart: Bool = false, codexOnly: Bool = false, whole: Bool = false) -> String? {
        visibleTail(input).flatMap { agentLine(in: $0, voiceStart: voiceStart, codexOnly: codexOnly, whole: whole) }
    }
    // The bottom of the screen only: enough for a wrapped prompt box and its footer.
    static func visibleTail(_ input: AXUIElement?) -> String? {
        guard let input else { return nil }
        // A terminal that shows Accessibility no usable text (cmux, Warp; iTerm2 under Claude Code,
        // which drops the spaces it never writes): the last fresh read of its window image, else its own text.
        let tail = accessibleTail(input)
        guard ScreenText.needsImage(input, tail: tail) else { return tail }
        return ScreenText.tail(for: input) ?? tail
    }
    // Never extend above the visible range or use the full AX value.
    static func accessibleTail(_ input: AXUIElement) -> String? {
        guard let visible = range(input, kAXVisibleCharacterRangeAttribute), visible.length > 0 else { return nil }
        func read(_ location: Int, _ length: Int) -> String? {
            var part = CFRange(location: location, length: length), output: CFTypeRef?
            guard length > 0, let box = AXValueCreate(.cfRange, &part),
                  ask(input, { AXUIElementCopyParameterizedAttributeValue(input, kAXStringForRangeParameterizedAttribute as CFString, box, &output) }) == .success
            else { return nil }
            return output as? String
        }
        var pid: pid_t = 0
        let bundle = AXUIElementGetPid(input, &pid) == .success ? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier : nil
        let end = visible.location + visible.length
        guard let value = bundle == "com.mitchellh.ghostty" ? characterTail(from: visible.location, end: end, limit: tailLimit, read: read)
            : read(end - min(tailLimit, visible.length), min(tailLimit, visible.length)) else { return nil }
        guard value.utf8.contains(0) else { return value }
        return bundle.map { terminalCells(value, bundle: $0) }
    }
    // A wide monitor needs this much for the prompt, a long draft and the rows under it (two rules and five background
    // agents are 1,500 characters at 209 columns), and to line up both conversations of a divided terminal.
    static let tailLimit = 12_000
    // Ghostty counts its text in characters and reads it in UTF-16 units. Each cell of a picture is one character of
    // four or five units, so with one on screen the counted end falls thousands of units short, above the prompt.
    // Read on from there until there is no text. Ghostty moves both ends of a range back out of a surrogate pair.
    static func characterTail(from first: Int = 0, end: Int, limit: Int, read: (Int, Int) -> String?) -> String? {
        let start = max(first, end - limit)
        guard var text = read(start, end - start) else { return nil }
        guard let next = read(end, 1) else { return text }
        var at = next.utf16.count == 2 ? end - 1 : end, size = 2048
        while size > 0, at < end + 100_000 {
            // Never below 2 after a read: one character can be a surrogate pair.
            if let more = read(at, size), !more.isEmpty { text += more; at += more.utf16.count; size = max(size, 2) } else { size /= 2 }
        }
        guard text.utf16.count > limit else { return text }
        return String(text.suffix(from: text.utf16.index(text.startIndex, offsetBy: text.utf16.count - limit)))
    }

    static func terminalCells(_ value: String, bundle: String) -> String {
        // iTerm exposes cursor-advanced cells as NUL. Each occupies one
        // column, including the indentation of a wrapped Claude prompt.
        ScreenText.collapsing.contains(bundle) ? value.replacingOccurrences(of: "\0", with: " ") : value
    }

    // Only for readback of text we already inserted. iTerm's AX stream drops
    // spaces after a Claude paste, but retains the characters and both rules.
    // Never use this compressed form to infer what the user typed.
    static func receiptTail(_ input: AXUIElement?, bundle: String) -> String? {
        if ScreenText.collapsing.contains(bundle), let input, let text = accessibleTail(input),
           ScreenText.collapsed(text) { return text }
        return visibleTail(input)
    }
    // cmux names each workspace in its sidebar: a cell with the workspace title and its folder.
    // The front workspace is the one titled like the window. Two alike: no guess.
    static func workspaceFolder(_ window: AXUIElement?, title: String) -> String? {
        guard let window, !title.isEmpty else { return nil }
        return folders.value(for: "\(CFHash(window)) \(bare(title))") { deadline in
            folder(titled: title, under: window, until: deadline, ask: row)
        }
    }
    // Without the spinner in front, which changes several times a second.
    private static func bare(_ title: String) -> Substring { title.drop { !$0.isLetter && !$0.isNumber } }
    // As soon as he comes to such a terminal, so that the first pause in his typing has it.
    static func prepareFolder(_ window: AXUIElement) {
        DispatchQueue.global(qos: .userInitiated).async {
            let title = string(window, kAXTitleAttribute)
            if string(window, kAXDocumentAttribute).isEmpty { _ = workspaceFolder(window, title: title) }
        }
    }
    private static let folders = Kept()
    struct Row<E> { var role: String, text: String, kids: [E] }
    private static func row(_ e: AXUIElement) -> Row<AXUIElement>? {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(e, [kAXRoleAttribute, kAXValueAttribute, kAXChildrenAttribute] as CFArray, [], &values) == .success,
            let a = values as? [AnyObject], a.count == 3 else { return nil }
        return Row(role: a[0] as? String ?? "", text: stringValue(a[1]), kids: a[2] as? [AXUIElement] ?? [])
    }
    // `done`: every row was looked at, so one answer is the only one.
    static func folder<E>(titled title: String, under root: E, until deadline: TimeInterval, ask: (E) -> Row<E>?) -> (value: String?, done: Bool) {
        var queue = [root], i = 0, found = [String]()
        while i < min(queue.count, 400) {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return (nil, false) }
            let e = ask(queue[i]); i += 1
            // A window that did not answer has no folder to forget.
            guard let e else { if i == 1 { return (nil, false) }; continue }
            guard e.role == "AXCell" else { queue += e.kids; continue }
            let texts = e.kids.compactMap(ask).filter { $0.role == "AXStaticText" }.map(\.text)
            if texts.count >= 2, bare(texts[0]) == bare(title), texts[1].hasPrefix("~/") || texts[1].hasPrefix("/") {
                found.append(URL(fileURLWithPath: texts[1]).lastPathComponent)
            }
        }
        return (found.count == 1 ? found[0] : nil, true)
    }
    // The last answer to a question that takes hundreds of others, asked several times per pause in typing. It is looked up
    // again in the background when it is three seconds old. The first time takes 50 ms at most, and goes on there too.
    final class Kept: @unchecked Sendable {
        private let lock = NSLock()
        private var key = "", value: String?, at: TimeInterval = -.infinity, busy = false

        func value(for key: String, find: @escaping (TimeInterval) -> (value: String?, done: Bool)) -> String? {
            let now = ProcessInfo.processInfo.systemUptime
            let (known, value, fresh, busy) = lock.withLock { (self.key == key, self.value, now - at < 3, self.busy) }
            if known {
                if !fresh { look(key, find) }
                return value
            }
            // Being looked up already: the next pause has it.
            if busy { return nil }
            let first = find(now + 0.05)
            if first.done { keep(key, first.value) } else { look(key, find) }
            return first.value
        }
        private func keep(_ key: String, _ value: String?) {
            lock.withLock { self.key = key; self.value = value; at = ProcessInfo.processInfo.systemUptime }
        }
        private func look(_ key: String, _ find: @escaping (TimeInterval) -> (value: String?, done: Bool)) {
            guard lock.withLock({ defer { busy = true }; return !busy }) else { return }
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let next = find(ProcessInfo.processInfo.systemUptime + 10)
                // Without an answer the last one stays, and it is not asked again at once.
                let last = lock.withLock { self.key == key ? value : nil }
                keep(key, next.done ? next.value : last)
                lock.withLock { busy = false }
            }
        }
    }
    // Which CLI draws the prompt: Claude Code's chevron is ❯, Codex's is ›.
    static func agentClient(in tail: String) -> String? {
        let all = tail.split(whereSeparator: \.isNewline).map(String.init)
        if TerminalView.claudeBox(all) != nil { return "Claude Code" }
        let rows = all.suffix(16).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let row = rows.last(where: { $0.first == "›" || $0.first == "❯" }) else { return nil }
        return row.first == "❯" ? "Claude Code" : "Codex CLI"
    }
    // Claude Code and Codex show their prompt box whatever the window title says.
    static func agentScreen(_ input: AXUIElement?) -> Bool {
        guard let tail = visibleTail(input), let view = TerminalView(tail, requested: false, review: true) else { return false }
        let split = view.pane != nil
        return agentLine(in: view.text, requested: split) != nil || agentLine(in: view.text, voiceStart: true, requested: split) != nil
    }
    // `whole`: the prompt as drawn, references included, to re-check it before sending.
    // `untouched`: he pressed no key here since his last Return, so text without a caret after it is Claude's suggestion.
    static func agentLine(in tail: String, voiceStart: Bool = false, codexOnly: Bool = false, whole: Bool = false,
                          receipt: Bool = false, requested: Bool = false, untouched: Bool = false) -> String? {
        let rows = tail.split(whereSeparator: \.isNewline).map(String.init)
        guard !TerminalView.covered(rows) else { return nil }
        let box = TerminalView.claudeBox(rows)
        let raw = Array(rows.suffix(max(16, box.map { rows.count - $0.lowerBound + 1 } ?? 0)))
        let lines = raw.map { $0.trimmingCharacters(in: .whitespaces) }
        // Claude Code separates its chevron from the user's text with a
        // nonbreaking space. Keep the rest of the draft byte-for-byte intact.
        // Under Claude Code's box an open list can have a chevron too.
        guard
            let index = box.map({ raw.count - (rows.count - $0.lowerBound) }) ?? lines.lastIndex(where: { row in
                guard row.first == "›" || row.first == "❯" else { return false }
                return row.dropFirst().first.map { $0 == " " || $0 == "\u{a0}" } ?? true
            })
        else { return nil }
        let hints = ["? for shortcuts", "context left", "accept edits", "shift+tab", "% left", "codex · ", "claude code", "gpt-"]
        let focused = requested && lines[index].hasPrefix("›") && lines.count >= index + 3
            && TerminalView.model(lines[lines.count - 2])
            && (TerminalView.hint(lines[lines.count - 1]) || TerminalView.warning(lines[lines.count - 1]))
        func hint(_ row: String) -> Bool {
            hints.contains(where: row.lowercased().contains) || focused && row == lines.last
        }
        let rule = TerminalView.rule
        // Claude Code and Codex draw a full-width rule above and below the prompt
        // box. A long draft wraps onto indented lines inside it. A custom status
        // line or warning may sit below, so the box alone identifies the prompt.
        func wrap(hints stop: Bool) -> Int {
            var end = index + 1
            while end < lines.count, end - index <= 12, raw[end].hasPrefix("  "), !lines[end].isEmpty, !rule(lines[end]), !(stop && hint(lines[end])) {
                end += 1
            }
            return end
        }
        // Inside a box only the bottom rule ends the draft: a wrapped line may say "claude code" or "gpt-5".
        var inBox = box.map { raw.count - (rows.count - $0.upperBound) } ?? wrap(hints: false)
        if whole, receipt, index > 0, rule(lines[index - 1]), lines[index].hasPrefix("❯"),
           ScreenText.collapsed(tail), let bottom = lines.indices.first(where: { $0 > index && rule(lines[$0]) }),
           bottom - index <= 13, !lines[(index + 1)..<bottom].contains(where: { $0.isEmpty || $0.hasPrefix("❯") || $0.hasPrefix("›") }) {
            inBox = bottom
        }
        let boxed = index > 0 && rule(lines[index - 1]) && inBox < lines.count && rule(lines[inBox])
        var end = boxed ? inBox : wrap(hints: true)
        func below(_ n: Int) -> [String] { lines.suffix(from: n).filter { !$0.allSatisfy({ "─━╭╮╰╯│ ".contains($0) }) } }
        // Codex CLI shades its composer instead of drawing rules: indented wrapped lines, then only its hints.
        let shaded = !boxed && end > index + 1 && !below(end).isEmpty && below(end).allSatisfy(hint)
        if !boxed && !shaded { end = index + 1 }
        let draft = ([String(lines[index].dropFirst())] + lines[(index + 1)..<end].filter { !$0.isEmpty })
            .joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let footer = below(end)
        // A selection menu (a permission prompt: "❯ 1. Yes") is never a prompt. A numbered list in the box is his.
        let list = requested && box != nil
            && !footer.contains { row in ["cancel", "confirm", "navigate", "select"].contains(where: row.lowercased().contains) }
        if !list, lines[index].dropFirst().drop(while: { $0 == " " || $0 == "\u{a0}" }).prefix(while: \.isNumber).count > 0,
            lines[index].dropFirst().drop(while: { $0 == " " || $0 == "\u{a0}" }).drop(while: \.isNumber).first == "."
        {
            return nil
        }
        // A boxed prompt stays a prompt while the agent works ("esc to interrupt" below it): Claude Code and
        // Codex queue what is typed then. An unboxed line with interrupt/cancel below is a menu or a dialog.
        let last = lines.last?.lowercased() ?? ""
        let queues = focused && TerminalView.queueHint(last)
        let dialog = footer.contains { row in
            row.localizedCaseInsensitiveContains("cancel") || row.localizedCaseInsensitiveContains("interrupt") && !(queues && row == lines.last)
        }
        guard boxed || !dialog,
            boxed || !footer.isEmpty && footer.allSatisfy(hint)
        else { return nil }
        // Claude Code shows a dimmed suggestion such as `Try "fix lint errors"` in an empty prompt, or how to get a
        // queued message back.
        let suggested = untouched && voiceStart && box.map({ !TerminalView.caretAfter(rows, $0) }) == true
        if lines[index].hasPrefix("❯"), draft == "Press up to edit queued messages" || suggested ||
            draft.hasPrefix("Try \"") && draft.hasSuffix("\"") && !draft.dropFirst(5).dropLast().contains("\"") {
            return voiceStart ? "" : nil
        }
        if codexOnly {
            guard lines[index].hasPrefix("›"),
                footer.contains(where: { row in
                    ["gpt-", "codex · ", "? for shortcuts", "context left"].contains(where: row.lowercased().contains)
                })
            else { return nil }
        }
        // Some terminals expose the hint and a user-entered copy identically.
        // Keep the literal for revalidation, never treat it as an empty line.
        if lines[index].hasPrefix("›"), draft == "Ask Codex to do anything" || draft == "Ask a follow-up question" {
            return voiceStart && footer.contains(where: { $0.lowercased().contains("gpt-") || $0.lowercased().contains("codex · ") })
                ? draft : nil
        }
        if voiceStart { return draft.isEmpty ? "" : nil }
        if whole { return draft }
        // A tap continues his own words, whatever they are about, and the text after a command or a path. Never a shell line.
        // References he added stand in it as they are: the tap goes on after them (Draft.own is what he typed himself).
        if requested, box != nil, !draft.isEmpty, !draft.hasPrefix("!"),
           !draft.hasPrefix("/") || draft.contains(" ") { return draft }
        guard draft.count >= (requested ? 1 : 5), !Draft.suspicious(requested ? Draft.own(draft) : draft),
            !draft.hasPrefix("/"), !draft.hasPrefix("!"), !draft.hasPrefix("$")
        else { return nil }
        return draft
    }
    static func frame(_ e: AXUIElement) -> CGRect {
        guard let pos = value(e, kAXPositionAttribute), let sz = value(e, kAXSizeAttribute),
            CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(sz) == AXValueGetTypeID()
        else { return .zero }
        var point = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(pos as! AXValue, .cgPoint, &point), AXValueGetValue(sz as! AXValue, .cgSize, &size), point.x.isFinite,
            point.y.isFinite, size.width.isFinite, size.height.isFinite
        else { return .zero }
        return CGRect(origin: point, size: size)
    }
    static func secure(_ e: AXUIElement?) -> Bool {
        guard let e else { return false }
        let sub = string(e, kAXSubroleAttribute)
        if sub == "AXSecureTextField" || sub.lowercased().contains("password") { return true }
        if value(e, "AXProtectedContent") as? Bool == true { return true }
        if hung(e) { return false }
        // A visible chat has hundreds of elements. Fetch labels in one round trip,
        // only after the subrole and protection checks above have passed.
        let keys = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, "AXDOMIdentifier"]
        var attributes: CFArray?
        let labels: [String]
        if ask(e, { AXUIElementCopyMultipleAttributeValues(e, keys as CFArray, [], &attributes) }) == .success,
           let items = attributes as? [AnyObject], items.count == keys.count {
            labels = items.map { stringValue($0) }
        } else {
            labels = keys.map { string(e, $0) }
        }
        let label = labels.joined(separator: " ").lowercased()
        return [
            "password", "passphrase", "secret key", "verification code", "one-time", "one time", "credit card", "security code", "two-factor",
            "access token", "api key", "recovery phrase", "wachtwoord", "passwort",
        ].contains(where: label.contains)
    }
    static func element(at p: CGPoint, in app: Foreground) -> AXUIElement? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &hit) == .success,
            let hit else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(hit, &pid) == .success, pid == app.pid else { return nil }
        return hit
    }
    static func webArea(_ root: AXUIElement?, focus: AXUIElement?, until deadline: TimeInterval = .infinity) -> AXUIElement? {
        var late: Bool { ProcessInfo.processInfo.systemUptime >= deadline }
        func ancestor(_ element: AXUIElement?) -> AXUIElement? {
            var item = element
            for _ in 0..<40 {
                guard !late, let e = item else { break }
                if string(e, kAXRoleAttribute) == "AXWebArea" { return e }
                item = node(e, kAXParentAttribute)
            }
            return nil
        }
        if let web = ancestor(focus) {
            guard let root else { return web }
            if let owner = node(web, kAXWindowAttribute), CFEqual(owner, root) { return web }
        }
        guard let root else { return nil }
        let rect = frame(root)
        var hit: AXUIElement?
        if !rect.isEmpty, AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(rect.midX), Float(rect.midY), &hit) == .success,
            let hit, let top = node(hit, kAXWindowAttribute), CFEqual(top, root), let web = ancestor(hit)
        {
            return web
        }
        var queue = [root], i = 0
        while i < min(queue.count, 48), !late {
            let e = queue[i]; i += 1
            let role = string(e, kAXRoleAttribute)
            if role == "AXWebArea" { return e }
            if ["AXToolbar", "AXTabGroup", "AXMenu", "AXButton", "AXTextField", "AXStaticText"].contains(role) { continue }
            if let children = value(e, kAXChildrenAttribute) as? [AXUIElement] { queue.append(contentsOf: children.prefix(12)) }
        }
        return nil
    }
    // The page at this address: the one the cursor is in, or the one around it when the cursor is in a page inside the page.
    static func document(_ window: AXUIElement, focus: AXUIElement?, url: String) -> AXUIElement? {
        var item = webArea(window, focus: focus)
        for _ in 0..<60 {
            guard let e = item, !CFEqual(e, window) else { return nil }
            if string(e, kAXRoleAttribute) == "AXWebArea", string(e, "AXURL") == url { return e }
            item = node(e, kAXParentAttribute)
        }
        return nil
    }
    // A window behind the active one can belong to the same process, even
    // across Chrome profiles. Check ancestry before reading a target label.
    static func belongs(_ element: AXUIElement?, to window: AXUIElement) -> Bool {
        guard let owner = node(element, kAXWindowAttribute) else { return false }
        return CFEqual(owner, window)
    }
    static func inDocument(_ element: AXUIElement?, window: AXUIElement, focus: AXUIElement?, url: String) -> Bool {
        guard !url.isEmpty, belongs(element, to: window), let page = webArea(nil, focus: element),
            belongs(page, to: window), string(page, "AXURL") == url else { return false }
        if let element, let focus, CFEqual(element, focus) { return true }
        guard let active = webArea(window, focus: focus) else { return false }
        return CFEqual(page, active)
    }
    static func visibleText(_ root: AXUIElement, viewport: CGRect, app: Foreground, window: AXUIElement, prefs: Preferences, url: String = "") -> (text: String, foreign: Bool) {
        guard !viewport.isEmpty else { return ("", false) }
        // The window of another app can be one web page as a whole: that is the app, not a page inside a page.
        let page = LivePage(window: window, pid: app.pid, seconds: 0.15) { url.isEmpty || allowsFrame($0, in: url, prefs) }
        return PageText.open(page, root: root, viewport: viewport, url: url)
    }
    // A page inside the page goes by its own address: an excluded site stays out, and a chat or mail in it is no part of a
    // page. One without an address of its own (about:, data:, blob:) belongs to the page around it.
    static func allowsFrame(_ frame: String?, in page: String, _ prefs: Preferences) -> Bool {
        guard let frame else { return false }
        let own = frame.hasPrefix("blob:") ? String(frame.dropFirst(5)) : frame
        if own.isEmpty || own.hasPrefix("about:") || own.hasPrefix("data:") || own == "null" { return true }
        guard let kind = browserKind(own, prefs) else { return false }
        return kind == "page" || kind == browserKind(page, prefs)
    }

    static func permittedBrowserLink(_ s: String, _ prefs: Preferences) -> Bool {
        let kind = browserKind(s, prefs)
        return kind == "page" || kind == "mail" && prefs.mail
    }
    static func browserKind(_ s: String, _ prefs: Preferences) -> String? {
        guard !s.utf8.contains(0), let u = URL(string: s), let scheme = u.scheme?.lowercased(),
            !["javascript", "data", "blob", "vbscript"].contains(scheme), recall_recovery_url(s) == 0 else { return nil }
        let domain = (u.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        func matches(_ hosts: [String]) -> Bool { hosts.contains { domain == $0 || domain.hasSuffix("." + $0) } }
        if !domain.isEmpty && matches(prefs.excluded_domains) { return nil }
        #if RECALL_DESKTOP_TEST
            // Offline chat fixture in a disposable Chrome profile. The shipped
            // app has no loopback exception.
            if domain == "127.0.0.1", u.path == "/recall-fixture-chat.html" { return "message" }
        #endif
        if Entry.chatSite(u) {
            return "message"
        }
        if matches(["mail.google.com", "outlook.office.com", "outlook.live.com", "outlook.office365.com", "mail.proton.me", "mail.yahoo.com"]) {
            return "mail"
        }
        return "page"
    }

    // A selected tab is not permission to attach other tab titles, the
    // address bar or the bookmarks bar. Require a matching document frame.
    // `refused`: which check said no, with sizes at most. Never a title or an address.
    static func captureArea(_ item: Entry, app: Foreground, prefs: Preferences, tabID: String?, refused: ((String) -> Void)? = nil) -> CGRect? {
        func no(_ why: String) -> CGRect? { refused?(why); return nil }
        guard app.isFront, Session.available, AXIsProcessTrusted() else { return no("not in front, locked or no Accessibility") }
        guard !item.personal, !Target.isAgent(item), !app.terminal, !app.mail, !app.messaging, !app.agent else { return no("private or an agent") }
        let ax = app.element
        guard let window = node(ax, kAXFocusedWindowAttribute) else { return no("no focused window") }
        guard let field = node(ax, kAXFocusedUIElementAttribute) else { return no("no focused element") }
        guard !secure(field) else { return no("a protected field") }
        let raw = string(window, kAXTitleAttribute)
        guard app.activityTitle(raw) == item.title else { return no("another window title") }
        let bounds = frame(window)
        var area = bounds
        if app.browser {
            guard !item.url.isEmpty else { return no("no address") }
            guard let web = document(window, focus: field, url: item.url) else {
                return no(webArea(window, focus: field) == nil ? "no web page in the window" : "another address")
            }
            guard let owner = node(web, kAXWindowAttribute), CFEqual(owner, window) else { return no("a page of another window") }
            var page = frame(web)
            // Some browsers expose a document taller than its scroll view.
            var ancestor = node(web, kAXParentAttribute)
            for _ in 0..<12 {
                guard let parent = ancestor, !CFEqual(parent, window) else { break }
                if string(parent, kAXRoleAttribute) == "AXScrollArea" { page = page.intersection(frame(parent)) }
                ancestor = node(parent, kAXParentAttribute)
            }
            let full = app.chrome && value(window, "AXFullScreen") as? Bool == true
            guard let part = pageArea(page, in: bounds, fullScreen: full) else {
                return no("page \(sizes(page)) in window \(sizes(bounds)), full screen \(full)")
            }
            area = part
            let tree = LivePage(window: window, pid: app.pid, seconds: 0.15) { allowsFrame($0, in: item.url, prefs) }
            switch PageText.showsForeign(tree, root: web, viewport: area, cursor: field) {
            case false?: break
            case true?: return no("an excluded page inside the page")
            case nil: return no("pages inside the page not checked in time")
            }
            if app.chrome {
                guard ChromeTab.matches(ChromeTab.page(app), url: item.url, tabID: tabID) else { return no("another tab") }
            }
        }
        guard app.isFront, Session.available else { return no("left") }
        guard area.width >= 80, area.height >= 80 else { return no("too small, \(sizes(area))") }
        return area
    }
    private static func sizes(_ r: CGRect) -> String {
        r.isNull ? "none" : [r.minX, r.minY, r.width, r.height].map { String(Int($0.rounded())) }.joined(separator: " ")
    }
    // The page's part of its window. One that reaches the window's top edge would bring the tab strip, the address and the
    // bookmarks along. In full screen Chrome has those in windows of their own, above this one, and the page fills it.
    static func pageArea(_ page: CGRect, in window: CGRect, fullScreen: Bool) -> CGRect? {
        let area = page.intersection(window)
        guard !area.isNull, area.minY > window.minY || fullScreen && page.minY >= window.minY else { return nil }
        return area
    }

    static func sample(app: Foreground, prefs: Preferences, at point: CGPoint?, type: Attention, previous: Int? = nil) -> Target? {
        guard !prefs.paused, !Session.locked, app.canObserve(prefs), app.isFront, AXIsProcessTrusted() else {
            return nil
        }
        if app.chrome {
            return ChromeTab.sample(app) { url, id in
                capture(app: app, prefs: prefs, at: point, type: type, previous: previous, page: url, tabID: id)
            }
        }
        return capture(app: app, prefs: prefs, at: point, type: type, previous: previous)
    }

    private static func capture(app: Foreground, prefs: Preferences, at point: CGPoint?, type: Attention, previous: Int?,
                                page: String? = nil, tabID: String? = nil) -> Target? {
        let ax = app.element
        guard let window = node(ax, kAXFocusedWindowAttribute), string(window, kAXRoleAttribute) == "AXWindow" else { return nil }
        let rawTitle = string(window, kAXTitleAttribute)
        let title = app.activityTitle(rawTitle)
        // A password box is never read, but the visit around it is kept.
        let focused = node(ax, kAXFocusedUIElementAttribute)
        let input = belongs(focused, to: window) && !secure(focused) ? focused : nil
        var link = "", web: AXUIElement?, viewport: MessageViewport?, foreign = false
        var kind = app.messaging ? "message" : app.mail ? "mail" : "focus"
        if app.browser {
            // Chromium answers over Apple Events. Safari, Arc, Firefox and others expose the page address to Accessibility.
            let url = page ?? string(webArea(window, focus: input), "AXURL")
            // A custom browser without a readable URL cannot be checked against domain exclusions.
            if url.isEmpty && AppRecognition.browser(app.bundle) { return nil }
            if !url.isEmpty {
                guard let category = browserKind(url, prefs) else { return nil }
                link = url; kind = category
            }
        }
        // Never relabel a private message as a click, selection or visual clip.
        if kind == "message" && type != .glance { return nil }
        let now = Date().ms
        var item = Entry(
            at: now, kind: kind, app: app.name, title: title, url: link,
            source: "screen")
        var box = frame(window)
        if type == .selection {
            guard let input, !app.terminal,
                !app.browser || inDocument(input, window: window, focus: input, url: link) else { return nil }
            let selected = String(string(input, kAXSelectedTextAttribute).prefix(1200))
            guard !selected.isEmpty else { return nil }
            item.text = selected; item.kind = "selection"
            box = frame(input)
        } else if let point {
            guard let hit = element(at: point, in: app),
                app.browser ? inDocument(hit, window: window, focus: input, url: link) : belongs(hit, to: window),
                !secure(hit) else { return nil }
            var ancestor: AXUIElement? = hit, label = "", role = "", ident = ""
            box = frame(hit)
            let hitBox = box
            for _ in 0..<6 {
                guard let e = ancestor else { break }
                let kind = string(e, kAXRoleAttribute)
                if ["AXWindow", "AXWebArea", "AXToolbar", "AXTabGroup", "AXApplication"].contains(kind) { break }
                if ["AXTextField", "AXTextArea", "AXComboBox"].contains(kind) && !app.terminal { return nil }
                if secure(e) { return nil }
                let name = string(e, kAXTitleAttribute)
                let description = string(e, kAXDescriptionAttribute)
                let isAction = [
                    "AXButton", "AXCheckBox", "AXRadioButton", "AXLink", "AXMenuItem", "AXPopUpButton", "AXDisclosureTriangle", "AXSwitch",
                    "AXTab",
                ].contains(kind)
                var value = isAction || prefs.snippets ? (name.isEmpty ? description : name) : ""
                if kind == "AXStaticText" && value.isEmpty && prefs.snippets && !app.terminal { value = string(e, kAXValueAttribute) }
                if !value.isEmpty && (label.isEmpty || isAction) {
                    label = String(value.prefix(135))
                    role = string(e, kAXRoleDescriptionAttribute)
                    ident = String(string(e, "AXDOMIdentifier").prefix(60))
                    box = frame(e)
                }
                if isAction { break }
                ancestor = node(e, kAXParentAttribute)
            }
            if label.isEmpty, type == .hover, !app.terminal {
                label = string(hit, kAXRoleDescriptionAttribute)
                guard hitBox.width > 3, hitBox.height > 3, hitBox.width < 1000, hitBox.height < 700 else { return nil }
            }
            if label.isEmpty, type == .clip { label = title; box = hitBox }
            guard !label.isEmpty else { return nil }
            item.kind = "click"
            item.text = [label, role, ident.isEmpty ? "" : "#" + ident].filter { !$0.isEmpty }.joined(separator: " · ")
        } else if type == .glance, prefs.visible_text, !app.terminal, item.windowKey != previous {
            if app.browser {
                web = document(window, focus: input, url: link)
            }
            if kind == "message" {
                if let root = web ?? (!app.browser ? window : nil), !secure(focused) {
                    // No rows: this read failed (no open chat, or it changed under the walk). Nil: no read was due.
                    viewport = messages(root, window: window, app: app, tab: tabID) ?? MessageViewport(identity: 0, rows: [], partial: true)
                }
            } else if let root = web ?? (!app.browser ? window : nil) {
                (item.text, foreign) = visibleText(root, viewport: box, app: app, window: window, prefs: prefs, url: link)
            }
            if kind == "message" && item.text.isEmpty && title.isEmpty { item.title = app.name }
        }
        guard app.isFront, !Session.locked,
            let activeWindow = node(ax, kAXFocusedWindowAttribute), CFEqual(activeWindow, window),
            title == app.activityTitle(string(window, kAXTitleAttribute))
        else { return nil }
        guard app.isFront, !item.title.isEmpty || !item.text.isEmpty || !item.url.isEmpty else { return nil }
        return Target(entry: item, rect: box, pid: app.pid, start: now, end: now, type: type, tabID: tabID, viewport: viewport, foreign: foreign)
    }
}
extension Entry {
    var windowKey: Int { (app + "|" + title + "|" + url).hashValue }
}
