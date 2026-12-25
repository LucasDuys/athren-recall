import AppKit
import Carbon

// Observe a separately running, signed app. No in-process watcher, model, database or editor.
// The oracle reads the real Chrome tab, terminal, screen, screenshots and loopback request counter.
extension TerminalLive {
    enum Trial: String, CaseIterable {
        case router, passive, glance, flow, unrelated, escape, tab, receive, edit, copy, retry, retract, undo
        case retryEdit = "retry-edit", receiveRetry = "receive-retry"
        var draft: String {
            switch self {
            case .unrelated: "write unit tests for an integer sum in rust"
            case .router, .passive: "make that sidebar move like that animatoin i just saw"
            default: sentence
            }
        }
        // Passive only shows the suggestion: nothing goes in without Tab Tab.
        var inserts: Bool { self != .unrelated && self != .escape && self != .retract && self != .passive }
        var handoff: Bool { self == .receive || self == .receiveRetry }
        var retries: Bool { self == .retry || self == .retryEdit || self == .receiveRetry }
        var interrupts: Bool { self == .edit || self == .copy || retries }
        var incomplete: Bool { self == .edit || self == .copy || self == .retryEdit }
    }

    struct Observation: Codable {
        let trial: String, terminal: String, client: String
        var passed = false
        var cueMs: Int?, actionMs: Int?, textMs: Int?, imagesMs: Int?
        var singleMs: Int?, firstChipMs: Int?, interruptedMs: Int?, changeMs: Int?, retractedMs: Int?, retryMs: Int?, undoMs: Int?, restoredMs: Int?
        var clipboardChanged = false
        var readableMs: Int?, readyMs: Int?
        var duringTyping = false
        var links = 0, chips = 0, blocks = 0
        // `original` means something only once `compared`: a trial that stops early never read the final draft.
        var quiet = true, original = false, compared = false, focus = true, leakedPath = false
        var images = [String]()
        var requests: Int?
        var receiverRequests = 0
        var clientTempPaths = 0
        var received = [String]()
        var error: String?
    }

    static func replay(_ arguments: [String]) async throws {
        guard let recall = app("nl.athren.recall"), recall.bundleURL?.path == "/Applications/Athren Recall.app" else {
            throw Failure("Start the signed guest app before running replay.")
        }
        try check(CGPreflightScreenCaptureAccess(), "The guest probe needs screen access.")
        let trials = arguments.compactMap(Trial.init(rawValue:))
        let terminals = arguments.filter { bundles[$0] != nil }, clients = arguments.filter { ["claude", "codex"].contains($0) }
        try check(!trials.isEmpty && !terminals.isEmpty && !clients.isEmpty && arguments.count == trials.count + terminals.count + clients.count,
                  "Use replay <trial> <terminal> <client>.")
        if trials.contains(where: \.handoff) {
            try check(trials.count == 1 && clients.count == 1 && terminals.count == 1, "Use a dedicated loopback receipt trial")
        }
        try shell("\(guest) setup")
        defer { _ = try? shell("\(guest) stop") }
        var failures = 0
        for terminal in terminals { for client in clients { for trial in trials {
            var result = Observation(trial: trial.rawValue, terminal: terminal, client: client)
            print("REPLAY \(trial.rawValue) \(terminal) \(client)")
            let before = try requests()
            try check(before == 0, "Unexpected prior provider traffic")
            do {
                try check(!recall.isTerminated && !Session.locked, "Recall exited or desktop locked.")
                try check(try shell("\(guest) ready").hasPrefix("ready"), "No local provider")
                try await observe(trial, terminal, client, recall.processIdentifier, &result)
                result.requests = try requests() - before - result.receiverRequests
                try check(result.requests == 0 && !recall.isTerminated, "Submitted or app exited")
                try check(result.focus && result.original && !result.leakedPath, "Lost focus, changed the draft or leaked a path")
                if trial.inserts {
                    try check(result.blocks == 1 && result.links == 2, "Expected one block with the two current pages")
                    try check(result.chips == (trial.incomplete ? 1 : 2) && result.images.sorted() == ["ops", "post"],
                              "Unexpected attachment count or source content")
                } else {
                    try check(result.blocks == 0 && result.chips == 0 && result.images.isEmpty, "Unexpected paste")
                    if trial == .unrelated { try check(result.quiet, "Irrelevant cue") }
                    if trial == .passive { try check(result.readyMs != nil, "No suggestion") }
                }
                result.passed = true
            } catch {
                failures += 1
                result.error = error.localizedDescription
                result.requests = (try? requests()).map { $0 - before - result.receiverRequests }
                _ = try? shell("screencapture -x /tmp/replay-\(trial.rawValue)-\(terminal)-\(client).png")
            }
            print("RESULT " + String(decoding: try JSONEncoder().encode(result), as: UTF8.self))
            try await close(terminal)
            try check(result.requests == 0, "Unexpected or unmeasured provider traffic. Stopping.")
        } } }
        try check(failures == 0, "\(failures) package trials failed")
    }

    // Doug's island names its window by phase: rest, cue, working or ready (App/Panels.swift).
    static func panel(_ pid: pid_t, ready: Bool = false) -> Bool {
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { w in
            guard w[kCGWindowOwnerPID as String] as? pid_t == pid, let name = w[kCGWindowName as String] as? String,
                  name.hasPrefix("Athren Recall ") else { return false }
            return ready ? name == "Athren Recall ready" : name != "Athren Recall rest"
        }
    }

    // Recognition of the *test observer's* screenshot can last longer than
    // the whole cue. Keep measuring the signed app's window during that work.
    // Only the foreground loop may act, after its independent draft check.
    private static func watchCue(_ recall: pid_t, since start: UInt64) async -> (Int?, Int?) {
        var cue: Int?
        while !Task.isCancelled {
            if panel(recall) {
                let elapsed = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                if cue == nil { cue = elapsed }
                if panel(recall, ready: true) { return (cue, elapsed) }
            }
            do { try await wait(16) } catch { break }
        }
        return (cue, nil)
    }

    // Act only on the visible Recall window, never on a matching word in
    // the terminal. Require the actual accessible receipt action.
    static func receiptButton(_ name: String, _ pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var queue = AX.value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        var seen = 0
        while let node = queue.popLast(), seen < 250 {
            seen += 1
            if AX.string(node, kAXRoleAttribute) == "AXButton",
               [kAXTitleAttribute, kAXDescriptionAttribute].contains(where: { AX.string(node, $0) == name }),
               AX.frame(node).width > 0, panel(pid) {
                return node
            }
            queue += AX.value(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        return nil
    }

    static func pressReceipt(_ name: String, _ pid: pid_t) -> Bool {
        guard let button = receiptButton(name, pid) else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    // A screen-only pane: one Vision pass at 1x can take Claude Code's chevron or block cursor for a
    // letter (VM 17 Dec: "❯ y use that…", "…in rustl" on frames that show the draft as typed).
    // Before deciding the draft is not the one expected, read it at the client's other scales.
    static func read(_ pid: pid_t, _ client: String, as expected: String) async -> String {
        let first = line(pid) ?? ""
        guard first != expected, ScreenText.needed(focused(pid)) else { return first }
        for scale in ScreenText.Scale.receipt(client == "claude" ? "Claude Code" : "Codex CLI") where scale != .native {
            if await ScreenText.refresh(pid, at: scale), line(pid) == expected { return expected }
        }
        return first
    }

    static func photos() -> Set<URL> {
        Set(((try? FileManager.default.contentsOfDirectory(at: Shots.installedFolder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "jpg" })
    }

    static func labels(_ shots: Set<URL>, proof: VisualProof) -> [String] {
        shots.sorted { $0.lastPathComponent < $1.lastPathComponent }.map { url in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width >= 600, image.height >= 400 else { return "invalid" }
            // The fixture uses a 510 pt window. Reject the full browser frame
            // even if the body contains the expected visual identifier.
            guard image.height <= 470 else { return "browser chrome" }
            let tag = proof.label(image)
            let seen = ScreenText.recognise(image, size: CGSize(width: image.width, height: image.height))
                .map(\.text).joined(separator: " ").lowercased()
            if tag == "post", seen.contains("alpine marigold") && !seen.contains("review changes") { return tag }
            if tag == "ops", seen.contains("review changes") && !seen.contains("alpine marigold") { return tag }
            return "other"
        }
    }

    static func observe(_ trial: Trial, _ terminal: String, _ client: String, _ recall: pid_t, _ result: inout Observation) async throws {
        let pid = try await open(terminal, client, "tandem-dashboard", named: true)
        let proof = VisualProof(), browser = try Browser(proof: proof)
        defer { browser.stop() }
        let prior = photos()
        let dwell = trial == .router || trial == .passive ? [1200, 4000, 2500] : [1000, 1000, 1000]
        try await browser.glance(dwell, verify: true, keyboard: trial != .passive)
        try await activate(pid)
        try await wait(410)
        try check(!panel(recall), "Stale pop-up before typing")
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(trial == .flow ? trial.draft : "fixture pasteboard", forType: .string)
        var saved = board.string(forType: .string)
        var expected = trial.draft
        if trial == .flow { post(kVK_ANSI_V, .maskCommand, to: pid, hid: true) }
        else {
            var cue = false
            try await type(trial.draft, to: pid, hid: true, interval: 38) { position in
                if !cue && position % 3 == 0 && position < trial.draft.utf16.count { cue = panel(recall) }
            }
            result.duringTyping = cue
            if cue { result.cueMs = 0; result.quiet = false }
        }
        let started = DispatchTime.now().uptimeNanoseconds
        func ms() -> Int { Int((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000) }
        var text = "", next = 0
        // Every insert waits for Tab Tab on the offer; Escape drops it.
        let presses = trial == .escape || trial.inserts
        let rapidRead = trial.interrupts && !ScreenText.needed(focused(pid))
        let delay = Int(ProcessInfo.processInfo.environment["RECALL_TEST_INTERRUPT_MS"] ?? "0") ?? -1
        try check((0...125).contains(delay), "Invalid fixture timing")
        var deadline = trial.inserts ? 12_000 : 5_000
        while ms() < deadline {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { result.focus = false; break }
            // Some editors acknowledge the first image in under 40 ms.
            // After measuring the cue, sample just the actual prompt until
            // our edit/copy lands. Never infer a chip from clipboard state.
            let intercepting = rapidRead && result.readyMs != nil && result.interruptedMs == nil
            let visible = !intercepting && panel(recall)
            if trial == .retract, let changed = result.changeMs, !visible, result.retractedMs == nil { result.retractedMs = ms() - changed }
            if visible && result.cueMs == nil { result.cueMs = ms(); result.quiet = false }
            let ready = visible && panel(recall, ready: true)
            if ready && result.readyMs == nil { result.readyMs = ms() }
            // OCR can take longer than the entire Tab window. Once the draft
            // has been read exactly, watch the real control until the press.
            // The final text, chips and key callback are still independent checks.
            let awaitingKey = (presses && result.actionMs == nil || trial == .retract) && text == trial.draft
            // An extra 350 ms between OCR reads can put our copy after the second paste.
            let awaitingFirstChip = trial.interrupts && result.actionMs != nil && result.interruptedMs == nil
            if (intercepting || awaitingFirstChip || ms() >= next) && !awaitingKey {
                if !intercepting && ScreenText.needed(focused(pid)) {
                    if result.readyMs == nil {
                        let probe = Task { await watchCue(recall, since: started) }
                        await ScreenText.refresh(pid)
                        probe.cancel()
                        let (cue, action) = await probe.value
                        if let cue, result.cueMs == nil { result.cueMs = cue; result.quiet = false }
                        if let action { result.readyMs = action }
                    } else { await ScreenText.refresh(pid) }
                }
                text = result.actionMs == nil && result.changeMs == nil ? await read(pid, client, as: trial.draft) : line(pid) ?? ""
                if result.readableMs == nil && text.hasPrefix(trial.draft) { result.readableMs = ms() }
                if flat(text).contains(flat(Draft.marker)) && result.textMs == nil { result.textMs = ms() }
                if flat(text).contains("[Image#2]") { result.imagesMs = ms(); break }
                if trial.interrupts, result.interruptedMs == nil, flat(text).contains("[Image#1]") {
                    try check(text.hasPrefix(trial.draft) && result.textMs != nil, "First attachment was not visible in this draft")
                    result.firstChipMs = ms()
                    if delay > 0 {
                        try await wait(delay)
                        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { result.focus = false; break }
                        guard let check = line(pid), check.hasPrefix(trial.draft), flat(check).hasSuffix("[Image#1]") else {
                            if flat(line(pid) ?? "").contains("[Image#2]") { result.imagesMs = ms() }
                            break
                        }
                    }
                    if trial == .edit {
                        result.interruptedMs = ms()
                        try await type("x", to: pid, hid: true)
                    } else {
                        saved = "copied during attachment"
                        board.clearContents()
                        try check(board.setString(saved!, forType: .string), "Fixture copy failed")
                        result.interruptedMs = ms()
                    }
                }
                if let interrupted = result.interruptedMs, ms() > interrupted + 1900 {
                    result.clipboardChanged = board.string(forType: .string) != saved
                    if !trial.retries { break }
                    if result.retryMs == nil {
                        try check(flat(text).hasSuffix("[Image#1]") && text.hasPrefix(trial.draft)
                                  && !result.clipboardChanged, "First image or clipboard changed before retry")
                        // Screen-only editors can still be verifying chip one.
                        // Wait for the actual control. Check every intervening
                        // draft and the copied value, and attempt one press only.
                        if let button = receiptButton("Retry", recall) {
                            if trial == .retryEdit {
                                // Change the real draft after the offer, just before pressing Retry.
                                // The final independently read chip must keep this edit beside it.
                                result.changeMs = ms()
                                try await type("x", to: pid, hid: true)
                            }
                            guard ms() <= interrupted + 3150, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                                  board.string(forType: .string) == saved,
                                  AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else { break }
                            result.retryMs = ms()
                            if trial == .retryEdit { deadline = max(deadline, ms() + 4000) }
                        } else if ms() >= interrupted + 3150 { break }
                    }
                }
                next = ms() + (terminal == "cmux" ? 350 : 40)
            }
            if presses, let full = result.readyMs, result.actionMs == nil, text == trial.draft, ms() > full + 75 {
                try check(NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                          && panel(recall, ready: true), "The offer disappeared before the key press")
                try check(result.textMs == nil, "Automatic insertion beat the action")
                if trial == .tab && result.singleMs == nil {
                    result.singleMs = ms()
                    post(kVK_Tab, to: pid, hid: true)
                    if client == "codex" {
                        // Codex sends an idle draft on Tab, so Recall keeps a lone Tab from it:
                        // nothing sent, nothing inserted, the draft and the offer unchanged.
                        try await wait(Int(GhostRules.double) + 500)
                        await look(pid)
                        try check(try requests() == 0, "A single Tab sent the draft")
                        try check(await read(pid, client, as: trial.draft) == trial.draft, "A single Tab changed the draft or inserted")
                        try check(panel(recall, ready: true), "A single Tab dropped the offer")
                        continue
                    }
                    // Elsewhere a single Tab is the app's: Recall sends it on after 300 ms, inserts nothing and steps back.
                    var back = false
                    for _ in 0..<60 where !back { try await wait(20); back = !panel(recall, ready: true) }
                    try check(back, "A single Tab kept the offer")
                    try await wait(500)
                    await look(pid)
                    try check(!flat(line(pid) ?? "").contains(flat(Draft.marker)), "A single Tab inserted")
                    // Change the draft and restore it, so Recall matches it again for Tab Tab.
                    try await type("x", to: pid, hid: true)
                    try await wait(600)
                    post(kVK_Delete, to: pid, hid: true)
                    try await wait(700)
                    result.readyMs = nil; text = ""
                    deadline = max(deadline, ms() + 8000)
                    continue
                }
                result.actionMs = ms()
                if trial == .escape {
                    post(kVK_Escape, to: pid, hid: true)
                } else {
                    post(kVK_Tab, to: pid, hid: true)
                    try await wait(90)
                    post(kVK_Tab, to: pid, hid: true)
                }
            }
            if trial == .retract, result.changeMs == nil, ready, text == trial.draft {
                let refusal = " without attaching anything"
                try check(ms() < deadline && panel(recall, ready: true), "The offer disappeared before the edit")
                var firstKey: Int?, disappeared: Int?
                try await type(refusal, to: pid, hid: true, interval: 35) { index in
                    if index == 1 { firstKey = ms() }
                    if let firstKey, disappeared == nil, !panel(recall) {
                        disappeared = ms() - firstKey
                    }
                }
                result.changeMs = firstKey
                result.retractedMs = disappeared
                expected += refusal
                // Give an edit made near the deadline its own observation interval.
                // Keep the original deadline for the cue and check the final text independently.
                deadline = max(deadline, ms() + 1_000)
            }
            try await wait(intercepting ? 4 : 20)
        }
        try await wait(AutoSend.seconds * 1000 + 420)
        await look(pid)
        text = trial.inserts ? line(pid) ?? "" : await read(pid, client, as: expected)
        if trial.inserts, ScreenText.needed(focused(pid)) {
            // Screen-only hosts have no AX draft. Require one complete reading,
            // never splice individual URLs or chips from different readings.
            func complete(_ value: String) -> Bool {
                let observed = flat(value)
                if trial.handoff {
                    return value.utf16.starts(with: expected.utf16) && observed == flat(receiverText(browser) + "[Image #1][Image #2]")
                }
                return value.hasPrefix(expected) && observed.contains(flat(Draft.marker))
                    && browser.pages.dropFirst().allSatisfy { observed.contains($0) }
                    && observed.contains(trial.incomplete ? "[Image#1]" : "[Image#2]")
            }
            for scale in ScreenText.Scale.allCases.dropFirst() where !complete(text) {
                if await ScreenText.refresh(pid, at: scale), let read = line(pid), complete(read) { text = read }
            }
            if complete(text), !trial.incomplete, result.imagesMs == nil { result.imagesMs = ms() }
        }
        let normal = flat(text)
        result.focus = result.focus && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        let edited = trial == .edit || trial == .retryEdit
        result.compared = true
        result.original = trial.inserts ? text.hasPrefix(expected) && (!edited || normal.hasSuffix("[Image#1]x")) : text == expected
        result.blocks = normal.components(separatedBy: flat(Draft.marker)).count - 1
        result.chips = normal.components(separatedBy: "[Image#").count - 1
        result.links = browser.pages.dropFirst().filter { normal.components(separatedBy: $0).count == 2 }.count
        result.images = labels(photos().subtracting(prior), proof: proof)
        result.requests = try requests()
        result.leakedPath = normal.contains("/Users/admin/") || normal.contains(".jpg")
        try check(!presses || result.actionMs != nil, "No actionable cue")
        result.clipboardChanged = board.string(forType: .string) != saved
        try check(!result.clipboardChanged, "Pasteboard was not restored")
        if trial == .retract {
            try check(result.retractedMs != nil && !panel(recall), "The offer did not retract")
        }
        if trial.inserts {
            if trial.retries {
                try check(result.retryMs != nil, result.chips > 1 ? "Second image appeared without Retry" : "Missing Retry control")
            }
            if trial.incomplete {
                try check(result.interruptedMs != nil && normal.contains("[Image#1]") && !normal.contains("[Image#2]"),
                          "Attachment interruption was missed")
            } else {
                try check(normal.contains("[Image#1]") && normal.contains("[Image#2]"), "Image labels missing")
            }
            try check(normal.components(separatedBy: "http").count == 3 && !normal.contains("start.html"), "Extra or missing URL")
        }
        if trial == .undo {
            try check(result.original && result.focus && result.blocks == 1 && result.links == 2 && result.chips == 2
                      && !result.leakedPath && result.images.sorted() == ["ops", "post"], "Draft not ready for undo")
            try check(try requests() == 0 && pressReceipt("Undo", recall), "Missing Undo control")
            result.undoMs = ms()
            for _ in 0..<90 {
                try await wait(60)
                try check(NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, "Lost focus during undo")
                if line(pid)?.utf16.elementsEqual(expected.utf16) == true {
                    result.restoredMs = ms()
                    break
                }
            }
            try await wait(2100)
            result.original = result.restoredMs != nil && line(pid)?.utf16.elementsEqual(expected.utf16) == true
            result.focus = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            try check(result.original && result.focus && board.string(forType: .string) == saved, "Undo did not stick")
        }
        if trial.handoff {
            try check(result.original && result.focus && result.blocks == 1 && result.links == 2 && result.chips == 2
                      && !result.leakedPath && result.images.sorted() == ["ops", "post"], "Draft not ready for receiver")
            if trial == .receiveRetry {
                guard let first = result.firstChipMs, let interrupted = result.interruptedMs, let pressed = result.retryMs,
                      let both = result.imagesMs, first <= interrupted, interrupted < pressed, pressed < both
                else { throw Failure("No confirmed recovery before handoff") }
            }
            try await receive(pid, client, text, browser, proof, &result)
        }
    }

    // The test knows the requested roles independently of the observed links.
    // A swapped prompt and swapped images must not validate one another.
    static func receiverText(_ browser: Browser) -> String {
        sentence + "      " + Draft.header
            + "   1. X · Animation for the activity timeline · \(browser.pages[1]) (image 1)"
            + "   2. Tandem Ops · Sidebar · \(browser.pages[2]) (image 2)"
    }

    // Test driver only, never linked into Recall. A separate, explicitly named
    // synthetic run ends by delivering the already-verified draft to loopback.
    // Auto-submit must still be zero throughout the full observation window.
    static func receive(_ pid: pid_t, _ client: String, _ text: String, _ browser: Browser, _ proof: VisualProof,
                        _ result: inout Observation) async throws {
        let root = URL(fileURLWithPath: "/Users/admin/term", isDirectory: true)
        let armed = root.appendingPathComponent("armed.json"), receipt = root.appendingPathComponent("receipt.json")
        let files = [0, 1].map { root.appendingPathComponent("received-\($0)") }
        defer { for url in files + [armed, receipt] { try? FileManager.default.removeItem(at: url) } }
        let literal = receiverText(browser)
        if flat(text) != flat(literal + "[Image #1][Image #2]") { FileHandle.standardError.write(Data(("observed draft: " + flat(text) + "\n").utf8)) }
        try check(flat(text) == flat(literal + "[Image #1][Image #2]"), "Unverified draft before handoff")
        let arm: [String: Any] = ["client": client, "urls": Array(browser.pages.dropFirst()),
                                  "marker": Draft.marker, "draft": sentence, "literal": literal]
        try JSONSerialization.data(withJSONObject: arm).write(to: armed, options: .atomic)
        try check(try shell("\(guest) isolated \(client)").hasPrefix("isolated"), "No isolated loopback client")
        try check(try requests() == 0, "Unexpected request before test handoff")
        let screen = ScreenText.needed(focused(pid))
        func unchanged() -> Bool {
            guard let shown = line(pid) else { return false }
            if shown.utf16.elementsEqual(text.utf16) { return true }
            // A second OCR pass can split a URL at a different column. Require
            // the exact original sentence, both URLs and all generated glyphs.
            // The receiver checks the actual CLI payload independently.
            return screen && shown.utf16.starts(with: sentence.utf16) && shown.dropFirst(sentence.count).first?.isWhitespace == true
                && shown.last?.isWhitespace == false && flat(shown).utf16.elementsEqual(flat(text).utf16)
        }
        if screen {
            var fresh = false
            for scale in ScreenText.Scale.allCases {
                if await ScreenText.refresh(pid, at: scale), unchanged() { fresh = true; break }
            }
            try check(fresh, "No fresh receipt before handoff")
        }
        try check(NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && !Session.locked && unchanged()
                  && AX.agentClient(in: tail(pid)) == (client == "claude" ? "Claude Code" : "Codex CLI"), "CLI changed before handoff")
        post(kVK_Return, to: pid, hid: true)
        for _ in 0..<90 where !FileManager.default.fileExists(atPath: receipt.path) { try await wait(100) }
        try await wait(600)
        result.receiverRequests = try requests()
        try check(result.receiverRequests > 0, "No loopback handoff")
        guard let data = try? Data(contentsOf: receipt),
              let value = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              value["count"] as? Int == 2, let temps = value["temps"] as? Int else { throw Failure("Wrong receiver payload") }
        result.clientTempPaths = temps
        let images = files.compactMap { url -> CGImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        result.received = images.map(proof.label)
        try check(proof.ordered(images, roles: ["post","ops"]), "Received images did not match their source roles")
        try check(value["input"] as? Bool == true && value["paths"] as? Int == 0, "Unexpected receiver text or source path")
    }
}
