import AppKit
import Carbon

// A reply box that hides its text from AXValue, as WhatsApp's Mac composer does (Catalyst, 19 Dec): AXValue nil, a
// character count and AXStringForRange, the selected-text write refused. "busy": it handles Cmd+V 600 ms late, as a busy
// app does. Lab guest only (Tests/VM/Terminal/ReplyBoxes.swift).
final class HiddenBox: NSTextView {
    var busy = false
    override func accessibilityValue() -> String? { nil }
    override func accessibilityNumberOfCharacters() -> Int { (string as NSString).length }
    override func accessibilityString(for range: NSRange) -> String? {
        guard NSMaxRange(range) <= (string as NSString).length else { return nil }
        return (string as NSString).substring(with: range)
    }
    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        if selector == #selector(setAccessibilitySelectedText(_:)) || selector == #selector(setAccessibilityValue(_:)) { return false }
        return super.isAccessibilitySelectorAllowed(selector)
    }
    override func setAccessibilitySelectedText(_ text: String?) {}
    // Refused at the attribute level too, so an accessibility write fails as WhatsApp's does.
    override func accessibilityIsAttributeSettable(_ attribute: NSAccessibility.Attribute) -> Bool {
        [.selectedText, .value].contains(attribute) ? false : super.accessibilityIsAttributeSettable(attribute)
    }
    override func accessibilitySetValue(_ value: Any?, forAttribute attribute: NSAccessibility.Attribute) {
        if [.selectedText, .value].contains(attribute) { return }
        super.accessibilitySetValue(value, forAttribute: attribute)
    }
    override func setAccessibilityValue(_ value: Any?) {}
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard busy, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
              event.charactersIgnoringModifiers == "v" else { return super.performKeyEquivalent(with: event) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.paste(nil) }
        return true
    }
}

// A part of WhatsApp's window without words of its own: the list of messages, or a picture opened over the message box.
final class Named: NSView {
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
}

// A Catalyst message has a description and no AXValue.
final class Bubble: NSView {
    var words = ""
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { words }
    override func accessibilityValue() -> Any? { nil }
    override func draw(_ dirtyRect: NSRect) { (words as NSString).draw(in: bounds) }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
// Cmd+V and Cmd+Z reach a text view through the Edit menu, as in any real app.
let menu = NSMenu(), appItem = NSMenuItem(), editItem = NSMenuItem(), edit = NSMenu(title: "Edit")
edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
editItem.submenu = edit
menu.addItem(appItem); menu.addItem(editItem)
app.mainMenu = menu
// "above": on a screen above the main one, where every y is negative. AppKit would pull a window back to the screen there is.
final class Free: NSWindow { override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame } }
let above = CommandLine.arguments.dropFirst().first == "above"
let window = Free(contentRect: .init(x: 200, y: 200, width: 560, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
window.title = "Reply box fixture"
window.isReleasedWhenClosed = false
let chat = CommandLine.arguments.dropFirst().first == "whatsapp"
let box = HiddenBox(frame: NSRect(x: chat ? 200 : 24, y: 24, width: chat ? 336 : 512, height: 120))
if chat {
    func bubble(_ label: String, _ y: CGFloat, sidebar: Bool = false) {
        let line = Bubble(frame: NSRect(x: sidebar ? 8 : 200, y: y, width: sidebar ? 140 : 336, height: 24))
        line.words = label
        line.setAccessibilityIdentifier("WAMessageBubble.\(Int(y))")
        window.contentView?.addSubview(line)
    }
    bubble("Message, sidebar only, 14:49, Received from Kai", 258, sidebar: true)
    // "long" and a number: a chat longer than its window, which opens that many messages above the newest. The wheel moves it.
    let arguments = CommandLine.arguments
    var above = arguments.firstIndex(of: "long").map { Int(arguments[$0 + 1])! } ?? 0
    func showLong() {
        window.contentView?.subviews.filter { $0 is Bubble && $0.frame.minX > 100 }.forEach { $0.removeFromSuperview() }
        for row in 0..<10 {
            let n = 39 - above - row, time = "13:\(n + 10)"
            bubble(n == 39 ? "Message, which part comes first?, 14:52, Received from Pat" : n % 3 == 2 ? "Your message, note \(n) about the hall, \(time), Sent to Pat, Read"
                   : "Message, question \(n) about the hall, \(time), Received from Pat", CGFloat(198 + 28 * row))
        }
    }
    if arguments.contains("long") {
        window.setContentSize(NSSize(width: 560, height: 520))
        window.setFrameOrigin(NSPoint(x: 200, y: 200)) // It grew downwards, with its box under the Dock.
        _ = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            if event.scrollingDeltaY != 0 { above = min(30, max(0, above + (event.scrollingDeltaY > 0 ? 1 : -1))); showLong() }
            return nil
        }
    }
    func showChat() {
        if arguments.contains("long") { return showLong() }
        bubble("Your message, got the slides, 14:50, Sent to Pat, Read", 254)
        // "plain": nothing private in the chat, so its reply may be prepared before the tap.
        if !CommandLine.arguments.contains("plain") { bubble("Message, wifi password: synthetic772, 14:51, Received from Pat", 226) }
        if CommandLine.arguments.contains("mine") { bubble("Your message, the live demo comes first, 14:52, Sent to Pat", 226) }
        else { bubble("Message, which part comes first?, 14:52, Received from Pat", CommandLine.arguments.contains("plain") ? 226 : 198) }
        // The newest message is one Recall cannot read out, or a voice note.
        if CommandLine.arguments.contains("secret") { bubble("Message, wifi password: synthetic772, 14:53, Received from Pat", 198) }
        if CommandLine.arguments.contains("voice") { bubble("Voice message, Length: 0 minutes, 9 seconds, 14:53, Not played", 198) }
    }
    if CommandLine.arguments.contains("late") {
        var waiting = true
        _ = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            if waiting, event.keyCode == kVK_RightOption, !event.modifierFlags.contains(.option) {
                waiting = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { showChat() }
            }
            return event
        }
    } else { showChat() }
    // "stalls": WhatsApp is busy for 0.2 s right after the tap. "hangs": for longer than Recall waits for one answer.
    let hangs = CommandLine.arguments.contains("hangs")
    if hangs || CommandLine.arguments.contains("stalls") {
        _ = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            if event.keyCode == kVK_RightOption, !event.modifierFlags.contains(.option) { Thread.sleep(forTimeInterval: hangs ? 0.4 : 0.2) }
            return event
        }
    }
    let other = NSTextField(string: "private input 884")
    other.frame = NSRect(x: 200, y: 158, width: 336, height: 24)
    window.contentView?.addSubview(other)
    var pastes = 0, returns = 0
    _ = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        if event.keyCode == kVK_ANSI_V && event.modifierFlags.contains(.command) { pastes += 1 }
        if event.keyCode == kVK_Return || event.keyCode == kVK_ANSI_KeypadEnter { returns += 1 }
        box.setAccessibilityIdentifier("pastes-\(pastes)-returns-\(returns)")
        // Return sends, as in WhatsApp: the box empties at once and the message shows a moment later.
        if event.keyCode == kVK_Return, CommandLine.arguments.contains("plain") {
            let text = box.string
            box.string = ""
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { bubble("Your message, \(text), 14:53, Sent to Pat", 198) }
            return nil
        }
        return event
    }
} else {
    let line = NSTextField(labelWithString: "Sam: are we still on for tuesday?")
    line.frame = NSRect(x: 24, y: 220, width: 500, height: 24)
    window.contentView?.addSubview(line)
    if above {
        let under = NSTextField(labelWithString: "Kai: another conversation, under the box")
        under.frame = NSRect(x: 24, y: 0, width: 500, height: 22)
        window.contentView?.addSubview(under)
        window.setFrameOrigin(NSPoint(x: 200, y: (NSScreen.screens.first?.frame.maxY ?? 0) + 400))
    }
}
box.busy = CommandLine.arguments.contains("busy")
box.font = .systemFont(ofSize: 16)
box.allowsUndo = true
box.isAutomaticTextReplacementEnabled = false
box.isAutomaticQuoteSubstitutionEnabled = false
box.string = chat ? CommandLine.arguments.dropFirst(2).first ?? "" : "tues?"
box.setAccessibilityLabel("Message")
window.contentView?.addSubview(box)
window.makeKeyAndOrderFront(nil)
window.makeFirstResponder(box)
var diary = [Any?]()
// "away": the message box does not have the keyboard, as after a click on a message. "away-search": the search box has it, which is a
// text area too. "away-covered": an opened picture lies over the message box. The names are the ones WhatsApp gives Accessibility (27.1.19).
if let away = CommandLine.arguments.first(where: { $0.hasPrefix("away") }) {
    let list = Named(frame: NSRect(x: 200, y: 150, width: 336, height: 150)), search = NSTextView(frame: NSRect(x: 8, y: 170, width: 140, height: 24))
    list.setAccessibilityIdentifier("ChatMessagesTableView")
    search.setAccessibilityIdentifier("TokenizedSearchBar_TextView")
    box.setAccessibilityIdentifier("ChatBar_ComposerTextView")
    window.contentView?.addSubview(list, positioned: .below, relativeTo: nil)
    window.contentView?.addSubview(search)
    if away == "away-covered" { window.contentView?.addSubview(Named(frame: box.frame.insetBy(dx: -8, dy: -8))) }
    window.makeFirstResponder(away == "away-search" ? search : nil)
    // It writes down by itself what reaches it: the tap key going down and up, typed or pasted text in the message box ("text") or in
    // another box ("text-elsewhere"), and the keyboard coming to the message box ("keyboard") or leaving it. What comes in while it
    // hangs stands here once it goes on. Text set by its own code would not.
    if let path = ProcessInfo.processInfo.environment["RECALL_BOX_DIARY"] {
        func note(_ what: String) {
            guard let file = FileHandle(forWritingAtPath: path) else { return }
            file.seekToEndOfFile(); file.write(Data((what + "\n").utf8)); try? file.close()
        }
        diary = [NotificationCenter.default.addObserver(forName: NSText.didChangeNotification, object: nil, queue: nil) { note($0.object as? NSTextView === box ? "text" : "text-elsewhere") },
                 window.observe(\.firstResponder) { window, _ in note(window.firstResponder === box ? "keyboard" : "keyboard-elsewhere") },
                 NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                     if event.keyCode == kVK_RightOption { note(event.modifierFlags.contains(.option) ? "down" : "up") }
                     return event
                 }]
    }
}
box.setSelectedRange(NSRange(location: box.string.utf16.count, length: 0))
app.activate(ignoringOtherApps: true)
Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { _ in app.terminate(nil) }
app.run()
