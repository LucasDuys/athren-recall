import CoreML
import Foundation

// A small cross-encoder (lupe-multilingual-reranker-small, fine-tuned) for "does this page fit what the sentence
// describes?" Core ML on this Mac; the sentence and page text never leave it. ModelStore installs it.
struct RerankScorer {
    // Probabilities measured for this model file, shipped in Resources/Rerank.json:
    // select/insert/margin are best on the describe eval's dev split with zero wrong inserts there and on the synthetic
    // validation lists; lone is the lowest bar no single wrong page reaches on any of them.
    let select, insert, margin, lone: Double

    private final class Engine {
        let model: MLModel
        let tokens: MetaspaceBPE
        let lock = NSLock()
        init(model: MLModel, tokens: MetaspaceBPE) {
            self.model = model
            self.tokens = tokens
        }
    }
    static let rows = 8, length = 128
    private let engine: Engine

    // `folder` holds Rerank.mlmodelc, Rerank.merges and Tokens.json (ModelStore.files).
    static func load(_ folder: URL, thresholds t: [Double]) -> RerankScorer? {
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndGPU
        guard t.count == 4, let tokens = tokenizer(folder),
            let model = try? MLModel(contentsOf: folder.appendingPathComponent("Rerank.mlmodelc"), configuration: config)
        else { return nil }
        return RerankScorer(select: t[0], insert: t[1], margin: t[2], lone: t[3], engine: Engine(model: model, tokens: tokens))
    }

    static func tokenizer(_ folder: URL) -> MetaspaceBPE? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("Tokens.json")),
            let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return MetaspaceBPE(o, merges: folder.appendingPathComponent("Rerank.merges"))
    }

    // Do not change: the model was trained on text cut exactly like this.
    static func squash(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    static func prefix(_ s: String, _ n: Int) -> String { String(String.UnicodeScalarView(s.unicodeScalars.prefix(n))) }
    // Never ends in a space, exactly as the training text was cut.
    static func cut(_ s: String, _ n: Int) -> String {
        var out = prefix(squash(s), n)
        while out.last == " " { out.removeLast() }
        return out
    }
    static func link(_ url: String) -> String {
        guard !url.isEmpty else { return "" }
        var s = Substring(url)
        if let i = s.firstIndex(of: "#") { s = s[..<i] }
        if let i = s.firstIndex(of: "?") { s = s[..<i] }
        if let r = s.range(of: "://") { s = s[r.upperBound...] }
        let slash = s.firstIndex(of: "/")
        var host = String(s[..<(slash ?? s.endIndex)]).lowercased()
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var out = host + "/" + (slash.map { String(s[s.index(after: $0)...]) } ?? "")
        while out.hasSuffix("/") { out.removeLast() }
        return prefix(out, 100)
    }
    // Chrome's window title ends in its own name; the model learned page titles.
    static func title(_ s: String) -> String {
        guard let r = s.range(of: " - Google Chrome", options: .backwards), r.lowerBound > s.startIndex else { return s }
        return String(s[..<r.lowerBound])
    }
    // Recall joins the screen's labels with " · ": cookie banners and redacted labels out, sentences before menu labels.
    // Cut to the first `n` characters, which is all the model reads. A page can hold 7,800 and every word he types scores
    // up to 48 pages, so this stops reading a page as soon as it has them.
    static func visible(_ s: String, _ n: Int) -> String {
        var s = s, long = [String](), short = [String](), have = 0
        let mark = Array(" · ".utf8)
        s.withUTF8 { b in
            var start = 0
            while start <= b.count, have < n {
                let rest = UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(b)[start...])
                let next = rest.baseAddress.flatMap { memmem($0, rest.count, mark, mark.count) }.map { start + (UnsafeRawPointer($0) - rest.baseAddress!) }
                let bytes = UnsafeBufferPointer(rebasing: b[start..<(next ?? b.count)])
                start = (next ?? b.count) + mark.count
                let part = String(decoding: bytes, as: UTF8.self)
                if noise.found(in: bytes), part.contains("[redacted]") || part.lowercased().contains("cookie") { continue }
                let (text, sentence) = lead(part, n)
                if sentence { long.append(text); have += text.unicodeScalars.count } else { short.append(text) }
            }
        }
        return cut((long + short).joined(separator: " · "), n)
    }
    private static let noise = PhraseSearch(["[redacted]", "cookie"])
    // The first words of a label, at least `n` characters of them when it has that many, and whether it has four words.
    private static func lead(_ s: String, _ n: Int) -> (text: String, sentence: Bool) {
        var out = "", size = 0, words = 0, rest = s[...]
        while words < 4 || size < n {
            rest = rest.drop(while: \.isWhitespace)
            let word = rest.prefix { !$0.isWhitespace }
            if word.isEmpty { break }
            out += (words == 0 ? "" : " ") + word
            size += word.unicodeScalars.count + 1; words += 1
            rest = rest[word.endIndex...]
        }
        return (out, words >= 4)
    }
    static func sentence(_ s: String) -> String { cut(s, 300) }

    func logits(_ sentence: String, _ candidates: [String]) -> [Double]? {
        let e = engine
        e.lock.lock()
        defer { e.lock.unlock() }
        guard !Task.isCancelled else { return nil }
        let q = e.tokens.encode(Self.sentence(sentence))
        var out = [Double]()
        var start = 0
        while start < candidates.count {
            guard !Task.isCancelled else { return nil }
            let chunk = candidates[start..<min(start + Self.rows, candidates.count)]
            guard let ids = try? MLMultiArray(shape: [Self.rows, Self.length] as [NSNumber], dataType: .int32),
                let mask = try? MLMultiArray(shape: [Self.rows, Self.length] as [NSNumber], dataType: .int32)
            else { return nil }
            let pid = ids.dataPointer.bindMemory(to: Int32.self, capacity: ids.count)
            let pmask = mask.dataPointer.bindMemory(to: Int32.self, capacity: mask.count)
            for i in 0..<ids.count { pid[i] = e.tokens.pad; pmask[i] = 0 }
            for (row, text) in chunk.enumerated() {
                let pair = e.tokens.pair(q, e.tokens.encode(text), max: Self.length)
                for (j, t) in pair.enumerated() { pid[row * Self.length + j] = t; pmask[row * Self.length + j] = 1 }
            }
            guard let result = try? e.model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["input_ids": ids, "attention_mask": mask])),
                let y = result.featureValue(for: "logits")?.multiArrayValue
            else { return nil }
            out += (0..<chunk.count).map { y[$0].doubleValue }
            start += Self.rows
        }
        return out
    }
}

// Whether a text holds any of a few plain phrases, whatever their case, in one pass over its bytes. Searching a page for
// each phrase in turn took longer than the model did.
struct PhraseSearch {
    private let phrases: [[UInt8]]
    private var pairs = [Bool](repeating: false, count: 65_536)  // the first two letters of a phrase

    // Phrases of two or more ASCII characters.
    init(_ list: [String]) {
        phrases = list.map { Array($0.lowercased().utf8) }
        for p in phrases { pairs[Int(p[0]) << 8 | Int(p[1])] = true }
    }
    private static func small(_ c: UInt8) -> UInt8 { (65...90).contains(c) ? c + 32 : c }
    func found(in s: String) -> Bool {
        var s = s
        return s.withUTF8 { found(in: $0) }
    }
    func found(in b: UnsafeBufferPointer<UInt8>) -> Bool {
        guard b.count > 1 else { return false }
        return pairs.withUnsafeBufferPointer { pairs in
            var last = Self.small(b[0])
            for i in 1..<b.count {
                let next = Self.small(b[i])
                // The Kelvin sign is the one other character whose small letter is ASCII, a "k".
                if last == 0xE2, next == 0x84, i + 1 < b.count, b[i + 1] == 0xAA { return found(in: String(decoding: b, as: UTF8.self).lowercased()) }
                if pairs[Int(last) << 8 | Int(next)], phrases.contains(where: { p in
                    p.count <= b.count - i + 1 && p.indices.allSatisfy { Self.small(b[i - 1 + $0]) == p[$0] }
                }) { return true }
                last = next
            }
            return false
        }
    }
}

// Gemma-style tokenizer (mmBERT rerankers): spaces become "▁", each word keeps its leading "▁", characters
// missing from the vocabulary fall back to byte tokens, then merges apply lowest rank first. Merges work on ids,
// so only single-character ids and the sorted merge table ship. Checked against Hugging Face by Tests/RerankTests.swift.
struct MetaspaceBPE {
    let chars: [Unicode.Scalar: Int32]
    let bytes: [Int32]
    let keys: [UInt64], ranks: [Int32], merged: [Int32]
    let unk, cls, sep, pad: Int32

    init?(_ o: [String: Any], merges url: URL) {
        guard let c = o["chars"] as? [[Int]], let b = o["bytes"] as? [Int], b.count == 256, let unk = o["unk"] as? Int,
            let cls = o["cls"] as? Int, let sep = o["sep"] as? Int, let pad = o["pad"] as? Int,
            let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count >= 4
        else { return nil }
        var chars = [Unicode.Scalar: Int32](minimumCapacity: c.count)
        // Code points, not strings: Swift treats canonically equal strings (the Kelvin sign and "K") as one key.
        for pair in c where pair.count == 2 { if let u = Unicode.Scalar(UInt32(pair[0])) { chars[u] = Int32(pair[1]) } }
        let n = Int(data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        guard data.count == 4 + n * 16 else { return nil }
        func read<T>(_ offset: Int, _ type: T.Type) -> [T] {
            data.withUnsafeBytes { raw in (0..<n).map { raw.loadUnaligned(fromByteOffset: offset + $0 * MemoryLayout<T>.size, as: T.self) } }
        }
        (keys, ranks, merged) = (read(4, UInt64.self), read(4 + n * 8, Int32.self), read(4 + n * 12, Int32.self))
        (self.chars, bytes, self.unk, self.cls, self.sep, self.pad) = (chars, b.map(Int32.init), Int32(unk), Int32(cls), Int32(sep), Int32(pad))
    }

    private func merge(_ a: Int32, _ b: Int32) -> (rank: Int32, id: Int32)? {
        let key = UInt64(UInt32(bitPattern: a)) << 32 | UInt64(UInt32(bitPattern: b))
        var lo = 0, hi = keys.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if keys[mid] < key { lo = mid + 1 } else { hi = mid }
        }
        return lo < keys.count && keys[lo] == key ? (ranks[lo], merged[lo]) : nil
    }

    func encode(_ text: String) -> [Int32] {
        var s = text.replacingOccurrences(of: " ", with: "▁")
        if !s.hasPrefix("▁") { s = "▁" + s }
        var out = [Int32](), word = [Int32]()
        func flush() {
            while word.count > 1 {
                var best: (rank: Int32, id: Int32)? = nil, at = -1
                for i in 0..<(word.count - 1) {
                    if let m = merge(word[i], word[i + 1]), best == nil || m.rank < best!.rank { (best, at) = (m, i) }
                }
                guard let best else { break }
                let (a, b) = (word[at], word[at + 1])
                var next = [Int32](), i = 0
                while i < word.count {
                    if i + 1 < word.count && word[i] == a && word[i + 1] == b { next.append(best.id); i += 2 } else { next.append(word[i]); i += 1 }
                }
                word = next
            }
            out += word
            word.removeAll()
        }
        for u in s.unicodeScalars {
            if u == "▁" && !word.isEmpty { flush() }
            if let id = chars[u] {
                word.append(id)
            } else {
                let ids = String(u).utf8.map { bytes[Int($0)] }
                word += ids.contains { $0 < 0 } ? [unk] : ids
            }
        }
        flush()
        return out
    }

    // [CLS] a [SEP] b [SEP], trimming the longer side first like Hugging Face's longest_first.
    func pair(_ a: [Int32], _ b: [Int32], max: Int) -> [Int32] {
        var a = a, b = b
        while a.count + b.count + 3 > max {
            if a.count >= b.count { a.removeLast() } else { b.removeLast() }
        }
        return [cls] + a + [sep] + b + [sep]
    }
}
