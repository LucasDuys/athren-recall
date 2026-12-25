import AppKit
import SwiftUI

// What Recall shows for a draft, whatever hosts it (Doug's island, Island.swift): rings are the references found
// for the draft, each filled by how sure the judge is; the card carries the Tab Tab offer and every other state.
// Never takes the keyboard, so typing stays in the prompt.

// What Recall saw, for the hover card: a stored still, a saved clip's frames, or a prompt's first line.
enum DockPicture: Equatable {
    case none
    case still(Data)
    case clip([Data], [Double])
    case line(String)
}

struct DockRing: Identifiable, Equatable {
    enum Icon: Equatable { case motion, page, shot, prompt }
    let id: String
    let title: String
    let icon: Icon
    let fit: Double
    let label: String
    let sure: String
    let seen: String
    let included: Bool
    // The source itself (its site mark) and what Recall kept of it; the dock fills the picture for the hovered ring.
    var entry: Entry? = nil
    var picture = DockPicture.none
}

struct DockCard: Equatable {
    var text = ""
    var keys = false
    var lit = 0
    var done = false
    var working = false
    var action = ""
    var dismiss = true
}

struct DockToday: Equatable, Identifiable {
    let id: String
    let offered: Int, added: Int, dismissed: Int
}

struct DockSettings: Equatable {
    var tab = "recall"
    var adding = "tab2"
    // Where Doug lives: notch, left, right or bottom.
    var home = "notch"
    var look = "Light"
    var sounds = "on"
    var today: [DockToday]?
    // The tab he sees first: never an empty one.
    static func first(_ today: [DockToday]?) -> String { today?.isEmpty == false ? "today" : "recall" }
}

struct DockState: Equatable {
    var open = false
    var rings: [DockRing] = []
    var card: DockCard?
    var settings: DockSettings?
    // What the lab and the window list read: rest, cue, working, ready, settings, or drafting (a reply being written).
    var phase = "rest"
    // The words the draft points with ("that animation"), shown while Recall looks.
    var words = ""
    // The rings are two or three posts he may mean: listed by what they say, a click puts that one in.
    var choice = false
}

final class DockHover: ObservableObject {
    @Published var id: String?
    var changed: (() -> Void)?
}

struct DockActions {
    var toggle: (String) -> Void = { _ in }
    var apply: () -> Void = {}
    var dismiss: () -> Void = {}
    var settings: (Bool) -> Void = { _ in }
    var tab: (String) -> Void = { _ in }
    var adding: (String) -> Void = { _ in }
    var home: (String) -> Void = { _ in }
    var look: (String) -> Void = { _ in }
    var sounds: (String) -> Void = { _ in }
    // Doug picked up, then let go: where (screen-local points) and how fast (points per second).
    var held: (Bool) -> Void = { _ in }
    var drop: (CGPoint, CGSize) -> Void = { _, _ in }
}

// The hover card: what Recall saw first (the stored still with its site mark, a saved clip looping, a prompt's first
// line), then the title and the time. `reveal` (0 to 1) opens the picture from the side it grows out of. It takes its
// data only, so any container can host it.
struct RingCard: View {
    let ring: DockRing
    var reveal = 1.0
    var from = UnitPoint.trailing
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let r = CGFloat(max(0, min(1, reveal)))
        VStack(alignment: .leading, spacing: 10) {
            picture
                .aspectRatio(16 / 10, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .scaleEffect(1.06 - 0.06 * r, anchor: from)
                .mask(alignment: Alignment(horizontal: from.x < 0.5 ? .leading : from.x > 0.5 ? .trailing : .center,
                                           vertical: from.y < 0.5 ? .top : from.y > 0.5 ? .bottom : .center)) {
                    // Opens away from the ring, and a little across, so it stays inside the growing shape.
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .scaleEffect(x: from.x == 0.5 ? 0.5 + 0.5 * r : max(0.001, r), y: from.y == 0.5 ? 0.5 + 0.5 * r : max(0.001, r), anchor: from)
                }
                .opacity(r > 0.01 ? 1 : 0)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(ring.title).font(.ui(14)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Text(ring.seen).font(.ui(13)).foregroundStyle(Color.muted).monospacedDigit().lineLimit(1).fixedSize()
            }
            .opacity(Double(max(0, (r - 0.6) / 0.4)))
        }
        .padding(14)
        .foregroundStyle(Color.ink)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var picture: some View {
        switch ring.picture {
        case .still(let data):
            if let image = NSImage(data: data) {
                Color.wash.overlay(Image(nsImage: image).resizable().scaledToFill()).overlay(alignment: .bottomLeading) { mark }
            } else { placeholder }
        case .clip(let frames, let offsets):
            ClipLoop(frames: frames, offsets: offsets, still: reduce)
        case .line(let text):
            Color.wash.overlay(alignment: .topLeading) {
                Text(text).font(.ui(15)).lineLimit(5).padding(14)
            }
        case .none:
            placeholder
        }
    }
    // Where nothing was kept: the site mark on its own.
    private var placeholder: some View {
        Color.wash.overlay {
            if let e = ring.entry { SourceBadge(e: e, size: 40) } else { DockIcon(icon: ring.icon).stroke(Color.sub, lineWidth: 1.7).frame(width: 28, height: 28) }
        }
    }
    @ViewBuilder private var mark: some View {
        if let e = ring.entry {
            SourceBadge(e: e, size: 22).padding(5).background(Color.paper, in: RoundedRectangle(cornerRadius: 8, style: .continuous)).padding(8)
        }
    }
}

// A saved clip's captured frames on a short loop, at their own timing; one still frame under reduced motion.
struct ClipLoop: View {
    let frames: [Data]
    let offsets: [Double]
    var still = false
    @State private var index = 0
    var body: some View {
        let i = still ? frames.count / 2 : index
        Color.wash.overlay {
            if frames.indices.contains(i), let image = NSImage(data: frames[i]) { Image(nsImage: image).resizable().scaledToFill() }
        }
        .task(id: frames.count) {
            guard !still, frames.count > 1 else { return }
            while !Task.isCancelled {
                let next = (index + 1) % frames.count
                let wait = next == 0 ? 0.5 : offsets.indices.contains(next) ? max(0.04, offsets[next] - offsets[index]) : 0.12
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                index = next
            }
        }
    }
}

// A key as the dock draws it: a pressed key fills with the accent, as on the canvas.
struct DockKey: View {
    let label: String
    let lit: Bool
    var body: some View {
        Text(label).font(.ui(12)).foregroundStyle(lit ? Color.keyText : Color.sub).fixedSize()
            .padding(.horizontal, 7).frame(height: 20)
            .background(lit ? Color.steel : Color.wash, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(lit ? Color.steel : Color.rule, lineWidth: 1))
            .animation(.easeOut(duration: 0.08), value: lit)
    }
}

// The dock's own spinner (an open ring), drawn in SwiftUI so still frames show it too.
struct DockSpinner: View {
    @State private var turning = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        Circle().trim(from: 0, to: 0.7).stroke(Color.sub, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: 14, height: 14)
            .rotationEffect(.degrees(turning ? 360 : 0))
            .animation(reduce ? nil : .linear(duration: 0.8).repeatForever(autoreverses: false), value: turning)
            .onAppear { turning = true }
    }
}

// The canvas's line icons on a 24-point grid.
struct DockIcon: Shape {
    let icon: DockRing.Icon
    func path(in rect: CGRect) -> Path {
        let k = rect.width / 24
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * k, y: rect.minY + y * k) }
        func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: rect.minX + x * k, y: rect.minY + y * k, width: w * k, height: h * k) }
        var path = Path()
        switch icon {
        case .motion:
            path.move(to: p(3, 12))
            path.addCurve(to: p(11, 12), control1: p(5.5, 6), control2: p(8.5, 6))
            path.addCurve(to: p(19, 12), control1: p(13.5, 18), control2: p(16.5, 18))
            path.move(to: p(3, 17)); path.addLine(to: p(6, 17))
            path.move(to: p(18, 7)); path.addLine(to: p(21, 7))
        case .page:
            path.addRoundedRect(in: r(3, 4, 18, 16), cornerSize: CGSize(width: 3 * k, height: 3 * k))
            path.move(to: p(9, 4)); path.addLine(to: p(9, 20))
            path.move(to: p(12.5, 9)); path.addLine(to: p(17.5, 9))
            path.move(to: p(12.5, 13)); path.addLine(to: p(15.5, 13))
        case .shot:
            path.addRoundedRect(in: r(3, 5, 18, 14), cornerSize: CGSize(width: 3 * k, height: 3 * k))
            path.move(to: p(4, 17)); path.addLine(to: p(9, 12)); path.addLine(to: p(13, 16)); path.addLine(to: p(15, 14)); path.addLine(to: p(20, 18))
            path.addEllipse(in: r(14, 8, 3, 3))
        case .prompt:
            path.move(to: p(5, 7)); path.addLine(to: p(10, 12)); path.addLine(to: p(5, 17))
            path.move(to: p(13, 17)); path.addLine(to: p(19, 17))
        }
        return path
    }
}

extension DraftController {
    // The dock for this draft. Panels sizes and names its window from the same value.
    var dockState: DockState {
        let surfaces: [Surface] = [.processing, .capturing, .typing, .proposal, .inserted, .sending]
        guard surfaces.contains(surface), surface != .typing || !cueOver else { return DockState() }
        let status = ReceiptStatus.of(surface, busy: busy, adding: selected.count, tab: ghost?.popupNames, hint: hint, sendIn: sendIn)
        let rings = (surface == .typing ? [] : Array(references.prefix(4))).map { DockRing($0) }
        var card = DockCard()
        if surface == .typing {
            card.text = "Match found"; card.dismiss = false
        } else if status.working {
            card.text = status.text; card.working = true; card.dismiss = false
        } else if let offer = status.offer {
            card.keys = true; card.lit = tabArmed ? 1 : 0; card.dismiss = false
            card.text = offer.count == 1 ? "Add " + offer[0] : "Add \(offer.count)"
        } else if status.sending {
            card.text = status.text; card.action = "Cancel"; card.dismiss = false
        } else if canRetryImages {
            card.text = "Pictures missing"; card.action = "Retry"
        } else if unverified {
            card.text = "Check paste"; card.action = "Done"; card.dismiss = false
        } else if canUndo || surface == .inserted {
            // A terminal has no undo: the card then only confirms.
            let n = references.filter(\.selected).count
            card.done = true; card.text = n > 0 ? "Added \(n)" : "Inserted"; card.action = canUndo ? "Undo" : ""; card.dismiss = false
        } else if !status.text.isEmpty {
            card.text = status.text; card.action = "Review"
        } else {
            let n = references.filter(\.selected).count
            card.text = n == 0 ? "Check match" : n == 1 ? "1 reference" : "\(n) references"; card.action = "Review"
        }
        let phase = surface == .typing ? "cue" : status.working ? "working" : "ready"
        return DockState(open: true, rings: rings, card: card, phase: phase, words: phase == "ready" ? "" : Pointing.pointed(prompt),
                         choice: surface == .proposal && !busy && !Ghost.choice(references).isEmpty)
    }
}

extension DockState {
    // A reply being written after the draft key: the dock's own working card, no choices. It goes in by itself.
    static let drafting = DockState(open: true, card: DockCard(text: "Drafting", working: true, dismiss: false), phase: "drafting")
    // With the key he tapped, when it is not Option.
    static func drafting(_ key: ReplyKey) -> DockState {
        var s: DockState = drafting
        s.words = key.flag == .control ? "⌃" : "⌥"
        return s
    }
    // The draft key found nothing on screen to reply to: a moment's quiet note, then rest.
    static func quiet(_ text: String) -> DockState {
        DockState(open: true, card: DockCard(text: text, dismiss: false), phase: "quiet")
    }
    // The rest of a recurring phrase, added with Tab Tab like the references.
    init(phrase: PhraseOffer, armed: Bool) {
        let rest = phrase.rest.trimmingCharacters(in: .whitespaces)
        self.init(open: true, card: DockCard(text: "…" + rest, keys: true, lit: armed ? 1 : 0, dismiss: false), phase: "ready")
    }
}

extension DockRing {
    init(_ ref: Reference, seen showSeen: Bool = false) {
        let kind = ref.entry.kind
        let icon: Icon =
            kind == "clip" ? .motion
            : ["screenshot", "screen", "image"].contains(kind) || ref.entry.source == "screen" && ref.entry.url.isEmpty ? .shot
            : ref.entry.isPrompt || kind == "session" ? .prompt : .page
        let age = Date().ms - ref.entry.at
        let seen = Self.time(ref.entry.date)
        let short = age < 60_000 ? "now" : age < 3_600_000 ? "\(age / 60_000)m" : age < 86_400_000 ? "\(age / 3_600_000)h" : "\(age / 86_400_000)d"
        if let fit = ref.fit {
            let percent = "\(Int((max(0, min(1, fit)) * 100).rounded()))%"
            self.init(id: ref.id, title: ref.title, icon: icon, fit: fit, label: showSeen ? short : percent, sure: percent, seen: seen,
                      included: ref.selected, entry: ref.entry)
        } else {
            // No model score: the arc shows how firmly it was pointed at, the label when it was seen.
            let fit = ref.uncertain ? 0.45 : ref.confident ? 0.9 : 0.75
            self.init(id: ref.id, title: ref.title, icon: icon, fit: fit, label: short, sure: ref.uncertain ? "Maybe" : "Likely",
                      seen: seen, included: ref.selected, entry: ref.entry)
        }
    }
    // "14:05" today, "Sat 14:05" in the last week, "3 Dec 14:05" before that.
    static func time(_ at: Date, now: Date = Date(), locale: Locale = .autoupdatingCurrent, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: at), to: calendar.startOfDay(for: now)).day ?? 0
        let clock = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).hour().minute()
        return at.formatted(days == 0 ? clock : (1...6).contains(days) ? clock.weekday(.abbreviated) : clock.day().month(.abbreviated))
    }
    // "rob on X: "hooks are half the video" / X" as he remembers it: who, and what it said.
    var post: (who: String, said: String) {
        guard let at = title.range(of: " on X: ") else { return ("", title) }
        let said = title[at.upperBound...].replacingOccurrences(of: " / X", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "\"“” "))
        return (String(title[..<at.lowerBound]), said)
    }
}
