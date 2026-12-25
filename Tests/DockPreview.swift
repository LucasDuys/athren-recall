import AppKit
import SwiftUI

// Renders Doug's island off-screen to PNGs with fixture references, on a drawn 1512 x 982 MacBook screen like the
// prototype's (menu bar, notch, a terminal with the prompt, a page behind). No window, no keychain, no capture: run from
// the repository root, output in .work/dock/.
@main @MainActor enum DockPreview {
    static let rings = [
        DockRing(id: "motion", title: "Sidebar collapse", icon: .motion, fit: 0.91, label: "91%", sure: "91%", seen: "12:41", included: true),
        DockRing(id: "ops", title: "Layout animations", icon: .page, fit: 0.84, label: "84%", sure: "84%", seen: "11:58", included: true),
        DockRing(id: "shot", title: "Nav, v3", icon: .shot, fit: 0.38, label: "38%", sure: "38%", seen: "Yesterday", included: false),
    ]
    static let size = CGSize(width: 1512, height: 982)
    // The prototype's Mac: a 32-point menu bar with a 200-point notch at its centre.
    static func screen(notch: Bool) -> IslandScreen {
        IslandScreen(size: size, visible: CGRect(x: 0, y: 32, width: 1512, height: 950), notch: notch ? CGRect(x: 656, y: 0, width: 200, height: 32) : nil)
    }
    // The caret at the end of the prompt in the drawn terminal.
    static let caret = CGPoint(x: 392, y: 775)

    struct Scene: View {
        let state: DockState
        let hover: String?
        let dark: Bool
        var home = IslandHome.notch
        var notch = true
        var body: some View {
            let hovering = DockHover()
            hovering.id = hover
            return ZStack(alignment: .topLeading) {
                LinearGradient(colors: dark ? [Color(0x253B48), Color(0x15232A)] : [Color(0xB9CCD6), Color(0xE4E9EC)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Rectangle().fill(.black.opacity(dark ? 0.28 : 0.06)).frame(height: 32)
                Text("Ghostty   File   Edit   View   Window   Help").font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(dark ? .white : .black).position(x: 190, y: 16)
                // A page behind, and the terminal with the prompt in front.
                RoundedRectangle(cornerRadius: 12).fill(Color.white).frame(width: 960, height: 770)
                    .overlay(alignment: .top) { Rectangle().fill(Color(0xDFE2E6)).frame(height: 40) }
                    .shadow(color: .black.opacity(0.35), radius: 30, y: 20).offset(x: 470, y: 60)
                RoundedRectangle(cornerRadius: 12).fill(Color(0x1C1D1F)).frame(width: 786, height: 600)
                    .overlay(alignment: .bottomLeading) {
                        Text("> use that animation on the sidebar").font(.system(size: 13.5, design: .monospaced)).foregroundStyle(Color(0xD9D9D6))
                            .padding(.horizontal, 14).frame(width: 750, height: 40, alignment: .leading)
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(0x5D5D5A))).padding(18).padding(.bottom, 32)
                    }
                    .shadow(color: .black.opacity(0.42), radius: 35, y: 24).offset(x: 84, y: 236)
                IslandView(state: state, home: home, screen: DockPreview.screen(notch: notch), hover: hovering, gaze: DockPreview.caret, still: true)
                // The hardware notch: nothing shows under it.
                if notch {
                    IslandShape(rect: CGRect(x: 656, y: 0, width: 200, height: 32), radius: 9, attached: true).fill(Color.black)
                }
            }
            .frame(width: DockPreview.size.width, height: DockPreview.size.height, alignment: .topLeading)
            .clipped()
            .environment(\.colorScheme, dark ? .dark : .light)
        }
    }

    // A synthetic page: bar, sidebar, lines of text and one coloured button. Never a real screen.
    static func page(_ accent: NSColor) -> Data {
        let image = NSImage(size: NSSize(width: 640, height: 400), flipped: true) { r in
            NSColor.white.setFill(); r.fill()
            NSColor(white: 0.95, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: 640, height: 44).fill(); NSRect(x: 0, y: 44, width: 150, height: 356).fill()
            NSColor(white: 0.82, alpha: 1).setFill()
            for i in 0..<6 { NSBezierPath(roundedRect: NSRect(x: 18, y: 64 + i * 30, width: 100 - i % 3 * 18, height: 10), xRadius: 5, yRadius: 5).fill() }
            for i in 0..<7 { NSBezierPath(roundedRect: NSRect(x: 180, y: 74 + i * 34, width: 400 - i % 4 * 60, height: 12), xRadius: 6, yRadius: 6).fill() }
            accent.setFill(); NSBezierPath(roundedRect: NSRect(x: 180, y: 330, width: 120, height: 36), xRadius: 18, yRadius: 18).fill()
            return true
        }
        return NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .jpeg, properties: [.compressionFactor: 0.8])!
    }
    static func clipFrames() -> [Data] {
        (0..<6).map { i in
            let image = NSImage(size: NSSize(width: 640, height: 400), flipped: true) { r in
                NSColor(red: 0.96, green: 0.95, blue: 0.93, alpha: 1).setFill(); r.fill()
                NSColor(white: 0.8, alpha: 1).setStroke()
                let track = NSBezierPath(); track.move(to: NSPoint(x: 60, y: 300)); track.curve(to: NSPoint(x: 580, y: 100), controlPoint1: NSPoint(x: 260, y: 300), controlPoint2: NSPoint(x: 380, y: 100))
                track.lineWidth = 4; track.stroke()
                let t = CGFloat(i) / 5, x = 60 + 520 * t, y = 300 - 200 * (t * t * (3 - 2 * t))
                NSColor(red: 0.26, green: 0.55, blue: 0.82, alpha: 1).setFill()
                NSBezierPath(ovalIn: NSRect(x: x - 26, y: y - 26, width: 52, height: 52)).fill()
                return true
            }
            return NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .jpeg, properties: [.compressionFactor: 0.8])!
        }
    }

    // The top edge of several Macs, at the default and "More Space" sizes, in one sheet. The 14-inch
    // More Space notch was measured; the 16-inch has the same pixel density, so the same notch at its own scaling.
    static let macs: [(String, IslandScreen)] = [
        ("14-inch default", 1512, 982, 185, 32), ("14-inch More Space", 1800, 1169, 208, 37),
        ("16-inch default", 1728, 1117, 185, 32), ("16-inch More Space", 2056, 1329, 220, 38),
        ("No notch default", 1440, 900, 0, 24), ("No notch More Space", 1680, 1050, 0, 24),
    ].map { (name: String, w: CGFloat, h: CGFloat, notch: CGFloat, bar: CGFloat) in
        (name, IslandScreen(size: CGSize(width: w, height: h), visible: CGRect(x: 0, y: bar, width: w, height: h - bar),
                            notch: notch == 0 ? nil : CGRect(x: ((w - notch) / 2).rounded(), y: 0, width: notch, height: bar)))
    }
    struct Edge: View {
        let state: DockState, screen: IslandScreen, width: CGFloat, height: CGFloat, zoom: CGFloat
        var body: some View {
            ZStack(alignment: .topLeading) {
                Color(0xB9CCD6)
                Rectangle().fill(Color(0xD3DEE4)).frame(height: screen.visible.minY)
                IslandView(state: state, home: .notch, screen: screen, hover: DockHover(), gaze: CGPoint(x: screen.size.width / 2, y: screen.size.height * 0.8), still: true)
                // The camera housing covers whatever is drawn under it.
                if let notch = screen.notch { IslandShape(rect: notch, radius: 9, attached: true).fill(Color(0x2A2A2A)) }
            }
            .frame(width: screen.size.width, height: screen.size.height, alignment: .topLeading)
            .offset(x: -(screen.size.width - width / zoom) / 2)
            .frame(width: width / zoom, height: height / zoom, alignment: .topLeading).clipped()
            .scaleEffect(zoom, anchor: .topLeading).frame(width: width, height: height, alignment: .topLeading)
        }
    }
    static func sheet(_ states: [(String, DockState)], to file: URL) throws {
        let view = VStack(alignment: .leading, spacing: 14) {
            ForEach(macs, id: \.0) { name, screen in
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(.black)
                    HStack(spacing: 10) {
                        Edge(state: DockState(), screen: screen, width: 460, height: 150, zoom: 1.5)
                        ForEach(states, id: \.0) { Edge(state: $0.1, screen: screen, width: 470, height: 150, zoom: 1) }
                    }
                }
            }
        }.padding(16).background(Color.white)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1.5
        guard let tiff = renderer.nsImage?.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { throw Failure("Could not render the sheet") }
        try png.write(to: file)
    }

    static func main() async throws {
        Assets.register()
        let out = URL(fileURLWithPath: ".work/dock", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let ready = DockState(open: true, rings: rings, card: DockCard(text: "Add 2", keys: true, dismiss: false), phase: "ready")
        var lit = ready
        lit.card?.lit = 1
        let today = [DockToday(id: "Claude Code", offered: 12, added: 7, dismissed: 1), DockToday(id: "Codex", offered: 4, added: 2, dismissed: 0)]
        let added = DockState(open: true, rings: rings, card: DockCard(text: "Inserted", done: true, dismiss: false), phase: "ready")
        let undo = DockState(open: true, rings: rings, card: DockCard(text: "Added 2", done: true, action: "Undo", dismiss: false), phase: "ready")
        let phrase = PhraseOffer(phrase: "we are high up on the concert budget, note what is left", rest: ", note what is left", count: 6, share: 1)
        let seenAt = Date().ms
        let pictured = [
            DockRing(id: "motion", title: "Sidebar collapse", icon: .motion, fit: 0.91, label: "91%", sure: "91%", seen: "12:41", included: true,
                     entry: Entry(at: seenAt, kind: "clip", app: "Google Chrome", title: "Sidebar collapse", source: "screen"),
                     picture: .clip(Self.clipFrames(), [0, 0.125, 0.25, 0.375, 0.5, 0.625])),
            DockRing(id: "ops", title: "Layout animations", icon: .page, fit: 0.84, label: "84%", sure: "84%", seen: "11:58", included: true,
                     entry: Entry(at: seenAt, kind: "page", app: "Google Chrome", title: "Layout animations", url: "https://motion.dev/docs/layout", source: "screen"),
                     picture: .still(Self.page(NSColor(red: 0.26, green: 0.58, blue: 0.78, alpha: 1)))),
            rings[2],
        ]
        let hover = DockState(open: true, rings: pictured, card: DockCard(text: "Add 2", keys: true, dismiss: false), phase: "ready")
        // A reply: Doug thinking while it is written, then his happy beat once it is typed in (Panels.cheer).
        let landed = DockState(open: true, card: DockCard(text: "Inserted", done: true, dismiss: false), phase: "ready")
        let settings = DockState(open: true, settings: DockSettings(), phase: "settings")
        // "Use rob's tweet as the hook", and he saw two or three: a list to click. Before 61 nothing at all came up.
        let posts = [("hooks are half the video", "2h"), ("ran a video model over the old 1974 yeti footage and it looks more real than I expected", "5h"), ("new loading states for our app", "1d")].enumerated().map { i, p in
            DockRing(id: "post\(i)", title: "rob on X: \"\(p.0)\" / X", icon: .page, fit: 0.45, label: p.1, sure: "Maybe", seen: "12:41", included: false)
        }
        let choice = DockState(open: true, rings: Array(posts.prefix(2)), card: DockCard(), phase: "ready", choice: true)
        let choiceThree = DockState(open: true, rings: posts, card: DockCard(), phase: "ready", choice: true), choiceBefore = DockState()
        if let i = CommandLine.arguments.firstIndex(of: "--macs"), CommandLine.arguments.count > i + 1 {
            try sheet([("cue", DockState(open: true, card: DockCard(text: "Match found", dismiss: false), phase: "cue", words: "that animation")),
                       ("ready", ready), ("drafting", .drafting)], to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
            return
        }
        // name, state, hovered ring, home, notch, light and dark
        let shots: [(String, DockState, String?, IslandHome, Bool, Bool)] = [
            ("island-1-rest", DockState(), nil, .notch, true, true),
            ("island-2-cue", DockState(open: true, card: DockCard(text: "Match found", dismiss: false), phase: "cue", words: "that animation"), nil, .notch, true, true),
            ("island-3-working", DockState(open: true, card: DockCard(text: "Matching", working: true, dismiss: false), phase: "working", words: "that animation"), nil, .notch, true, false),
            ("island-4-ready", ready, nil, .notch, true, true),
            ("island-4b-first-tab", lit, nil, .notch, true, false),
            ("island-5-hover", hover, "ops", .notch, true, true),
            ("island-5b-hover-clip", hover, "motion", .notch, true, false),
            ("island-5c-choice", choice, nil, .notch, true, true),
            ("island-5d-choice-three", choiceThree, nil, .right(0.4), true, true),
            ("island-5e-choice-before", choiceBefore, nil, .notch, true, true),
            ("island-6-added", added, nil, .notch, true, true),
            ("island-6b-added-undo", undo, nil, .notch, true, false),
            ("island-7-reply-drafting", .drafting, nil, .notch, true, true),
            ("island-7b-reply-landed", landed, nil, .notch, true, false),
            ("island-8-settings", settings, nil, .notch, true, true),
            ("island-8b-today", DockState(open: true, settings: DockSettings(tab: "today", today: today), phase: "settings"), nil, .notch, true, false),
            ("island-9-phrase", DockState(phrase: phrase, armed: false), nil, .notch, true, false),
            ("island-9b-check-paste", DockState(open: true, rings: rings, card: DockCard(text: "Check paste", action: "Done", dismiss: false), phase: "ready"), nil, .notch, true, false),
            ("nonotch-1-rest", DockState(), nil, .notch, false, true),
            ("nonotch-4-ready", ready, nil, .notch, false, true),
            ("edge-right-rest", DockState(), nil, .right(0.4), true, true),
            ("edge-right-ready", ready, nil, .right(0.4), true, true),
            ("edge-right-hover", hover, "ops", .right(0.4), true, false),
            ("edge-right-drafting", .drafting, nil, .right(0.4), true, false),
            ("edge-right-settings", settings, nil, .right(0.4), true, false),
            ("edge-left-rest", DockState(), nil, .left(0.45), true, false),
            ("edge-left-ready", ready, nil, .left(0.45), true, true),
            ("edge-left-hover", hover, "ops", .left(0.45), true, false),
            ("edge-bottom-rest", DockState(), nil, .bottom(0.5), true, false),
            ("edge-bottom-ready", ready, nil, .bottom(0.5), true, true),
            ("edge-bottom-added", added, nil, .bottom(0.5), true, false),
            ("edge-bottom-hover", hover, "ops", .bottom(0.5), true, false),
            ("edge-bottom-drafting", .drafting, nil, .bottom(0.5), true, false),
        ]
        var count = 0
        for (name, state, hovered, home, notch, both) in shots {
            for dark in both ? [true, false] : [true] {
                var image: NSImage?
                NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
                    let renderer = ImageRenderer(content: Scene(state: state, hover: hovered, dark: dark, home: home, notch: notch))
                    renderer.scale = 2
                    image = renderer.nsImage
                }
                guard let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                    let png = rep.representation(using: .png, properties: [:])
                else { throw Failure("Could not render \(name)") }
                try png.write(to: out.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
                count += 1
            }
        }
        // Website marks as the dashboard draws them: Gmail keeps its colours, the rest take the text colour.
        let marks = HStack(spacing: 18) {
            ForEach(["https://mail.google.com/mail/u/0", "https://app.slack.com/client", "https://github.com/x"], id: \.self) { url in
                SourceBadge(e: Entry(kind: "page", app: "Google Chrome", title: "Visit", url: url, source: "screen"), size: 30)
            }
        }.padding(20).background(Color.sheet)
        let renderer = ImageRenderer(content: marks)
        renderer.scale = 3
        if let tiff = renderer.nsImage?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
            let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: out.appendingPathComponent("marks.png"))
        }
        // The text a double Tab inserts, for a page, a window with no link, and a button.
        let now = Date().ms
        var page = Reference(entry: Entry(at: now - 300_000, kind: "page", app: "Google Chrome", title: "Tandem Ops · Sidebar",
                                          url: "https://ops.tandem.local/sidebar", source: "screen"), reason: "")
        page.label = "that sidebar"
        var window = Reference(entry: Entry(at: now - 600_000, kind: "screen", app: "Ghostty", title: "Mac app pre-launch validation",
                                            source: "screen"), reason: "")
        window.label = "this entirely local it woul"; window.quote = "◑ Mac app pre-launch validation · tab"
        var button = Reference(entry: Entry(at: now - 60_000, kind: "click", app: "Google Chrome", title: "Billing settings", text: "Export details",
                                            url: "https://app.example.org/billing", source: "screen"), reason: "")
        button.label = "this button"
        for (i, r) in [page, window, button].enumerated() { r.entry.id == 0 ? () : (); print("\(i + 1). " + Draft.line(r)) }
        print("---- terminal")
        print(Draft.compose("make the sidebar move like that", [page, button].map { var r = $0; r.selected = true; return r }, terminal: true, screenshots: false))
        print("Rendered \(count) island frames to \(out.path)")
    }
}
