import SwiftUI

// The pictures of setup: what stays on this Mac and what leaves it, and a reply that is ready against one that is written
// after the tap.
private func ease(_ t: Double, _ start: Double, _ length: Double) -> Double {
    let x = min(1, max(0, (t - start) / length))
    return x * x * (3 - 2 * x)
}
private func mix(_ a: Double, _ b: Double, _ k: Double) -> Double { a + (b - a) * k }

// Drawn at one size and fitted to the window.
struct Fitted<Content: View>: View {
    let size: CGSize
    @ViewBuilder var content: () -> Content
    var body: some View {
        GeometryReader { geo in
            content().frame(width: size.width, height: size.height)
                .scaleEffect(min(geo.size.width / size.width, geo.size.height / size.height))
                .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

// Plays once, then rests. With Reduce Motion it is the still picture from the start, which says the same.
struct Moving<Content: View>: View {
    // Fixed for pictures and checks.
    var moment: Double?
    let seconds: Double, still: Double
    @ViewBuilder var content: (Double) -> Content
    @State private var start = Date()
    @State private var over = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        Group {
            if let moment { content(moment) } else if reduce { content(still) } else {
                TimelineView(.animation(minimumInterval: 1 / 60, paused: over)) { content(over ? seconds : min(seconds, $0.date.timeIntervalSince(start))) }
            }
        }
        .task {
            do { try await Task.sleep(for: .seconds(seconds + 0.1)) } catch { return }
            over = true
        }
    }
}

// Whose mark stands there.
struct WriterMark: View {
    var name = "Claude"
    var size: CGFloat = 60
    var body: some View {
        HStack(spacing: size * 0.12) {
            ForEach(name == "Claude or Codex" ? ["claude", "openai"] : [name == "Codex" ? "openai" : "claude"], id: \.self) { mark in
                if let icon = WebsiteMarks.icons[mark] {
                    Image(nsImage: icon).resizable().scaledToFit().foregroundStyle(mark == "claude" ? Color(0xD97757) : Color.ink)
                        .frame(width: name.contains(" ") ? size * 0.62 : size)
                }
            }
        }.frame(height: size)
    }
}

private struct Bar: View {
    var width: CGFloat
    var height: CGFloat = 5
    var color = Color.rule
    var body: some View { Capsule().fill(color).frame(width: width, height: height) }
}
private struct Paper: ViewModifier {
    var radius: CGFloat = 8
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background(Color.paper, in: shape).overlay(shape.strokeBorder(Color.ink.opacity(0.07)))
            .shadow(color: .black.opacity(0.1), radius: 5, y: 3)
    }
}
private struct Bubble: View {
    var lines: [CGFloat]
    var body: some View {
        VStack(alignment: .leading, spacing: 5) { ForEach(Array(lines.enumerated()), id: \.offset) { Bar(width: $1, color: .muted.opacity(0.55)) } }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(Color.wash, in: UnevenRoundedRectangle(topLeadingRadius: 11, bottomLeadingRadius: 3, bottomTrailingRadius: 11, topTrailingRadius: 11, style: .continuous))
    }
}

private struct Said: View {
    let text: String
    var size: CGFloat = 14
    var body: some View {
        Text(text).font(.ui(size, .medium)).fixedSize().padding(.horizontal, size * 0.8).padding(.vertical, size * 0.5)
            .background(Color.wash, in: UnevenRoundedRectangle(topLeadingRadius: 11, bottomLeadingRadius: 3, bottomTrailingRadius: 11, topTrailingRadius: 11, style: .continuous))
    }
}

// MARK: Welcome

// Live's example, as it was in build 60: two things he saw, one sentence, and the two words that find them.
struct FirstGlance: View {
    @State private var active = true
    @State private var moved = false
    @State private var inspected: String?
    @Environment(\.accessibilityReduceMotion) var reduce
    static let sentence = "Make this move like that."
    private static let links = PracticeExample.resolve(sentence).filter(\.selected)

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 14) {
                sample(PracticeExample.post, name: "X · Motion")
                sample(PracticeExample.sidebar, name: "Athren")
            }.frame(height: 126)
            VStack(alignment: .leading, spacing: 13) {
                    HStack(spacing: 0) {
                        Text("Make ")
                        Text("this").foregroundStyle(ink(PracticeExample.sidebar))
                        Text(" move like ")
                        Text("that").foregroundStyle(ink(PracticeExample.post))
                        Text(".")
                    }.font(.ui(21, .medium)).tracking(-0.6).lineLimit(1).minimumScaleFactor(0.82)
                        .accessibilityElement(children: .ignore).accessibilityLabel(Self.sentence)
                        .modifier(Arrive(y: 5))
                    ForEach(Self.links) { ref in
                        linkRow(ref)
                            .modifier(Arrive(delay: ref.label == "this" ? 0.14 : 0.26))
                    }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(19)
                .background(Color.paper, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .shadow(color: .black.opacity(0.045), radius: 6, y: 3)
            HStack {
                Spacer()
                Button {
                    if reduce { moved.toggle() } else { active.toggle() }
                } label: {
                    HStack(spacing: 7) {
                        Rune("arrow.clockwise", 13)
                        Text(reduce ? "Change view" : "Replay")
                    }
                }.buttonStyle(TapStyle())
            }.padding(.horizontal, 4).font(.ui(13, .medium)).foregroundStyle(Color.steel).frame(height: 23)
        }.frame(maxWidth: 408).padding(22)
            .task(id: active) {
                guard !reduce else { moved = true; return }
                moved = false
                do {
                    try await Task.sleep(for: .milliseconds(260))
                    withAnimation(.spring(response: 0.64, dampingFraction: 0.70)) { moved = true }
                } catch {}
            }
    }

    private func ink(_ item: Entry) -> Color {
        item.kind == "post" ? .steel : .moss
    }

    private func linkRow(_ ref: Reference) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Button {
                withAnimation(reduce ? nil : Motion.leading) { inspected = inspected == ref.id ? nil : ref.id }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 9) {
                        SourceBadge(e: ref.entry, size: 23)
                        Text(ref.label).foregroundStyle(ink(ref.entry)).font(.ui(14, .medium))
                        Rune("arrow-right", 13).foregroundStyle(Color.muted)
                        Text(ref.title).font(.ui(14)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    if inspected == ref.id {
                        Text(verbatim: ref.entry.url).lineLimit(2).font(.ui(12)).foregroundStyle(Color.sub).padding(.leading, 32)
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(TapStyle()).help(ref.entry.url).accessibilityLabel("Inspect \(ref.title)")
                .accessibilityValue(inspected == ref.id ? ref.entry.url : ref.label)
        }
    }

    private func sample(_ item: Entry, name: String) -> some View {
        let inspiration = item.kind == "post"
        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 7) {
                SourceBadge(e: item, size: 21)
                Text(name).font(.ui(12.5, .medium)).lineLimit(1)
            }
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 10).fill(inspiration ? Color(0x121418) : Color.wash)
                if inspiration {
                    Ribbon(progress: moved ? 1 : 0)
                        .animation(reduce ? nil : .spring(response: 0.73, dampingFraction: 0.70), value: moved)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    HStack(spacing: 7) {
                        Rune("chart.bar", 13)
                        Text("Reports").font(.ui(12.5, .medium)).lineLimit(1)
                    }.frame(maxWidth: .infinity).frame(height: 32)
                        .background(Color.paper, in: RoundedRectangle(cornerRadius: 10))
                        .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
                        .padding(.horizontal, 10)
                        .offset(x: moved ? 0 : -14, y: moved ? -6 : 8)
                        .animation(reduce ? nil : .spring(response: 0.73, dampingFraction: 0.70).delay(0.38), value: moved)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(13).background(Color.paper, in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.035), radius: 4, y: 3)
    }
}

// MARK: What stays, what goes

// What he saw stays in the Mac, and "this" and "that" find their piece in it. His key lets the chat through to Claude, and the
// answer comes back into the chat. The clock and a search have their own ways out.
struct StayGoPicture: View {
    var writer = "Claude"
    // Claude gets a few lines about him each hour; only Claude does.
    var hourly = true
    // As he sets the switches behind "What stays, what goes".
    var apps = true, text = true, pages = true, prompts = true
    static let size = CGSize(width: 884, height: 362)
    private var linked: Bool { pages && prompts }

    var body: some View {
        ZStack {
            lanes
            back
            lid
            pieces
            travellers
            gates
            places
        }.frame(width: Self.size.width, height: Self.size.height)
    }

    // Three ways out, each through its own gate, and the one way back.
    private var lanes: some View {
        ZStack {
            lane(y: 118, to: CGPoint(x: 720, y: 118), quiet: false)
            if hourly { lane(y: 200, to: CGPoint(x: 736, y: 168), quiet: true) }
            if apps { lane(y: 272, to: CGPoint(x: 752, y: 294), quiet: true) }
        }
    }
    private func lane(y: CGFloat, to end: CGPoint, quiet: Bool) -> some View {
        let line = Path { p in
            p.move(to: CGPoint(x: 470, y: y))
            p.addLine(to: CGPoint(x: 636, y: y))
            p.addCurve(to: end, control1: CGPoint(x: 684, y: y), control2: CGPoint(x: 694, y: end.y))
        }
        return line.stroke(quiet ? Color.muted.opacity(0.55) : Color.steel, style: StrokeStyle(lineWidth: quiet ? 2 : 3, lineCap: .round, dash: quiet ? [2, 7] : []))
            .overlay { Head(at: end, angle: 0).stroke(quiet ? Color.muted.opacity(0.8) : Color.steel, style: StrokeStyle(lineWidth: quiet ? 2 : 3, lineCap: .round, lineJoin: .round)) }
    }
    // The answer goes over the key and into the chat it came from. The lid covers the end of its way.
    private static let wayX: [Double] = [748, 650, 490, 392], wayY: [Double] = [66, -14, 4, 236]
    private static func along(_ k: Double) -> CGPoint {
        let u: Double = 1 - k
        let part: [Double] = [u * u * u, 3 * u * u * k, 3 * u * k * k, k * k * k]
        return CGPoint(x: zip(part, wayX).reduce(0) { $0 + $1.0 * $1.1 }, y: zip(part, wayY).reduce(0) { $0 + $1.0 * $1.1 })
    }
    private static let way: Path = Path { p in
        p.move(to: CGPoint(x: wayX[0], y: wayY[0]))
        p.addCurve(to: CGPoint(x: wayX[3], y: wayY[3]), control1: CGPoint(x: wayX[1], y: wayY[1]), control2: CGPoint(x: wayX[2], y: wayY[2]))
    }
    private var back: some View {
        let line = StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)
        return ZStack {
            Self.way.stroke(Color.signal, style: line)
            Head(at: Self.along(0.6), angle: 152).stroke(Color.signal, style: line)
        }
    }

    // The Mac: its lid, the notch with Doug beside it, and the base.
    @ViewBuilder private var lid: some View {
        RoundedRectangle(cornerRadius: 21, style: .continuous).fill(Color.graphite).frame(width: 438, height: 284)
            .shadow(color: .black.opacity(0.16), radius: 16, y: 10).position(x: 252, y: 150)
        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.sheet).frame(width: 418, height: 264).position(x: 252, y: 150)
        UnevenRoundedRectangle(bottomLeadingRadius: 9, bottomTrailingRadius: 9, style: .continuous).fill(Color.graphite)
            .frame(width: 94, height: 19).position(x: 252, y: 27)
        DougFigure(mood: .happy).frame(width: 26, height: 23).position(x: 316, y: 31)
        UnevenRoundedRectangle(bottomLeadingRadius: 11, bottomTrailingRadius: 11, style: .continuous).fill(Color.muted.opacity(0.45))
            .frame(width: 500, height: 12).position(x: 252, y: 298)
    }
    private var pieces: some View {
        ZStack {
            if pages { piece(x: 122, y: 94) { window }; piece(x: 276, y: 94) { post } }
            if text { piece(x: 406, y: 74, tilt: 2) { mail } }
            piece(x: 410, y: 130, tilt: -2) { hidden }
            if prompts { piece(x: 172, y: 224) { prompt } }
            piece(x: 386, y: 222) { chat }
            if linked { threads }
        }
    }
    // From each word to what it means, in its colour.
    private var threads: some View {
        ZStack {
            thread(from: 117, to: 122).stroke(Color.moss, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
            thread(from: 246, to: 276).stroke(Color.steel, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
        }
    }
    private func thread(from a: CGFloat, to b: CGFloat) -> Path {
        Path { p in p.move(to: CGPoint(x: a, y: 214)); p.addCurve(to: CGPoint(x: b, y: 148), control1: CGPoint(x: a, y: 186), control2: CGPoint(x: b, y: 178)) }
    }
    private func piece<V: View>(x: CGFloat, y: CGFloat, tilt: Double = 0, @ViewBuilder _ what: () -> V) -> some View {
        what().modifier(Paper(radius: 10)).rotationEffect(.degrees(tilt)).position(x: x, y: y)
    }
    // Live's two pieces: a post with a moving wave, and a window whose sidebar should move like it.
    private var post: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) { SourceBadge(e: PracticeExample.post, size: 18); Text("X · Motion").font(.ui(12, .medium)) }
            Ribbon(progress: 1).frame(width: 126, height: 62).background(Color(0x121418)).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }.padding(9).overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(linked ? Color.steel : .clear, lineWidth: 2.4))
    }
    private var window: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) { SourceBadge(e: PracticeExample.sidebar, size: 18); Text("Athren").font(.ui(12, .medium)) }
            HStack(spacing: 6) { Rune("chart.bar", 12); Text("Reports").font(.ui(12, .medium)) }
                .frame(width: 104, height: 27).background(Color.paper, in: RoundedRectangle(cornerRadius: 8, style: .continuous)).shadow(color: .black.opacity(0.07), radius: 2, y: 1)
                .offset(y: -6)
                .frame(width: 126, height: 62).background(Color.wash, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }.padding(9).overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(linked ? Color.moss : .clear, lineWidth: 2.4))
    }
    private var prompt: some View {
        HStack(spacing: 0) {
            Text("Make ")
            Text("this").foregroundStyle(linked ? Color.moss : Color.ink)
            Text(" move like ")
            Text("that").foregroundStyle(linked ? Color.steel : Color.ink)
            Text(".")
        }.font(.ui(18, .medium)).tracking(-0.4).fixedSize().padding(.horizontal, 15).frame(height: 46)
    }
    private var mail: some View {
        HStack(spacing: 7) {
            Rune("mail", 15).foregroundStyle(Color.amber)
            VStack(alignment: .leading, spacing: 5) { Bar(width: 34, height: 5, color: .muted.opacity(0.7)); Bar(width: 48, height: 4) }
        }.padding(.horizontal, 9).frame(height: 36)
    }
    // A private window is kept too.
    private var hidden: some View {
        Rune("eye.slash", 19).foregroundStyle(Color.white.opacity(0.8)).frame(width: 74, height: 42)
            .background(Color(0x2B2C31), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
    // The one the key is for: the question, and then the answer in its box.
    private var chat: some View {
        VStack(alignment: .leading, spacing: 8) {
            Said(text: SampleChat.message)
            HStack(spacing: 2) {
                Text(SampleChat.reply).font(.ui(14, .medium)).foregroundStyle(Color.steel)
                Spacer(minLength: 0)
            }.padding(.leading, 11).frame(width: 118, height: 33)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.signal, lineWidth: 1.6))
        }.padding(10)
    }

    // What is on its way: the chat behind his key, the lines about him behind the clock, one page behind the search.
    private var travellers: some View {
        ZStack {
            Said(text: SampleChat.message, size: 11.5).shadow(color: .black.opacity(0.12), radius: 5, y: 3).position(x: 663, y: 118)
            if hourly { about }
            if apps { found }
        }
    }
    private var about: some View {
        HStack(spacing: 6) {
            Rune("person", 13).foregroundStyle(Color.steel)
            VStack(alignment: .leading, spacing: 4) { Bar(width: 26, height: 4, color: .muted.opacity(0.7)); Bar(width: 18, height: 4) }
        }.padding(7).modifier(Paper()).position(x: 657, y: 195)
    }
    private var found: some View {
        VStack(alignment: .leading, spacing: 4) {
            RoundedRectangle(cornerRadius: 3).fill(Color(0x121418)).frame(width: 32, height: 13).overlay { Bar(width: 20, height: 2, color: Color(0x91CEFA)) }
            Bar(width: 32, height: 4, color: .muted.opacity(0.7)); Bar(width: 22, height: 4)
        }.padding(6).modifier(Paper()).position(x: 662, y: 276)
    }
    // Nothing passes by itself: his key, the clock, a search.
    private var gates: some View {
        ZStack {
            Text("⌥").font(.ui(31, .medium)).foregroundStyle(Color.keyText).frame(width: 78, height: 70)
                .background { RaisedFace(surface: .solid, depth: 0) }.position(x: 578, y: 118)
            if hourly { gate("clock").position(x: 578, y: 200) }
            if apps { gate("search").position(x: 578, y: 272) }
        }
    }
    private func gate(_ icon: String) -> some View {
        Rune(icon, 19).foregroundStyle(Color.ink).frame(width: 42, height: 42)
            .background(Color.paper, in: Circle()).overlay(Circle().strokeBorder(Color.rule, lineWidth: 1))
    }
    private var places: some View {
        ZStack {
            WriterMark(name: writer, size: 64).frame(width: 144, height: 144).background(Color.paper, in: Circle())
                .shadow(color: .black.opacity(0.07), radius: 12, y: 7).position(x: 802, y: 118)
            label(writer).position(x: 802, y: 212)
            if apps { appsTile }
            HStack(spacing: 7) { Rune("lock", 14); Text("This Mac") }.font(.ui(17, .medium)).position(x: 252, y: 336)
        }
    }
    @ViewBuilder private var appsTile: some View {
        Rune("terminal", 31).foregroundStyle(Color.keyText).frame(width: 78, height: 78)
            .background(Color.keyFace, in: RoundedRectangle(cornerRadius: 20, style: .continuous)).position(x: 802, y: 284)
        label("AI apps").position(x: 802, y: 344)
    }
    private func label(_ text: String) -> some View { Text(text).font(.ui(17, .medium)).tracking(-0.2) }
}

// The point of an arrow.
private struct Head: Shape {
    let at: CGPoint, angle: Double
    func path(in rect: CGRect) -> Path {
        Path { p in p.move(to: CGPoint(x: -8, y: -7)); p.addLine(to: .zero); p.addLine(to: CGPoint(x: -8, y: 7)) }
            .applying(CGAffineTransform(rotationAngle: angle * .pi / 180)).applying(CGAffineTransform(translationX: at.x, y: at.y))
    }
}

// MARK: Ready, or written after the tap

// The same chat and the same tap, in real time. What differs is when Claude gets the chat, and so when the reply is there.
struct ReadyPicture: View {
    let ready: Bool
    var time = ReadyPicture.seconds
    // Still: a moment after the tap, with one reply there and one being written.
    static let size = CGSize(width: 430, height: 316), tap = 0.9, seconds = 2.98, still = 2.0
    private var after: Double { ready ? 0.3 : 2 }
    private var done: Bool { time >= Self.tap + after }
    private var gone: Double { min(after, max(0, time - Self.tap)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(SampleChat.message).font(.ui(21)).padding(.horizontal, 18).padding(.vertical, 13)
                .background(Color.wash, in: UnevenRoundedRectangle(topLeadingRadius: 19, bottomLeadingRadius: 5, bottomTrailingRadius: 19, topTrailingRadius: 19, style: .continuous))
            HStack(spacing: 3) {
                if done { Text(SampleChat.reply).font(.ui(21)) } else if time > Self.tap { dots } else {
                    Rectangle().fill(Color.steel).frame(width: 1.6, height: 26)
                }
                Spacer(minLength: 0)
                clock
            }.padding(.leading, 18).padding(.trailing, 14).frame(height: 66)
                .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous).strokeBorder(Color.muted.opacity(0.45), lineWidth: 1.4))
                .padding(.top, 14)
            Spacer(minLength: 0)
            order.frame(height: 64)
        }.padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 6).frame(width: Self.size.width, height: Self.size.height)
    }
    private var dots: some View {
        HStack(spacing: 6) { ForEach(0..<3, id: \.self) { i in Circle().fill(Color.muted).frame(width: 8, height: 8).opacity(dot(i)) } }
    }
    private func dot(_ i: Int) -> Double {
        let wave: Double = sin(time * 7 - Double(i) * 0.9)
        return 0.35 + 0.65 * max(0, wave)
    }
    // A full round is the two seconds.
    private var clock: some View {
        HStack(spacing: 10) {
            Text(ready ? "0.3 s" : "2 s").font(.ui(19, .medium)).monospacedDigit().opacity(ease(time, Self.tap, 0.2))
            ZStack {
                Circle().stroke(Color.rule, lineWidth: 4)
                Circle().trim(from: 0, to: gone / 2).stroke(Color.steel, style: StrokeStyle(lineWidth: 4, lineCap: .round)).rotationEffect(.degrees(-90))
            }.frame(width: 30, height: 30)
        }
    }
    // Who comes first: Claude before the key, or the key before Claude.
    private var order: some View {
        let claude: Double = ready ? 170 : 268, key: Double = ready ? 268 : 170
        let k: Double = ease(time, ready ? 0.12 : Self.tap + 0.08, 0.5)
        let press: Double = ease(time, Self.tap - 0.12, 0.12) - ease(time, Self.tap + 0.2, 0.18)
        let far: Double = mix(74, claude, k), x: Double = mix(60, claude - 45, k)
        return ZStack {
            rail(from: 74, to: 320).stroke(Color.rule, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            rail(from: 74, to: far).stroke(Color.steel, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            WriterMark(size: 25).frame(width: 46, height: 46).background(Color.paper, in: Circle()).overlay(Circle().strokeBorder(Color.rule)).position(x: claude, y: 32)
            Text("⌥").font(.ui(18, .medium)).foregroundStyle(Color.ink).frame(width: 46, height: 42)
                .background { RaisedFace(surface: .pale, depth: press) }.scaleEffect(1 - 0.08 * press).position(x: key, y: 32)
            Bubble(lines: [26, 16]).scaleEffect(0.86).position(x: x, y: 32)
        }.frame(width: 382, height: 64)
    }
    private func rail(from a: Double, to b: Double) -> Path { Path { p in p.move(to: CGPoint(x: a, y: 32)); p.addLine(to: CGPoint(x: b, y: 32)) } }
}

private struct Ribbon: View, Animatable {
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }
    var body: some View {
        Canvas { canvas, size in
            for index in 0..<18 {
                let strand = Double(index) / 17 - 0.5
                let phase = 0.28 + 0.43 * progress
                var path = Path()
                for step in 0...68 {
                    let x = Double(step) / 68
                    let d = x - phase
                    let envelope = exp(-12 * d * d)
                    let wave = 0.27 * sin(11 * d + strand * 2.8) * envelope
                    let y = 0.49 + wave + 0.19 * strand * sin(5 * x)
                    let point = CGPoint(x: x * size.width, y: y * size.height)
                    if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                let color = index < 6 ? Color(0xBCE7FF) : Color(0x91CEFA)
                canvas.stroke(path, with: .color(color.opacity(0.33 + 0.2 * cos(strand * 5))), lineWidth: 0.8)
            }
        }
    }
}
