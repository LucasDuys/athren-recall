import AppKit

// About you and automatic agent connections. Temp HOME folders, fake CLIs and an in-memory store only: never the
// real Keychain, Recall data, ~/.claude, ~/.codex or the screen. Run: Scripts/check.sh (or --about).
@main @MainActor enum AboutYouTests {
    static func check(_ ok: Bool, _ why: String) throws { if !ok { throw Failure("About you · " + why) } }
    static let fm = FileManager.default
    static let base = fm.temporaryDirectory.appendingPathComponent("RecallAboutTests-" + UUID().uuidString).resolvingSymlinksInPath()
    static let app = "/Applications/Athren Recall.app/Contents/MacOS/Recall"

    static func main() async {
        do {
            try fm.createDirectory(at: base, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: base) }
            try await autoConnect()
            try configFiles()
            try await profile()
            try await agentTool()
            try companyAndSources()
            try findsTools()
            try privateWindows()
            try await safeConnections()
            try await twoSearches()
            try await settingsChangeMeanwhile()
            print("About you tests passed")
        } catch { print(error.localizedDescription); exit(1) }
    }

    static func folder(_ name: String) throws -> URL {
        let url = base.appendingPathComponent(name)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    static func script(_ url: URL, _ body: String) throws -> URL {
        try ("#!/bin/bash\n" + body).write(to: url, atomically: true, encoding: .utf8)
        try standIn(url)
        return url
    }
    static func json(_ url: URL) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]
    }
    static func write(_ url: URL, _ text: String) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
    static func lines(_ url: URL) -> Int { ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").count }

    // Fake Claude Code and Codex CLIs: they log each call and keep the Recall entry where the real ones do.
    static func clis(_ bin: URL) throws -> [AgentHost: URL] {
        let claude = try script(bin.appendingPathComponent("claude"), """
            echo "$*" >> "$HOME/claude.calls"
            [ -f "$HOME/Library/Application Support/Athren Recall/Connections/auto.json" ] || echo unclaimed >> "$HOME/claude.calls"
            [ "$1" = --version ] && { echo "2.1.30 (Claude Code)"; exit 0; }
            /usr/bin/python3 - "$@" <<'PY'
            import json, os, sys
            path = os.path.join(os.environ["HOME"], ".claude.json")
            root = json.load(open(path)) if os.path.exists(path) else {}
            args = sys.argv[1:]
            servers = root.setdefault("mcpServers", {})
            if args[1] == "add":
                i = args.index("--")
                servers["recall"] = {"type": "stdio", "command": args[i + 1], "args": args[i + 2:], "env": {}}
            elif args[1] == "remove":
                servers.pop("recall", None)
            json.dump(root, open(path, "w"), indent=2)
            PY
            """)
        let codex = try script(bin.appendingPathComponent("codex"), """
            echo "$*" >> "$HOME/codex.calls"
            [ "$1" = --version ] && { echo "codex-cli 0.80.0"; exit 0; }
            /usr/bin/python3 - "$@" <<'PY'
            import json, os, sys
            state = os.path.join(os.environ["HOME"], ".codex", "recall.json")
            os.makedirs(os.path.dirname(state), exist_ok=True)
            open(os.path.join(os.environ["HOME"], ".codex", "config.toml"), "a").close()
            args = sys.argv[1:]
            if args[1] == "get":
                if not os.path.exists(state):
                    print("Error: No MCP server named 'recall' found."); sys.exit(1)
                print(open(state).read())
            elif args[1] == "add":
                i = args.index("--")
                json.dump({"name": "recall", "enabled": True,
                           "transport": {"type": "stdio", "command": args[i + 1], "args": args[i + 2:]}}, open(state, "w"))
            elif args[1] == "remove":
                os.remove(state)
            PY
            """)
        return [.claude: claude, .codex: codex]
    }

    static func autoConnect() async throws {
        let home = try folder("home"), bin = try folder("bin")
        let fake = try clis(bin)
        let other = #"{"mcpServers":{"other":{"command":"/usr/bin/true","args":[]}},"projects":{"/tmp/x":{"allowedTools":[]}}}"#
        try write(home.appendingPathComponent(".claude.json"), other)
        let cursorFile = home.appendingPathComponent(".cursor/mcp.json")
        let cursorBefore = #"{"mcpServers":{"figma":{"url":"http://127.0.0.1:3845/mcp"}},"theme":"dark"}"#
        try write(cursorFile, cursorBefore)
        var installed: Set<String> = ["com.todesktop.230313mzl4w4u92", "com.microsoft.VSCode"]
        var auto = AutoConnect(home: home, command: app, cli: { fake[$0] }, locate: { installed.contains($0) })

        let first = auto.run()
        try check(first == ["Codex", "Claude Code", "Cursor", "VS Code"], "every installed client connected: \(first)")
        let claude = try json(home.appendingPathComponent(".claude.json"))
        let servers = claude["mcpServers"] as? [String: Any]
        let entry = servers?["recall"] as? [String: Any]
        try check(entry?["command"] as? String == app && (entry?["args"] as? [String])?.prefix(3) == ["--mcp", "--connection", "claude"],
                  "Claude Code user-scope entry: \(String(describing: entry))")
        try check(servers?["other"] != nil && claude["projects"] != nil, "Claude Code's other servers and projects kept")
        try check(try String(contentsOf: home.appendingPathComponent("claude.calls"), encoding: .utf8)
                    .contains("mcp add --scope user --transport stdio recall -- " + app + " --mcp --connection claude"),
                  "registered with user scope")
        try check(fm.fileExists(atPath: home.appendingPathComponent(".codex/recall.json").path), "Codex entry")
        let cursor = try json(cursorFile)
        let cursorServers = cursor["mcpServers"] as? [String: Any]
        try check(cursorServers?["figma"] != nil && cursor["theme"] as? String == "dark", "Cursor's own entries kept")
        try check((cursorServers?["recall"] as? [String: Any])?["args"] as? [String] == ["--mcp"], "Cursor entry")
        try check(try String(contentsOf: cursorFile.appendingPathExtension("recall-backup"), encoding: .utf8) == cursorBefore,
                  "backup beside the Cursor file")
        let vscode = (try json(home.appendingPathComponent(".copilot/mcp-config.json"))["mcpServers"] as? [String: Any])?["recall"] as? [String: Any]
        try check(vscode?["type"] as? String == "stdio" && vscode?["tools"] as? [String] == ["*"] && vscode?["command"] as? String == app,
                  "VS Code (Copilot) entry: \(String(describing: vscode))")
        try check(!fm.fileExists(atPath: home.appendingPathComponent("Library/Application Support/Claude").path), "a missing app is skipped")
        for host in AgentHost.allCases {
            let skill = try String(contentsOf: RecallSkill.file(host, home: home), encoding: .utf8)
            try check(skill == RecallSkill.text && skill.contains("search_recall") && skill.contains("about_me"), "skill for \(host.name)")
        }
        try check(auto.done && auto.connected == ["codex", "claude", "cursor", "vscode"], "recorded: \(auto.connected)")
        try check(!(try String(contentsOf: home.appendingPathComponent("claude.calls"), encoding: .utf8)).contains("unclaimed"),
                  "recorded before the first client, so a cut-short run never repeats")

        // Once: a second launch runs no client and writes nothing.
        let calls = lines(home.appendingPathComponent("claude.calls"))
        let cursorNow = try Data(contentsOf: cursorFile)
        try check(auto.run().isEmpty && lines(home.appendingPathComponent("claude.calls")) == calls
                  && (try Data(contentsOf: cursorFile)) == cursorNow, "nothing runs twice")

        // Disconnect, as Settings → Agent access does it: entries and skill files go, the rest stays.
        try AgentConnector(.claude, home: home, cli: fake[.claude], command: app).disconnect()
        RecallSkill.remove(.claude, home: home)
        try ConfigClient(.cursor, home: home, command: app).disconnect()
        let after = try json(home.appendingPathComponent(".claude.json"))["mcpServers"] as? [String: Any]
        try check(after?["recall"] == nil && after?["other"] != nil, "Claude Code entry removed, others kept")
        try check(!fm.fileExists(atPath: RecallSkill.file(.claude, home: home).deletingLastPathComponent().path), "Claude skill folder removed")
        try check(fm.fileExists(atPath: RecallSkill.file(.codex, home: home).path), "Codex skill stays while Codex is connected")
        let cursorAfter = try json(cursorFile)["mcpServers"] as? [String: Any]
        try check(cursorAfter?["recall"] == nil && cursorAfter?["figma"] != nil, "Cursor entry removed, figma kept")

        // Never again on its own: not a disconnected client, not an app installed later (Agent access connects those).
        installed.insert("com.anthropic.claudefordesktop")
        auto.locate = { installed.contains($0) }
        try check(auto.run().isEmpty, "once per install")
        try check(try json(cursorFile)["mcpServers"].map { ($0 as? [String: Any])?["recall"] == nil } == true
                  && (try json(home.appendingPathComponent(".claude.json"))["mcpServers"] as? [String: Any])?["recall"] == nil
                  && !fm.fileExists(atPath: home.appendingPathComponent("Library/Application Support/Claude").path),
                  "a disconnected client is not reconnected")
        try ConfigClient(.desktop, home: home, command: app).connect()
        let desktop = try json(home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json"))
        try check(((desktop["mcpServers"] as? [String: Any])?["recall"] as? [String: Any])?["command"] as? String == app, "Claude Desktop entry")

        // Nothing installed: nothing written.
        let bare = try folder("bare")
        let none = AutoConnect(home: bare, command: app, cli: { _ in nil }, locate: { _ in false })
        try check(none.run().isEmpty && none.connected.isEmpty && !fm.fileExists(atPath: bare.appendingPathComponent(".claude.json").path),
                  "nothing installed, nothing written")

        // An install that finished its welcome before this build is recorded as done, connecting nothing.
        let upgraded = try folder("upgraded")
        let earlier = AutoConnect(home: upgraded, command: app, cli: { fake[$0] }, locate: { _ in true })
        let model = try Workspace(store())
        model.autoConnect(earlier, existing: true)
        try await Task.sleep(for: .milliseconds(200))
        try check(earlier.done && earlier.connected.isEmpty && !fm.fileExists(atPath: upgraded.appendingPathComponent(".claude.json").path)
                  && !fm.fileExists(atPath: upgraded.appendingPathComponent(".cursor").path), "an existing install keeps its choices")

        // Accessibility left from an earlier install: nothing is connected before he agreed on the first screen.
        let again = try folder("again")
        let returning = AutoConnect(home: again, command: app, cli: { _ in nil }, locate: { $0 == "com.todesktop.230313mzl4w4u92" })
        let fresh = try Workspace(store())
        fresh.trusted = true
        fresh.autoConnect(returning, existing: false)
        try await Task.sleep(for: .milliseconds(200))
        try check(!returning.done && !fm.fileExists(atPath: again.appendingPathComponent(".cursor/mcp.json").path), "no agent is connected before he agreed")
        fresh.autoConnect(returning, existing: false, agreed: true)
        // A no stays a no. First: switched off, window closed or Recall quit, then the first button.
        defer { UserDefaults.standard.removeObject(forKey: "RecallConnectsAgents") }
        func client(_ name: String) throws -> (Workspace, AutoConnect, URL) {
            let home = try folder(name), model = try Workspace(store())
            model.work = {}
            model.auto = AutoConnect(home: home, command: app, cli: { _ in nil }, locate: { $0 == "com.todesktop.230313mzl4w4u92" })
            model.configChanged = { [unowned model] _ in model.configure(nil) }
            Profile.of(model.memory).writer = ProfileWriter(home: home, name: "Test Person", cli: { nil })
            return (model, model.auto!, home.appendingPathComponent(".cursor/mcp.json"))
        }
        func untouched(_ auto: AutoConnect, _ file: URL) async throws -> Bool {
            try await Task.sleep(for: .milliseconds(300))
            return auto.done && auto.connected.isEmpty && !fm.fileExists(atPath: file.path)
        }
        try client("no-before").0.connects = false
        let (back, never, nothing) = try client("no-before-again")
        try check(!back.connects && back.offersAgents, "his no is gone after closing the window")
        back.trusted = true
        back.agree()
        try check(try await untouched(never, nothing) && !back.prefs.mcp && !back.offersAgents, "a no, and every AI app was connected")
        back.stop()
        // Second: a yes, Back, a no, and only then Accessibility, in the System Settings window that was still open.
        UserDefaults.standard.removeObject(forKey: "RecallConnectsAgents")
        let (waiting, changed, none2) = try client("no-after")
        waiting.trusted = false
        waiting.agree()
        try check(waiting.connects && !changed.done && waiting.offersAgents, "nothing without Accessibility, and the switch still counts")
        waiting.connects = false
        waiting.trusted = true
        try check(try await untouched(changed, none2) && !waiting.prefs.mcp, "a no after the first click was not heard")
        waiting.stop()
        UserDefaults.standard.removeObject(forKey: "RecallConnectsAgents")
        // Third: a yes, Back, and "What stays, what goes" while they are being connected. No switch that would do nothing.
        let (busy, _, _) = try client("no-during"), hold = DispatchSemaphore(value: 0)
        busy.auto?.locate = { hold.wait(); hold.signal(); return $0 == "com.todesktop.230313mzl4w4u92" }
        busy.trusted = true
        busy.agree()
        let offered = busy.offersAgents
        hold.signal()
        for _ in 0..<100 where busy.auto?.connected.isEmpty != false || !busy.prefs.mcp { try await Task.sleep(for: .milliseconds(50)) }
        try check(!offered, "a switch for his AI apps while they are being connected, and a no that nobody hears")
        try check(busy.auto?.connected == ["cursor"] && busy.prefs.mcp && !busy.offersAgents, "his yes connected nothing")
        busy.stop()

        // A yes stays a yes: agreed, "Not now" at Accessibility, finished, restarted by an update, and Accessibility a day later.
        let marks = [SetupStep.key, SetupStep.agreed, SetupStep.finished, MacAccess.later]
        marks.forEach(UserDefaults.standard.removeObject)
        defer { marks.forEach(UserDefaults.standard.removeObject) }
        let (before, _, _) = try client("yes-later")
        before.trusted = false
        before.launch(replay: false)
        before.agree()
        before.setup = .app
        before.finishSetup()
        before.stop()
        let (resumed, kept, connected) = try client("yes-later")
        resumed.trusted = false
        resumed.launch(replay: false)
        try check(resumed.setup == nil && !kept.done && resumed.offersAgents, "his yes to AI apps is lost at a restart without Accessibility")
        resumed.trusted = true
        for _ in 0..<40 where kept.connected.isEmpty || !resumed.prefs.mcp { try await Task.sleep(for: .milliseconds(50)) }
        try check(kept.connected == ["cursor"] && fm.fileExists(atPath: connected.path) && resumed.prefs.mcp, "Accessibility came later, and no AI app was connected")
        resumed.stop()

        // He goes on with setup while they connect: another key, or a yes to prepared replies.
        fresh.set { $0.reply_key = "option" }
        for _ in 0..<40 where returning.connected.isEmpty || !fresh.prefs.mcp || fresh.configuring { try await Task.sleep(for: .milliseconds(50)) }
        try check(returning.connected == ["cursor"], "and every one found is, right after: \(returning.connected)")
        try check(fresh.prefs.mcp && fresh.prefs.everywhere && fresh.prefs.reply_key == "option", "connected, and lookups stay off without a word")
        print("auto-connect: Claude Code, Codex, Cursor, VS Code once per install; skips missing apps; never after Disconnect; upgrades untouched")
    }

    static func configFiles() throws {
        let home = try folder("files")
        let file = home.appendingPathComponent(".cursor/mcp.json")
        let commented = "{\n  // mine\n  \"mcpServers\": {}\n}\n"
        try write(file, commented)
        let client = ConfigClient(.cursor, home: home, command: app)
        try check((try? client.connect()) == nil && (try String(contentsOf: file, encoding: .utf8)) == commented
                  && !fm.fileExists(atPath: file.path + ".recall-backup"), "a file with comments is left alone")
        let foreign = #"{"mcpServers":{"recall":{"command":"/opt/other/recall","args":["serve"]}}}"#
        try write(file, foreign)
        try check((try? client.connect()) == nil && (try? client.disconnect()) == nil
                  && (try String(contentsOf: file, encoding: .utf8)) == foreign && !client.connected, "someone else's recall entry stays")
        try write(file, "")
        try client.connect()
        try check(client.connected, "an empty file gets the entry")
        // Recall's entry from an earlier app location is repaired by Connect and removed by Disconnect.
        let moved = #"{"mcpServers":{"recall":{"command":"/Users/x/Downloads/Athren Recall.app/Contents/MacOS/Recall","args":["--mcp"]}}}"#
        try write(file, moved)
        try check(!client.connected, "an old location is not connected")
        try client.connect()
        try check(client.connected, "Connect repairs a moved app's entry")
        try write(file, moved)
        try client.disconnect()
        try check((try json(file)["mcpServers"] as? [String: Any])?.isEmpty == true, "Disconnect removes a moved app's entry")
        // A read-only file stays as it is.
        try write(file, "{}")
        try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file.path)
        try check((try? client.connect()) == nil && (try String(contentsOf: file, encoding: .utf8)) == "{}", "a read-only file is left alone")
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let link = home.appendingPathComponent("Library/Application Support/Claude")
        try fm.createDirectory(at: link, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: link.appendingPathComponent("claude_desktop_config.json").path, withDestinationPath: file.path)
        try check((try? ConfigClient(.desktop, home: home, command: app).connect()) == nil, "a linked settings file is refused")
        // A skill folder the user wrote is never removed.
        try write(RecallSkill.file(.claude, home: home), "---\nname: mine\n---\n")
        RecallSkill.remove(.claude, home: home)
        try check(fm.fileExists(atPath: RecallSkill.file(.claude, home: home).path), "a foreign SKILL.md stays")
        try RecallSkill.install(.codex, home: home)
        let extra = RecallSkill.file(.codex, home: home).deletingLastPathComponent().appendingPathComponent("notes.md")
        try write(extra, "mine")
        RecallSkill.remove(.codex, home: home)
        try check(!fm.fileExists(atPath: RecallSkill.file(.codex, home: home).path) && fm.fileExists(atPath: extra.path),
                  "Disconnect removes Recall's SKILL.md and keeps files the user added beside it")
        print("config files: comments, foreign entries and links left alone; backups kept")
    }

    static let day: Int64 = 86_400_000
    static func page(_ title: String, _ url: String, at: Int64) -> Entry {
        Entry(at: at, kind: "page", app: "Google Chrome", title: title, url: url, source: "screen")
    }
    // Synthetic days: two apps in front, GitHub and (with `company`) the company site and inbox, pages naming other
    // people, and typed prompts in each project folder (the first project most), some in Dutch, all naming a person.
    static func history(_ days: Range<Int>, _ projects: [String], from start: Int64, company: Bool = true) -> ProfileWriter.History {
        var h = ProfileWriter.History()
        let dutch = ["maak de knop iets groter en zet hem rechts onderin", "kun je de tekst korter maken voor de pagina",
                     "zet de kleuren terug naar de vorige versie", "voeg een test toe voor de nieuwe functie",
                     "waarom werkt de knop niet meer na de laatste update"]
        for d in days {
            let t = start + Int64(d) * day
            for m in 0..<30 {
                h.screen.append(Entry(at: t + Int64(m) * 120_000, kind: "focus", app: m % 3 == 0 ? "Codex" : "Ghostty", title: "w", source: "screen"))
            }
            for i in 0..<3 { h.web.append(page("Pull request \(i) · vercel/next.js", "https://github.com/vercel/next.js/pull/\(d * 10 + i)", at: t + 4_000_000 + Int64(i) * 1000)) }
            if company {
                h.web.append(page("Fabrikam", "https://fabrikam.example/", at: t + 4_100_000))
                h.mail.append(Entry(at: t + 4_400_000, kind: "mail", app: "Google Chrome", title: "Inbox - test@fabrikam.example - Gmail", url: "https://mail.google.com/mail/u/0/"))
            }
            h.web.append(page("Call notes with Jan Jansen", "https://notes.example.org/call/\(d)", at: t + 4_200_000))
            h.web.append(page("Offer for Pieter de Vries | Jansen Ferns", "https://crm.example.org/deals/\(d)", at: t + 4_300_000))
            for (i, text) in dutch.enumerated() {
                h.prompts.append(Entry(at: t + 4_500_000 + Int64(i) * 1000, kind: "prompt", app: "Codex", text: text, project: "/Users/x/dev/\(projects[0])"))
            }
            for (k, name) in projects.enumerated() {
                for i in 0..<2 {
                    h.prompts.append(Entry(at: t + 5_000_000 + Int64(k * 20 + i) * 1000, kind: "prompt", app: "Codex",
                                           text: "make the \(name.lowercased()) sidebar match what jan jansen asked for, take \(i)",
                                           project: "/Users/x/dev/\(name)-2026-12-0\(k % 9 + 1)"))
                }
            }
            h.prompts.append(Entry(at: t + 6_000_000, kind: "voice", app: "Mail", text: "Dear Pieter, the invoice is attached"))
        }
        return h
    }

    static func store() throws -> Memory { try Memory(path: ":memory:", key: String(repeating: "7", count: 64)) }

    static func profile() async throws {
        let home = try folder("profile-home"), bin = try folder("profile-bin")
        try write(home.appendingPathComponent(".gitconfig"), "[core]\n\teditor = vim\n[user]\n\tname = Test Person\n\temail = test@fabrikam.example\n")
        // Fake Haiku: one line per topic from the names in its evidence; with name-leak present, a line naming a person.
        let claude = try script(bin.appendingPathComponent("claude"), #"""
            printf '%s\n' "$@" > "$HOME/haiku.args"
            input=$(cat)
            printf '%s\n=====\n' "$input" >> "$HOME/haiku.input"
            echo x >> "$HOME/haiku.calls"
            names() { printf '%s\n' "$input" | sed -n "$1" | paste -sd, - | sed 's/,/, /g'; }
            case "$input" in
              *"Topic: Company"*) line="Works at Fabrikam (fabrikam.example)." ;;
              *"Topic: Current projects"*) line="Current projects: $(names 's/^- Project folder: \([A-Za-z]*\).*/\1/p')." ;;
              *"Topic: Main tools"*) line="Main tools: $(names 's/^- \([A-Za-z ]*\) (.*/\1/p')." ;;
              *"Topic: How"*) line="Writes short, lowercase prompts without end punctuation." ;;
              *"Topic: Languages"*) line="Writes in $(names 's/^- \([A-Za-z]*\): .*/\1/p' | sed 's/, / and /')." ;;
            esac
            [ -f "$HOME/name-leak" ] && line="Works with Jansen Ferns on parcels."
            printf '{"type":"result","subtype":"success","is_error":false,"result":"%s"}' "$line"
            """#)
        let calls = home.appendingPathComponent("haiku.calls")
        let writer = ProfileWriter(home: home, name: "Test Person", cli: { claude }, timeout: 10)
        let p = Profile(try store(), writer: writer)
        let now = Calendar.current.startOfDay(for: Date()).ms + 10 * 3_600_000
        let first = ["Alpha", "Bravo", "Charlie", "Delta"]
        p.history = { _ in history(0..<10, first, from: now - 10 * day) }
        func facts() -> [String] { p.record?.facts.map(\.key) ?? [] }
        func text() -> String { p.record?.text ?? "" }
        func rows() -> [String] { text().components(separatedBy: "\n") }

        // First look: Name and Email, then every topic the evidence supports, in one run.
        await p.refresh(paused: false, now: now)
        let grown = """
            Name: Test Person
            Email: test@fabrikam.example

            Works at Fabrikam (fabrikam.example).
            Current projects: Alpha, Bravo, Charlie.
            Main tools: Ghostty, Codex, Google Chrome, GitHub.
            Writes short, lowercase prompts without end punctuation.
            Writes in English and Dutch.
            """
        try check(text() == grown && facts() == ["work", "projects", "tools", "style", "languages"] && lines(calls) == 5,
                  "several lines in one run:\n\(text())")
        await p.refresh(paused: false, now: now + 3_600_000)
        try check(text() == grown && lines(calls) == 5, "nothing new, no call")

        // He deletes one fact, rewrites another and adds his own line.
        let mine = grown.replacingOccurrences(of: "Main tools: Ghostty, Codex, Google Chrome, GitHub.\n", with: "")
            .replacingOccurrences(of: "Works at Fabrikam (fabrikam.example).", with: "Founder of Fabrikam, a logistics software company.")
            .replacingOccurrences(of: "Email: test@fabrikam.example", with: "Email: test@fabrikam.example\nPrefers short answers in English.")
        try await p.save(mine, from: p.record)
        try check(p.record?.dropped == ["work", "tools"] && facts() == ["projects", "style", "languages"] && text() == mine,
                  "a removed or changed fact is remembered: \(p.record?.dropped ?? [])")
        await p.refresh(paused: false, now: now + 2 * 3_600_000)
        try check(text() == mine && lines(calls) == 5, "a deleted or changed fact never returns")

        // The current projects move on: within a day nothing is rewritten; after that the line changes in place.
        let moved = history(10..<20, ["Kilo", "Lima", "Mike"], from: now)
        p.history = { _ in moved }
        await p.refresh(paused: false, now: now + 12 * 3_600_000)
        try check(text() == mine && lines(calls) == 5, "no rewrite within a day of writing")
        let at = rows().firstIndex(of: "Current projects: Alpha, Bravo, Charlie.")
        await p.refresh(paused: false, now: now + 20 * day)
        try check(at != nil && rows()[at!] == "Current projects: Kilo, Lima, Mike." && lines(calls) == 6
                  && text() == mine.replacingOccurrences(of: "Alpha, Bravo, Charlie", with: "Kilo, Lima, Mike"),
                  "updated in place, nothing else touched:\n\(text())")
        let own = ["Name: Test Person", "Email: test@fabrikam.example", "Prefers short answers in English.", "",
                   "Founder of Fabrikam, a logistics software company."]
        try check(Array(rows().prefix(5)) == own, "his lines untouched")

        // A rewrite he never saw, made while he edited, takes its old line's place in his save.
        let opened = p.record
        p.history = { _ in history(30..<40, ["November", "Oscar", "Papa"], from: now) }
        await p.refresh(paused: false, now: now + 40 * day)
        try await p.save(opened!.text.replacingOccurrences(of: "short answers in English.", with: "short answers in English or Dutch."), from: opened)
        try check(rows().contains("Current projects: November, Oscar, Papa.") && !rows().contains("Current projects: Kilo, Lima, Mike.")
                  && rows().contains("Prefers short answers in English or Dutch.") && facts().contains("projects")
                  && !(p.record?.dropped.contains("projects") ?? true), "an unseen rewrite survives his save:\n\(text())")

        // A line naming someone Recall saw in a title or prompt is refused, and not asked again for the same evidence.
        try write(home.appendingPathComponent("name-leak"), "")
        p.history = { _ in history(50..<60, ["Quebec", "Romeo", "Sierra"], from: now) }
        let before = text(), asked = lines(calls)
        await p.refresh(paused: false, now: now + 60 * day)
        await p.refresh(paused: false, now: now + 60 * day + 3_600_000)
        try check(text() == before && !text().contains("Jansen") && lines(calls) == asked + 1, "a name in the answer is refused")
        try fm.removeItem(at: home.appendingPathComponent("name-leak"))
        let sent = try String(contentsOf: home.appendingPathComponent("haiku.input"), encoding: .utf8)
        for secret in ["Jansen", "jansen", "Pieter", "notes.example.org", "crm.example.org", "mail.google.com", "invoice", "sidebar match"] {
            try check(!sent.contains(secret), "\(secret) never sent to Claude")
        }
        try check(sent.contains("Project folder: Alpha (") && sent.contains("Ghostty") && sent.contains("His own email domain: fabrikam.example"),
                  "only counted labels are sent")
        let args = try String(contentsOf: home.appendingPathComponent("haiku.args"), encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
        for flag in ["-p", "--safe-mode", "--restricted", "--strict-mcp-config", "--no-session-persistence", "haiku", "--system-prompt"] {
            try check(args.contains(Substring(flag)), "flag \(flag)")
        }
        try check(args.firstIndex(of: "--permission-mode").map { args[$0 + 1] == "manual" } == true, "manual permission mode")
        try check(args.firstIndex(of: "--tools").map { args[$0 + 1].isEmpty } == true, "no tools")
        try check(Profile.text == text(), "cached for reply prompts")

        // The short limit: with his long text only what fits is added; later a stale fact makes room in place.
        let q = Profile(try store(), writer: writer)
        var long = (1...8).map { "My own note number \($0) about how I like to work, kept." }.joined(separator: "\n")
        long += "\nExtra" + String(repeating: ".", count: 440 - long.count - 6)
        try await q.save(long, from: nil)
        q.history = { _ in history(0..<10, first, from: now - 10 * day) }
        let start = lines(calls)
        await q.refresh(paused: false, now: now)
        let full = q.record?.text ?? ""
        try check(q.record?.facts.map(\.key) == ["work", "projects", "tools"] && lines(calls) == start + 3 && full.count <= Profile.maxCharacters
                  && full.hasPrefix(long), "only what fits, no call once full: \(full.count) chars")
        let workRow = full.components(separatedBy: "\n").firstIndex(of: "Works at Fabrikam (fabrikam.example).")
        q.history = { _ in history(35..<45, first, from: now, company: false) }
        await q.refresh(paused: false, now: now + 45 * day)
        let later = (q.record?.text ?? "").components(separatedBy: "\n")
        try check(q.record?.facts.map(\.key) == ["style", "projects", "tools"] && workRow != nil
                  && later[workRow!] == "Writes short, lowercase prompts without end punctuation." && lines(calls) == start + 4
                  && (q.record?.text.count ?? 999) <= Profile.maxCharacters && (q.record?.text ?? "").hasPrefix(long),
                  "the stale company line made room for style: \(q.record?.facts.map(\.key) ?? [])")

        // The line check on its own; and one quiet day supports nothing.
        let allowed: Set<String> = ["ghostty", "codex", "github"]
        try check(ProfileWriter.line("Main tools: Ghostty, Codex, GitHub.", allowed: allowed) != nil, "evidence names pass")
        for bad in ["Works with Jan Jansen.", "Uses GitHub, see https://github.com/x", "Mail test@fabrikam.example for more", "Uses\nGhostty daily"] {
            try check(ProfileWriter.line(bad, allowed: allowed) == nil, "refused: \(bad)")
        }
        let thin = writer.candidates(history(0..<1, ["Alpha"], from: now).thinned, prefs: Preferences(), now: now)
        try check(thin.isEmpty, "one quiet day supports nothing: \(thin.map(\.key))")

        // His own company: git says gmail, but his webmail account and his project folders are Fabrikam's. A customer's
        // folder alone names nobody.
        let gmail = try folder("profile-home-gmail")
        try write(gmail.appendingPathComponent(".gitconfig"), "[user]\n\tname = Test Person\n\temail = test.person@gmail.com\n")
        let ownWriter = ProfileWriter(home: gmail, name: "Test Person", cli: { claude }, timeout: 10)
        func work(_ h: ProfileWriter.History) -> String? {
            ownWriter.candidates(h, prefs: Preferences(), now: now).first { $0.key == "work" }?.evidence.joined(separator: " | ")
        }
        let webmail = work(history(0..<10, ["fabrikam-alpha", "fabrikam-bravo", "contoso-cases"], from: now - 10 * day))
        try check(webmail?.contains("His own company or product: Fabrikam") == true && webmail?.contains("fabrikam.example") == true
                  && webmail?.contains("Contoso") == false, "his webmail domain and folders make Fabrikam his: \(webmail ?? "none")")
        let foldersOnly = work(history(0..<10, ["fabrikam-alpha", "fabrikam-bravo", "contoso-cases"], from: now - 10 * day, company: false))
        try check(foldersOnly?.contains("His own company or product: Fabrikam") == true && foldersOnly?.contains("fabrikam-alpha") == true,
                  "his fabrikam-* folders alone make Fabrikam his: \(foldersOnly ?? "none")")
        let customer = work(history(0..<10, ["alpha", "contoso-cases"], from: now - 10 * day, company: false))
        try check(customer == nil, "one customer folder makes no company: \(customer ?? "none")")
        let fabrikam = ownWriter.candidates(history(0..<10, ["fabrikam-alpha", "fabrikam-bravo"], from: now - 10 * day), prefs: Preferences(), now: now)
            .first { $0.key == "work" }
        try check(fabrikam.map { ProfileWriter.line("Building Fabrikam (logistics software).", allowed: $0.words) != nil } == true
                  && ProfileWriter.rules.contains("own company or product"), "a line about building Fabrikam is kept")

        // A stuck CLI is stopped at the deadline.
        let stuck = try script(bin.appendingPathComponent("stuck"), "trap '' TERM\nsleep 30\n")
        let began = Date()
        let none = await ProfileWriter(home: home, name: "", cli: { stuck }, timeout: 1).ask(String(repeating: "Titles ", count: 40_000), cli: stuck)
        try check(none == nil && Date().timeIntervalSince(began) < 5, "a stuck CLI times out")
        print("profile: name, email and every supported topic at once; updated in place; deleted never back; his lines untouched; limit with stale first; no names")
        print("grown profile ↓\n" + grown)
    }

    static func agentTool() async throws {
        let memory = try store()
        let server = AgentServer(memory)
        var serial = 0
        func call(_ method: String, _ params: [String: Any] = [:]) throws -> [String: Any] {
            serial += 1
            let body: [String: Any] = ["jsonrpc": "2.0", "id": serial, "method": method, "params": params]
            return server.response(try JSONSerialization.data(withJSONObject: body))?["result"] as? [String: Any] ?? [:]
        }
        func names() throws -> [String] { (try call("tools/list")["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String } }
        _ = try call("initialize", ["protocolVersion": "2025-11-25"])
        let _: Bool = try await memory.read("setProfile", ["profile": ["text": "Name: Test Person\n\nBuilds Recall."]])
        try check(try !names().contains("about_me"), "hidden while agent access is off")
        let off = try call("tools/call", ["name": "about_me", "arguments": [String: Any]()])
        try check(off["isError"] as? Bool == true, "refused while agent access is off")
        var prefs = Preferences()
        prefs.mcp = true
        let _: Preferences = try await memory.read("configure", ["preferences": try prefs.object()])
        try check(try names() == ["search_recall", "fetch_recall", "recent_activity", "about_me"], "listed with a profile and access on")
        let on = try call("tools/call", ["name": "about_me", "arguments": [String: Any]()])
        let text = ((on["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        try check(on["isError"] as? Bool == false && text.hasSuffix("\nName: Test Person\n\nBuilds Recall.") && text.hasPrefix("The user's own profile"),
                  "about_me returns the text: \(text)")
        let bare = try call("tools/call", ["name": "about_me"])
        try check(bare["isError"] as? Bool == false, "callable without arguments")
        let _: Bool = try await memory.read("setProfile", ["profile": ["text": ""]])
        try check(try !names().contains("about_me"), "hidden when empty")
        print("MCP: about_me only with a profile and agent access on")
    }

    // A private address names a provider, not an employer; a part of a company's domain names the company. A source he
    // turned off gives no evidence, also not from what was recorded before.
    static func companyAndSources() throws {
        let now = Calendar.current.startOfDay(for: Date()).ms + 10 * 3_600_000
        func candidates(_ email: String, _ site: String, _ change: (inout Preferences) -> Void = { _ in }) throws -> [ProfileWriter.Candidate] {
            let home = try folder("company-" + UUID().uuidString)
            try write(home.appendingPathComponent(".gitconfig"), "[user]\n\temail = \(email)\n")
            var h = history(0..<10, ["Alpha"], from: now - 10 * day, company: false)
            for d in 0..<10 { h.web.append(page("Start", "https://\(site)/", at: now - Int64(d) * day)) }
            var prefs = Preferences()
            change(&prefs)
            return ProfileWriter(home: home, name: "Test Person", cli: { nil }).candidates(h, prefs: prefs, now: now)
        }
        for (email, site) in [("test@yahoo.co.uk", "mail.yahoo.co.uk"), ("test@hotmail.nl", "www.hotmail.nl"), ("test@comcast.net", "login.comcast.net"),
                              ("test@users.noreply.github.com", "users.noreply.github.com")] {
            let work = try candidates(email, site).first { $0.key == "work" }
            try check(work == nil, "\(email) names no employer: \(work?.evidence ?? [])")
        }
        let hidden = try folder("company-noreply")
        try write(hidden.appendingPathComponent(".gitconfig"), "[user]\n\temail = 1234+test@users.noreply.github.com\n")
        try check(ProfileWriter(home: hidden, name: "Test Person", cli: { nil }).email(seen: []).isEmpty, "GitHub's noreply address is not his email")
        for (email, site) in [("test@student.fabrikam.example", "student.fabrikam.example"), ("test@fabrikam.co.uk", "www.fabrikam.co.uk"),
                              ("test@mail.fabrikam.co.uk", "mail.fabrikam.co.uk")] {
            let work = try candidates(email, site).first { $0.key == "work" }?.evidence.joined(separator: " | ") ?? "none"
            try check(work.contains("His own company or product: Fabrikam"), "\(email) is Fabrikam: \(work)")
        }
        let all = try candidates("test@gmail.com", "ferns.example").map(\.key)
        try check(all == ["projects", "tools", "style", "languages"], "with every source on: \(all)")
        let quiet = try candidates("test@gmail.com", "ferns.example") { $0.agents = false }.map(\.key)
        try check(quiet == ["tools"], "prompts off, nothing from prompts: \(quiet)")
        // A link in a prompt is a page of the source the prompt came from (Core index_links).
        for (source, off) in [("codex", \Preferences.agents), ("claude", \Preferences.agents), ("recall", \Preferences.agents)] {
            var h = ProfileWriter.History()
            for d in 0..<10 {
                var link = page("github.com", "https://github.com/test/ferns/\(d)", at: now - Int64(d) * day)
                link.source = source; link.app = "Codex"; link.parent = 7
                h.web.append(link)
            }
            var prefs = Preferences()
            let writer = ProfileWriter(home: base, name: "Test Person", cli: { nil })
            try check(writer.candidates(h, prefs: prefs, now: now).map(\.key) == ["tools"], "links from \(source) count while it is on")
            prefs[keyPath: off] = false
            let left = writer.candidates(h, prefs: prefs, now: now)
            try check(left.isEmpty, "links in \(source) prompts, which are off: \(left.flatMap(\.evidence))")
        }
        let still = try candidates("test@gmail.com", "ferns.example") { $0.activity = false }.map(\.key)
        try check(still == ["projects", "style", "languages"], "activity off, no apps or sites: \(still)")
        print("profile: no employer from a private address, the company from any part of its domain, nothing from a source that is off")
    }

    // Every way Claude Code and Codex get installed, as folders in a made-up home.
    static func findsTools() throws {
        var missing = [String]()
        for (name, place) in [
            ("nvm", ".nvm/versions/node/v24.1.0/bin"), ("fnm", ".local/share/fnm/node-versions/v24.1.0/installation/bin"),
            ("fnm, older folder", "Library/Application Support/fnm/node-versions/v24.1.0/installation/bin"), ("volta", ".volta/bin"), ("bun", ".bun/bin"),
            ("asdf", ".asdf/installs/nodejs/24.1.0/bin"), ("asdf shims", ".asdf/shims"), ("mise", ".local/share/mise/installs/node/24.1.0/bin"),
            ("pnpm", "Library/pnpm"), ("npm prefix", ".npm-mine/bin"), ("Claude's own folder", ".claude/local"),
        ] {
            let home = try folder("tool " + name), bin = home.appendingPathComponent(place)
            if name == "npm prefix" { try write(home.appendingPathComponent(".npmrc"), "//registry.example.test/:_authToken=made-up\nprefix = ~/.npm-mine\n") }
            try fm.createDirectory(at: bin, withIntermediateDirectories: true)
            let tool = try script(bin.appendingPathComponent("made-up-tool"), "exit 0\n")
            if AgentHost.installed("made-up-tool", in: home)?.path != tool.path { missing.append(name) }
        }
        try check(missing.isEmpty, "not found: \(missing.joined(separator: ", "))")
        // Several versions of Node: the newest that has the tool, by number and not by letter.
        let home = try folder("versions")
        for v in ["v9.11.2", "v22.3.0", "v24.1.0"] {
            let bin = home.appendingPathComponent(".nvm/versions/node/\(v)/bin")
            try fm.createDirectory(at: bin, withIntermediateDirectories: true)
            if v != "v24.1.0" { _ = try script(bin.appendingPathComponent("made-up-tool"), "exit 0\n") }
        }
        try check(AgentHost.installed("made-up-tool", in: home)?.path.contains("v22.3.0") == true, "newest with the tool")
        try check(AgentHost.installed("made-up-tool", in: try folder("empty home")) == nil, "nothing invented")
        print("tools: found in every usual place, newest Node first, no shell")
    }

    // What marks a private window stays with it, and About you takes nothing from one.
    static func privateWindows() throws {
        let code = Entry(at: 1, kind: "mail", app: "Safari", title: "Your Lumen code is 482913 — Private Browsing", text: "Hi · Your Lumen code is 482913",
                         url: "https://mail.proton.me/u/0/inbox", source: "screen")
        let kept = SignInCode.fit(code)
        try check(!kept.title.contains("482913") && kept.privateWindow, "a title without its code forgets that the window is private: \(kept.title)")
        let writer = ProfileWriter(home: try folder("no git"), name: "Test Person", cli: { nil }, timeout: 1)
        func mail(_ title: String) -> Entry { Entry(at: 1, kind: "mail", app: "Safari", title: title, url: "https://mail.google.com/mail/u/0/", source: "screen") }
        try check(writer.workDomain(seen: [mail("Inbox - sam@fabrikam.example - Gmail")]) == "fabrikam.example", "an ordinary window names the account")
        try check(writer.workDomain(seen: [mail("Inbox - sam@fabrikam.example - Gmail — Private Browsing")]) == nil
                  && writer.email(seen: [mail("Inbox - sam@fabrikam.example - Gmail — Private Browsing")]).isEmpty, "About you reads a private window")
        print("private windows: marked after their title changed, not read for About you")
    }

    static func safeConnections() async throws {
        let bin = try folder("bin2"), fake = try clis(bin)
        // Opened from Downloads: nothing is connected to a path that is gone after a restart, and it is not marked done.
        let home = try folder("translocated"), cursor = home.appendingPathComponent(".cursor/mcp.json")
        let random = "/private/var/folders/xx/AppTranslocation/0A1B/d/Athren Recall.app/Contents/MacOS/Recall"
        let early = AutoConnect(home: home, command: random, cli: { fake[$0] }, locate: { _ in true })
        try check(early.run().isEmpty && !early.done && !fm.fileExists(atPath: home.appendingPathComponent(".claude.json").path)
                  && !fm.fileExists(atPath: cursor.path), "a temporary path is connected")
        try check((try? AgentConnector(.claude, home: home, cli: fake[.claude], command: random).connect(project: "")) == nil
                  && (try? ConfigClient(.cursor, home: home, command: random).connect()) == nil, "Connect in Settings refuses it as well")
        // Moved to Applications and opened again: now it connects, although setup was finished in the first place.
        let model = try Workspace(store())
        let settled = AutoConnect(home: home, command: app, cli: { fake[$0] }, locate: { _ in true })
        try check(settled.waits && settled.run() == ["Codex", "Claude Code", "Claude Desktop", "Cursor", "VS Code"] && !settled.waits, "connected from Applications")
        _ = model

        // Cut short by "Quit & Reopen": the record is there, empty, and so is the mark that it did not finish.
        let cut = try folder("cut"), again = AutoConnect(home: cut, command: app, cli: { fake[$0] }, locate: { _ in false })
        again.finish([])
        try Data().write(to: cut.appendingPathComponent("Library/Application Support/Athren Recall/Connections/later"))
        try check(again.run() == ["Codex", "Claude Code"] && !again.waits && again.run().isEmpty, "a run that was cut short is done once more")
        // His "no" in setup, and an install from before this version: a record without that mark. Nothing is connected, not now
        // and not at a later start, with setup finished or not.
        for (name, existing) in [("no", false), ("earlier version", true)] {
            let place = try folder(name), refused = AutoConnect(home: place, command: app, cli: { fake[$0] }, locate: { _ in true })
            if existing { try write(place.appendingPathComponent("Library/Application Support/Athren Recall/Connections/auto.json"), "[]") } else { refused.finish([]) }
            try check(refused.done && !refused.waits && refused.run().isEmpty, "\(name): connected after all")
            try Workspace(store()).autoConnect(refused, existing: existing)
            try await Task.sleep(for: .milliseconds(200))
            try check(refused.connected.isEmpty && !fm.fileExists(atPath: place.appendingPathComponent(".claude.json").path)
                      && !fm.fileExists(atPath: place.appendingPathComponent(".cursor").path), "\(name): connected at the next start")
        }
        // He agreed, left Accessibility for later and finished setup. The next start does not take him for an old install, so
        // his yes still counts on the day he allows it.
        let suite = "recall-about-\(getpid())", answers = UserDefaults(suiteName: suite)!
        defer { answers.removePersistentDomain(forName: suite) }
        try check(!AutoConnect.existing(answers), "setup is not finished")
        answers.set(true, forKey: "didCompleteRecallWelcome")
        try check(AutoConnect.existing(answers), "an install from before this step")
        answers.set(true, forKey: "RecallAsksLater")
        let agreed = try folder("agreed"), patient = AutoConnect(home: agreed, command: app, cli: { fake[$0] }, locate: { _ in false })
        try Workspace(store()).autoConnect(patient, existing: AutoConnect.existing(answers))
        try check(!AutoConnect.existing(answers) && !patient.done && patient.run() == ["Codex", "Claude Code"], "his yes is lost when Accessibility comes after a restart")
        // A "no" also ends a run that was cut short or waited for Applications.
        try Data().write(to: cut.appendingPathComponent("Library/Application Support/Athren Recall/Connections/later"))
        again.finish([])
        try check(!again.waits && again.run().isEmpty, "a no after a run that was cut short")

        // The copy of a settings file can hold other servers' keys: Disconnect takes it away.
        try ConfigClient(.cursor, home: home, command: app).disconnect()
        try write(cursor, #"{"mcpServers":{"other":{"env":{"KEY":"made-up"}}}}"#)
        try ConfigClient(.cursor, home: home, command: app).connect()
        try check(fm.fileExists(atPath: cursor.path + ".recall-backup"), "a copy while connected")
        try ConfigClient(.cursor, home: home, command: app).disconnect()
        try check(!fm.fileExists(atPath: cursor.path + ".recall-backup") && (try String(contentsOf: cursor, encoding: .utf8)).contains("made-up"), "no copy left after Disconnect")
        print("connections: none to a temporary path, connected after the move, a cut-short run repeated once, no copies left")
    }

    static func twoSearches() async throws {
        let memory = try store()
        var prefs = Preferences(); prefs.mcp = true; prefs.everywhere = true
        let _: Preferences = try await memory.read("configure", ["preferences": try prefs.object()])
        for (i, name) in ["heron", "lantern"].enumerated() {
            _ = try await memory.remember(Entry(at: Date().ms - 5000 - Int64(i), kind: "page", app: "Google Chrome", title: "The \(name) guide",
                                                text: "Notes about the \(name) in the garden.", url: "https://example.org/\(name)", source: "screen"))
        }
        let server = AgentServer(memory)
        var serial = 0
        func call(_ name: String, _ arguments: [String: Any]) throws -> String {
            serial += 1
            let body: [String: Any] = ["jsonrpc": "2.0", "id": serial, "method": "tools/call", "params": ["name": name, "arguments": arguments]]
            let result = server.response(try JSONSerialization.data(withJSONObject: body))?["result"] as? [String: Any]
            return ((result?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        }
        _ = server.response(try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 0, "method": "initialize", "params": ["protocolVersion": "2025-11-25"]]))
        func id(_ reply: String) throws -> Int {
            let rows = try JSONSerialization.jsonObject(with: Data(reply.split(separator: "\n", maxSplits: 1).last!.utf8)) as? [[String: Any]]
            guard let id = rows?.first?["id"] as? Int else { throw Failure("no hit: " + reply) }
            return id
        }
        let first = try id(call("search_recall", ["query": "heron"])), second = try id(call("search_recall", ["query": "lantern"]))
        try check(try first != second && call("fetch_recall", ["id": first]).contains("Notes about the heron"), "a second search blocks the first one's hit")
        _ = try call("search_recall", ["query": "nothing like it"])
        try check(try call("fetch_recall", ["id": second]).contains("Notes about the lantern"), "an empty search blocks an earlier hit")
        try check(try call("fetch_recall", ["id": 999_999]).contains("Use an ID"), "an id that was never shown is refused")
        // A refused lookup ends them all.
        _ = try call("search_recall", ["query": "heron", "folder": "/"])
        try check(try call("fetch_recall", ["id": first]).contains("Use an ID") && call("fetch_recall", ["id": second]).contains("Use an ID"), "an earlier hit after a refused search")
        _ = try call("search_recall", ["query": "heron"])
        // Pausing ends what earlier searches gave.
        for paused in [true, false] { prefs.paused = paused; let _: Preferences = try await memory.read("configure", ["preferences": try prefs.object()]) }
        try check(try call("fetch_recall", ["id": first]).contains("Access changed"), "an earlier hit after a pause")

        // Two copies of the app: the second one answers once the first has gone.
        let path = fm.temporaryDirectory.appendingPathComponent("recall-\(getpid()).sock").path  // a socket path has room for 104 bytes
        guard let one = AgentBroker(engine: memory, path: path) else { throw Failure("no socket") }
        var two: AgentBroker?
        AgentBroker.keep(memory, path: path, every: 0.2) { two = $0 }
        try await Task.sleep(for: .milliseconds(300))
        try check(two == nil, "one copy answers at a time")
        one.stop()
        for _ in 0..<40 where two == nil { try await Task.sleep(for: .milliseconds(50)) }
        try check(two != nil && AgentSocket.connect(path, timeout: 0.5).map { close($0); return true } == true, "agents are without an answer after the first copy quits")
        two?.stop()
        print("MCP: hits of the last searches stay open while access is the same; a second copy takes over")
    }
}

extension ProfileWriter.History {
    // One day, a few events each: below every support threshold.
    var thinned: Self { Self(web: Array(web.prefix(3)), screen: Array(screen.prefix(3)), prompts: Array(prompts.prefix(5)), mail: mail) }
}

extension AboutYouTests {
    // Right after setup his AI apps connect, and that changes a setting while About you is being written. His name must be in
    // the next reply all the same, and the rest must not wait an hour. Seen once on 23 Dec, in the full test of 61.
    static func settingsChangeMeanwhile() async throws {
        let memory = try store(), p = Profile(memory)
        p.writer = ProfileWriter(home: try folder("no git"), name: "Test Person", cli: { nil }, timeout: 1)
        var looks = 0
        p.history = { memory in
            looks += 1
            if looks == 1 {
                var prefs = (try? await memory.read("preferences", as: Preferences.self)) ?? Preferences()
                prefs.mcp = true; prefs.everywhere = true
                _ = try? await memory.read("configure", ["preferences": (try? prefs.object()) ?? [:]], as: Preferences.self)
            }
            return ProfileWriter.History()
        }
        p.start(again: .milliseconds(20)) { false }
        for _ in 0..<100 where looks < 1 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        try check(p.record?.text.contains("Test Person") == true && Profile.text.contains("Test Person"), "a setting changed meanwhile, and replies do not know his name")
        for _ in 0..<100 where looks < 2 { try await Task.sleep(for: .milliseconds(10)) }
        try check(looks == 2, "one more look right after, then hourly: \(looks)")
        p.start { true }
        p.invalidate()
        print("About you: there at once when his AI apps connect meanwhile, and looked at again")
    }
}
