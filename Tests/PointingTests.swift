import Foundation
import CoreGraphics

@main struct PointingTests {
    static func main() {
        func verify(_ ok: Bool, _ msg: String = "invariant") { if !ok { print("FAIL " + msg); exit(1) } }; let start: Int64 = 10_000_000
        func target(
            _ id: Int64, _ text: String, _ a: Int64, _ b: Int64, _ type: Attention = .glance, _ url: String = "https://ops.tandem.example/agents",
            _ app: String = "Google Chrome"
        ) -> Target {
            let kind = url.hasPrefix("https://x.com/") ? "post" : type == .glance ? "page" : "click"
            let e = Entry(
                id: id, at: start + a, kind: kind, app: app, title: text, text: type == .glance ? "" : text, url: url, source: "screen")
            return Target(entry: e, rect: CGRect(x: 100 * Int(id), y: 120, width: 50, height: 25), start: start + a, end: start + b, type: type)
        }
        let x = target(1, "Animated dropdown, from Flo", -9000, -8000, .glance, "https://x.com/flo/status/123")
        let weekend = target(2, "Weekend train timetable", -7700, -7150, .glance, "https://rail.test/timetable")
        let ops = target(3, "Operations dashboard · Tandem", -6900, -2100)
        let agent = target(4, "A new conversation", -2000, 0, .glance, "", "Codex")
        let trail = [x, weekend, ops, agent]
        let spelling = Reference(hit: Match(event: x.entry, reason: "Check spelling", score: 0, selected: true, quote: ""))
        verify(spelling.uncertain && !spelling.selected, "A spelling fallback is always review-only")
        func check(_ q: String, _ ts: [Target], _ expected: [Int64], words: [SpokenWord] = []) {
            let got = Pointing.resolve(q, timed: words, start: start, trail: ts, now: start + 5000)
            let ids = got.filter(\.selected).map(\.entry.id)
            verify(ids == expected, "\(q) expected \(expected) got \(ids) \(got.map{($0.label,$0.entry.id,$0.rank,$0.reason)})")
        }
        check("use that animation on the sidebar", trail, [1, 3])
        let pricing = target(12, "Pricing | Stripe", -9000, -8000, .glance, "https://stripe.com/pricing")
        check("Use the page I just saw", [pricing, weekend], [2])
        let named = Pointing.resolve("Use the Stripe pricing page I just saw", start: start, trail: [pricing, weekend], now: start + 5000)
        verify(!named.contains { $0.selected && $0.entry.id == 2 }, "a named page cannot point at an unrelated last tab")
        let otherPost = target(13, "Wren on X: Mira inspired this aurora photo", -6000, -5000, .glance, "https://x.com/wren/status/22")
        let otherRef = Reference(entry: otherPost.entry, selected: false)
        verify(Pointing.described("use Mira’s aurora post", among: [otherRef]) == nil, "a mention in the post cannot stand in for its author")
        let aurora = target(14, "Mira on X: An aurora photo", -8000, -7000, .glance, "https://x.com/mirasky/status/23")
        let author = Reference(entry: aurora.entry, selected: false)
        for draft in ["use Mira’s aurora post", "use the post from Mira about aurora", "use @mirasky's aurora post"] {
            verify(Pointing.described(draft, among: [otherRef, author])?.entry.id == 14, "match the byline or handle: \(draft)")
        }
        var sameTopic = otherRef
        sameTopic.entry.title = "Wren on X: An aurora photo"
        verify(Pointing.described("use Mira’s aurora post", among: [sameTopic]) == nil, "a topic match cannot stand in for its author")
        // A "that" opening a clause points at nothing; with a comma after it, or after "like", it still points (shortcut and voice too).
        for q in ["use that, the operations dashboard is better", "check that, the operations dashboard is broken",
                  "make it look like that the operations dashboard", "give that operations dashboard a hover state"] {
            verify(!Pointing.resolve(q, start: start, trail: [ops], now: start + 5000).isEmpty, "still points: \(q)")
        }
        for q in ["mention that the operations dashboard moved", "make sure that there are two operations dashboards",
                  "check that the operations dashboard builds"] {
            verify(Pointing.resolve(q, start: start, trail: [ops], now: start + 5000).isEmpty, "points at nothing: \(q)")
        }
        let landing = target(90, "Landing page layout", -8800, -7600, .glance, "https://example.org/studio")
        let bounce = target(91, "Single bounce animation and motion", -7200, -6200, .glance, "https://x.com/fox/status/765")
        let metrics = target(92, "Landing page bounce rate", -2900, -1900, .glance, "https://metrics.test/rates")
        let snap = target(93, "Double snap animation and motion", -4900, -3700, .glance, "https://x.com/fox/status/876")
        check("Use the landing page layout and the bounce I saw.", [landing, bounce, weekend], [90, 91])
        check("Use the landing page layout and the bounce I saw.", [landing, bounce, snap, metrics], [90, 91])
        check("Use that bounce on the sidebar", [bounce, snap, ops], [91, 3])
        check("Actually use the single bounce instead.", [bounce, snap, ops], [91])
        check("Use that bounce on the sidebar", [snap, ops], [3])
        check("Use the bounce rate for our forecast", [bounce, metrics], [])
        check("Use the single bounce I saw on the panel", [landing, snap, metrics], [])
        let wrong = target(94, "Double bounce animation", -4100, -3150, .glance, "https://x.com/fox/status/489")
        check("Actually use the single bounce instead.", [wrong, metrics], [])
        check("Actually use the single bounce instead.", [bounce, wrong, metrics], [91])
        check("Use the landing page layout and the bounce I saw.", [landing, metrics], [90])
        check("Use the bounce rate I saw", [metrics, bounce], [])
        // Build 47: a typo in "animation" ruled the post out, and the user's own
        // click into the Ghostty prompt took its place. One typo still names the word.
        let post = target(31, "X · Animation for the activity timeline", -12_000, -8_000, .glance, "http://127.0.0.1:61918/post.html")
        let opsSidebar = target(32, "Tandem Ops · Sidebar", -6_000, -3_500, .glance, "http://127.0.0.1:61918/ops.html")
        let prompt = target(33, "Terminal pane · group", -1_000, -1_000, .click, "", "Ghostty")
        check("make that sidebar move like that animatoin i just saw", [post, opsSidebar, prompt], [32, 31])
        let lastPost = target(41, post.entry.title, -39000, -38000, .glance, "http://127.0.0.1:61000/post.html")
        let lastOps = target(42, opsSidebar.entry.title, -38000, -37000, .glance, "http://127.0.0.1:61000/ops.html")
        var visitsAgain = Trail()
        visitsAgain.add(lastPost); visitsAgain.add(lastOps)
        var firstRead = post
        firstRead.end = firstRead.start
        visitsAgain.add(firstRead)
        visitsAgain.stillViewing(post, at: post.end)
        visitsAgain.add(opsSidebar)
        visitsAgain.stillViewing(post, at: start)
        verify(visitsAgain.recent.suffix(2).map(\.duration) == [4000, 2500], "idle foreground ID extends only its own visit")
        visitsAgain.leave(start - 3500)
        visitsAgain.stillViewing(opsSidebar, at: start)
        verify(visitsAgain.recent.last?.end == opsSidebar.end, "a late confirmation cannot inflate a prior tab")
        var tabs = Trail(), first = post, redraw = post, sibling = post
        first.tabID = "a"; redraw.tabID = "a"; sibling.tabID = "b"
        redraw.entry.id += 100; redraw.entry.at += 100
        sibling.entry.id += 200; sibling.entry.at += 200
        tabs.add(first); tabs.add(redraw); tabs.add(sibling)
        verify(tabs.recent.map(\.entry) == [redraw.entry, sibling.entry], "a redraw retains one complete source and an identical tab is separate")
        var loaded = redraw
        loaded.entry.text = "Timeline loaded"
        tabs.refill(redraw, with: loaded)
        verify(tabs.recent.map(\.entry) == [loaded.entry, sibling.entry], "a delayed load cannot replace an identical sibling tab")
        check("make that sidebar move like that animatoin i just saw", visitsAgain.recent + [prompt], [32, 31])
        check("use that animation on the sidebar", visitsAgain.recent, [31, 32])
        let rival = target(43, post.entry.title, -7800, -6100, .glance, "https://motion.test/other")
        check("use that animation on the sidebar", [post, rival, opsSidebar], [32])
        var consecutive = Trail()
        consecutive.add(target(101, post.entry.title, -17_500, -16_500, .glance, "https://motion.test/old"))
        consecutive.add(target(102, opsSidebar.entry.title, -16_500, -15_500, .glance, "https://ops.test/old"))
        let earlier = consecutive.recent
        let again = "use that animation on the sidebar"
        check(again, earlier + [post, opsSidebar], [])
        consecutive.delivered(through: start - 14_000)
        check(again, consecutive.recent + [post, opsSidebar], [31, 32])
        check(again, consecutive.recent + [post, rival, opsSidebar], [32])
        check(again, consecutive.recent + [opsSidebar], [101])
        verify(Pointing.close("animatoin", "animation") && Pointing.close("sidbar", "sidebar") && Pointing.close("dashbord", "dashboard")
            && Pointing.close("toolbat", "toolbar"), "one typo")
        verify(!Pointing.close("headed", "header") && !Pointing.close("post", "pots") && !Pointing.close("animate", "animation"), "not a typo")
        let bursts = (0...1).flatMap { cycle -> [Target] in
            let t: Int64 = cycle == 0 ? -61_050 : -1_050
            return [
                target(Int64(20 + cycle), "Animation source", t, t + 285, .glance, "https://x.com/demo/status/\(400000000+cycle)"),
                target(3, "Reports sidebar", t + 295, t + 580),
            ]
        }
        let repeatedTasks = Pointing.resolve("Use that animation on the sidebar", start: start, trail: bursts, now: start)
        verify(
            repeatedTasks.filter(\.selected).map(\.entry.id) == [21, 3],
            "current pair after a one-minute task change \(repeatedTasks.map { ($0.entry.id, $0.rank, $0.selected) })")
        check("Put that animation onto the sidebar, please.", trail, [1, 3])
        check("Don't change the font, use that animation on the sidebar.", trail, [1, 3])
        for request in [
            "Don't use that animation on the sidebar", "Never include that post", "Do not attach anything to this",
            "Use that animation on the sidebar without extra context", "No references, make this move like that",
            "Use the page I just saw. Don’t include links.", "Make this move like that. Skip Recall.",
        ] {
            check(request, trail, [])
        }
        check("Use the page I just saw.", trail, [3])
        check("Reference the tab I just visited.", [ops, x, weekend, agent], [3])
        check("Never include the page I just saw.", trail, [])
        check("use the animation on the sidebar", trail, [1, 3])
        check("make this like that", [x, ops, agent], [3, 1])
        let pair = [SpokenWord(word: "this", start: 0.35, end: 0.49), SpokenWord(word: "that", start: 0.95, end: 1.13)]
        check("make this like that", trail, [3, 1], words: pair)
        check("Make this move like that.", trail, [3, 1])
        verify(Pointing.resolve("Make this move like that.", start: start, trail: trail, now: start + 5000).map(\.label) == ["this", "that"])
        check("Make this move like that.", [x, ops, agent], [3, 1], words: pair)
        check("Can we make that sidebar move like the animation I just saw?", [x, ops, weekend, agent], [3, 1])
        check("Use that animation on this sidebar.", [ops, x, agent], [1, 3])
        check("make this, like that.", trail, [3, 1])
        check(
            "use that animation on the sidebar", trail, [1, 3],
            words: [SpokenWord(word: "that", start: 0.4, end: 0.5), SpokenWord(word: "sidebar", start: 1.4, end: 1.9)])
        check("Write a Rust function for converting kilograms to pounds", trail, [])
        check("Can you ensure that it compiles?", trail, [])
        check("that email from Kim yesterday", trail, [])
        check("that X post about deep sea geology", [], [])
        check("use that animation on the sidebar", [weekend, agent], [])
        let repeated: [Target] = (1...5).map { (n: Int) -> Target in
            target(
                Int64(100 + n), "Animation sample", Int64(n) * 1300 - 8200, Int64(n) * 1300 - 7300, .glance,
                "https://x.com/atlas/status/\(n)")
        }
        check("Use that animation.", repeated, [])
        check("Write a test for this.cache.load().", trail, [])
        check("Why does this fail? \u{0060}this == nil\u{0060}", trail, [])
        check("Apply the animation to the sidebar in \u{0060}this.ui.ts\u{0060}", trail, [1, 3])
        check(
            "Use this button, actually the previous one.",
            [target(50, "Publish button", -4200, -3800, .click), target(51, "Queue button", -2100, -1700, .click)], [50])
        let refs = [
            target(5, "Transition effect", 0, 1100, .hover, "https://x.com/name/status/555"),
            target(6, "Approve buttons", 1650, 2850, .click),
            target(7, "Search card padding", 3600, 4550, .hover, "https://example.org/library"),
        ]
        let ordered = "Take this animation, apply it to these buttons, keep the spacing from here."
        let times = [
            SpokenWord(word: "this", start: 0.30, end: 0.48), SpokenWord(word: "these", start: 2.1, end: 2.22),
            SpokenWord(word: "here.", start: 4.20, end: 4.44),
        ]
        check(ordered, refs, [5, 6, 7], words: times)
        check(ordered, refs, [5, 6, 7])
        check("make this like that", [refs[0], refs[1]], [6, 5])
        check(
            "take this button, actually the one next to it",
            [target(8, "Save button", 0, 1100, .hover), target(9, "Open button", 1800, 3000, .hover)], [9],
            words: [SpokenWord(word: "this", start: 0.2, end: 0.5), SpokenWord(word: "one", start: 2.0, end: 2.3)])
        check(
            "take this button, actually the one next to it", [target(8, "Edit", 0, 1100, .hover), target(9, "Edit", 1800, 3000, .hover)], [9],
            words: [SpokenWord(word: "this", start: 0.2, end: 0.5), SpokenWord(word: "one", start: 2.0, end: 2.3)])
        check(
            "take this button, actually the one next to it",
            [target(8, "Save button", 0, 1100, .hover), target(9, "Open button", 1800, 3000, .hover, "https://other.example/")], [],
            words: [SpokenWord(word: "this", start: 0.2, end: 0.5), SpokenWord(word: "one", start: 2.0, end: 2.3)])
        check(
            "take this button, actually the one next to it", [target(8, "Save button", 0, 1100, .hover)], [],
            words: [SpokenWord(word: "this", start: 0.2, end: 0.5)])
        let tied = [target(10, "Red button", 0, 490, .hover), target(11, "Blue button", 510, 1000, .hover)]
        let tie = Pointing.resolve(
            "this button", timed: [SpokenWord(word: "this", start: 0.45, end: 0.55)], start: start, trail: tied, now: start + 1300)
        verify(tie.count == 1 && tie[0].uncertain && !tie[0].selected && tie[0].alternatives.count == 2)
        var buffer = Trail()
        for t in trail { buffer.add(t) }
        buffer.remove(x.entry)
        verify(buffer.recent.count == 3)
        buffer.clear()
        verify(buffer.recent.isEmpty)
        // Links opened from a terminal: its clicks are not a sidebar, so a brief look at the
        // dashboard still wins over them.
        func terminal(_ id: Int64, _ a: Int64, _ b: Int64, _ type: Attention) -> Target {
            let e = Entry(
                id: id, at: start + a, kind: type == .glance ? "focus" : "click", app: "Ghostty", title: "Recall feedback",
                text: type == .glance ? "" : "Terminal · text entry area", source: "screen")
            return Target(entry: e, rect: type == .glance ? .zero : CGRect(x: 400, y: 400, width: 900, height: 600), start: start + a, end: start + b, type: type)
        }
        let opened = [
            terminal(80, -15_400, -14_500, .glance), terminal(81, -15_100, -15_100, .click),
            target(82, "X · Animation for the activity timeline", -14_400, -13_600, .glance, "https://x.com/flo/status/123"),
            terminal(83, -13_600, -12_700, .glance), terminal(84, -13_300, -13_300, .click),
            target(85, "Agents · Tandem Ops", -12_600, -11_800, .glance, "https://ops.tandem.example/agents"),
            terminal(86, -11_800, -9_800, .glance),
        ]
        check("make that sidebar move like the animation I just saw", opened, [85, 82])
        // The last terminal click fits neither "sidebar" nor a UI kind, only the expected order.
        check("use that animation on the sidebar", opened + [terminal(87, -11_400, -11_400, .click)], [82, 85])
        // Ninety seconds of thought after a look with a detour: the first page ended 104 s ago.
        check("make that sidebar move like the animation I just saw", opened.map { var t = $0; t.start -= 90_000; t.end -= 90_000; return t }, [85, 82])
        // A button in another window is no sidebar, even when the pointer rested on it (VM ladder, +field detour).
        func field(_ id: Int64, _ a: Int64, _ b: Int64, _ type: Attention = .glance) -> Target {
            let e = Entry(
                id: id, at: start + a, kind: type == .glance ? "focus" : "click", app: "Local Field", title: "Recall · Local insertion test",
                text: type == .glance ? "" : "Run · button", source: "screen")
            return Target(entry: e, rect: type == .glance ? .zero : CGRect(x: 490, y: 700, width: 76, height: 30), start: start + a, end: start + b, type: type)
        }
        let detour = [
            field(90, -15_500, -14_900), field(91, -15_000, -13_500, .hover),
            target(92, "Agents · Tandem Ops", -12_700, -11_900, .glance, "https://ops.tandem.example/agents"), field(93, -11_900, -11_300),
            target(94, "X · Animation for the activity timeline", -9_000, -8_200, .glance, "https://x.com/flo/status/123"),
            field(95, -8_200, -6_000),
        ]
        check("make that sidebar move like the animation I just saw", detour, [92, 94])
        // Every picked reference says why, in plain words built from the trail.
        let opsPage = target(70, "Reports · Tandem Ops", -30_000, -14_000, .glance, "https://ops.tandem.example/reports")
        var rest = target(71, "Reports · Tandem Ops", -24_000, -20_000, .hover, "https://ops.tandem.example/reports")
        rest.entry.text = "Reports sidebar · text"
        let seen = target(72, "Animation for the activity timeline", -14_000, -12_000, .glance, "https://x.com/flo/status/9")
        let why = Pointing.resolve(
            "make that sidebar move like the animation I just saw", start: start, trail: [opsPage, rest, seen, agent], now: start)
        verify(
            why.filter(\.selected).map(\.reason) == ["Pointer on Reports sidebar 4 s · 20 s ago", "You said 'animation' · last page you viewed"],
            "reasons \(why.map { ($0.entry.id, $0.reason) })")
        let clicked = Pointing.resolve(
            "use this button", start: start, trail: [target(73, "Publish button", -4200, -3800, .click)], now: start)
        verify(clicked.map(\.reason) == ["You clicked Publish button · 3 s ago"], "click reason \(clicked.map(\.reason))")
        var approve = target(74, "Approve", 0, 1100, .hover)
        approve.entry.text = "Approve · button"
        let pointed = Pointing.resolve(
            "make this blue", timed: [SpokenWord(word: "this", start: 0.3, end: 0.5)], start: start, trail: [approve], now: start + 1500)
        verify(pointed.map(\.reason) == ["Pointer on Approve 1 s · as you said 'this'"], "speech reason \(pointed.map(\.reason))")
        // A visit recorded in two pieces reports the whole time on the page.
        let pieces = [ops, target(3, "Operations dashboard · Tandem", -1500, -1100), agent]
        let whole = Pointing.resolve("make that dashboard bigger", start: start, trail: pieces, now: start + 5000)
        verify(whole.map(\.reason) == ["You said 'dashboard' · last page you viewed"], "pieces \(whole.map(\.reason))")
        let total = Pointing.resolve("make that sidebar bigger", start: start, trail: pieces, now: start + 5000)
        verify(total.map(\.reason) == ["Viewed 5 s · last page you viewed"], "pieces \(total.map(\.reason))")
        let page = Pointing.resolve("Use the page I just saw.", start: start, trail: trail, now: start + 5000)
        verify(page.map(\.reason) == ["Last page you viewed · 7 s ago"], "page reason \(page.map(\.reason))")
        verify(
            [0, 1500, 45_000, 125_000, 7_300_000, 90_000_000, 260_000_000].map(Reference.ago)
                == ["just now", "just now", "45 s ago", "2 min ago", "2 h ago", "1 day ago", "3 days ago"], "ago wording")
        var still = Trail()
        still.add(rest)
        still.rest(start - 1000)
        verify(still.recent[0].end == start - 1000, "a resting pointer lasts")
        still.leave(start)
        still.rest(start + 9000)
        verify(still.recent[0].end <= start, "a rest ends when the page is left")
        print("Pointing tests passed")
    }
}
