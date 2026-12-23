import Foundation

/// Cuts text into the pieces a language model knows, and back: byte-level pair merging, as set out in the
/// model's own tokenizer.json. Marks such as <|im_start|> are only ever added by number, so a file that
/// contains one can't pass for part of the conversation.
public final class Tokens: @unchecked Sendable {
    private let ids: [String: Int32], ranks: [Pair: Int32], marks: [String: Int32], split: NSRegularExpression, composes: Bool
    /// The bytes behind each token; empty for marks.
    public let bytes: [[UInt8]]
    private struct Pair: Hashable { let a: Int32, b: Int32 }
    private var known: [String: [Int32]] = [:]
    private let lock = NSLock()

    // Every byte has a printable character standing for it in the vocabulary.
    private static let letters: [Character] = {
        var out = [Character](repeating: " ", count: 256), next: UInt32 = 256
        for b in 0..<256 {
            if (33...126).contains(b) || (161...172).contains(b) || (174...255).contains(b) { out[b] = Character(UnicodeScalar(UInt32(b))!) } else { out[b] = Character(UnicodeScalar(next)!); next += 1 }
        }
        return out
    }()
    private static let byLetter = Dictionary(uniqueKeysWithValues: letters.enumerated().map { ($1, UInt8($0)) })

    public init?(_ json: Data) {
        guard let d = try? JSONSerialization.jsonObject(with: json) as? [String: Any], let m = d["model"] as? [String: Any], let vocab = m["vocab"] as? [String: Int], let merges = m["merges"] as? [Any] else { return nil }
        let added = (d["added_tokens"] as? [[String: Any]] ?? []).compactMap { a in (a["content"] as? String).flatMap { c in (a["id"] as? Int).map { (c, Int32($0)) } } }
        marks = Dictionary(added, uniquingKeysWith: { a, _ in a })
        ids = vocab.mapValues(Int32.init)
        var table = [[UInt8]](repeating: [], count: max(vocab.values.max() ?? 0, Int(added.map(\.1).max() ?? 0)) + 1)
        for (t, i) in vocab { table[i] = t.compactMap { Self.byLetter[$0] } }
        for (_, i) in added { table[Int(i)] = [] }
        bytes = table
        var r: [Pair: Int32] = [:]
        r.reserveCapacity(merges.count)
        for (i, x) in merges.enumerated() {
            let two = x as? [String] ?? (x as? String)?.split(separator: " ", maxSplits: 1).map(String.init) ?? []
            if two.count == 2, let a = ids[two[0]], let b = ids[two[1]] { r[Pair(a: a, b: b)] = Int32(i) }
        }
        ranks = r
        func pattern(_ x: Any?) -> String? {
            guard let p = x as? [String: Any] else { return nil }
            if let s = (p["pattern"] as? [String: Any])?["Regex"] as? String { return s }
            return (p["pretokenizers"] as? [Any] ?? []).lazy.compactMap(pattern).first
        }
        guard let p = pattern(d["pre_tokenizer"]), let e = try? NSRegularExpression(pattern: p) else { return nil }
        split = e
        composes = (d["normalizer"] as? [String: Any])?["type"] as? String == "NFC"
    }

    public func mark(_ s: String) -> Int32? { marks[s] }

    public func encode(_ text: String) -> [Int32] {
        let s = (composes ? text.precomposedStringWithCanonicalMapping : text) as NSString
        var out: [Int32] = []
        split.enumerateMatches(in: s as String, range: NSRange(location: 0, length: s.length)) { m, _, _ in if let m { out += word(s.substring(with: m.range)) } }
        return out
    }
    private func word(_ w: String) -> [Int32] {
        lock.lock(); defer { lock.unlock() }
        if let k = known[w] { return k }
        var parts = w.utf8.compactMap { ids[String(Self.letters[Int($0)])] }
        while parts.count > 1 {
            var best = Int32.max, at = -1
            for i in 0..<parts.count - 1 { if let r = ranks[Pair(a: parts[i], b: parts[i + 1])], r < best { best = r; at = i } }
            guard at >= 0 else { break }
            let pair = (parts[at], parts[at + 1])
            guard let joined = ids[Self.text(bytes[Int(pair.0)]) + Self.text(bytes[Int(pair.1)])] else { break }
            var next: [Int32] = [], i = 0
            while i < parts.count { if i + 1 < parts.count, parts[i] == pair.0, parts[i + 1] == pair.1 { next.append(joined); i += 2 } else { next.append(parts[i]); i += 1 } }
            parts = next
        }
        if known.count > 50_000 { known = [:] }
        known[w] = parts
        return parts
    }
    private static func text(_ b: [UInt8]) -> String { String(b.map { letters[Int($0)] }) }
    public func decode(_ t: [Int32]) -> String { String(decoding: t.flatMap { bytes[Int($0)] }, as: UTF8.self) }
}

/// The shape an answer has to take. The model only ever fills the gaps in it, so what comes back always parses.
public indirect enum Shape: Sendable {
    case text(Int), choice([String]), list(Shape, Int, Int), object([(String, Shape)])
    /// Objects told apart by the value of their first field.
    case either(String, [(String, [(String, Shape)])])
}

/// Something that says how likely each token is to come next.
public protocol Predictor: AnyObject {
    /// Scores for what follows `tokens`, then, if two are asked for, before that for what follows all but the last.
    func scores(after tokens: [Int32], last: Int) async throws -> [[Float16]]
}

/// Has a model write an answer of a given shape: what the shape settles is written for it, and at each gap the
/// likeliest token that fits is taken.
///
/// What is written for it often ends in the middle of what the model would write in one go: `"*.` is one token,
/// so after a lone quote it takes it that no star follows. So at each gap it may choose the last token again, as
/// long as the new one starts the same way.
public struct Writer {
    private let tokens: Tokens, model: Predictor
    /// `carry` is what the token taken back stood for: already in `out`, but not in `all`.
    private var all: [Int32], pending = "", out = "", carry = ""
    public private(set) var asked = 0
    /// Told all that is written so far, as a text in it grows.
    private var progress: ((String) -> Void)?
    public init(_ tokens: Tokens, _ model: Predictor, prompt: [Int32]) { self.tokens = tokens; self.model = model; all = prompt }

    public static func write(_ shape: Shape, _ tokens: Tokens, _ model: Predictor, prompt: [Int32], progress: ((String) -> Void)? = nil) async throws -> String {
        var w = Writer(tokens, model, prompt: prompt)
        w.progress = progress
        try await w.fill(shape)
        return w.out + w.pending
    }

    private mutating func fill(_ s: Shape) async throws {
        switch s {
        case .text(let limit): pending += "\""; try await text(limit)
        case .choice(let c): pending += "\""; _ = try await choose(c)
        case .object(let f): pending += "{"; try await fields(f, first: true); pending += "}"
        case .either(let key, let kinds):
            pending += "{\(Self.quoted(key)): \""
            let i = try await choose(kinds.map(\.0))
            try await fields(kinds[i].1, first: false)
            pending += "}"
        case .list(let item, let least, let most):
            pending += "["
            for i in 0..<most {
                if i >= least, try await ends(first: i == 0) { break }
                if i > 0 { pending += ", " }
                try await fill(item)
            }
            pending += "]"
        }
    }
    private mutating func fields(_ f: [(String, Shape)], first: Bool) async throws {
        for (i, (name, shape)) in f.enumerated() {
            pending += (first && i == 0 ? "" : ", ") + Self.quoted(name) + ": "
            try await fill(shape)
        }
    }
    static func quoted(_ s: String) -> String { String(decoding: (try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data("\"\"".utf8), as: UTF8.self) }

    /// Scores for what comes next, and the token before it with its own scores if that one can be chosen again.
    private mutating func next() async throws -> (scores: [Float16], again: (token: Int32, scores: [Float16])?) {
        try Task.checkCancellation()
        let written = tokens.encode(carry + pending)
        all += written; out += pending; pending = ""; carry = ""
        asked += 1
        guard let t = written.last else { return (try await model.scores(after: all, last: 1)[0], nil) }
        let s = try await model.scores(after: all, last: 2)
        return (s[1], (t, s[0]))
    }
    /// Has the model choose what comes next. Gives the token, and the part of it that is new.
    private mutating func pick(_ fits: ([UInt8]) -> Bool) async throws -> (token: Int32, new: [UInt8])? {
        let s = try await next()
        if let (token, scores) = s.again {
            let start = tokens.bytes[Int(token)]
            if let t = best(scores, { $0.starts(with: start) && ($0.count == start.count || fits(Array($0.dropFirst(start.count)))) }), t != token {
                all.removeLast(); carry = String(decoding: start, as: UTF8.self)
                return (t, Array(tokens.bytes[Int(t)].dropFirst(start.count)))
            }
        }
        return best(s.scores, fits).map { ($0, tokens.bytes[Int($0)]) }
    }
    private mutating func take(_ t: Int32) { all.append(t); carry = "" }
    /// The likeliest token `fits` accepts. Nearly always among the first few, so only those are sorted.
    private func best(_ scores: [Float16], _ fits: ([UInt8]) -> Bool) -> Int32? {
        let n = min(scores.count, tokens.bytes.count)
        var last = Float16.infinity, seen = Set<Int>()
        for _ in 0..<40 {
            var top = -Float16.infinity, at = -1
            for i in 0..<n where scores[i] > top && scores[i] <= last && !(scores[i] == last && seen.contains(i)) { top = scores[i]; at = i }
            guard at >= 0 else { return nil }
            if top < last { seen = [] }
            last = top; seen.insert(at)
            if !tokens.bytes[at].isEmpty, fits(tokens.bytes[at]) { return Int32(at) }
        }
        var top = -Float16.infinity, at: Int32?
        for i in 0..<n where scores[i] > top && !tokens.bytes[i].isEmpty && fits(tokens.bytes[i]) { top = scores[i]; at = Int32(i) }
        return at
    }

    /// Writes one of the options and its closing quote.
    private mutating func choose(_ options: [String]) async throws -> Int {
        let whole = options.map { Array(Self.quoted($0).utf8.dropFirst()) }
        var said: [UInt8] = []
        while true {
            let left = whole.indices.filter { whole[$0].starts(with: said) }
            // Once only one is left there is nothing to ask.
            if left.count == 1 || Set(left.map { whole[$0] }).count == 1 { pending += String(decoding: whole[left[0]].dropFirst(said.count), as: UTF8.self); return left[0] }
            // A token may run past the closing quote, into what is written for it anyway.
            guard let (t, b) = try await pick({ b in left.contains { i in let rest = whole[i].dropFirst(said.count); return b.count <= rest.count ? rest.starts(with: b) : b.starts(with: rest) } }) else { throw CancellationError() }
            if let i = left.first(where: { b.count >= whole[$0].count - said.count && b.starts(with: whole[$0].dropFirst(said.count)) }) { pending += String(decoding: whole[i].dropFirst(said.count), as: UTF8.self); return i }
            said += b; take(t); out += String(decoding: b, as: UTF8.self)
        }
    }
    /// Writes free text up to its closing quote.
    private mutating func text(_ limit: Int) async throws {
        var said: [UInt8] = []
        // Where the text ends in these bytes, or nil if they can't be part of it.
        func read(_ b: [UInt8]) -> (ok: Bool, end: Int?) {
            var escaped = Self.isEscaped(said)
            for (i, c) in b.enumerated() {
                if escaped { guard "\"\\/bfnrt".utf8.contains(c) else { return (false, nil) }; escaped = false; continue }
                if c == UInt8(ascii: "\"") { return (true, i) }
                if c < 32 { return (false, nil) }
                escaped = c == UInt8(ascii: "\\")
            }
            return (true, nil)
        }
        while said.count < limit * 4 {
            guard let (t, b) = try await pick({ read($0).ok }) else { break }
            if let end = read(b).end {
                pending += String(decoding: b.prefix(end), as: UTF8.self) + "\""
                said += b.prefix(end)
                return finish(said)
            }
            said += b; take(t)
            if let progress, !Self.isEscaped(said), let s = String(validatingUTF8: said.map { CChar(bitPattern: $0) } + [0]) { progress(out + s) }
            // Whole characters only, as one may be spread over several tokens.
            if String(decoding: said, as: UTF8.self).count >= limit, !Self.isEscaped(said), String(validatingUTF8: said.map { CChar(bitPattern: $0) } + [0]) != nil { break }
        }
        pending = "\""
        finish(said)
    }
    private static func isEscaped(_ b: [UInt8]) -> Bool { b.reversed().prefix { $0 == UInt8(ascii: "\\") }.count % 2 == 1 }
    /// `out` takes the text as a whole.
    private mutating func finish(_ said: [UInt8]) {
        let tail = pending.dropLast()
        out += String(decoding: said.dropLast(tail.utf8.count), as: UTF8.self)
    }
    private mutating func ends(first: Bool) async throws -> Bool {
        let s = try await next(), other = UInt8(ascii: first ? "\"" : ",")
        /// The best log-likelihood of a token that goes on with this mark after `start`.
        func top(_ mark: UInt8, _ scores: [Float16], after start: [UInt8] = []) -> Double {
            var t = -Float16.infinity
            for i in 0..<min(scores.count, tokens.bytes.count) where scores[i] > t { let b = tokens.bytes[i]; if b.count > start.count, b.starts(with: start), b.dropFirst(start.count).first(where: { $0 != 32 && $0 != 10 }) == mark { t = scores[i] } }
            return Double(t) - sum(scores)
        }
        guard let (token, scores) = s.again else { return top(UInt8(ascii: "]"), s.scores) >= top(other, s.scores) }
        // Either in one token with what was written, or on its own after it.
        let alone = Double(scores[Int(token)]) - sum(scores), start = tokens.bytes[Int(token)]
        func either(_ m: UInt8) -> Double { max(top(m, scores, after: start), alone + top(m, s.scores)) }
        // It may be one token with what is now written after it.
        defer { all.removeLast(); carry = String(decoding: start, as: UTF8.self) }
        return either(UInt8(ascii: "]")) >= either(other)
    }
    /// What makes scores into log-likelihoods, among tokens that can be written.
    private func sum(_ s: [Float16]) -> Double {
        var most = -Float16.infinity, all = 0.0
        let n = min(s.count, tokens.bytes.count)
        for i in 0..<n where s[i] > most && !tokens.bytes[i].isEmpty { most = s[i] }
        for i in 0..<n where s[i] > most - 20 && !tokens.bytes[i].isEmpty { all += exp(Double(s[i] - most)) }
        return Double(most) + log(all)
    }
}
