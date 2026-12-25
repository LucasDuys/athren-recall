import SwiftUI

// The first win: a made-up chat, and a reply that is there as soon as the key goes up. Nothing is read, sent or saved,
// and no model is asked: message and reply are fixed.
enum SampleChat {
    // The same few words on every screen that shows a chat.
    static let message = "Which day?", reply = "Thursday!"
}

struct ChatSample: View {
    let key: ReplyKey
    var replied: Bool
    // nil: only to look at.
    var tap: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) var reduce

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(SampleChat.message).font(.ui(16)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16).padding(.vertical, 13)
                .background(Color.paper, in: UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 5, bottomTrailingRadius: 18, topTrailingRadius: 18, style: .continuous))
                .padding(.trailing, 54)
            HStack(spacing: 2) {
                if replied { Text(SampleChat.reply).font(.ui(16)).transition(.opacity) }
                Rectangle().fill(Color.steel).frame(width: 1.5, height: 21).accessibilityHidden(true)
                Spacer(minLength: 0)
            }.frame(height: 50).padding(.horizontal, 16)
                .background(Color.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.steel.opacity(tap == nil && !replied ? 0.25 : 0.7), lineWidth: 1.2))
                .accessibilityElement(children: .ignore).accessibilityLabel("Reply box").accessibilityValue(replied ? SampleChat.reply : "Empty")
            KeyPicture(key: key, tap: tap).padding(.top, 20)
        }.frame(maxWidth: 420).padding(28)
            .animation(reduce ? nil : .easeOut(duration: 0.1), value: replied)
            .background { if let tap { SampleKey(key: key, fill: tap).id(key.id) } }
    }
}

// The keys around the one to tap, so nobody has to look for "right Option". Clicking it does the same.
private struct KeyPicture: View {
    let key: ReplyKey
    var tap: (() -> Void)?

    var body: some View {
        HStack(spacing: 7) {
            if key.id == "right_option_tap" || key.id == "right_option" {
                cap("", wide: true)
                cap("⌘")
                pick("⌥")
                cap("◀"); cap("▼"); cap("▶")
            } else {
                ForEach(key.codes.count > 1 && key.flag == .option ? ["⌃", "⌥", "⌘"] : ["fn", "⌃", "⌥"], id: \.self) { name in
                    if name == (key.flag == .control ? "⌃" : "⌥") { pick(name) } else { cap(name) }
                }
                cap("", wide: true)
            }
        }.frame(maxWidth: .infinity)
    }
    private func cap(_ name: String, wide: Bool = false) -> some View {
        Text(name).font(.ui(15, .medium)).foregroundStyle(Color.muted)
            // The space bar gives way in a narrow picture.
            .frame(minWidth: wide ? 24 : 38, maxWidth: wide ? 118 : 42).frame(height: 44)
            .background { RaisedFace(surface: .pale) }.opacity(0.75).accessibilityHidden(true)
    }
    private func pick(_ name: String) -> some View {
        Button { tap?() } label: {
            Text(name).font(.ui(20, .medium)).foregroundStyle(Color.keyText)
                .frame(width: 52, height: 48).background { RaisedFace(surface: .solid) }.contentShape(Rectangle())
        }.buttonStyle(TapStyle()).disabled(tap == nil).accessibilityLabel("Tap " + key.name)
    }
}

// The practice shortcut belongs only to this window.
// The normal global monitor sees only other apps. No permission or writer is needed here.
struct SampleKey: NSViewRepresentable {
    let key: ReplyKey
    let fill: () -> Void

    final class Receiver: NSView {
        var monitor: Any?
        var gesture = ModifierTap()
        var action: (() -> Void)?
    }

    func makeNSView(context: Context) -> Receiver {
        let view = Receiver()
        let key = key
        view.monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown]) { [weak view] event in
            guard let view, let window = view.window, (event.window ?? NSApp.keyWindow) === window else { return event }
            let flags = event.type == .flagsChanged
            if key.feed(&view.gesture, flagsChanged: flags, code: flags ? event.keyCode : 0, flags: event.modifierFlags,
                        raw: event.modifierFlags.rawValue, at: Date().ms) { view.action?() }
            return event
        }
        return view
    }
    func updateNSView(_ view: Receiver, context: Context) { view.action = fill }
    static func dismantleNSView(_ view: Receiver, coordinator: ()) {
        if let monitor = view.monitor { NSEvent.removeMonitor(monitor) }
        view.action = nil
    }
}
