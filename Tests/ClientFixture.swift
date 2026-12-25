import AVFoundation
import Foundation

// Only linked into the isolated CLI test. No production keychain or index.
@main enum ClientFixture {
    static func main() async {
        do { try await run() } catch {
            FileHandle.standardError.write(Data((String(describing: error) + "\n").utf8))
            exit(1)
        }
    }
    static func run() async throws {
        let home = URL(fileURLWithPath: Agents.executable).resolvingSymlinksInPath().deletingLastPathComponent()
        let marker = home.appendingPathComponent(".recall-client-test")
        guard home.lastPathComponent.hasPrefix("recall-clients-"),
            (try? String(contentsOf: marker, encoding: .utf8)) == "local test"
        else { throw Failure("Run with Tests/Clients.py") }
        let mode = CommandLine.arguments.dropFirst().first ?? ""
        let readOnly = ["--hook", "--mcp", "--handoff", "--read-review"].contains(mode)
        let db = try Memory(
            path: home.appendingPathComponent("fixture.sqlite").path, key: String(repeating: "6", count: 64),
            readOnly: readOnly, agentCounters: mode == "--hook" || mode == "--mcp")
        switch mode {
        case "--codex-draft":
            let cli = URL(fileURLWithPath: CommandLine.arguments[2])
            let context = ReplyContext(platform: .whatsapp, thread: [ThreadLine(mine: false, text: "Which train is \(CommandLine.arguments[3])?")])
            let response = try await CodexReply.ask(ReplyPrompt.message(context, book: StyleBook(), codex: true),
                                                    rules: ReplyPrompt.codexRules, cli: cli)
            guard response == "the early one" else { throw Failure("No isolated draft received") }
            let now = Date().ms
            let pages = ["Spring", "Autumn"].map { title in
                Entry(at: now - 30_000, kind: "page", app: "Safari", title: title + " timetable",
                      text: "LocalOnlyBody", url: "https://rail.example.org/\(title)?localOnlyQuery#localOnlyFragment", source: "screen")
            }
            let request = AskClaude.Request(draft: "Find the autumn timetable \(CommandLine.arguments[3])", pages: pages, now: now)
            let prefs = Preferences(ask_codex: true)
            let picks = try await CodexReply.references(request, prefs: prefs, cli: cli, settle: .zero, consent: { true })
            guard picks == [1] else { throw Failure("No isolated reference selection received") }
        case "--enable-review":
            var options: Preferences = try db.request("preferences")
            options.daily_review = true
            let _: Preferences = try db.request("configure", ["preferences": try options.object()])
        case "--read-review":
            let day = try await ReviewDay.load(db, on: Date())
            FileHandle.standardOutput.write(try day.json(detail: true))
        case "--seed":
            let token = CommandLine.arguments.last!
            guard token.count == 12 && token.allSatisfy(\.isHexDigit) else { throw Failure("Expected a random test identifier") }
            var options = Preferences()
            options.hooks = true; options.mcp = true; options.scope = home.appendingPathComponent("workspace").path
            let _: Preferences = try db.request("configure", ["preferences": try options.object()])
            // Search returns a short preview. Keep the receipt beyond it so only a real fetch can expose it.
            let note = Entry(
                kind: "note", title: "Three phase rebuild",
                text: "A three phase rebuild keeps previous results active during indexing. First build a parallel index. "
                    + "Then confirm all rows match the expected version and check the item counts. Finally swap the active index "
                    + "in a single transaction and retire the old one. Checkpoint \(token).")
            let id: Int64 = try db.request("add", ["event": try note.object()])
            let _: Bool = try db.request("share", ["id": id])
            let now = Date().ms
            let n = String(2_100_000_000_000_000_000 + UInt64(token, radix: 16)!)
            for (age, kind, title, url, share) in [
                (Int64(2900), "post", "Sliding animation", "https://x.com/recallfixture/status/" + n, true),
                (Int64(1580), "page", "Reports sidebar", "https://ops.example.org/reports/" + token, true),
                (Int64(900), "page", "Charts", "https://other.example.org/budget", true),
                (Int64(500), "page", "Sidebar animation", "https://excluded.example.org/private", false),
            ] {
                let source = Entry(
                    at: now - age, kind: kind, app: "Google Chrome", title: title, text: "LocalOnlyCaption", url: url, source: "screen")
                guard let ref: Int64 = try db.request("add", ["event": try source.object()], as: Int64?.self) else {
                    throw Failure("Rejected test source " + title)
                }
                if share { let _: Bool = try db.request("share", ["id": ref]) }
            }
            for file in [".codex/hooks.json", ".claude/settings.json"] {
                try Agents.changeHook(home.appendingPathComponent(file), install: true)
            }
        case "--handoff":
            try await handoff(db, home: home)
        case "--pause", "--resume", "--scope", "--other", "--reuse", "--other-reuse", "--stop", "--start", "--everywhere":
            var options: Preferences = try db.request("preferences")
            switch mode {
            case "--pause", "--resume": options.paused = mode == "--pause"
            case "--stop", "--start": options.mcp = mode == "--start"
            case "--everywhere": options.everywhere = true; options.cross_project = false
            default:
                options.cross_project = mode == "--reuse" || mode == "--other-reuse"
                options.scope = home.appendingPathComponent(mode.hasPrefix("--other") ? "other" : "workspace").path
            }
            let _: Preferences = try db.request("configure", ["preferences": try options.object()])
        case "--note", "--pattern":
            let input = FileHandle.standardInput.readDataToEndOfFile()
            let id: Int64
            if mode == "--note" {
                let note = try JSONDecoder().decode([String: String].self, from: input)
                let entry = Entry(title: note["title"]!, text: note["text"]!, project: note["project"] ?? "")
                id = try db.request("add", ["event": try entry.object()])
            } else {
                let pattern = try JSONDecoder().decode([String: String].self, from: input)
                let folder = home.appendingPathComponent(pattern["folder"]!).appendingPathComponent("workspace").standardizedFileURL
                let item: [String: Any] = [
                    "id": pattern["folder"]!, "title": pattern["title"]!, "project": "workspace", "category": "Backend",
                    "at": Date().ms, "summary": pattern["summary"]!, "symbol": "ensureToken", "path": "Core/retry.rs",
                    "line": 31, "commit": pattern["commit"]!, "link": "file:///workspace/Core/retry.rs",
                ]
                let _: Int = try db.request("patterns", ["root": folder.path, "patterns": [item]])
                let entries: [Entry] = try db.request("list", ["filter": "patterns", "limit": 10])
                guard let row = entries.first(where: { $0.title == pattern["title"] }) else { throw Failure("Missing pattern") }
                id = row.id
            }
            print(id)
        case "--share", "--forget", "--pin", "--reject":
            guard let id = Int64(CommandLine.arguments.last!) else { throw Failure("Expected a fixture ID") }
            let result: Bool = try db.request(String(mode.dropFirst(2)), ["id": id])
            if !result { throw Failure("Expected a fixture item") }
        case "--hook":
            let bytes = FileHandle.standardInput.readDataToEndOfFile()
            if let result = try Agents.hook(memory: db, data: bytes) { FileHandle.standardOutput.write(result) }
        case "--mcp":
            try AgentServer(db, arguments: Array(CommandLine.arguments.dropFirst(2)), home: home).run()
        case "--client":
            let args = CommandLine.arguments
            guard args.count >= 5, let host = AgentHost(rawValue: args[2]) else { throw Failure("Select a test client") }
            let client = AgentConnector(host, home: home, cli: URL(fileURLWithPath: args[3]))
            let project = home.appendingPathComponent("workspace").path
            switch args[4] {
            case "connect", "connect-everywhere":
                let stored = try client.connect(project: args[4] == "connect" ? project : "")
                FileHandle.standardOutput.write(try JSONEncoder().encode(stored))
            case "disconnect": try client.disconnect()
            case "check": print(try client.startCheck().topic)
            case "prompt":
                let probe = try client.startCheck()
                print(probe.topic)
                print(probe.prompt)
            case "cancel": client.cancelCheck()
            case "confirm": try client.confirm(args.last!)
            case "status":
                if let saved = client.registration {
                    print(!saved.active ? "off" : saved.verified == nil ? "configured" : "connected")
                } else {
                    print("none")
                }
            default: throw Failure("Choose a test action")
            }
        default: throw Failure("Choose a test fixture mode")
        }
    }

    // Send only fixed sample audio through the local engine, paced as it would
    // arrive during a hold. Measure the final buffer through draft composition.
    static func handoff(_ db: Memory, home: URL) async throws {
        let file = try AVAudioFile(forReading: home.appendingPathComponent("speech.aiff"))
        let rate = file.processingFormat.sampleRate
        let inputs: [Entry] = try db.request("list", ["filter": "web", "limit": 6])
        guard let post = inputs.first(where: { $0.kind == "post" && $0.shared }),
            let ops = inputs.first(where: { $0.title == "Reports sidebar" && $0.shared }),
            let token = ops.url.split(separator: "/").last, token.count == 12, token.allSatisfy(\.isHexDigit)
        else { throw Failure("Expected two permitted visits.") }
        // A public, link-only path allowed by the same domain rules as an ordinary draft.
        let page = "https://ops.tandem.example/reports/" + token.map { String(UnicodeScalar(97 + $0.hexDigitValue!)!) }.joined()
        var latency = [Int64](), packets = [String: String]()
        for iteration in 0...6 {
            let start = Date().ms
            var x = post, sidebar = ops
            x.at = start - 2600; sidebar.at = start - 1450; sidebar.url = page
            x.shared = false; sidebar.shared = false
            let trail = [
                Target(entry: x, start: x.at, end: x.at + 1000, type: .glance),
                Target(entry: sidebar, start: sidebar.at, end: sidebar.at + 1000, type: .glance),
            ]
            let text: String
            let words: [SpokenWord]
            let release: Int64
            if iteration == 0 {
                text = "Make this move like that."; words = []; release = start
            } else {
                file.framePosition = 0
                let (feed, sink) = AsyncStream<AVAudioPCMBuffer>.makeStream()
                let transcription = Task.detached {
                    try await SpeechPipeline.transcribe(
                        stream: feed, locale: Locale(identifier: "en_US"), hints: Vocabulary.developer, interim: { _ in })
                }
                defer { sink.finish(); transcription.cancel() }
                while file.framePosition < file.length {
                    guard let chunk = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2048) else {
                        throw Failure("No buffer")
                    }
                    try file.read(into: chunk)
                    if chunk.frameLength == 0 { break }
                    let due = start + Int64(1000 * Double(file.framePosition) / rate)
                    try await Task.sleep(for: .milliseconds(max(0, due - Date().ms)))
                    sink.yield(chunk)
                }
                release = Date().ms; sink.finish()
                let transcript = try await transcription.value
                text = transcript.text; words = transcript.words
                guard Pointing.tokens(text) == ["make", "this", "move", "like", "that"],
                    words.filter({ !Set(Pointing.tokens($0.word)).isDisjoint(with: ["this", "that"]) }).count == 2
                else { throw Failure("Synthetic comparison was not recognized with both anchors.") }
            }
            let now = Date().ms
            let refs = try await Resolve.gather(
                memory: db, prefs: Preferences(), prompt: text, project: "", trail: trail, words: words, start: start, now: now)
            let matches = refs.compactMap { Draft.automatic($0, trail: trail, start: start, crossProject: false, now: now) }
            let output = Draft.compose(text, matches, terminal: true)
            guard matches.map(\.entry.url) == [page, x.url], output.hasPrefix(text), Draft.canPasteIntoTerminal(output),
                !output.contains("LocalOnlyCaption"), output.contains("this → " + page), output.contains("that → " + x.url)
            else { throw Failure("The source-to-target mapping or disclosure budget changed.") }
            latency.append(Date().ms - release)
            packets[iteration == 0 ? "typed" : "speech"] = output
        }
        var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
        let result: [String: Any] = ["drafts": packets, "ms": latency, "maxrss": usage.ru_maxrss]
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: result))
    }
}
