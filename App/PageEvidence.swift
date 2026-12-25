import CoreGraphics
import Foundation

// Chrome can publish the new URL, title and AX document while its window
// surface still contains the previous tab. Check what actually painted.
// Discount the preceding document, even across a pause or repeat visit.
struct PageEvidence: Sendable {
    private let title: Set<String>
    private let body: Set<String>
    private static let common: Set<String> = [
        "home", "settings", "search", "menu", "more", "next", "previous", "help", "share",
        "sign", "open", "back", "close", "view", "profile", "privacy", "terms", "about", "with", "from",
    ]
    private static func words(_ text: String) -> Set<String> {
        Set(Pointing.tokens(text).filter { $0.count >= 4 && $0.contains(where: \.isLetter) && !common.contains($0) })
    }

    struct Previous {
        let window: CGWindowID
        let location: Int
        let vocabulary: Set<Int>
        let preceding: Set<Int>
        let time: ContinuousClock.Instant
    }
    let previous: Previous
    private let shared: Set<Int>
    init(_ entry: Entry, tab: String?, window: CGWindowID, after prior: Previous?, at time: ContinuousClock.Instant = .now) {
        title = Self.words(entry.title)
        body = Self.words(entry.text)
        let location = (entry.url + "\u{0}" + (tab ?? "")).hashValue
        if let prior, prior.window == window {
            shared = prior.location == location ? prior.preceding : prior.vocabulary
        } else {
            shared = []
        }
        previous = Previous(window: window, location: location, vocabulary: Set(title.union(body).map(\.hashValue)),
                            preceding: shared, time: time)
    }

    func matches(_ text: String) -> Bool { mismatch(text) == nil }

    // Why the pixels don't prove this page, as counts only (never the words).
    func mismatch(_ text: String) -> String? {
        guard !text.utf8.contains(0), recall_sensitive_visual(text) == 0 else { return "sensitive or invalid text" }
        let seen = Self.words(text)
        let visible = seen.filter { !shared.contains($0.hashValue) }
        let anchors = title.intersection(visible)
        let labels = body.intersection(visible)
        let counts = "\(seen.count) words, \(seen.count - visible.count) shared with the previous page, \(anchors.count) of \(title.count) title, \(labels.count) of \(body.count) body"
        if body.isEmpty { return anchors.count >= 2 ? nil : counts }
        // When the document names the page, require that name in the pixels.
        // Only fall back to three independent labels for a generic title.
        let names = title.intersection(body).filter { !shared.contains($0.hashValue) }
        let ok = names.isEmpty ? labels.count >= 3 : labels.count >= 2 && !anchors.isDisjoint(with: names)
        return ok ? nil : counts
    }

    // One bounded, local read of the cropped document. No OCR transcript
    // goes into Activity, the draft, a diagnostic log or the screenshot cache.
    actor Verifier {
        func rejects(_ jpeg: Data, for page: PageEvidence) -> String? {
            guard page.previous.time.duration(to: .now) < .seconds(3) else { return "older than 3 s" }
            let lines: [Recognition.Line]
            if let worker = (Judge.scorer as? LocalScorer)?.process {
                lines = worker.recognise(jpeg, .document) ?? []
            } else {
                lines = Recognition.decode(jpeg, .document)
            }
            guard page.previous.time.duration(to: .now) < .seconds(3) else { return "read took past 3 s" }
            return page.mismatch(lines.map(\.text).joined(separator: "\n"))
        }
    }
}
