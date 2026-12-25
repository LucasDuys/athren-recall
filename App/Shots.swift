import AppKit
import Combine
import CryptoKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

// In-memory screenshots expire even if there is no further activity. Keep a
// file only when preparing a reference for delivery. Limit it to seven days.
@MainActor enum Shots {
    nonisolated static let installedFolder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("nl.athren.recall/shots", isDirectory: true)
    // Only the installed GUI opts into the user's cache at launch. A test,
    // self-check or CLI with its own database must never evict a real image.
    nonisolated(unsafe) static var folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-synthetic-" + UUID().uuidString, isDirectory: true)
    #if RECALL_DESKTOP_TEST
        static var captured: ((Entry, Data) -> Void)?
    #endif
    // Seven days, or the time he keeps his history when that is shorter.
    nonisolated(unsafe) static var days = 7.0
    // A reference can be saved or withdrawn while its Activity row is open.
    static let changed = PassthroughSubject<Int64?, Never>()
    private static let lifetime: TimeInterval = 180
    private static var recent = [Int64: (at: Date, source: Data, jpeg: Data)]()
    private static var pending = [Int64: UUID]()
    private static var checking = [Int64: UUID]()
    private static var previous: [PageEvidence.Previous] = []
    private static let verifier = PageEvidence.Verifier()
    private static var expiry: Task<Void, Never>?

    nonisolated static func file(_ id: Int64) -> URL { folder.appendingPathComponent("\(id).jpg") }
    nonisolated private static var realFolder: Bool {
        guard let info = try? FileManager.default.attributesOfItem(atPath: folder.path) else { return false }
        return info[.type] as? FileAttributeType == .typeDirectory
    }
    nonisolated private static func seal(_ id: Int64) -> URL { folder.appendingPathComponent("\(id).seal") }

    // Row numbers can recur in a restored or newly created history. Bind the
    // exact bytes to the immutable visit, without saving any of its text here.
    nonisolated private static func source(_ entry: Entry) -> Data? {
        guard entry.id > 0, Draft.permitsImage(entry) else { return nil }
        let fields = ["content-v4", String(entry.id), String(entry.at), entry.kind, entry.app, entry.source, entry.url, entry.title, entry.text]
        guard let data = try? JSONEncoder().encode(fields) else { return nil }
        return Data(SHA256.hash(data: data))
    }
    nonisolated private static func binding(_ source: Data, _ jpeg: Data) -> Data {
        var hash = SHA256()
        hash.update(data: source)
        hash.update(data: jpeg)
        return Data(hash.finalize())
    }

    nonisolated private static func fileExpiry(_ id: Int64, now: Date) -> Date? {
        guard id > 0, realFolder, let attributes = try? FileManager.default.attributesOfItem(atPath: file(id).path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, (1...8_000_000).contains(size.intValue),
              let date = attributes[.modificationDate] as? Date,
              (0..<(days * 86_400)).contains(now.timeIntervalSince(date)) else { return nil }
        return date.addingTimeInterval(days * 86_400)
    }

    // The metadata check precedes the visit and byte checks in saved().
    nonisolated static func savedUntil(_ id: Int64, now: Date = Date()) -> Date? {
        guard let until = fileExpiry(id, now: now),
              let attributes = try? FileManager.default.attributesOfItem(atPath: seal(id).path),
              attributes[.type] as? FileAttributeType == .typeRegular, (attributes[.size] as? NSNumber)?.intValue == 32 else { return nil }
        return until
    }

    nonisolated static func data(_ entry: Entry, now: Date = Date()) -> Data? {
        saved(entry, now: now)?.jpeg
    }

    // Before visit seals, the number was only a filename. Never use it to
    // look up a visit, create a seal or provide an attachment.
    struct Unlinked: Identifiable, Equatable, Sendable {
        let id: Int64
        let expires: Date
        var saved: Date { expires.addingTimeInterval(-days * 86_400) }
        fileprivate let inode: ino_t
        fileprivate let bytes: Int
    }

    nonisolated private static func unlinked(_ id: Int64) -> Unlinked? {
        var info = stat()
        guard let expires = fileExpiry(id, now: Date()),
              lstat(seal(id).path, &info) == -1, errno == ENOENT, // Even a broken seal is not a legacy file.
              lstat(file(id).path, &info) == 0, info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_mode & S_IFMT == S_IFREG, (1...8_000_000).contains(info.st_size) else { return nil }
        return Unlinked(id: id, expires: expires, inode: info.st_ino, bytes: Int(info.st_size))
    }

    // One directory listing for both sections. Only sealed IDs go to the
    // Activity query. Older images remain separate from verified visits.
    nonisolated static func catalog() -> (ids: [Int64], older: [Unlinked]) {
        guard realFolder, let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return ([], []) }
        let ids = Set(names.compactMap { $0.hasSuffix(".seal") ? Int64($0.dropLast(5)) : nil })
        let older = names.compactMap { name -> Unlinked? in
            guard name.hasSuffix(".jpg"), let id = Int64(name.dropLast(4)), name == "\(id).jpg", !ids.contains(id) else { return nil }
            return unlinked(id)
        }
        return (Array(ids), older.sorted { ($0.expires, $0.id) > ($1.expires, $1.id) })
    }

    // Owner viewer only. Read a bounded regular file, rechecking the file
    // identity, seal absence and deadline around the read.
    nonisolated static func openUnlinked(_ item: Unlinked, thumbnail: Int? = nil) -> CGImage? {
        guard unlinked(item.id) == item else { return nil }
        let fd = open(file(item.id).path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_ino == item.inode, info.st_mode & S_IFMT == S_IFREG,
              let data = try? handle.read(upToCount: item.bytes + 1), data.count == item.bytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetType(source) == UTType.jpeg.identifier as CFString,
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int, let h = properties[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= 6_000_000 / h else { return nil }
        var options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        if let thumbnail {
            options[kCGImageSourceCreateThumbnailFromImageAlways] = true
            options[kCGImageSourceThumbnailMaxPixelSize] = thumbnail
        }
        let image = thumbnail == nil ? CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
            : CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        return unlinked(item.id) == item ? image : nil
    }

    nonisolated static func imageSource(_ entry: Entry) -> (source: CGImageSource, expires: Date)? {
        guard let shot = saved(entry), let source = CGImageSourceCreateWithData(shot.jpeg as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) == 1 else { return nil }
        return (source, shot.expires)
    }

    nonisolated private static func saved(_ entry: Entry, now: Date = Date()) -> (jpeg: Data, expires: Date)? {
        guard let until = savedUntil(entry.id, now: now), let source = source(entry),
              let proof = try? Data(contentsOf: seal(entry.id)), let jpeg = try? Data(contentsOf: file(entry.id)),
              binding(source, jpeg) == proof else { return nil }
        return (jpeg, until)
    }
    private static func trim(_ now: Date) {
        recent = recent.filter { (0..<lifetime).contains(now.timeIntervalSince($0.value.at)) }
        while recent.count > 24, let oldest = recent.min(by: { $0.value.at < $1.value.at })?.key { recent[oldest] = nil }
        guard let oldest = recent.values.map(\.at).min() else {
            expiry?.cancel(); expiry = nil; return
        }
        guard expiry == nil else { return }
        let delay = max(0.1, lifetime - now.timeIntervalSince(oldest))
        expiry = Task {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            expiry = nil
            trim(Date())
        }
    }

    static func remember(_ entry: Entry, jpeg: Data, at: Date = Date()) {
        guard let key = source(entry), !jpeg.isEmpty, jpeg.count <= 8_000_000 else { return }
        recent[entry.id] = (at, key, jpeg)
        trim(Date())
        #if RECALL_DESKTOP_TEST
            captured?(entry, jpeg)
        #endif
    }

    // Where the page of a visit is on screen. `missing`: not to be found now. `gone`: that visit is over.
    enum Page: Equatable { case at(CGRect), missing(String), gone(String) }
    enum Frame { case kept, again(String), over(String) }

    // The first frame of a visit, as soon as one shows the page. Returns why there is none.
    // Chrome can switch its title and URL before painting the page: a frame that fails gets one more try. A page opened right
    // after the browser started has no document yet: that is looked for again, up to a second.
    static func early(browser: Bool, lost: @MainActor () -> String?, page: @MainActor () async -> Page,
                      frame: @MainActor (CGRect) async -> Frame) async -> String? {
        let start = ContinuousClock.now
        var tries = 0, why = ""
        while true {
            // Verify the exact document while the browser paints. Don't
            // add the full AX round trip to the wait on a brief glance.
            let ready = ContinuousClock.now.advanced(by: .milliseconds(browser && tries == 0 ? 65 : 0))
            if let gone = lost() { return gone }
            switch await page() {
            case .gone(let reason): return reason
            case .missing(let reason):
                guard browser, start.duration(to: .now) < .seconds(1) else { return reason }
            case .at(let area):
                if ready > .now { try? await Task.sleep(until: ready, clock: .continuous) }
                if let gone = lost() { return gone }
                switch await frame(area) {
                case .kept: return nil
                case .over(let reason): return reason
                case .again(let reason): why = reason
                }
                tries += 1
                guard browser, tries < 2 else { return why }
            }
            try? await Task.sleep(for: .milliseconds(160))
        }
    }

    // `seen`: the words on screen now. The entry can also have those of the parts he scrolled past.
    static func capture(_ entry: Entry, seen: String, pid: pid_t, browser: Bool, tab: String?, current: @escaping @MainActor () async -> Page) {
        let id = entry.id
        guard id > 0, Draft.permitsImage(entry), CGPreflightScreenCaptureAccess(), let active = VisualClip.Window.active(pid) else { return }
        let prior = previous.first { $0.window == active.id }
        var view = entry
        view.text = seen
        let proof = browser ? PageEvidence(view, tab: tab, window: active.id, after: prior) : nil
        if let proof {
            previous.removeAll { $0.window == active.id }
            if previous.count == 8 { previous.removeFirst() }
            previous.append(proof.previous)
        }
        let token = UUID()
        pending[id] = token
        Task {
            defer { if pending[id] == token { pending[id] = nil } }
            @MainActor func skip(_ frame: String, _ why: String) {
                draftLog.notice("picture \(id, privacy: .public) kept no \(frame, privacy: .public) frame: \(why, privacy: .public)")
            }
            // A taken frame can still land after the window is gone, once its page check ends.
            @MainActor func verify(_ jpeg: Data, _ page: PageEvidence) async -> String? {
                checking[id] = token
                defer { if checking[id] == token { checking[id] = nil } }
                return await verifier.rejects(jpeg, for: page)
            }
            @MainActor func lost() -> String? {
                if pending[id] != token { return "a newer read of this visit took over" }
                return active.still(VisualClip.Window.active(pid), page: browser) ? nil : "the window lost focus or changed"
            }
            let start = ContinuousClock.now
            var kept: (jpeg: Data, area: CGRect)?
            let missed = await early(browser: browser, lost: lost, page: current) { area in
                guard let shot = try? await image(active, pid: pid, page: browser ? area : nil) else { return .again("blank or failed capture") }
                guard await current() == .at(area), lost() == nil, CGPreflightScreenCaptureAccess() else {
                    return .over(lost() ?? "the page area moved")
                }
                if let proof {
                    if let why = await verify(shot.sharp, proof) { return .again(why) }
                    guard pending[id] == token, Session.available, CGPreflightScreenCaptureAccess() else { return .over("session ended") }
                }
                remember(entry, jpeg: shot.jpeg)
                kept = (shot.jpeg, area)
                return .kept
            }
            if let missed { skip("early", missed) }
            // The early frame can be a loading placeholder, or a window Chrome had not
            // repainted yet. Once the same visit has settled, keep a stable frame instead.
            try? await Task.sleep(until: max(start.advanced(by: .milliseconds(2600)), .now + .milliseconds(1500)), clock: .continuous)
            if let why = lost() { return skip("settled", why) }
            let area: CGRect
            switch await current() {
            case .at(let found): area = found
            case .missing(let why), .gone(let why): return skip("settled", why)
            }
            guard let first = try? await image(active, pid: pid, page: browser ? area : nil) else { return skip("settled", "blank or failed capture") }
            // Nothing moved since the early frame, which was checked: it is the stable one.
            if let kept, kept.area == area, steady(kept.jpeg, first.jpeg) { return }
            try? await Task.sleep(for: .milliseconds(250))
            if let why = lost() { return skip("settled", why) }
            guard await current() == .at(area) else { return skip("settled", "the page area moved") }
            guard let shot = try? await image(active, pid: pid, page: browser ? area : nil) else { return skip("settled", "blank or failed capture") }
            guard steady(first.jpeg, shot.jpeg) else { return skip("settled", "still changing") }
            guard CGPreflightScreenCaptureAccess() else { return skip("settled", "no screen access") }
            if browser {
                let settled = PageEvidence(view, tab: tab, window: active.id, after: prior, at: .now)
                if let why = await verify(shot.sharp, settled) { return skip("settled", why) }
                guard pending[id] == token, Session.available, CGPreflightScreenCaptureAccess() else { return skip("settled", "session ended") }
            }
            remember(entry, jpeg: shot.jpeg)
        }
    }

    // A longer read of a page takes the place of the shorter one: the picture it had stays with it until there is a newer one.
    static func carry(_ old: Entry, to new: Entry) {
        guard let shot = recent[old.id], shot.source == source(old), old.url == new.url, recent[new.id] == nil else { return }
        remember(new, jpeg: shot.jpeg, at: shot.at)
    }

    static func capturing(_ id: Int64) -> Bool { pending[id] != nil }

    // An insert waits up to a second for pictures whose frame is taken and whose page
    // check is still running. Never for a capture without a frame: its window is gone.
    static func waitForChecks(_ ids: [Int64]) async -> Duration {
        let start = ContinuousClock.now
        while ids.contains(where: { checking[$0] != nil }), start.duration(to: .now) < .seconds(1) {
            try? await Task.sleep(for: .milliseconds(25))
        }
        return start.duration(to: .now)
    }

    // Two frames 250 ms apart: under 1% of cells may differ (a caret, a spinner).
    nonisolated static func steady(_ a: Data, _ b: Data) -> Bool {
        func grid(_ jpeg: Data) -> [UInt8]? {
            guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return try? VisualClip.Samples.grid(image)
        }
        guard let x = grid(a), let y = grid(b) else { return false }
        let changed = stride(from: 0, to: x.count, by: 4).filter { i in (0..<3).contains { abs(Int(x[i + $0]) - Int(y[i + $0])) >= 16 } }.count
        return changed * 100 < x.count / 4
    }

    // A loading canvas or flat sheet has no usable visual evidence. Ignore
    // the outer edge, which can include a window boundary or rounded corner.
    nonisolated static func painted(_ image: CGImage) -> Bool {
        guard let pixels = try? VisualClip.Samples.grid(image) else { return false }
        var changed = 0
        let origin = 4 * (2 * 64 + 2)
        for y in 2..<62 {
            for x in 2..<62 {
                let i = 4 * (y * 64 + x)
                if (0..<3).contains(where: { abs(Int(pixels[i + $0]) - Int(pixels[origin + $0])) >= 16 }) {
                    changed += 1
                    if changed >= 8 { return true }
                }
            }
        }
        return false
    }

    nonisolated static func region(_ area: CGRect, in window: CGRect) -> CGRect? {
        let clip = area.intersection(window)
        // captureArea found it inside its own window: one that starts above this window is of another.
        guard !clip.isNull, area.minY >= window.minY, clip.width >= 80, clip.height >= 80 else { return nil }
        return CGRect(x: ceil(clip.minX - window.minX), y: ceil(clip.minY - window.minY),
                      width: floor(clip.maxX) - ceil(clip.minX), height: floor(clip.maxY) - ceil(clip.minY))
    }

    // `sharp`: the same frame for the check of its words. A page on a 2560 point display is kept at 1600 pixels, where small
    // letters can no longer be told apart.
    struct Picture { var jpeg: Data, sharp: Data }
    nonisolated static func sharpWidth(_ size: CGSize) -> CGFloat {
        guard size.width > 1600 else { return size.width }
        // The reader takes six million pixels at most (Recognition.decode).
        return min(2560, size.width * 2, (5_800_000 * size.width / max(size.height, 1)).squareRoot())
    }
    private static func image(_ active: VisualClip.Window, pid: pid_t, page: CGRect? = nil) async throws -> Picture? {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == active.id && $0.owningApplication?.processID == pid })
        else { return nil }
        let format = SCScreenshotConfiguration()
        format.showsCursor = false
        format.ignoreShadows = true
        format.dynamicRange = .sdr
        let filter = SCContentFilter(desktopIndependentWindow: window)
        // The filter's content area, not the window frame: a mismatched aspect
        // ratio left an unpainted band along the right edge.
        var size = filter.contentRect.size
        if let page {
            guard window.frame == active.frame, let rect = region(page, in: window.frame) else { return nil }
            format.sourceRect = rect
            // Included unless said otherwise: in full screen Chrome's tab strip can slide over the page in one.
            format.includeChildWindows = false
            size = rect.size
        }
        let most = page == nil ? min(1600, size.width) : sharpWidth(size), scale = most / max(size.width, 1)
        format.width = Int(size.width * scale)
        format.height = Int(size.height * scale)
        let result = try await SCScreenshotManager.captureScreenshot(
            contentFilter: filter, configuration: format)
        guard let image = result.sdrImage, page == nil || painted(image) else { return nil }
        return picture(image)
    }
    nonisolated static func picture(_ image: CGImage) -> Picture? {
        func jpeg(_ image: CGImage) -> Data? {
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
            return CGImageDestinationFinalize(dest) ? data as Data : nil
        }
        guard let sharp = jpeg(image) else { return nil }
        guard image.width > 1600 else { return Picture(jpeg: sharp, sharp: sharp) }
        return jpeg(Recognition.resample(image, factor: 1600 / Double(image.width))).map { Picture(jpeg: $0, sharp: sharp) }
    }

    // A build's first ScreenCaptureKit capture makes macOS ask to "bypass the private window
    // picker". Setup captures Recall's own window once, so it asks on the Screenshots step
    // and not later over the browser step or an agent.
    static func confirm() async {
        // Only the installed app; a test binary must never raise a system prompt.
        guard Bundle.main.bundleIdentifier == "nl.athren.recall" else { return }
        let pid = getpid()
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        guard CGPreflightScreenCaptureAccess(), let own = VisualClip.Window.target(pid, front: pid, list: rows) else { return }
        _ = try? await image(own, pid: pid)
    }

    // Freeze a candidate without promoting a rejected draft to a week of disk history.
    static func staged(_ entry: Entry) -> Data? {
        if let saved = data(entry) { return saved }
        trim(Date())
        guard let shot = recent[entry.id], shot.source == source(entry) else { return nil }
        return shot.jpeg
    }

    static func keep(_ entries: [Entry]) {
        // Do not enumerate a week of files on the main thread for every paste.
        trim(Date())
        let fm = FileManager.default
        for entry in entries {
            let id = entry.id
            guard let shot = recent[id], shot.source == source(entry), data(entry) == nil else { continue }
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                guard realFolder else { continue }
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
                try shot.jpeg.write(to: file(id), options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(id).path)
                try binding(shot.source, shot.jpeg).write(to: seal(id), options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: seal(id).path)
            } catch { discardFiles(id) }
            changed.send(id)
        }
    }

    static func remove(_ id: Int64) {
        pending[id] = nil
        checking[id] = nil
        recent[id] = nil
        previous.removeAll()
        discardFiles(id)
        changed.send(id)
    }
    nonisolated private static func discardFiles(_ id: Int64) {
        guard realFolder else { return }
        try? FileManager.default.removeItem(at: file(id))
        try? FileManager.default.removeItem(at: seal(id))
    }
    static func discardPending() {
        pending.removeAll(); checking.removeAll(); recent.removeAll(); previous.removeAll()
        expiry?.cancel(); expiry = nil
    }

    static func removeAll() {
        discardPending()
        try? FileManager.default.removeItem(at: folder)
        changed.send(nil)
    }

    // The store has already applied the new exclusions or text redaction.
    // Check both membership and the seal so an edited visit cannot keep
    // its pre-redaction pixels. Do the file reads off the main thread.
    static func reconcile(_ memory: Memory, clear: Bool = false) async throws {
        discardPending()
        defer { changed.send(nil) }
        try await Task.detached(priority: .utility) {
            guard realFolder else { return }
            let fm = FileManager.default
            if clear {
                try fm.removeItem(at: folder)
                return
            }
            let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            let ids = Set(files.filter { ["jpg", "seal"].contains($0.pathExtension) }
                .compactMap { Int64($0.deletingPathExtension().lastPathComponent) })
            for id in ids {
                // Age is for prune() alone: it knows whether the clock can be trusted.
                let saved = (try? fm.attributesOfItem(atPath: file(id).path))?[.modificationDate] as? Date
                if let saved, let entry: Entry = try await memory.read("get", ["id": id], as: Entry?.self),
                   data(entry, now: saved) != nil { continue }
                discardFiles(id)
                if fm.fileExists(atPath: file(id).path) || fm.fileExists(atPath: seal(id).path) {
                    throw Failure("Couldn’t remove an old screenshot from this Mac.")
                }
            }
        }.value
    }

    // `now`: the time to clean up by, which can be behind the clock (clean_time in Core/store.rs).
    static func prune(now: Date = Date(), clock: Date = Date()) {
        let clock = max(now, clock)
        trim(clock)
        let fm = FileManager.default
        guard realFolder else { return }
        let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let ids = files.filter { ["jpg", "seal"].contains($0.pathExtension) }
            .compactMap { Int64($0.deletingPathExtension().lastPathComponent) }
        for id in Set(ids) {
            // Saved while the clock was ahead: its days start now.
            if let date = (try? fm.attributesOfItem(atPath: file(id).path))?[.modificationDate] as? Date, date > clock {
                try? fm.setAttributes([.modificationDate: clock], ofItemAtPath: file(id).path)
            }
            // Newer than the time to clean up by, or not old enough yet by it: kept.
            if fileExpiry(id, now: now) == nil, fileExpiry(id, now: clock) == nil { discardFiles(id) }
        }
    }

    static func start() {
        if Bundle.main.bundleIdentifier == "nl.athren.recall" { folder = installedFolder }
    }
}
