import AppKit
import Carbon
import CryptoKit
import ScreenCaptureKit
import Vision
import os

// Some terminals (cmux, Warp, other GPU-drawn ones) give Accessibility no text. Read their prompt
// from the window image instead: only the bottom of the focused pane, recognised on this Mac, read after a keystroke settles,
// a paste or an insert, never continuously. The text stays in memory for the decision only.
enum ScreenText {
    typealias Line = Recognition.Line
    struct Read: @unchecked Sendable {  // AXUIElement: an immutable reference, read on any thread
        let pid: pid_t
        let window: CGWindowID
        let frame: CGRect
        let pane: CGRect
        // cmux keeps every tab's terminal at the same pane rectangle in one window, each with its own element (VM 19 Dec).
        let field: AXUIElement
        let at: TimeInterval
        let tail: String
        let pixels: SHA256.Digest?
        let scale: Scale

        func sameSurface(pid: pid_t, window: CGWindowID, frame: CGRect, pane: CGRect, field: AXUIElement, at now: TimeInterval,
                         scale: Scale, verifyingDelivery: Bool) -> Bool {
            self.pid == pid && self.window == window && self.frame == frame && self.pane == pane && CFEqual(self.field, field)
                && (0...(verifyingDelivery ? 30 : freshFor)).contains(now - at)
                && !tail.isEmpty && pixels != nil && self.scale == scale
        }
        func reusable(pid: pid_t, window: CGWindowID, frame: CGRect, pane: CGRect, field: AXUIElement, at now: TimeInterval,
                      pixels: SHA256.Digest?, scale: Scale, verifyingDelivery: Bool = false) -> Bool {
            sameSurface(pid: pid, window: window, frame: frame, pane: pane, field: field, at: now,
                        scale: scale, verifyingDelivery: verifyingDelivery) && self.pixels == pixels
        }
        // Store this read, unless a concurrent read already stored a later frame: a slower read must not replace it.
        // That later frame of the same field answers this read too (cmux + Codex: an insert's check ran OCR on a
        // caret-blink frame while the draft probe reused the unchanged frame 142 ms later and landed first, VM 18 Dec).
        // Never across a forget(). `fresh`: the caller now holds a fresh, non-empty read of its field.
        func publish(over stored: Read?, epoch: UInt64, generation: UInt64, now: TimeInterval) -> (store: Bool, fresh: Bool) {
            guard generation == epoch else { return (false, false) }
            guard let stored, stored.at > at else { return (true, !tail.isEmpty) }
            return (false, stored.sameSurface(pid: pid, window: window, frame: frame, pane: pane, field: field, at: now,
                                              scale: scale, verifyingDelivery: false))
        }
    }
    static let height: CGFloat = 340
    static let freshFor: TimeInterval = 2
    private static let lock = NSLock()
    nonisolated(unsafe) private static var last: Read?
    nonisolated(unsafe) private static var times = [Double]()
    #if RECALL_DESKTOP_TEST
        // The VM ladder records real recognised lines as unit-test fixtures.
        nonisolated(unsafe) static var debug: ([Line], [Mark]) = ([], [])
        nonisolated(unsafe) static var debugImage: CGImage?
    #endif

    // Terminals whose own text can't be trusted for the prompt line: iTerm2 drops the spaces Claude Code
    // never writes after a paste. Ghostty and Terminal keep their own text (build 44 read Ghostty's prompt
    // line as collapsed on a real Mac and stopped watching it). cmux and Warp show no text at all.
    static let collapsing: Set<String> = ["com.googlecode.iterm2"]

    // A terminal field that exposes no usable text of its own.
    static func needed(_ input: AXUIElement?) -> Bool {
        guard let input else { return false }
        return needsImage(input, tail: AX.accessibleTail(input))
    }

    static func needsImage(_ input: AXUIElement?, tail: @autoclosure () -> String?) -> Bool {
        var pid: pid_t = 0
        guard let input, AXUIElementGetPid(input, &pid) == .success, let app = Foreground(NSRunningApplication(processIdentifier: pid)),
            app.terminal
        else { return false }
        guard let text = tail() else { return (AX.value(input, kAXValueAttribute) as? String)?.isEmpty != false }
        return collapsing.contains(app.bundle) && collapsed(text)
    }

    // A prompt of 16 or more characters without one space: the terminal dropped the spaces the CLI
    // never wrote as characters (iTerm2 under Claude Code, VM 14 Dec). Its Accessibility text is unusable.
    static func collapsed(_ tail: String) -> Bool {
        let rows = tail.split(whereSeparator: \.isNewline).suffix(16).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let row = rows.last(where: { $0.hasPrefix("❯ ") || $0.hasPrefix("› ") || $0.hasPrefix("❯\u{a0}") }) else { return false }
        let draft = row.dropFirst(2)
        return draft.count >= 16 && !draft.contains(" ")
    }

    // The last read of this field's window, while it is fresh and the window has not moved.
    static func tail(for input: AXUIElement?) -> String? {
        var pid: pid_t = 0
        guard let input, AXUIElementGetPid(input, &pid) == .success else { return nil }
        let read = lock.withLock { last }
        guard let read, read.pid == pid, ProcessInfo.processInfo.systemUptime - read.at <= freshFor,
            CFEqual(input, read.field), AX.frame(input) == read.pane, let now = frontWindow(pid), now.id == read.window, now.frame == read.frame
        else { return nil }
        return read.tail
    }

    nonisolated(unsafe) private static var generation: UInt64 = 0
    static func forget() {
        lock.withLock {
            generation &+= 1
            last = nil
        }
    }
    // Read times in ms, newest last (counts and timings only, never text).
    static var timings: [Double] { lock.withLock { times } }

    // The front, on-screen, uncovered window of `pid` and the region to read.
    static func frontWindow(_ pid: pid_t) -> (id: CGWindowID, frame: CGRect)? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
            let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        func frame(_ row: [String: Any]) -> CGRect? {
            (row[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
        }
        guard
            let index = rows.firstIndex(where: {
                $0[kCGWindowLayer as String] as? Int == 0 && $0[kCGWindowOwnerPID as String] as? pid_t == pid
                    && (frame($0).map { $0.width >= 200 && $0.height >= 120 } ?? false)
            }),
            let id = rows[index][kCGWindowNumber as String] as? CGWindowID, let box = frame(rows[index])
        else { return nil }
        // Skip when another app's window is drawn over the prompt region. Recall's own pop-ups and
        // system chrome (Dock, menu bar, notifications: layer 20 and up) do not count.
        let region = CGRect(x: box.minX, y: box.maxY - min(height, box.height), width: box.width, height: min(height, box.height))
        let me = ProcessInfo.processInfo.processIdentifier
        let covered = rows[..<index].contains { row in
            guard row[kCGWindowOwnerPID as String] as? pid_t != me, (row[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                (row[kCGWindowLayer as String] as? Int ?? 0) < 20, let f = frame(row)
            else { return false }
            return f.intersects(region)
        }
        return covered ? nil : (id, box)
    }

    // Capture the bottom of the focused terminal pane (not cmux's sidebar), find its rules and
    // shaded bands, and recognise its lines.
    // Narrow cmux prompts can lose different URL characters at 1× and 2.5×.
    // Retry an entire fresh read, never combine fragments across frames.
    enum Scale: Double, CaseIterable, Sendable {
        case native = 1, compact = 0.85, medium = 1.75, large = 2.5

        // A wrapped Claude URL is easier to distinguish at medium scale.
        // For each subsequent check, prefer the scale that read this draft.
        static func receipt(_ client: String, previous: Scale? = nil) -> [Scale] {
            let order: [Scale] = client == "Claude Code" ? [.medium, .large, .native, .compact] : [.native, .large, .compact, .medium]
            guard let previous else { return order }
            return [previous] + order.filter { $0 != previous }
        }
    }

    // The screen-only editor is redrawn between pastes. Save a fingerprint,
    // never the frame, so two identical captures need just one Vision read.
    static func fingerprint(_ image: CGImage) -> SHA256.Digest? {
        guard image.bitsPerPixel == 32, let bytes = image.dataProvider?.data,
              CFDataGetLength(bytes) == image.bytesPerRow * image.height else { return nil }
        var digest = SHA256()
        let geometry = [image.width, image.height, image.bytesPerRow, Int(image.bitmapInfo.rawValue)]
        geometry.withUnsafeBytes { digest.update(bufferPointer: $0) }
        digest.update(data: bytes as Data)
        return digest.finalize()
    }

    // macOS can stop answering a screenshot (cmux after hours, lab 22 Dec). Such a call is left behind, not waited for.
    static func answer<T>(within limit: Duration = .seconds(8), _ work: @escaping () async -> T?) async -> T? {
        await withCheckedContinuation { done in
            let answered = OSAllocatedUnfairLock(initialState: false)
            func finish(_ value: T?) {
                let late = answered.withLock { was in defer { was = true }; return was }
                if !late { done.resume(returning: value) }
            }
            let end = Task { do { try await Task.sleep(for: limit) } catch { return }; finish(nil) }
            Task { finish(await work()); end.cancel() }
        }
    }

    @discardableResult static func refresh(_ pid: pid_t, at scale: Scale = .native, verifyingDelivery: Bool = false) async -> Bool {
        let start = ProcessInfo.processInfo.systemUptime
        var step = start, spent = [String]()
        // Where the time went, and which step gave nothing: only names and milliseconds, never text.
        func passed(_ name: String) {
            let now = ProcessInfo.processInfo.systemUptime
            spent.append("\(name) \(Int((now - step) * 1000))"); step = now
        }
        func none(_ why: String) -> Bool {
            draftLog.notice("screen text: none, \(why, privacy: .public) · \(spent.joined(separator: " "), privacy: .public) ms \(Int((ProcessInfo.processInfo.systemUptime - start) * 1000))")
            return false
        }
        let epoch = lock.withLock { generation }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard !Task.isCancelled, Session.available, !IsSecureEventInputEnabled(), CGPreflightScreenCaptureAccess(),
            let front = frontWindow(pid), let field = AX.node(app, kAXFocusedUIElementAttribute), !AX.secure(field)
        else { forget(); return none("no uncovered window or field in front") }
        let pane = AX.frame(field)
        func current() -> Bool {
            guard !Task.isCancelled, Session.available, !IsSecureEventInputEnabled(), lock.withLock({ generation == epoch }),
                  let active = frontWindow(pid), active.id == front.id, active.frame == front.frame,
                  let focused = AX.node(app, kAXFocusedUIElementAttribute), CFEqual(focused, field),
                  !AX.secure(focused), AX.frame(focused) == pane else { return false }
            return true
        }
        guard pane.width > 40, pane.height > 40 else { forget(); return none("no pane") }
        let content = await answer { try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) }
        passed("windows")
        guard let content else { forget(); return none("macOS gave no window list") }
        guard let window = content.windows.first(where: { $0.windowID == front.id && $0.owningApplication?.processID == pid })
        else { forget(); return none("the window is not in macOS's list") }
        let visible = pane.intersection(window.frame)
        let h = min(height, visible.height)
        let region = CGRect(x: visible.minX - window.frame.minX, y: visible.maxY - h - window.frame.minY, width: visible.width, height: h)
        guard region.width > 40, region.height > 40 else { forget(); return none("no pane in the window") }
        // Capture at one pixel per point. Keep the recognition scale independent
        // of the geometry used for prompt marks and pane identity.
        let format = SCScreenshotConfiguration()
        format.showsCursor = false
        format.ignoreShadows = true
        format.dynamicRange = .sdr
        format.sourceRect = region
        format.width = Int(region.width)
        format.height = Int(region.height)
        let filter = SCContentFilter(desktopIndependentWindow: window)
        func capture() async -> CGImage? {
            guard current() else { return nil }
            let shot = await answer { try? await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: format).sdrImage }
            guard current() else { return nil }
            return shot
        }
        let first = await capture()
        passed("picture")
        guard var image = first else { forget(); return none("no picture, or he moved on") }
        let size = region.size
        let prior = lock.withLock { last }
        var captured = ProcessInfo.processInfo.systemUptime
        var pixels = fingerprint(image)
        // A blinking terminal caret can change Vision's reading of a wrapped
        // URL. Give the previous frame one blink to recur before doing OCR.
        // Compare every pixel of a fresh capture. Never mask the caret area.
        if verifyingDelivery, let prior, prior.sameSurface(pid: pid, window: front.id, frame: front.frame, pane: pane, field: field,
                                                          at: captured, scale: scale, verifyingDelivery: true) {
            for delay in [175, 215, 245] {
                if pixels == prior.pixels { break }
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return false }
                guard let next = await capture() else { return none("no second picture, or he moved on") }
                image = next
                captured = ProcessInfo.processInfo.systemUptime
                pixels = fingerprint(next)
            }
        }
        let tail: String
        if let prior, prior.reusable(pid: pid, window: front.id, frame: front.frame, pane: pane, field: field,
                                     at: captured, pixels: pixels, scale: scale, verifyingDelivery: verifyingDelivery) {
            tail = prior.tail
        } else {
            let (lines, found) = await Task.detached(priority: .userInitiated) { [image] in
                let found = marks(image, size: size)
                let text = withoutCursor(image)
                if let worker = (Judge.scorer as? LocalScorer)?.process {
                    let bytes = Recognition.pixels(text)
                    let lines = bytes.flatMap { worker.recognise($0, .terminal(size: size, factor: scale.rawValue)) }
                    return (lines ?? [], found)
                }
                return (recognise(Recognition.resample(text, factor: scale.rawValue), size: size), found)
            }.value
            tail = lines.isEmpty ? "" : assemble(lines, marks: found)
            #if RECALL_DESKTOP_TEST
                debug = (lines, found); debugImage = image
            #endif
        }
        passed("words")
        guard current() else { return none("he moved on") }
        let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
        let read = Read(pid: pid, window: front.id, frame: front.frame, pane: pane, field: field, at: captured, tail: tail,
                        pixels: pixels, scale: scale)
        let fresh: Bool = lock.withLock {
            let (store, fresh) = read.publish(over: last, epoch: epoch, generation: generation, now: ProcessInfo.processInfo.systemUptime)
            guard store else { return fresh }
            last = read
            times.append(ms)
            if times.count > 200 { times.removeFirst(times.count - 200) }
            return fresh
        }
        guard fresh else { return none(tail.isEmpty ? "no words in the picture" : "overtaken by a later read") }
        draftLog.notice("screen text: \(Int(ms)) ms (\(spent.joined(separator: " "), privacy: .public))")
        return true
    }

    static func recognise(_ image: CGImage, size: CGSize, level: VNRequestTextRecognitionLevel = .accurate) -> [Line] {
        Recognition.recognise(image, size: size, level: level)
    }

    // A full-width rule (Claude Code draws one above and below its prompt) or a shaded band
    // (Codex's composer). Vision reads no text there, so they come from the pixels.
    struct Mark: Codable, Equatable, Sendable {
        var y: CGFloat  // top, points
        var x: CGFloat  // left edge, points
        var height: CGFloat
        var rule: Bool { height <= 3 }
    }
    static func marks(_ image: CGImage, size: CGSize) -> [Mark] {
        let w = image.width, h = image.height
        guard w > 8, h > 8, let space = CGColorSpace(name: CGColorSpace.sRGB),
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return [] }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return [] }
        let px = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        func luma(_ x: Int, _ y: Int) -> Int {
            let i = (y * w + x) * 4
            return (Int(px[i]) * 3 + Int(px[i + 1]) * 6 + Int(px[i + 2])) / 10
        }
        // The terminal background: the most common brightness.
        let step = max(1, w / 300)
        var counts = [Int: Int]()
        for y in stride(from: 0, to: h, by: max(1, h / 120)) { for x in stride(from: 0, to: w, by: step) { counts[luma(x, y) / 6, default: 0] += 1 } }
        let background = (counts.max { $0.value < $1.value }?.key ?? 0) * 6 + 3
        var hits = [(y: Int, x: Int)]()
        for y in 0..<h {
            var differ = 0, total = 0, first = -1
            for x in stride(from: 0, to: w, by: step) {
                total += 1
                if abs(luma(x, y) - background) > 10 { differ += 1; if first < 0 { first = x } }
            }
            if differ * 10 >= total * 7 { hits.append((y, first)) }
        }
        let perPoint = CGFloat(h) / size.height
        var result = [Mark](), group = [(y: Int, x: Int)]()
        for hit in hits + [(y: Int.max, x: 0)] {
            if let tail = group.last, hit.y == tail.y + 1 { group.append(hit); continue }
            if let top = group.first, let bottom = group.last {
                result.append(Mark(y: CGFloat(top.y) / perPoint, x: CGFloat(group.map(\.x).min() ?? 0) / perPoint,
                                   height: CGFloat(bottom.y - top.y + 1) / perPoint))
            }
            group = [hit]
        }
        return result
    }

    // A solid block the size of a character cell: the CLI's own cursor after the draft. Vision reads
    // it as l, 1, I or _ glued to the last word (VM 17 Dec cmux: "…in rustl", "…(image 2)1"), which
    // changes the draft. Paint each such block with the background before recognition.
    static func withoutCursor(_ image: CGImage) -> CGImage {
        let w = image.width, h = image.height
        guard w > 16, h > 16, let space = CGColorSpace(name: CGColorSpace.sRGB),
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return image }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return image }
        let px = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        func luma(_ x: Int, _ y: Int) -> Int {
            let i = (y * w + x) * 4
            return (Int(px[i]) * 3 + Int(px[i + 1]) * 6 + Int(px[i + 2])) / 10
        }
        var counts = [Int: Int]()
        for y in stride(from: 0, to: h, by: 2) { for x in stride(from: 0, to: w, by: 2) { counts[luma(x, y) / 6, default: 0] += 1 } }
        let background = (counts.max { $0.value < $1.value }?.key ?? 0) * 6 + 3
        func ink(_ x: Int, _ y: Int) -> Bool { abs(luma(x, y) - background) > 90 }
        // The one solid run of each column, when it is cell-high: (top, bottom) inclusive.
        let scale = max(1, h / 340)
        let tall = (10 * scale)...(26 * scale), wide = (4 * scale)...(14 * scale)
        var runs = [(top: Int, bottom: Int)?](repeating: nil, count: w)
        for x in 0..<w {
            var y = 0
            while y < h {
                guard ink(x, y) else { y += 1; continue }
                let top = y
                while y < h, ink(x, y) { y += 1 }
                if tall.contains(y - top) { runs[x] = (top, y - 1) }
            }
        }
        var x = 0, painted = false
        while x < w {
            guard let run = runs[x] else { x += 1; continue }
            var end = x
            while end + 1 < w, let next = runs[end + 1], abs(next.top - run.top) <= 1, abs(next.bottom - run.bottom) <= 1 { end += 1 }
            let width = end - x + 1, height = run.bottom - run.top + 1
            // Clear above and below: a block, not part of a taller shape.
            let alone = (x...end).allSatisfy { c in (run.top == 0 || !ink(c, run.top - 1)) && (run.bottom == h - 1 || !ink(c, run.bottom + 1)) }
            if wide.contains(width), height >= width, alone {
                let fill = run.top > 0 ? (run.top - 1) * w * 4 + x * 4 : (run.bottom + 1) * w * 4 + x * 4
                let color = (px[fill], px[fill + 1], px[fill + 2], px[fill + 3])
                for y in max(0, run.top - 1)...min(h - 1, run.bottom + 1) {
                    for c in max(0, x - 1)...min(w - 1, end + 1) {
                        let i = (y * w + c) * 4
                        (px[i], px[i + 1], px[i + 2], px[i + 3]) = color
                    }
                }
                painted = true
            }
            x = end + 1
        }
        return painted ? ctx.makeImage() ?? image : image
    }

    // Lines, rules and bands, top to bottom, as the terminal shows them: indent in character
    // widths from the left edge of the rules, and the prompt chevron the CLI draws (Vision
    // drops a lone ❯ and misreads it next to text), restored on the first row of the box.
    static func assemble(_ lines: [Line], marks: [Mark]) -> String {
        let usable = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty && $0.box.height > 2 }
        let widths = usable.filter { $0.text.count >= 4 }.map { $0.box.width / CGFloat($0.text.count) }.sorted()
        let cell = widths.isEmpty ? 8 : widths[widths.count / 2]
        let lineHeight = usable.isEmpty ? 16 : usable.map(\.box.height).sorted()[usable.count / 2]
        let left = marks.map(\.x).min() ?? usable.map(\.box.minX).min() ?? 0
        // Rows: pieces whose vertical centres are within half a line of each other.
        var rows = [[Line]]()
        for line in usable.sorted(by: { $0.box.midY < $1.box.midY }) {
            if let first = rows.last?.first, abs(first.box.midY - line.box.midY) < lineHeight / 2 { rows[rows.count - 1].append(line) } else { rows.append([line]) }
        }
        var out = [(y: CGFloat, text: String, x: CGFloat)]()
        for row in rows {
            let pieces = row.sorted { $0.box.minX < $1.box.minX }
            var text = "", end = pieces[0].box.minX
            for piece in pieces {
                if !text.isEmpty { text += String(repeating: " ", count: max(1, Int(((piece.box.minX - end) / cell).rounded()))) }
                text += piece.text
                end = piece.box.maxX
            }
            out.append((pieces.map(\.box.midY).reduce(0, +) / CGFloat(pieces.count), text, pieces[0].box.minX))
        }
        func indent(_ x: CGFloat) -> String { String(repeating: " ", count: max(0, Int(((x - left) / cell).rounded()))) }
        let rules = marks.filter(\.rule).sorted { $0.y < $1.y }
        // Text on a rule is a name in it (Claude Code's /rename chip), not a row of its own.
        var text = out.filter { row in !rules.contains { abs($0.y + $0.height / 2 - row.y) < lineHeight / 2 } }
            .map { (y: $0.y, text: indent($0.x) + $0.text, x: $0.x) }
        // The prompt box: between two rules (Claude Code) or at the top of a shaded band (Codex).
        let codex = usable.contains { ["gpt-", "codex · "].contains(where: $0.text.lowercased().contains) }
        var box: (top: CGFloat, bottom: CGFloat)?
        for (a, b) in zip(rules, rules.dropFirst()) where b.y - a.y < lineHeight * 14 { box = (a.y + a.height, b.y) }
        if box == nil, let band = marks.filter({ !$0.rule && $0.height >= lineHeight * 0.8 }).max(by: { $0.y < $1.y }) {
            box = (band.y, band.y + band.height)
        }
        if let box {
            let chevron = codex ? "›" : "❯"
            if let i = text.firstIndex(where: { $0.y > box.top && $0.y < box.bottom }) {
                var body = Substring(text[i].text.drop { $0 == " " })
                // In a Claude box the chevron occupies column zero. Vision
                // sometimes reports it as 1, J or y (VM 17 Dec). A user's own first digit or
                // letter begins two columns farther in and must survive.
                let edge = !codex && rules.count >= 2 && abs(text[i].x - left) < cell * 0.75
                let misread = edge && body.count > 2 && body.dropFirst().first == " " && body.first != " "
                if let first = body.first, misread || [">", "›", "❯", "»", ")", "≻", ","].contains(first) {
                    body = body.dropFirst().drop { $0 == " " }
                }
                text[i].text = chevron + " " + body
            } else {
                text.append((y: (box.top + box.bottom) / 2, text: chevron, x: left))
            }
        }
        // The block cursor at the end of the draft reads as _, | or █. It blinks, so it is never part of the text.
        if let box, let i = text.lastIndex(where: { $0.y > box.top && $0.y < box.bottom }) {
            while let last = text[i].text.last, "_|▌█▏ ".contains(last), text[i].text.count > 1 { text[i].text.removeLast() }
        }
        text += rules.map { (y: $0.y, text: String(repeating: "─", count: 40), x: $0.x) }
        return text.sorted { $0.y < $1.y }.map(\.text).joined(separator: "\n")
    }

    // Edit-distance similarity, 0 to 1, of two short strings (a pasted tail and its recognised copy).
    static func similar(_ a: String, _ b: String) -> Double {
        let x = Array(a.lowercased()), y = Array(b.lowercased())
        guard !x.isEmpty || !y.isEmpty else { return 1 }
        var row = Array(0...y.count)
        for i in 1...max(1, x.count) where !x.isEmpty {
            var previous = row[0]
            row[0] = i
            for j in 1...max(1, y.count) where !y.isEmpty {
                let current = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (x[i - 1] == y[j - 1] ? 0 : 1))
                previous = current
            }
        }
        return 1 - Double(row[y.count]) / Double(max(x.count, y.count))
    }
}
