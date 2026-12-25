import SwiftUI

// Only render native examples. Nothing from a repository or a saved page is executed.
extension Entry {
    var webSource: Bool { kind == "page" || kind == "post" || kind == "note" && !url.isEmpty }
    var attribution: String {
        if kind == "post", let handle = URL(string: url)?.pathComponents.dropFirst().first, handle != "i" { return "@" + handle }
        return site.isEmpty ? app : site
    }
    var cardTitle: String {
        let linked = parent != nil || title.isEmpty || title == "Reference"
        if !linked { return title }
        if kind == "note" && !text.isEmpty && text != url { return preview }
        if kind == "post" && !text.isEmpty {
            let line = preview.replacingOccurrences(of: url, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty && !line.contains("://") { return line }
        }
        let path = URL(string: url)?.lastPathComponent ?? ""
        if kind == "post" { return "Post by " + attribution }
        if !path.isEmpty { return path.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ") }
        return attribution
    }
    var sampleLabel: String {
        switch kind {
        case "backend": "Flow example"
        case "template": "Layout example"
        case "motion": "Motion example"
        case "interaction": "Interaction example"
        default: "UI example"
        }
    }
}

struct ControlSample: View {
    let entry: Entry
    let active: Bool
    private var symbol: String { entry.patternSymbol }

    var body: some View {
        Group {
            if ["TokenBucket", "TokenBucketRateLimiter"].contains(symbol) {
                bucket
            } else if ["rrfFuse", "retrieve"].contains(symbol) {
                ranking
            } else if ["Timeline", "TraceView"].contains(symbol) {
                trace
            } else if entry.kind == "backend" {
                FlowSample(symbol: symbol, active: active)
            } else {
                control
            }
        }.frame(width: 149, height: 74).font(.ui(10.5, .medium))
            .animation(Motion.spring, value: active)
    }

    @ViewBuilder private var control: some View {
        switch symbol {
        case "OnboardingProgress", "FirstRun":
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    ForEach(0..<4) { i in
                        let done = i <= (active ? 2 : 1)
                        Capsule().fill(done ? Color.ink : Color.clear).frame(width: 26, height: 5)
                            .overlay(Capsule().strokeBorder(done ? Color.clear : Color.sub, style: StrokeStyle(lineWidth: 0.8, dash: [2, 2])))
                    }
                }
                Text(active ? "3   Connect tools" : "2   Workspace").font(.ui(10.5, .semibold)).monospacedDigit()
                if symbol != "OnboardingProgress" {
                    HStack(spacing: 6) {
                        Rune("chevron.left", 10); Spacer(); Text("Skip")
                        Text("Continue").padding(.horizontal, 7).frame(height: 17)
                            .foregroundStyle(Color.keyText).background(Color.keyFace, in: Capsule())
                    }.font(.ui(9.5, .medium))
                }
            }.frame(width: 119).padding(8).background(Color.paper, in: RoundedRectangle(cornerRadius: 9))
        case "Switch", "ThemeToggle", "Toggle", "ToggleGroup", "ThemeSwitch":
            Capsule().fill(active ? Color.steel : Color.muted.opacity(0.55)).frame(width: 64, height: 33)
                .overlay {
                    Circle().fill(.white).shadow(color: .black.opacity(0.24), radius: 1.6, y: 1)
                        .overlay {
                            if symbol == "ThemeToggle" { Rune(active ? "moon.fill" : "sun.max.fill", 14).foregroundStyle(Color(0x25282D)) }
                        }
                        .frame(width: 27, height: 27).offset(x: active ? 15.5 : -15.5)
                }
        case "Checkbox", "Check", "StatusIcon", "Badge", "Consent":
            HStack(spacing: 7) {
                if symbol == "Checkbox" {
                    RoundedRectangle(cornerRadius: 4).fill(active ? Color.steel : Color.paper)
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(active ? Color.steel : Color.rule, lineWidth: 1))
                        .frame(width: 16, height: 16)
                        .overlay { if active { Rune("check", 11).foregroundStyle(Color.paper) } }
                } else {
                    Circle().fill(active ? Color.moss : Color.signal).frame(width: 7, height: 7)
                }
                Text(symbol == "Checkbox" ? "Select all" : active ? "Complete" : "In review").font(.ui(11.5, .medium))
            }.padding(.horizontal, 11).frame(height: 30).background(Color.paper, in: Capsule())
        case "Input", "FormField", "Textarea":
            VStack(alignment: .leading, spacing: 4) {
                Text(symbol == "Textarea" ? "Notes" : "Work email").font(.ui(9.5, .medium))
                HStack(spacing: 4) {
                    if symbol != "Textarea" { Rune("envelope", 10) }
                    Text(active ? (symbol == "Textarea" ? "New note" : "name@") : "").lineLimit(1)
                    if active { Rectangle().fill(Color.steel).frame(width: 1, height: 13) }
                    Spacer(minLength: 0)
                }.foregroundStyle(Color.sub).padding(.horizontal, 8).frame(width: 122, height: symbol == "Textarea" ? 37 : 27)
                    .background(Color.paper, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(active ? Color.steel : Color.rule, lineWidth: 1))
            }
        case "Dialog", "DestructiveConfirm", "Alert", "ToastProvider", "Toaster", "Popover":
            let confirm = symbol == "DestructiveConfirm"
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    Rune(confirm ? "trash" : "checkmark.circle", 12).foregroundStyle(confirm ? Color.danger : Color.moss)
                    Text(confirm ? "Remove item?" : "Changes saved")
                }
                if symbol == "Dialog" || confirm {
                    HStack {
                        Spacer(); Text("Cancel").foregroundStyle(Color.sub)
                        Text(confirm ? "Remove" : "OK").foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 3)
                            .background(confirm ? Color.danger : Color(0x242321), in: Capsule())
                    }.font(.ui(9, .medium))
                }
            }.frame(width: 108, alignment: .leading).padding(8).background(Color.paper, in: RoundedRectangle(cornerRadius: 9))
                .shadow(color: .black.opacity(0.09), radius: 3, y: 2).offset(y: active ? -4 : 3)
        case "Select", "DropdownMenu", "@base-ui/react", "@radix-ui/":
            VStack(spacing: 2) {
                ForEach(0..<2) { i in
                    let selected = active == (i == 1)
                    HStack(spacing: 5) {
                        Rune(i == 0 ? "square.grid.2x2" : "list.bullet", 10)
                        Text(i == 0 ? "Grid" : "List")
                        Spacer()
                        if selected { Rune("check", 10) }
                    }.padding(.horizontal, 7).frame(height: 21).background(
                        selected ? Color.wash : .clear, in: RoundedRectangle(cornerRadius: 5))
                }
            }.padding(4).frame(width: 101).background(Color.paper, in: RoundedRectangle(cornerRadius: 9))
                .shadow(color: .black.opacity(0.10), radius: 2, y: 1)
        case "Nav", "MobileNav", "Topbar", "Segmented":
            HStack(spacing: 0) {
                ForEach(0..<2) { i in
                    let selected = active == (i == 1)
                    Text(i == 0 ? "Overview" : "Activity").foregroundStyle(selected ? Color.keyText : Color.sub)
                        .frame(width: 61, height: 26)
                }
            }.background(alignment: .leading) {
                Capsule().fill(Color.keyFace).frame(width: 61, height: 26).offset(x: active ? 61 : 0)
            }.padding(3).background(Color.paper, in: Capsule())
        case "ProgressCircle", "Live":
            ZStack {
                Circle().stroke(Color.rule, lineWidth: 4)
                Circle().trim(from: 0, to: active ? 0.94 : 0.63).stroke(Color.steel, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if symbol == "ProgressCircle" {
                    Text(active ? "94%" : "63%").monospacedDigit()
                } else {
                    Rune("diamond.fill", 16).rotationEffect(.degrees(active ? 150 : 0))
                }
            }.frame(width: 46, height: 46)
        case "PricingCard":
            HStack(spacing: 6) {
                ForEach(0..<2) { i in
                    let selected = active == (i == 1)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(i == 0 ? "Basic" : "Pro").font(.ui(10, .semibold))
                        bar(36, 3); bar(27, 3)
                        Capsule().fill(selected ? Color.steel : Color.rule).frame(width: 38, height: 8)
                    }.padding(7).background(Color.paper, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? Color.steel : Color.rule))
                        .offset(y: selected ? -3 : 2)
                }
            }
        case "class-variance-authority":
            VStack(spacing: 4) {
                ForEach(0..<2) { i in
                    Text(i == 0 ? "Primary" : "Outline").foregroundStyle(i == 0 ? Color.keyText : Color.ink)
                        .frame(width: 88, height: 24).background(i == 0 ? Color.keyFace : Color.paper, in: RoundedRectangle(cornerRadius: 7))
                        .scaleEffect(active == (i == 0) ? 1 : 0.91)
                }
            }
        case "Bars", "BarList", "MiniBars":
            chart
        case "HeroBackdrop", "AnimatedBackground", "GlassCard", "Skyline":
            orb
        case "FAQItem":
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Details"); Spacer(); Rune("chevron.down", 10).rotationEffect(.degrees(active ? 180 : 0))
                }
                if active { bar(91); bar(62) }
            }.padding(9).frame(width: 116).background(Color.paper, in: RoundedRectangle(cornerRadius: 9))
        case "Timeline", "TraceView", "Flow", "FlowViewport":
            FlowSample(symbol: symbol, active: active)
        case "TextShimmer", "Marquee", "gsap",
            "framer-motion":
            HStack(spacing: 0) {
                ForEach(Array("Motion".enumerated()), id: \.offset) { i, ch in
                    Text(String(ch)).font(.ui(23, .medium)).tracking(-1).foregroundStyle(active ? Color.steel : Color.ink)
                        .offset(y: active ? -3 : (i % 3 == 0 ? 1 : 4)).animation(Motion.spring.delay(0.035 * Double(i)), value: active)
                }
            }
        case "lucide-react", "Dots":
            HStack(spacing: 8) {
                ForEach(0..<3) { i in
                    Rune(["cube", "layers-2", "sparkle"][i], 15).frame(width: 31, height: 31).background(
                        Color.paper, in: RoundedRectangle(cornerRadius: 10)
                    )
                    .offset(y: active && i == 1 ? -5 : 0)
                }
            }
        case "Sidebar", "Home":
            dashboard
        case "Hero", ".hero", "LandingFooter":
            landing
        default:
            if entry.kind == "feature" || entry.kind == "template" { dashboard } else { card }
        }
    }

    private func bar(_ width: CGFloat, _ height: CGFloat = 4) -> some View {
        Capsule().fill(Color.muted.opacity(0.26)).frame(width: width, height: height)
    }
    private var trace: some View {
        ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                for x in stride(from: 12, to: 145, by: 24) {
                    var path = Path()
                    path.move(to: .init(x: x, y: 8)); path.addLine(to: .init(x: x, y: 67))
                    ctx.stroke(path, with: .color(Color.rule), style: StrokeStyle(lineWidth: 0.6, dash: [2, 3]))
                }
                var path = Path()
                path.move(to: .init(x: 20, y: 14))
                path.addLine(to: .init(x: 20, y: 47))
                path.addQuadCurve(to: .init(x: 29, y: 56), control: .init(x: 20, y: 56))
                path.addLine(to: .init(x: 49, y: 56))
                path.move(to: .init(x: 20, y: 25))
                path.addQuadCurve(to: .init(x: 30, y: 34), control: .init(x: 20, y: 34))
                path.addLine(to: .init(x: 46, y: 34))
                ctx.stroke(path, with: .color(Color.muted), lineWidth: 1)
            }
            ForEach(0..<3) { i in
                let base: CGFloat = [12, 35, 48][i]
                let width: CGFloat = [65, 38, 53][i]
                HStack(spacing: 4) {
                    Capsule().fill([Color.ink, Color.steel, Color.signal][i]).frame(width: active ? width : width * 0.62, height: 8)
                    Circle().fill(active ? Color.moss : Color.muted).frame(width: 4, height: 4)
                }.offset(x: base, y: CGFloat(10 + i * 21)).animation(Motion.spring.delay(0.055 * Double(i)), value: active)
            }
            Rectangle().fill(Color.signal.opacity(0.8)).frame(width: 1, height: 58).offset(x: active ? 124 : 84, y: 8)
        }
    }

    private var bucket: some View {
        HStack(spacing: 12) {
            VStack(spacing: 4) {
                ForEach(0..<3) { i in
                    HStack(spacing: 4) {
                        ForEach(0..<4) { j in
                            let allowed = !active || i * 4 + j > 7
                            Circle().fill(allowed ? Color.steel : Color.rule).frame(width: 8, height: 8)
                                .animation(Motion.leading.delay(Double(i * 4 + j) * 0.024), value: active)
                        }
                    }
                }
            }.padding(8).background(Color.paper, in: RoundedRectangle(cornerRadius: 10))
            VStack(spacing: 4) {
                Rune("timer", 17)
                Text(active ? "4 left" : "12 left").font(.ui(10, .medium)).monospacedDigit()
            }.foregroundStyle(Color.steel).frame(width: 43)
        }
    }

    private var ranking: some View {
        ZStack {
            Canvas { ctx, _ in
                for i in 0..<4 {
                    let y = CGFloat(14 + i * 15), end = CGFloat(14 + [2, 0, 3, 1][i] * 15)
                    var curve = Path(); curve.move(to: .init(x: 48, y: y))
                    curve.addCurve(to: .init(x: 101, y: end), control1: .init(x: 82, y: y), control2: .init(x: 65, y: end))
                    ctx.stroke(curve, with: .color(i == 1 ? Color.signal : Color.muted.opacity(0.45)), lineWidth: i == 1 ? 1.8 : 0.9)
                }
            }
            ForEach(0..<4) { i in
                let tone = [Color.steel, Color.signal, Color.muted, Color.moss][i]
                Capsule().fill(tone.opacity(0.8)).frame(width: 33, height: 8)
                    .position(x: 32, y: CGFloat(14 + i * 15))
                Capsule().fill(tone).frame(width: 33, height: 8)
                    .position(x: 118, y: CGFloat(14 + [2, 0, 3, 1][i] * 15))
                Circle().fill(tone).frame(width: 6, height: 6)
                    .position(x: active ? 101 : 48, y: CGFloat(14 + (active ? [2, 0, 3, 1][i] : i) * 15))
                    .animation(.easeInOut(duration: 0.44).delay(Double(i) * 0.035), value: active)
            }
        }
    }

    private var chart: some View {
        HStack(alignment: .bottom, spacing: 5) {
            ForEach(0..<8) { i in
                let h: CGFloat = [18, 31, 20, 36, 26, 28, 40, 47][i]
                RoundedRectangle(cornerRadius: 2.8)
                    .fill(i == (active ? 6 : 3) ? Color.steel : Color.signal.opacity(0.38))
                    .frame(width: 9, height: h * (active ? 1 : 0.78))
            }
        }.frame(width: 122, height: 52, alignment: .bottom).padding(.bottom, 5).background(Color.paper, in: RoundedRectangle(cornerRadius: 10))
    }

    private var orb: some View {
        ZStack {
            LinearGradient(colors: [Color(0x101A29), Color(0x2C4E68)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(
                RadialGradient(
                    colors: [Color(0xE2F8FF), Color(0x68B0CA), Color(0x263855), Color(0xA7DAF1)], center: active ? .top : .leading,
                    startRadius: 4, endRadius: 48)
            )
            .frame(width: 49, height: 49).offset(x: active ? 13 : -6)
            if symbol == "GlassCard" {
                RoundedRectangle(cornerRadius: 9).fill(.white.opacity(0.18)).overlay(
                    RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.5))
                )
                .frame(width: 74, height: 36).rotationEffect(.degrees(active ? 0 : -8))
            }
        }
    }

    private var dashboard: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(0..<3) { i in
                    let chosen = i == (active ? 1 : 0)
                    HStack(spacing: 3) {
                        Rune(["house", "chart.bar", "gearshape"][i], 8)
                        Text(["Home", "Reports", "Settings"][i]).font(.ui(8, .medium))
                        Spacer(minLength: 0)
                    }.padding(.horizontal, 5).frame(height: 14).foregroundStyle(chosen ? Color.keyText : Color.sub)
                        .background(chosen ? Color.keyFace : .clear, in: RoundedRectangle(cornerRadius: 4))
                }
            }.frame(width: 58)
            VStack(alignment: .leading, spacing: 5) {
                bar(32, 5)
                if active {
                    HStack(alignment: .bottom, spacing: 3) {
                        ForEach(0..<5) { i in
                            RoundedRectangle(cornerRadius: 1.5).fill(Color.steel).frame(width: 7, height: CGFloat([18, 11, 24, 17, 29][i]))
                        }
                    }
                } else {
                    bar(51); bar(41); bar(48)
                }
            }.frame(width: 53, alignment: .leading)
        }.padding(7).background(Color.paper, in: RoundedRectangle(cornerRadius: 9))
    }

    private var landing: some View {
        ZStack(alignment: .leading) {
            Text(entry.project.isEmpty ? "Overview" : entry.project).font(.ui(13, .semibold)).lineLimit(1)
        }.offset(y: active ? -6 : -2).frame(width: 127, height: 57)
            .background(Color.paper, in: RoundedRectangle(cornerRadius: 9))
            .overlay(alignment: .bottom) { Capsule().fill(Color.keyFace).frame(width: active ? 44 : 33, height: 8).padding(.bottom, 7) }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 5).fill(Color.tintFill).frame(width: 20, height: 20)
                    .overlay { if symbol != "Skeleton" { Rune("layers-2", 11).foregroundStyle(Color.steel) } }
                bar(61, 5)
            }
            bar(90); bar(60)
        }.padding(9).background(Color.paper, in: RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.08), radius: 3, y: 2).rotationEffect(.degrees(active ? -3 : 0))
    }
}

// Source-specific diagrams explain the operation without inventing account data.
private struct FlowSample: View {
    let symbol: String
    let active: Bool
    private var stages: [String] {
        switch symbol {
        case "TokenBucket", "TokenBucketRateLimiter": ["Request", "Limit", "Pass"]
        case "Check": ["Ask", "Review", "Allow"]
        case "rrfFuse", "retrieve": ["Find", "Rank", "Result"]
        case "MemorySessionStore": ["Session", "Save", "Read"]
        case "events": ["Event", "Queue", "Emit"]
        case "Timeline", "TraceView", "Flow", "FlowViewport":
            ["Start", "Step", "End"]
        default: ["Input", "Process", "Output"]
        }
    }
    private var icon: String {
        switch stages[1] {
        case "Limit": "timer"
        case "Review", "Check": "shield-check"
        case "Rank": "arrow.up.arrow.down"
        case "Index", "Save": "cylinder"
        case "Tools": "wrench.and.screwdriver"
        case "Queue": "list.bullet"
        case "Step": "arrow.triangle.branch"
        default: "slider.horizontal.3"
        }
    }
    var body: some View {
        let labels = stages
        ZStack {
            Canvas { ctx, _ in
                for x in stride(from: 3, to: 150, by: 8) {
                    for y in stride(from: 3, to: 74, by: 8) {
                        ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1, height: 1)), with: .color(Color.muted.opacity(0.23)))
                    }
                }
            }
            Rectangle().fill(Color.muted.opacity(0.38)).frame(width: 96, height: 1).offset(y: -8)
            Circle().fill(Color.signal).frame(width: 5, height: 5).offset(x: active ? 48 : -48, y: -8)
                .animation(.easeInOut(duration: 0.62), value: active)
            HStack(spacing: 0) {
                ForEach(0..<3) { i in
                    VStack(spacing: 6) {
                        Rune(i == 1 ? icon : i == 0 ? "square.stack" : "checkmark", i == 1 ? 14 : 11)
                            .foregroundStyle(i == 1 ? Color.keyText : i == 2 && active ? Color.paper : Color.sub)
                            .frame(width: i == 1 ? 33 : 25, height: i == 1 ? 31 : 25)
                            .background(
                                i == 1 ? Color.keyFace : i == 2 && active ? Color.moss : Color.paper, in: RoundedRectangle(cornerRadius: 8)
                            )
                            .shadow(color: .black.opacity(0.12), radius: 1.6, y: 1)
                            .frame(height: 31)
                        Text(labels[i]).font(.ui(9.5, .medium)).lineLimit(1)
                    }.frame(width: 48)
                }
            }
        }
    }
}

// Use only persisted metadata. Rendering a saved link must never contact its host.
struct TabSample: View {
    let active: Bool
    var body: some View {
        HStack(spacing: 0) {
            ForEach(["List", "Grid", "Map"], id: \.self) { name in
                Text(name).font(.ui(12, .medium)).frame(width: 45, height: 28)
            }
        }.padding(3).background(alignment: .topLeading) {
            LiquidPick(box: CGRect(x: active ? 93 : 3, y: 3, width: 45, height: 28))
        }.background(Color.well, in: RoundedRectangle(cornerRadius: 12))
    }
}

// Two sites get a small drawing instead of a thumbnail, labelled as a sample, never as a screenshot of the site.
extension Entry {
    var siteExample: String? {
        switch site {
        case "runeicons.com": "Bundled icons"
        case "obsidianui.dev": "Tab example"
        default: nil
        }
    }
}

struct WebThumbnail: View {
    let entry: Entry
    let active: Bool
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        if entry.site == "runeicons.com" {
            let names = ["layers-2", "mail", "link", "mic", "folder", "terminal", "bookmark", "activity"]
            VStack(spacing: 5) {
                ForEach(0..<2) { row in
                    HStack(spacing: 5) {
                        ForEach(0..<4) { column in
                            let i = row * 4 + column
                            let lit = active ? i == 6 : i == 1
                            Rune(names[i], 14).frame(width: 26, height: 26)
                                .foregroundStyle(lit ? Color.keyText : Color.ink)
                                .background(lit ? Color.keyFace : Color.paper, in: RoundedRectangle(cornerRadius: 7))
                                .scaleEffect(lit ? 1.09 : 1)
                        }
                    }
                }
            }.animation(reduce ? nil : Motion.spring, value: active)
        } else if entry.site == "obsidianui.dev" {
            TabSample(active: active).scaleEffect(0.9)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    SourceBadge(e: entry, size: 12)
                    Text(verbatim: entry.attribution).font(.ui(9.5, .medium)).foregroundStyle(Color.sub).lineLimit(1)
                }
                Text(verbatim: entry.cardTitle).font(.ui(10.5, .medium)).lineLimit(2)
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }.padding(.horizontal, 9).frame(width: 131, height: 58)
                .background(Color.paper, in: RoundedRectangle(cornerRadius: 7))
                .shadow(color: .black.opacity(0.08), radius: 1.5, y: 1)
                .offset(y: active ? -2 : 0).animation(reduce ? nil : Motion.spring, value: active)
        }
    }
}

struct SavedPageSample: View {
    let entry: Entry
    var clip: VisualClip?
    @State private var active = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        let post = entry.kind == "post"
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                SourceBadge(e: entry, size: 23)
                Text(entry.attribution).font(.ui(14, .medium)).foregroundStyle(post ? Color.ink : Color.steel).lineLimit(1)
                Spacer(minLength: 0)
                Text(entry.date, format: .dateTime.day().month(.abbreviated)).font(.ui(12)).foregroundStyle(Color.muted)
            }
            if let clip {
                ClipPlayer(clip: clip)
            } else if let example = entry.siteExample {
                Button {
                    active.toggle()
                } label: {
                    WebThumbnail(entry: entry, active: active).frame(width: 149, height: 74)
                        .scaleEffect(1.48).offset(y: -5).frame(maxWidth: .infinity).frame(height: 135)
                        .background(Color.wash, in: RoundedRectangle(cornerRadius: 11))
                        .overlay(alignment: .bottomLeading) {
                            Text(example).font(.ui(11.5, .medium)).foregroundStyle(Color.sub).padding(9)
                        }.overlay(alignment: .bottomTrailing) {
                            Rune("hand.tap", 13).padding(8).background(Color.paper, in: Circle()).padding(6)
                        }.contentShape(Rectangle())
                }.buttonStyle(TapStyle()).accessibilityLabel("Try " + example)
                    .transaction { if reduce { $0.disablesAnimations = true } }
            } else if !post {
                Divider()
            }
            Text(verbatim: entry.cardTitle).font(.ui(18, .medium)).tracking(-0.4).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let path = URL(string: entry.url)?.path, !path.isEmpty && path != "/" {
                Text(verbatim: entry.site + path).font(.ui(12)).foregroundStyle(Color.sub).lineLimit(2)
                    .truncationMode(.middle).textSelection(.enabled)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(Color.paper, in: RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.07), radius: 2, y: 1).padding(11)
    }
}
