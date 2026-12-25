import AppKit
import CryptoKit

// Model an editor that consumes images in a separate tray and exposes only
// the typed text to Recall. The test driver can verify or clear the tray.
final class PromptField: NSTextView {
    let clear = NSButton()
    private var images: [NSImage] = []
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
            event.charactersIgnoringModifiers == "v" else { return super.performKeyEquivalent(with: event) }
        paste(nil)
        return true
    }
    override func paste(_ sender: Any?) {
        guard let image = NSImage(pasteboard: .general) else { super.paste(sender); return }
        images.append(image)
        updateTray()
    }
    @objc func clearImages() {
        images.removeAll()
        updateTray()
    }
    private func updateTray() {
        clear.title = "Clear images (\(images.count))"
        let proof = images.compactMap(\.tiffRepresentation).map { Data(SHA256.hash(data: $0)).base64EncodedString() }
        clear.setAccessibilityHelp(proof.joined(separator: ","))
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(
    contentRect: .init(x: 160, y: 220, width: 590, height: 214), styleMask: [.titled, .closable], backing: .buffered, defer: false)
window.title = "Recall · Local insertion test"
window.isReleasedWhenClosed = false
let view = PromptField(frame: NSRect(x: 24, y: 24, width: 542, height: 124))
view.font = .systemFont(ofSize: 16)
view.isAutomaticTextReplacementEnabled = false
view.isAutomaticQuoteSubstitutionEnabled = false
view.textContainerInset = NSSize(width: 8, height: 8)
view.string = ""
view.setAccessibilityLabel("Prompt")
window.contentView?.addSubview(view)
view.clear.target = view
view.clear.action = #selector(PromptField.clearImages)
view.clear.refusesFirstResponder = true
view.clear.frame = NSRect(x: 24, y: 158, width: 170, height: 30)
view.clearImages()
window.contentView?.addSubview(view.clear)
// Something to click that is not the draft, like a terminal's own controls.
let run = NSButton(title: "Run", target: nil, action: nil)
run.frame = NSRect(x: 490, y: 158, width: 76, height: 30)
run.refusesFirstResponder = true
window.contentView?.addSubview(run)
window.orderFront(nil)
window.makeFirstResponder(view)
let lifetime = CommandLine.arguments.dropFirst().first.flatMap(Double.init) ?? 24
let timer = Timer.scheduledTimer(withTimeInterval: lifetime, repeats: false) { _ in app.terminate(nil) }
app.run()
