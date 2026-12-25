import AppKit
import SwiftUI
import CoreText

enum Assets {
    static var root: URL {
        if let root = Bundle.main.resourceURL,
            FileManager.default.fileExists(atPath: root.appendingPathComponent("Fonts/Inter-Latin.woff2").path)
        {
            return root
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources")
    }
    static let runes: [String: NSImage] = {
        let path = root.appendingPathComponent("Rune")
        var symbols = [String: NSImage]()
        for url in (try? FileManager.default.contentsOfDirectory(at: path, includingPropertiesForKeys: nil)) ?? []
        where url.pathExtension == "svg" {
            if let img = NSImage(contentsOf: url) {
                img.isTemplate = true
                symbols[url.deletingPathExtension().lastPathComponent] = img
            }
        }
        return symbols
    }()
    static let menuMark: NSImage? = {
        guard let icon = NSImage(contentsOf: root.appendingPathComponent("Brand/cream.svg")) else { return nil }
        icon.size = NSSize(width: 21, height: 18.375)
        icon.isTemplate = true
        return icon
    }()
    static func register() {
        _ = WebsiteMarks.icons
        for file in ["Inter-Latin", "JetBrainsMono-Latin"] {
            CTFontManagerRegisterFontsForURL(root.appendingPathComponent("Fonts/" + file + ".woff2") as CFURL, .process, nil)
        }
    }
}

extension Font {
    // macOS SwiftUI ignores Dynamic Type. Exercise fit at larger sizes
    // only in the isolated controls test, leaving user preferences alone.
    private static func points(_ size: CGFloat) -> CGFloat {
        #if RECALL_LARGE_TEXT_TEST
            size * (size >= 19 ? 1.08 : 1.15)
        #else
            size
        #endif
    }
    static func ui(_ size: CGFloat = 14, _ weight: Font.Weight = .regular) -> Font {
        let face = weight == .regular ? "Inter-Regular" : weight == .bold ? "Inter-Regular_SemiBold" : "Inter-Regular_Medium"
        return .custom(face, size: points(size))
    }
    static func digits(_ size: CGFloat = 13) -> Font {
        .custom("JetBrainsMonoRoman-Medium", size: points(size))
    }
}

extension Color {
    init(_ rgb: Int) {
        self.init(red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }
    private static func tone(_ light: Int, _ dark: Int) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let x = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
                return NSColor(
                    srgbRed: CGFloat(x >> 16 & 255) / 255, green: CGFloat(x >> 8 & 255) / 255, blue: CGFloat(x & 255) / 255, alpha: 1)
            })
    }
    // Light: warm paper a touch deeper than white (a user found pure white too light); text a hair darker so
    // contrast holds on it. Dark unchanged.
    static let ink = tone(0x242321, 0xF5F5F7)
    static let sub = tone(0x5A5953, 0xC5C6CB)
    static let muted = tone(0x69675F, 0xA5A7AF)
    static let rule = tone(0xDBD7CE, 0x35363A)
    static let paper = tone(0xFCFAF6, 0x1C1D20)
    static let well = tone(0xE5E1D9, 0x2C2E34)
    static let wash = tone(0xEEEBE4, 0x242529)
    static let sheet = tone(0xF3F0EA, 0x131416)
    static let hover = tone(0xE8E4DC, 0x292B30)
    static let steel = tone(0x315D70, 0xA1D3FA)
    static let tintFill = tone(0xE9EFF1, 0x243648)
    static let signal = tone(0x4294C6, 0x4FAEEC)
    static let danger = tone(0xB2382C, 0xFF9C90)
    static let moss = tone(0x267052, 0x90D5B1)
    static let amber = tone(0xA45B05, 0xF9B868)
    static let graphite = tone(0x403F3C, 0x08090B)
    static let keyFace = tone(0x252422, 0xF2F2F4)
    static let keyText = tone(0xFFFFFF, 0x161719)
    // The edge dock: beige in light, graphite in dark, and the dot it rests as.
    static let dock = tone(0xF2F1ED, 0x08090B)
    static let restDot = tone(0x403F3C, 0xF5F5F7)
}

struct RecordHighlight: ViewModifier {
    let selected: Bool
    let hovered: Bool
    let radius: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let focused = selected || hovered
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .foregroundStyle(focused ? Color.white : Color.ink)
            .environment(\.colorScheme, focused ? .dark : scheme)
            .background {
                // Change the fill and its text together. Fading the fill alone
                // leaves a white title on white during quick filter changes.
                shape.fill(focused ? Color(selected ? 0x141414 : 0x222222) : Color.clear)
                    .overlay(shape.strokeBorder(.white.opacity(scheme == .dark && focused ? 0.23 : 0)))
                    .transaction { $0.animation = nil }
            }
    }
}

struct Backdrop: View {
    var body: some View { Color.wash.allowsHitTesting(false).accessibilityHidden(true) }
}

// macOS material that lets the desktop show through, as in Finder's and Notes' sidebars.
// Content keeps Athren's ink on paper. Reduce Transparency and Increase Contrast get
// Athren's opaque surface instead.
struct NativeMaterial: View {
    @Environment(\.accessibilityReduceTransparency) private var reduce
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if reduce || contrast == .increased {
            Color.sheet
        } else {
            // In light the system's sidebar grey reads cold and near white: a warm veil deepens it a little.
            Effect().allowsHitTesting(false).accessibilityHidden(true)
                .overlay { if scheme == .light { Color(0xE8E2D6).opacity(0.5).allowsHitTesting(false) } }
        }
    }

    private struct Effect: NSViewRepresentable {
        func makeNSView(context: Context) -> NSVisualEffectView {
            let view = NSVisualEffectView()
            view.blendingMode = .behindWindow
            view.material = .sidebar
            view.state = .followsWindowActiveState
            return view
        }
        func updateNSView(_ view: NSVisualEffectView, context: Context) {}
    }
}

struct Rune: View {
    let name: String
    var size: CGFloat
    init(_ name: String, _ size: CGFloat = 16) { self.name = name; self.size = size }
    var body: some View {
        Group {
            if let image = Assets.runes[name] {
                Image(nsImage: image).renderingMode(.template).resizable().interpolation(.high)
            } else {
                Image(systemName: name).resizable().scaledToFit().fontWeight(.medium)
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct AthrenMark: View {
    var singleColor = false
    @Environment(\.colorScheme) var scheme
    var body: some View {
        Canvas { context, size in
            // The two paths in Athren's 128 × 112 symbol. Keep the 1024 px icon vector-sharp.
            context.scaleBy(x: size.width / 128, y: size.height / 112)
            var roof = Path()
            roof.addArc(
                center: CGPoint(x: 60.569805, y: 73.569805), radius: 46,
                startAngle: .degrees(157.733367), endAngle: .degrees(292.266633), clockwise: false)
            roof.closeSubpath()
            context.fill(roof, with: singleColor ? .foreground : .color(scheme == .dark ? Color(0xF2EFE9) : Color(0x201A1A)))
            var pillar = Path()
            pillar.move(to: .init(x: 80, y: 34))
            pillar.addCurve(to: .init(x: 120, y: 74), control1: .init(x: 103, y: 34), control2: .init(x: 120, y: 51))
            pillar.addLine(to: .init(x: 120, y: 103))
            pillar.addLine(to: .init(x: 80, y: 103))
            pillar.closeSubpath()
            context.fill(pillar, with: singleColor ? .foreground : .color(Color(0x79B8D8)))
        }.aspectRatio(128.0 / 112, contentMode: .fit).accessibilityHidden(true)
    }
}

struct AthrenButton: ButtonStyle {
    enum Surface { case solid, pale, clear, remove }
    var surface: Surface = .pale
    var height: CGFloat = 34
    var inset: CGFloat = 12
    func makeBody(configuration: Configuration) -> some View {
        Face(c: configuration, surface: surface, height: height, inset: inset)
    }
    private struct Face: View {
        let c: Configuration
        let surface: Surface
        let height: CGFloat
        let inset: CGFloat
        @State var hovering = false
        @Environment(\.accessibilityReduceMotion) var reduce
        @Environment(\.isEnabled) var enabled
        var body: some View {
            let press = c.isPressed && !reduce
            c.label
                .font(.ui(height >= 38 ? 15 : 14, .medium))
                .tracking(-0.085)
                .foregroundStyle(surface == .solid ? Color.keyText : surface == .remove ? Color.danger : Color.ink)
                .padding(.horizontal, inset).frame(height: height)
                .contentShape(RoundedRectangle(cornerRadius: 12))
                .background { RaisedFace(surface: surface, depth: press ? 1 : 0, hover: hovering ? 1 : 0) }
                .scaleEffect(press ? 0.97 : 1)
                .offset(y: press ? 1 : 0)
                .animation(reduce ? nil : Motion.arrive(press ? 0.09 : 0.16), value: press)
                .animation(reduce ? nil : Motion.arrive(), value: hovering)
                .onHover { hovering = $0 }
                .opacity(enabled ? 1 : 0.43)
        }
    }
}

struct IconAction: View {
    let icon: String
    let label: String
    var kind: AthrenButton.Surface
    var size: CGFloat
    let action: () -> Void
    init(_ icon: String, _ label: String, _ kind: AthrenButton.Surface = .clear, size: CGFloat = 32, action: @escaping () -> Void) {
        self.icon = icon; self.label = label; self.kind = kind; self.size = size; self.action = action
    }
    var body: some View {
        Button(action: action) { Rune(icon, 16).frame(width: size) }
            .buttonStyle(AthrenButton(surface: kind, height: size, inset: 0)).accessibilityLabel(label).help(label)
    }
}

struct Segment: Identifiable, Hashable {
    let id: String
    let label: String
    let icon: String
    init(_ value: String, _ label: String, _ icon: String = "") { id = value; self.label = label; self.icon = icon }
}

struct Switcher: View {
    let items: [Segment]
    @Binding var choice: String
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) var reduce

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items) { item in
                let selected = item.id == choice
                Button {
                    if !selected { choice = item.id }
                } label: {
                    HStack(spacing: 6) {
                        if !item.icon.isEmpty { Rune(item.icon, 14) }
                        Text(item.label).lineLimit(1).fixedSize()
                    }.font(.ui(13, .medium)).foregroundStyle(selected ? Color.ink : Color.sub)
                        .padding(.horizontal, 12).frame(height: 29)
                        .contentShape(Capsule())
                        .background {
                            if selected {
                                Capsule().fill(Color.paper)
                                    .shadow(color: .black.opacity(0.10), radius: 1.2, y: 1)
                                    .matchedGeometryEffect(id: "selected", in: selection)
                            }
                        }
                }.buttonStyle(TapStyle()).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.padding(3).background(Color.well, in: Capsule())
            .animation(reduce ? nil : Motion.spring, value: choice)
    }
}

enum WebsiteMarks {
    // Exact, finite aliases. Visiting a new host can never grow this table
    // or trigger disk, browser-profile or network access while scrolling.
    private static let sites = [
        "github.com": "github", "gist.github.com": "github", "docs.github.com": "github", "gitlab.com": "gitlab",
        "x.com": "x", "twitter.com": "x", "mobile.twitter.com": "x", "youtube.com": "youtube", "youtu.be": "youtube",
        "mail.google.com": "gmail", "slack.com": "slack", "app.slack.com": "slack", "notion.so": "notion",
        "notion.com": "notion", "stackoverflow.com": "stackoverflow", "google.com": "google",
        "docs.google.com": "googledocs", "drive.google.com": "googledrive", "calendar.google.com": "googlecalendar",
        "linkedin.com": "linkedin", "figma.com": "figma", "vercel.com": "vercel", "claude.ai": "claude",
        "openai.com": "openai", "chatgpt.com": "openai", "linear.app": "linear", "discord.com": "discord",
        "reddit.com": "reddit", "rust-lang.org": "rust", "doc.rust-lang.org": "rust", "anthropic.com": "anthropic",
        "bsky.app": "bluesky", "apple.com": "apple", "developer.apple.com": "apple", "developer.mozilla.org": "mdnwebdocs",
        "web.whatsapp.com": "whatsapp", "dropbox.com": "dropbox",
    ]
    static let icons: [String: NSImage] = {
        var result = [String: NSImage]()
        for name in Set(sites.values) {
            // A site with a colour version (Gmail) keeps its own colours; the rest take the text colour.
            let color = NSImage(contentsOf: Assets.root.appendingPathComponent("Sites/\(name)-color.svg"))
            guard let icon = color ?? NSImage(contentsOf: Assets.root.appendingPathComponent("Sites/\(name).svg")) else { continue }
            icon.isTemplate = color == nil
            result[name] = icon
        }
        return result
    }()
    static func name(for entry: Entry) -> String? {
        guard !entry.url.isEmpty, ["page", "post", "note", "click", "selection", "mail", "message"].contains(entry.kind) else { return nil }
        return sites[entry.site]
    }
}

struct SourceBadge: View {
    let e: Entry
    var size: CGFloat = 30
    private static var icons = [String: NSImage]()
    private static var missing = Set<String>()
    private static let names = [
        "Codex": "com.openai.codex", "Claude Code": "com.anthropic.claudefordesktop", "Claude": "com.anthropic.claudefordesktop",
        "Google Chrome": "com.google.Chrome", "Safari": "com.apple.Safari", "Terminal": "com.apple.Terminal", "Mail": "com.apple.mail",
        "Cursor": "com.todesktop.230313mzl4w4u92", "WhatsApp": "net.whatsapp.WhatsApp", "ChatGPT": "com.openai.codex",
        "Grok Bot": "com.anysphere.sand",
        "Finder": "com.apple.finder", "Messages": "com.apple.MobileSMS", "Slack": "com.tinyspeck.slackmacgap",
        "Xcode": "com.apple.dt.Xcode", "Ghostty": "com.mitchellh.ghostty", "Visual Studio Code": "com.microsoft.VSCode",
        "Brave Browser": "com.brave.Browser", "Microsoft Edge": "com.microsoft.edgemac", "Notes": "com.apple.Notes",
    ]
    private var native: NSImage? {
        guard let id = Self.names[e.app], !Self.missing.contains(id), !["clip", "voice"].contains(e.kind) else { return nil }
        if let icon = Self.icons[id] { return icon }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { Self.missing.insert(id); return nil }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        Self.icons[id] = img
        return img
    }
    var body: some View {
        Group {
            if let key = WebsiteMarks.name(for: e), let icon = WebsiteMarks.icons[key] {
                Image(nsImage: icon).resizable().scaledToFit()
                    .foregroundStyle(key == "x" ? Color.white : Color.ink)
                    .padding(size * (key == "x" ? 0.21 : 0.105))
                    .background(key == "x" ? Color(0x121212) : .clear, in: RoundedRectangle(cornerRadius: size * 0.25))
            } else if e.app == "Athren Recall" || e.app == "Recall" || e.app == "Athren" || e.site.split(separator: ".").contains("athren") {
                AthrenMark().padding(size * 0.06).offset(x: -size * 0.03, y: -size * 0.05)
            } else if let native {
                Image(nsImage: native).resizable().scaledToFit()
            } else {
                Rune(e.kind == "clip" ? "play" : e.logo, size * 0.54)
                    .foregroundStyle(Color.steel)
                    .frame(width: size * 0.87, height: size * 0.87)
                    .background(
                        LinearGradient(colors: [Color.paper, Color.tintFill], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: size * 0.24)
                    )
                    .overlay(RoundedRectangle(cornerRadius: size * 0.24).strokeBorder(Color.steel.opacity(0.18), lineWidth: 0.75))
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct SearchBar: View {
    @Binding var value: String
    @FocusState var active: Bool
    var placeholder = "Search"
    var focusOnAppear = false
    var body: some View {
        HStack(spacing: 8) {
            Rune("search", 17).foregroundStyle(Color.muted)
            TextField(placeholder, text: $value).textFieldStyle(.plain).focused($active).font(.ui()).onAppear {
                if focusOnAppear { active = true }
            }
            ZStack {
                // Keep the shortcut registered when returning to an earlier search.
                Button("⌘F") { active = true }.buttonStyle(.plain).foregroundStyle(Color.muted)
                    .font(.ui(12, .medium)).keyboardShortcut("f", modifiers: .command).help("Search")
                    .opacity(value.isEmpty ? 1 : 0).accessibilityHidden(!value.isEmpty)
                if !value.isEmpty {
                    Button {
                        value = ""
                    } label: {
                        Rune("x", 14)
                    }.buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }
        }.padding(.horizontal, 11).frame(height: 35).background(Color.wash, in: Capsule())
            .overlay(Capsule().strokeBorder(active ? Color.steel : Color.clear, lineWidth: 1))
    }
}
