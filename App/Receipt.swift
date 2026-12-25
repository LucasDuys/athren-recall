import AppKit
import SwiftUI

// The pop-up in the screen's top-right corner, from matching to added: the references, the
// list to pick from, Undo after the insert. Never takes the keyboard, so typing stays in the prompt.
struct Receipt: View {
    let face: ReceiptFace
    let left: Bool
    let busy: Bool
    let hold: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        let anchor: Alignment = left ? .topLeading : .topTrailing
        ZStack(alignment: anchor) {
            face
                .animation(reduce ? nil : Motion.spring, value: face.progress)
                .animation(reduce ? nil : Motion.arrive(), value: face.items.map(\.selected))
                .id(reduce && face.cue == 1)
                .transition(.opacity)
                .onHover(perform: hold)
                .disabled(busy)
        }
        .animation(reduce ? .easeOut(duration: 0.1) : .easeInOut(duration: 0.15), value: face.cue)
        .padding(.top, 22).padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: anchor)
    }
}

extension DraftController {
    // The pop-up for this draft. Panels sizes its panel from the same value.
    var receiptFace: ReceiptFace {
        ReceiptFace(
            items: surface == .typing ? [] : Array(references.prefix(4)), progress: expanded ? 1 : 0,
            cue: surface == .typing ? 1 : 0, undo: canUndo, unverified: unverified, retry: canRetryImages, destination: destination,
            status: .of(surface, busy: busy, adding: selected.count, tab: ghost?.popupNames, hint: hint, sendIn: sendIn), top: true,
            menu: expand, edit: review,
            apply: { [weak self] in
                guard let self else { return }
                if self.canRetryImages { self.retryImages() } else if self.surface == .sending { self.cancelSend() } else if self.unverified { self.cancel() } else if self.canUndo { self.undo() } else { self.review() }
            },
            dismiss: dismissLive, toggle: { [weak self] id in if self?.unverified == false { self?.adjust(id) } })
    }
}

// What the bar says instead of the reference count: work under way (a spinner and no
// buttons), an actionable Tab Tab suggestion, a hint, or the send countdown.
struct ReceiptStatus: Equatable {
    var text = ""
    var working = false
    var sending = false
    var offer: [String]?

    static func of(_ surface: Surface, busy: Bool, adding: Int, tab: [String]?, hint: String, sendIn: Int) -> ReceiptStatus {
        switch surface {
        case .processing: return ReceiptStatus(text: "Matching your prompt", working: true)
        case .capturing: return ReceiptStatus(text: "Saving clip", working: true)
        case .sending: return ReceiptStatus(text: "Sending in \(sendIn) · Esc", sending: true)
        case .proposal where busy: return ReceiptStatus(text: "Adding \(adding) " + (adding == 1 ? "reference" : "references"), working: true)
        case .proposal where tab != nil: return ReceiptStatus(text: ReceiptFace.keys + " · add " + (tab ?? []).joined(separator: " · "), offer: tab)
        default: return ReceiptStatus(text: hint)
        }
    }
}

struct ReceiptFace: View, Animatable {
    let items: [Reference]
    var progress: Double
    var cue: Double = 0
    var undo: Bool
    var unverified = false
    var retry = false
    var destination = ""
    var status = ReceiptStatus()
    // At the top of the screen the bar stays on top and the list opens below it.
    var top = false
    var pressing: String = ""
    var depth: Double = 0
    var menu: () -> Void
    var edit: () -> Void
    var apply: () -> Void
    var dismiss: () -> Void
    var toggle: (String) -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    var animatableData: AnimatablePair<Double, Double> {
        get { .init(progress, cue) }
        set { progress = newValue.first; cue = newValue.second }
    }

    static let open: CGFloat = 410
    // The keys that add an offer, on their key cap.
    static let keys = "Tab Tab"
    private var selected: Int { items.filter(\.selected).count }
    private var label: String {
        let n = selected
        if let offer = status.offer { return offer.count == 1 ? "Add " + offer[0] : "Add \(offer.count) references" }
        if !status.text.isEmpty { return status.text }
        if unverified { return "Check paste" }
        if !destination.isEmpty && n > 0 { return "\(n) → " + String(destination.prefix(15)) }
        if n == 0 { return undo && items.isEmpty ? "Inserted" : "Check match" }
        return String(n) + (n == 1 ? " reference" : " references")
    }
    private var title: String { status.sending ? "Cancel" : retry ? "Retry" : unverified ? "Done" : undo ? "Undo" : "Review" }
    // Closed, the bar is as wide as before for a count, wider for a longer status, at most as wide as open.
    var closed: CGFloat {
        let n = selected
        let count = CGFloat(286 + (max(1, n) - 1) * 16 + (destination.isEmpty ? 0 : 44))
        guard !status.text.isEmpty else { return count }
        let marks: CGFloat = status.working || n == 0 ? 23 : CGFloat(23 + (min(4, n) - 1) * 16)
        // Padding, gaps and the x, plus the chevron and the button unless work is under way.
        let rest: CGFloat = status.working ? 72 : 104 + (status.sending ? 0 : 22) + Self.measure(title, 14)
        let text = status.offer == nil ? Self.measure(status.text, 14) : Self.measure(label, 14) + Self.measure(Self.keys, 11) + 22
        return min(Self.open, max(status.working ? 0 : count, marks + text + rest))
    }
    private var barWidth: CGFloat { closed + (Self.open - closed) * progress }
    var size: CGSize {
        let w = barWidth
        let h = max(52, 52 + CGFloat(items.count * 56 + 8) * progress)
        return CGSize(width: w + (144 - w) * cue, height: h + (40 - h) * cue)
    }
    // SwiftUI sets Inter about 4 % wider than NSFont measures it.
    private static func measure(_ text: String, _ points: CGFloat) -> CGFloat {
        let font = NSFont(name: "Inter-Regular_Medium", size: points) ?? .systemFont(ofSize: points, weight: .medium)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width * 1.05)
    }

    var body: some View {
        let on = items.filter(\.selected)
        let n = on.count
        let p = max(0, min(1, progress))
        let size = self.size
        let barWidth = cue == 0 ? size.width : self.barWidth
        // Only a found or added list opens; work under way and the countdown do not.
        let opens = !status.working && !status.sending
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                // Rows arrive from the bar outwards.
                let visible = max(0, min(1, (p - Double(top ? i : items.count - i - 1) * 0.07) * 1.25))
                HStack(spacing: 10) {
                    Button(action: edit) {
                        HStack(spacing: 10) {
                            SourceBadge(e: item.entry, size: 28)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title).lineLimit(1).font(.ui(14, .medium))
                                Text(item.reason.isEmpty ? (item.entry.site.isEmpty ? item.entry.app : item.entry.site) : item.reason)
                                    .lineLimit(1).font(.ui(13)).foregroundStyle(Color.sub)
                            }
                            Spacer(minLength: 0)
                        }.contentShape(Rectangle())
                    }.buttonStyle(TapStyle()).opacity(item.selected ? 1 : 0.64).disabled(unverified)
                    Button {
                        toggle(item.id)
                    } label: {
                        Rune("plus", 15).foregroundStyle(Color.sub).rotationEffect(.degrees(item.selected ? 45 : 0))
                            .frame(width: 28, height: 28)
                            .background(Color.wash, in: Circle())
                            .scaleEffect(pressing == item.id ? 1 - 0.14 * depth : 1)
                    }.buttonStyle(TapStyle()).disabled(unverified).accessibilityLabel(item.selected ? "Remove source" : "Include source")
                }.frame(width: 378, height: 56).opacity(visible).offset(y: (top ? -9 : 9) * (1 - visible)).allowsHitTesting(p > 0.95)
            }
        }
        .padding(.top, top ? 52 : 8)
        .padding(.bottom, top ? 8 : 52)
        .frame(width: size.width, height: size.height, alignment: top ? .top : .bottom)
        .clipShape(shape)
        .overlay(alignment: top ? .top : .bottom) {
            if cue == 0 || !items.isEmpty {
                HStack(spacing: 8) {
                    Button(action: items.isEmpty ? edit : menu) {
                        HStack(spacing: 8) {
                            if status.working {
                                ProgressView().controlSize(.small).frame(width: 23, height: 23)
                            } else if n > 0 {
                                BadgeStack(items: on.map(\.entry))
                            } else {
                                AthrenMark().frame(width: 23, height: 23)
                            }
                            if status.offer != nil {
                                Text(Self.keys).font(.ui(11, .semibold)).padding(.horizontal, 5).frame(height: 22)
                                    .background(Color.wash, in: RoundedRectangle(cornerRadius: 5))
                                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.rule, lineWidth: 0.8)).fixedSize()
                            }
                            Text(label).font(.ui(14, .medium)).lineLimit(1).truncationMode(.tail).contentTransition(.numericText())
                            if opens {
                                Rune("chevron-down", 14).rotationEffect(.degrees(180 * (top ? progress : 1 - progress)))
                                    .foregroundStyle(Color.sub)
                            }
                        }.contentShape(Rectangle())
                            .scaleEffect(pressing == "menu" ? 1 - 0.03 * depth : 1)
                    }.buttonStyle(TapStyle()).disabled(!opens)
                        .accessibilityLabel(
                            status.offer != nil ? status.text : opens ? (p > 0.5 ? "Collapse references" : "Show references") : label)
                    Spacer(minLength: 0)
                    if undo && p > 0.75 {
                        Button(action: edit) { Text("Sources").font(.ui(14, .medium)).padding(.horizontal, 4).frame(height: 32) }.buttonStyle(
                            TapStyle()
                        ).opacity((p - 0.75) * 4)
                    }
                    if !status.working {
                        Button(action: apply) {
                            Text(title).font(.ui(14, .medium)).fixedSize()
                                .padding(.horizontal, 12).frame(height: 32)
                                .background(RaisedFace(surface: .pale, depth: pressing == "apply" ? depth : 0))
                                .scaleEffect(pressing == "apply" ? 1 - 0.04 * depth : 1)
                        }.buttonStyle(TapStyle())
                    }
                    Button(action: dismiss) { Rune("x", 14).frame(width: 22, height: 32).foregroundStyle(Color.sub) }.buttonStyle(TapStyle())
                        .accessibilityLabel("Dismiss")
                }.padding(.leading, 16).padding(.trailing, 10)
                    // Keep the label on one layout throughout the reveal. Reflowing
                    // every frame would briefly truncate it at several different letters.
                    .frame(width: barWidth, height: 52)
                    .scaleEffect(size.width / barWidth)
                    .frame(width: size.width, height: min(52, size.height))
                    .background(Color.paper)
                    .overlay(alignment: top ? .bottom : .top) { Rectangle().fill(Color.rule.opacity(p)).frame(height: 0.7) }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .opacity(max(0, 1 - 2.5 * cue))
                    .allowsHitTesting(cue == 0)
                    .accessibilityHidden(cue > 0)
            }
        }
        .overlay {
            if cue > 0 {
                HStack(spacing: 8) {
                    AthrenMark().frame(width: 20, height: 20)
                    Text("Match found").font(.ui(13.5, .medium))
                }.fixedSize().opacity(min(1, max(0, (cue - 0.4) * 2.5))).allowsHitTesting(false)
            }
        }
        .foregroundStyle(Color.ink)
        .background {
            shape.fill(Color.paper)
                .shadow(color: .black.opacity(0.09), radius: 1.5, y: 1)
                .shadow(color: .black.opacity(0.06), radius: 7, y: 6)
                .shadow(color: .black.opacity(0.08), radius: 21, y: 16)
        }
        .overlay(shape.strokeBorder(contrast == .increased ? Color.muted : .black.opacity(0.065), lineWidth: 0.8))
    }
}
