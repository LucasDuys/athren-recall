import AppKit

// One visible message pane, an unrelated inbox, an editable draft and two
// deliberately clipped rows. Only the six full rows may reach the index.
final class Document: NSView { override var isFlipped: Bool { true } }
final class Feed: NSScrollView {
    var page = 0
    var stride = 6
    var offset = 0
    var reverse = false
    var log: URL!
    override var acceptsFirstResponder: Bool { true }
    func show(_ step: Int) {
        guard step <= 4 else { return }
        page = step
        let first = offset + (reverse ? 4 - page : page) * stride
        contentView.scroll(to: NSPoint(x: 0, y: CGFloat(first * 64 + 40)))
        reflectScrolledClipView(contentView)
        displayIfNeeded()
        guard contentsMatch(first), let stream = try? FileHandle(forWritingTo: log) else { exit(4) }
        defer { try? stream.close() }
        stream.seekToEndOfFile()
        stream.write(Data("\(page) \(Int64(Date().timeIntervalSince1970 * 1000))\n".utf8))
    }
    private func contentsMatch(_ first: Int) -> Bool {
        guard let doc = documentView else { return false }
        let visible = doc.subviews.enumerated().filter { documentVisibleRect.contains($0.element.frame) }.map(\.offset)
        return visible == Array((first + 1)...(first + 6))
    }
    override func scrollWheel(with event: NSEvent) { show(page + 1) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) { show(page + 1) }
    override func mouseUp(with event: NSEvent) {}
}

let args = CommandLine.arguments
guard (6...8).contains(args.count), FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.recall-lab-ready") else { exit(2) }
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let box = NSWindow(
    contentRect: NSRect(x: 180, y: 210, width: 960, height: 610),
    styleMask: [.titled, .closable], backing: .buffered, defer: false)
box.title = "Local chat fixture"
box.isReleasedWhenClosed = false
let view = box.contentView!
// "labelled": each message keeps its words only in its accessibility description, as WhatsApp's Mac app does.
final class Bubble: NSView {
    var words = ""
    override var isFlipped: Bool { true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { words }
    override func accessibilityValue() -> Any? { nil }
    override func draw(_ dirtyRect: NSRect) {
        (words as NSString).draw(at: NSPoint(x: 0, y: 12), withAttributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.labelColor])
    }
}
// "whatsapp": each bubble is labelled the way WhatsApp's Mac app labels it (19 Dec).
func label(_ text: String, _ rect: NSRect, _ parent: NSView) {
    if args.contains("labelled") || args.contains("whatsapp"), parent is Document {
        let b = Bubble(frame: rect); b.words = text
        if args.contains("repeated") { b.setAccessibilityIdentifier("row-\(parent.subviews.count)") }
        parent.addSubview(b); return
    }
    let v = NSTextField(labelWithString: text)
    v.frame = rect
    v.font = .systemFont(ofSize: 15)
    if args.contains("repeated"), parent is Document { v.setAccessibilityIdentifier("row-\(parent.subviews.count)") }
    parent.addSubview(v)
}
let feed = Feed(frame: NSRect(x: 298, y: 89, width: 630, height: 432))
feed.setAccessibilityLabel("Messages")
feed.hasVerticalScroller = false
feed.hasHorizontalScroller = false
feed.automaticallyAdjustsContentInsets = false
feed.stride = args[2] == "overlap" ? 3 : 6
feed.reverse = args[3] == "reverse"
feed.log = URL(fileURLWithPath: args[4])
feed.offset = args.contains("long") ? 160 : 0
let total = 32 + feed.offset * 2
let document = Document(frame: NSRect(x: 0, y: 0, width: 630, height: total * 64))
let rows = try String(contentsOfFile: args[5], encoding: .utf8).split(separator: "\n")
for i in 0..<total {
    let local = i - feed.offset
    var text = local <= 0 || local > 30 ? "offscreen \(args[1])" : String(rows[local - 1])
    if args.contains("whatsapp") { text = "\u{200E}Message, \(text), 14:\(10 + max(0, local)), \u{200E}Received from Fixture" }
    label(text, NSRect(x: 18, y: i * 64 + 9, width: 590, height: 44), document)
}
feed.documentView = document
view.addSubview(feed)
label("Other conversations", NSRect(x: 16, y: 552, width: 255, height: 23), view)
label("private sidebar \(args[1])", NSRect(x: 16, y: 429, width: 251, height: 45), view)
label("Notes", NSRect(x: 325, y: 551, width: 220, height: 24), view)
let editor = NSTextField(string: "unsent draft \(args[1])")
editor.frame = NSRect(x: 319, y: 28, width: 580, height: 37)
view.addSubview(editor)
box.makeKeyAndOrderFront(nil)
box.makeFirstResponder(feed)
let input = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
    guard event.keyCode == 121 || event.keyCode == 116 else { return event }
    feed.show(feed.page + 1)
    return nil
}
app.activate(ignoringOtherApps: true)
feed.show(0)
app.run()
