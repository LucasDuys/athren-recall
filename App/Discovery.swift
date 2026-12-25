import Foundation

struct Pattern: Codable, Hashable, Identifiable, Sendable {
    let id, project, category, title, summary, path, symbol, commit, version, link, preview, constraints: String
    let dependencies: [String]
    let line: Int
    let at: Int64
    var root: String?
}

enum Discovery {
    private struct Unavailable: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private struct Snapshot {
        let root: URL
        let origin: String?
        let sha: String
        let time: Int64

        init(_ url: URL) throws {
            guard url.isFileURL, url.host?.isEmpty != false, FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path)
            else { throw Unavailable("Choose the root of a local Git repository.") }
            root = url.resolvingSymlinksInPath()
            let refs = try Self.git(
                root,
                [
                    "for-each-ref", "--format=%(refname) %(objectname) %(committerdate:unix)",
                    "refs/remotes/origin/HEAD", "refs/remotes/origin/main", "refs/remotes/origin/master",
                ])
            let lines = String(decoding: refs, as: UTF8.self).split(separator: "\n")
            let tip = ["HEAD", "main", "master"].compactMap { name in
                lines.first { $0.hasPrefix("refs/remotes/origin/\(name) ") }
            }.first
            let revision: [Substring]
            if let tip {
                revision = Array(tip.split(separator: " ").dropFirst())
            } else {
                revision = String(
                    decoding: try Self.git(root, ["log", "-1", "--no-show-signature", "--no-notes", "--format=%H %ct", "HEAD", "--"]),
                    as: UTF8.self
                )
                .split(whereSeparator: \.isWhitespace)
            }
            guard revision.count == 2, [40, 64].contains(revision[0].count), revision[0].allSatisfy(\.isHexDigit),
                let ts = Int64(revision[1]), (0...253_402_300_799).contains(ts)
            else { throw Unavailable("The local Git revision is unavailable.") }
            sha = String(revision[0])
            time = ts * 1000
            let raw = try? Self.git(root, ["config", "--local", "--no-includes", "--get", "remote.origin.url"])
            let remote = String(decoding: raw ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            origin =
                tip == nil
                ? nil
                : Self.github.firstMatch(in: remote, range: NSRange(remote.startIndex..., in: remote)).flatMap {
                    Range($0.range(at: 1), in: remote).map { String(remote[$0]) }
                }
        }

        private static let github = try! NSRegularExpression(
            pattern:
                #"^(?:https://github\.com/|(?:ssh://)?git@github\.com[:/])([A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}?)(?:\.git)?/?$"#
        )

        // Query Git's object database by ID. Never check out a file, run a filter, or fetch a missing blob.
        static func git(_ root: URL, _ args: [String], input: String = "", limit: Int = 8192) throws -> Data {
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.environment = [
                "PATH": "/usr/bin:/bin", "HOME": "/var/empty", "GIT_CONFIG_NOSYSTEM": "1",
                "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_ALLOW_PROTOCOL": "", "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C",
            ]
            process.arguments =
                [
                    "--no-pager", "--no-lazy-fetch", "--no-optional-locks", "--no-replace-objects",
                    "--git-dir=\(root.appendingPathComponent(".git").path)",
                    "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
                ] + args
            process.standardError = FileHandle.nullDevice
            process.standardOutput = output
            if !input.isEmpty {
                // At most 120 ASCII object IDs, below the macOS pipe buffer.
                let pipe = Pipe()
                try pipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
                try pipe.fileHandleForWriting.close()
                process.standardInput = pipe.fileHandleForReading
            } else {
                process.standardInput = FileHandle.nullDevice
            }
            let finished = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in finished.signal() }
            try process.run()
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 6, execute: timeout)
            let file = output.fileHandleForReading
            defer {
                timeout.cancel()
                try? file.close()
                if process.isRunning { process.terminate() }
            }
            var result = Data()
            while let chunk = try file.read(upToCount: 65536), !chunk.isEmpty {
                guard result.count + chunk.count <= limit else { throw Unavailable("This source exceeds the local scan limit.") }
                result.append(chunk)
            }
            finished.wait()
            guard process.terminationStatus == 0 else { throw Unavailable("Git couldn’t read this repository locally.") }
            return result
        }
        func link(_ path: String, _ line: Int) -> String {
            if let origin {
                let base = URL(string: "https://github.com/\(origin)/blob/\(sha)")!
                return base.appendingPathComponent(path).absoluteString + "#L\(line)"
            }
            return root.appendingPathComponent(path).absoluteString + "#L\(line)"
        }
    }

    private struct File {
        let path: String, oid: String, name: String, category: String, priority: Int
        let size: Int
    }
    private static let blocked = try! NSRegularExpression(
        pattern:
            #"(?i)(?:^|[./_-])(?:tests?|fixtures?|specs?|evals?|benchmarks?|mocks?|generated|vendor|node_modules|dist|build|examples?|samples?|demos?|seeds?|snapshots?|cases?|customers?|clients?|credentials?|secrets?|private|passwords?|users?|profiles?|oauth|auth|tokens?|emails?|invoices?|payments?|billing|accounts?|exports?|archives?|backups?|logs?|data|translations?|locales?|i18n|config|env|keys?|contact|team|testimonials?|portraits?|staff|people|brand-logos|prospects?|loaders)(?:$|[./_-])"#
    )
    private static let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-./")
    private static let preferred: Set<String> = [
        "motion", "button", "press-ring", "settle", "hero", "hero.module", "tokens", "ops", "toggle-group",
        "dropdown-menu", "roll", "timeline", "tiles", "segmented", "nav", "sidebar", "use-liquid", "animatedshinybutton",
        "marquee", "rate-limiter", "rrf", "recency", "query-classifier", "query-transform", "concurrency", "runtime", "window",
        "animated-background", "glide", "form-field", "skyline", "topbar", "live", "mini", "inbox", "flow", "onboardingshell",
        "onboarding-shell", "onboardingprogress", "onboarding-progress", "first-run",
    ]

    private static func candidate(_ line: Substring) -> File? {
        let pair = line.split(separator: "\t", maxSplits: 1)
        guard pair.count == 2 else { return nil }
        let meta = pair[0].split(separator: " ")
        guard meta.count == 4, ["100644", "100755"].contains(meta[0]), meta[1] == "blob",
            [40, 64].contains(meta[2].count), meta[2].allSatisfy(\.isHexDigit),
            let size = Int(meta[3]), (1...140_000).contains(size)
        else { return nil }
        let path = String(pair[1])
        guard path.utf8.count <= 220, path.unicodeScalars.allSatisfy(allowed.contains),
            !path.contains(".."), !path.contains("/."), !path.hasPrefix("/")
        else { return nil }
        let lower = path.lowercased()
        let parts = lower.split(separator: "/")
        guard let file = parts.last, let dot = file.lastIndex(of: ".") else { return nil }
        let name = String(file[..<dot])
        let ext = String(file[file.index(after: dot)...])
        let manifest = file == "package.json"
        guard manifest || ["ts", "tsx", "js", "jsx", "css", "swift", "rs", "py", "go"].contains(ext) else { return nil }
        if blocked.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)) != nil { return nil }
        guard !["types", "index", "common", "schema", "constants", "env", "utils", "styles.module", "next.config"].contains(name),
            !name.hasSuffix(".d"), !name.hasSuffix("data"), !name.contains("secret"), !name.contains("password"),
            !name.contains("credential"), !name.contains("customer"), !name.contains("testimonial")
        else { return nil }
        var priority = preferred.contains(name) ? 100 : 0
        if lower.contains("/landing/") { priority += 8 }
        if lower.contains("/ui/") || lower.contains("/primitives/") { priority += 6 }
        let category: String
        let ui = lower.contains("/components/") || lower.hasPrefix("components/") || lower.contains("/ui/") || lower.hasPrefix("ui/")
        let server =
            lower.hasPrefix("packages/") || lower.hasPrefix("backend/") || lower.contains("/server/") || lower.hasPrefix("server/")
            || lower.hasPrefix("src/") || lower.contains("/api/")
        let has: ([String]) -> Bool = { arr in arr.contains { name.contains($0) } }
        if manifest {
            category = "Manifest"
        } else if ext == "css" {
            guard ["tokens", "ops", "hero.module", "animations", "motion", "transitions"].contains(name) else { return nil }
            category = "Motion"
        } else if has(["template", "blueprint", "scaffold", "recipe", "boilerplate"]) {
            category = "Template"
        } else if ui && has(["onboarding", "first-run"]) {
            category = has(["progress", "stepper"]) ? "Component" : "Feature"
        } else if name == "motion" || lower.contains("/waves/")
            || ui
                && (name == "roll"
                    || has([
                        "motion", "animat", "transition", "loader", "shimmer", "wave", "reveal", "marquee", "glide", "settle", "morph",
                        "spring",
                        "press-ring", "liquid", "slider",
                    ]))
        {
            category = "Motion"
        } else if ui
            && has([
                "tabs", "segmented", "tiles", "toggle", "sidebar", "nav", "menu", "popover", "dialog", "confirm", "accordion", "hover",
                "select",
                "tooltip", "carousel", "draggable", "toast", "viewport", "undo", "switch",
            ])
        {
            category = "Interaction"
        } else if ui
            && (lower.contains("/ui/") || lower.contains("/primitives/")
                || has(["button", "card", "input", "badge", "avatar", "chart", "list", "chip", "pill", "label", "table", "skeleton", "header"]))
        {
            category = "Component"
        } else if ui
            && (lower.contains("/landing/") || lower.contains("/product/")
                || has([
                    "panel", "timeline", "chart", "gallery", "canvas", "hero", "shell", "landing", "flow", "layout", "view", "window",
                    "compose",
                    "toolbar",
                ]))
        {
            category = "Feature"
        } else if server
            && (priority >= 100
                || has([
                    "cache", "batch", "pool", "rate-limit", "rate_limit", "limiter", "handler", "worker", "router", "event", "retry", "session",
                    "queue", "scheduler", "replay", "policy", "retriev", "parser", "sync", "stream", "search", "memory", "ranking", "resolver",
                    "matcher", "gateway", "store", "engine", "audit", "transport", "classifier", "registry", "signal", "artifact", "chunk",
                    "consent", "serializer",
                ]))
        {
            category = "Backend"
        } else {
            return nil
        }
        return File(path: path, oid: String(meta[2]), name: name, category: category, priority: priority, size: size)
    }

    static func scan(repository: URL) throws -> [Pattern] {
        try autoreleasepool { try scan(Snapshot(repository)) }
    }

    private static func scan(_ git: Snapshot) throws -> [Pattern] {
        let roots = [
            "apps", "app", "src", "web", "server", "backend", "frontend", "lib", "components", "ui", "styles", "packages",
            "package.json",
        ]
        let tree = try Snapshot.git(git.root, ["ls-tree", "-rzl", git.sha, "--"] + roots, limit: 4 * 1024 * 1024)
        let files = String(decoding: tree, as: UTF8.self).split(separator: "\0").compactMap(candidate)
        var budget = ["Component": 15, "Motion": 18, "Interaction": 13, "Feature": 12, "Backend": 16, "Template": 5]
        var chosen = [File]()
        var selected = Set<String>()
        var bytes = 0
        for file in files.sorted(by: { $0.priority != $1.priority ? $0.priority > $1.priority : $0.path < $1.path }) {
            guard budget[file.category, default: 0] > 0, bytes + file.size <= 3_000_000, selected.insert(file.oid).inserted else { continue }
            budget[file.category, default: 0] -= 1
            bytes += file.size
            chosen.append(file)
        }
        let manifests = files.filter { $0.category == "Manifest" }.sorted { $0.path < $1.path }
        let packages = manifests.filter { m in
            let prefix = m.path.dropLast("package.json".count)
            return chosen.contains { $0.path.hasPrefix(prefix) }
        }.prefix(24)
        let batch = chosen + packages
        guard !batch.isEmpty else { return [] }
        let input = batch.map { $0.oid + "\n" }.joined()
        let raw = try Snapshot.git(git.root, ["cat-file", "--batch"], input: input, limit: 7 * 1024 * 1024)
        var contents = [String: String]()
        var position = 0
        for file in batch {
            let header = Data("\(file.oid) blob \(file.size)\n".utf8)
            guard raw[position...].starts(with: header), position + header.count + file.size < raw.count
            else { throw Unavailable("Git returned an incomplete source snapshot.") }
            position += header.count
            if let text = String(data: raw[position..<(position + file.size)], encoding: .utf8), !text.contains("\0") {
                contents[file.path] = text
            }
            position += file.size + 1
        }
        let metadata = packages.compactMap { m -> Package? in
            guard let text = contents[m.path], let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
                return nil
            }
            let declared = (json["dependencies"] as? [String: String] ?? [:]).merging(json["peerDependencies"] as? [String: String] ?? [:]) {
                a, _ in a
            }
            let versions = declared.filter { key, version in
                key.range(of: #"^(?:@[a-zA-Z0-9._-]+/)?[a-zA-Z0-9._-]{1,80}$"#, options: .regularExpression) != nil && validVersion(version)
            }
            let v = json["version"] as? String ?? ""
            return Package(
                dir: String(m.path.dropLast("package.json".count)), version: validVersion(v) ? v : String(git.sha.prefix(8)), versions: versions
            )
        }.sorted { $0.dir.count > $1.dir.count }
        var result = [Pattern]()
        var libraries = Set<String>()
        var identifiers = Set<String>()
        for file in chosen {
            guard let text = contents[file.path], safe(file.path) else { continue }
            let lines = text.components(separatedBy: "\n")
            let package = metadata.first { file.path.hasPrefix($0.dir) }
            let imports = dependencies(text, package)
            let category = file.category
            let project = git.root.lastPathComponent
            func append(_ index: Int, _ symbol: String, _ title: String, _ summary: String, _ constraints: String, _ kind: String) {
                let id = (git.origin ?? git.root.path) + "#" + file.path + "#" + symbol
                guard result.count < 96, index < lines.count, safe(lines[index]), safe(symbol), safe(title), safe(project),
                    identifiers.insert(id).inserted
                else {
                    return
                }
                let preview = lines.dropFirst(index).prefix(9).prefix(while: safe)
                    .map { trim($0, to: 260) }.joined(separator: "\n")
                result.append(
                    Pattern(
                        id: id, project: project, category: kind, title: title,
                        summary: summary, path: file.path, symbol: symbol, commit: git.sha,
                        version: package?.version ?? String(git.sha.prefix(8)),
                        link: git.link(file.path, index + 1), preview: trim(preview, to: 680), constraints: constraints,
                        dependencies: imports, line: index + 1, at: git.time))
            }
            if file.path.hasSuffix(".css") {
                for (symbol, title, kind) in css where text.contains(symbol) {
                    if symbol == ".hero" && !file.path.contains("/landing/") { continue }
                    if title.contains("Obsidian UI") && !text.contains("Obsidian UI") { continue }
                    if let pos = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix(symbol + " ") }) {
                        append(pos, symbol, title, comment(lines, pos) ?? trim(lines[pos], to: 130), "", kind)
                    }
                }
                continue
            }
            let declarations = declaration.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
                match -> (String, Int, Int)? in
                guard let r = Range(match.range(at: 1), in: text), let whole = Range(match.range, in: text) else { return nil }
                let symbol = String(text[r])
                let matching = symbol.lowercased() == file.name.replacingOccurrences(of: "-", with: "")
                guard symbol.uppercased() != symbol else { return nil }
                let weight = (matching ? 12 : 0) + (text[whole].contains("export") ? 6 : 0) + (text[whole].contains("const") ? 0 : 1)
                return (symbol, match.range.location, weight)
            }.sorted { $0.2 != $1.2 ? $0.2 > $1.2 : $0.1 < $1.1 }
            let preference = declarations.filter { titles[$0.0] != nil }
            let picks = preference.isEmpty ? declarations.prefix(1) : preference.prefix(3)
            for (symbol, whereAt, _) in picks {
                let idx = (text as NSString).substring(to: whereAt).utf8.filter { $0 == 10 }.count
                var headline = titles[symbol] ?? readable(symbol)
                if symbol == "useLiquid" && !text.contains("Obsidian UI") { headline = "Sliding selection" }
                if symbol == "Hero" && !file.path.contains("/landing/") { headline = readable(file.name) }
                let summary = comment(lines, idx) ?? (file.path.contains("/landing/") ? "Landing page" : file.path)
                append(idx, symbol, headline, summary, "", category)
            }
            for (module, title) in libraryNames where text.contains(module) && !libraries.contains(project + "/" + module) {
                if let line = lines.firstIndex(where: { row in
                    guard row.contains("import ") || row.contains(" from "), safe(row) else { return false }
                    return row.split(whereSeparator: { $0 == "'" || $0 == "\"" }).contains {
                        $0 == module || $0.hasPrefix(module.hasSuffix("/") ? module : module + "/")
                    }
                }) {
                    append(line, module, title, "Used in " + readable(file.name), package?.versions[module] ?? "", "Library")
                    libraries.insert(project + "/" + module)
                }
            }
        }
        return result
    }

    private struct Package { let dir: String, version: String, versions: [String: String] }
    private static func validVersion(_ s: String) -> Bool {
        s.range(of: #"^(?:workspace:)?[~^*<>=\d.x -]{1,34}$"#, options: .regularExpression) != nil
    }
    private static let declaration = try! NSRegularExpression(
        pattern:
            #"(?m)^[ \t]*(?:export\s+)?(?:default\s+)?(?:(?:public|open|async|final|private|internal|pub|static|mutating)\s+)*(?:function|class|const|struct|enum|func|fn|def)\s+([A-Za-z_$][a-zA-Z0-9_$]{1,72})\b"#
    )
    private static let dependency = try! NSRegularExpression(
        pattern: #"(?:\bfrom\s+|\bimport\s*(?:\(\s*)?|\brequire\s*\(\s*)['"]((?:@[a-zA-Z0-9._-]+/)?[a-zA-Z0-9._-]+)(?:/[^'"]*)?['"]"#)
    private static func dependencies(_ text: String, _ package: Package?) -> [String] {
        var seen = Set<String>()
        let s = String(text.prefix(5200))
        return Array(
            dependency.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { match -> String? in
                guard let range = Range(match.range(at: 1), in: s) else { return nil }
                let name = String(s[range])
                guard name != ".", name != "..", name.count < 80, seen.insert(name).inserted, safe(name) else { return nil }
                if let v = package?.versions[name] { return name + " " + v }
                return name
            }.prefix(8))
    }
    private static let risky = try! NSRegularExpression(
        pattern:
            #"(?i)(?:api[_ -]?(?:key|token)|(?:access|refresh|session|bearer)[_ -]?token|token\s*[:=]|pass(?:word|phrase)|bearer |authorization|(?:BEGIN |PRIVATE )KEY|secret|credential|prompt injection|ignore (?:all |prior |previous |above )|system prompt|\bsk[-_]|gh[pousr]_|github_pat_|glpat-|AIza|AKIA|ASIA[A-Z0-9]{16}|eyJ[A-Za-z0-9_-]{9,}|xox[baprs]-|[A-Za-z0-9/_+.-]{36,}={1,2}$|[A-Za-z0-9_]{42,}|/Users/|https?://|[a-zA-Z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}|(?:\d[ -]?){12,}|[\x00-\x08\x0B-\x1F\u200B-\u200F\u202A-\u202E\u2066-\u2069])"#
    )
    private static func safe(_ s: String) -> Bool {
        s.utf8.count <= 1024 && risky.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) == nil
    }
    private static func trim(_ s: String, to n: Int) -> String {
        let str = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard str.count > n else { return str }
        return String(str.prefix(n - 1)) + "…"
    }
    private static func readable(_ s: String) -> String {
        let human = s.replacingOccurrences(of: #"([a-z0-9])([A-Z])"#, with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: #"[-_.]+"#, with: " ", options: .regularExpression)
        return human.prefix(1).uppercased() + human.dropFirst()
    }
    private static func comment(_ lines: [String], _ index: Int) -> String? {
        var comments = [String]()
        let chars = CharacterSet(charactersIn: "/ *#\t")
        for line in lines.prefix(index).suffix(20).reversed() {
            let s = line.trimmingCharacters(in: .whitespaces)
            if s.isEmpty {
                if !comments.isEmpty { break }
                continue
            }
            if s.hasPrefix("//") || s.hasPrefix("/*") || s.hasPrefix("*") || s.hasPrefix("#") || s.hasSuffix("*/")
                || (!comments.isEmpty && line.hasPrefix("   "))
            {
                let value = s.trimmingCharacters(in: chars)
                if !value.isEmpty && safe(s) { comments.append(value) }
                if s.hasPrefix("/*") { break }
            } else if !s.hasPrefix("import ") || !comments.isEmpty {
                break
            }
        }
        let joined = comments.reversed().joined(separator: " ")
        guard joined.count > 15, !joined.hasPrefix("TODO"), !joined.hasPrefix("Copyright") else { return nil }
        let sentence = joined.components(separatedBy: ". ").first ?? joined
        return trim(sentence.count >= 35 ? sentence : joined, to: 165)
    }

    private static let css = [
        (".m-press", "Button press and release", "Motion"),
        (".m-liquid > .m-liquid-hover", "Obsidian UI hover highlight", "Interaction"),
        (".m-liquid[data-axis=\"x\"][data-liquid=\"fwd\"] > .m-liquid-shape", "Leading and trailing springs", "Motion"),
        ("::view-transition-group(*)", "Shared element transitions", "Motion"),
        (".m-ring", "Pointer press ring", "Motion"),
        (".m-in", "Staggered entrance", "Motion"),
        (".hero", "Landing page hero spacing", "Component"),
        (".tile-fill", "Sliding tile selection", "Motion"),
        (".roll", "Rolling digits", "Motion"),
        (".pill-slider", "Sliding navigation pill", "Interaction"),
    ]
    private static let titles = [
        "useLiquid": "Obsidian UI sliding selection", "AnimatedShinyButton": "Animated shiny button",
        "Hero": "Landing page hero", "Roll": "Rolling number animation", "Tiles": "Animated dashboard tiles",
        "rrfFuse": "Reciprocal rank fusion", "TokenBucketRateLimiter": "Per-tool rate limiting",
    ]
    private static let libraryNames = [
        ("@base-ui/react", "Base UI"), ("framer-motion", "Framer Motion"), ("motion/react", "Motion for React"),
        ("@radix-ui/", "Radix UI"), ("lucide-react", "Lucide icons"), ("class-variance-authority", "Class Variance Authority"),
        ("three", "Three.js"), ("gsap", "GSAP"),
    ]
}
