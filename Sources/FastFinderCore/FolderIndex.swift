import Foundation

/// How often and how recently folders were visited.
public struct Frecency: Codable, Sendable {
    public struct Entry: Codable, Sendable { public var count: Double; public var last: TimeInterval }
    public private(set) var entries: [String: Entry] = [:]
    public init() {}

    public mutating func visit(_ path: String, now: TimeInterval = Date().timeIntervalSince1970) {
        var e = entries[path] ?? Entry(count: 0, last: now)
        e.count += 1
        e.last = now
        entries[path] = e
        if entries.count > 600 {
            let keep = entries.sorted { Self.value($0.value, now) > Self.value($1.value, now) }.prefix(400)
            entries = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
    }
    public mutating func forget(_ path: String) { entries[path] = nil }

    static func value(_ e: Entry, _ now: TimeInterval) -> Double {
        let age = now - e.last
        return e.count * (age < 3600 ? 4 : age < 86400 ? 2 : age < 604800 ? 0.5 : 0.25)
    }
    public func boost(_ path: String, now: TimeInterval) -> Int {
        guard let e = entries[path] else { return 0 }
        return min(250, Int(60 * log2(1 + Self.value(e, now))))
    }
    /// The boost, once something has been used more than once and not too long ago. A single use says little.
    public func usual(_ key: String, now: TimeInterval = Date().timeIntervalSince1970) -> Int {
        guard let e = entries[key], e.count >= 2, Self.value(e, now) >= 1 else { return 0 }
        return boost(key, now: now)
    }
    /// Things used often whose name has every word of the query, each at the start of a word. Best first.
    public func usual(matching query: String, limit: Int = 10, now: TimeInterval = Date().timeIntervalSince1970,
                      name: (String) -> String = Paths.name) -> [(key: String, score: Int)] {
        let tokens = Matcher.tokens(query)
        guard !tokens.isEmpty else { return [] }
        var out: [(key: String, score: Int)] = []
        for key in entries.keys {
            let use = usual(key, now: now)
            guard use > 0 else { continue }
            let target = TextKey.fold(name(key)), scores = tokens.compactMap { Matcher.score($0, target) }.filter { $0 >= 640 }
            if scores.count == tokens.count { out.append((key, scores.reduce(0, +) / tokens.count + use)) }
        }
        return Array(out.sorted { $0.score != $1.score ? $0.score > $1.score : $0.key < $1.key }.prefix(limit))
    }
    /// Something moved or renamed keeps its place, and so does what's inside it.
    public mutating func move(_ from: String, _ to: String) {
        for (p, e) in entries where p == from || p.hasPrefix(from + "/") {
            entries[p] = nil
            entries[to + p.dropFirst(from.count)] = e
        }
    }
    public func top(_ limit: Int, now: TimeInterval = Date().timeIntervalSince1970) -> [String] {
        entries.sorted {
            let a = Self.value($0.value, now), b = Self.value($1.value, now)
            return a != b ? a > b : $0.value.last > $1.value.last
        }.prefix(limit).map(\.key)
    }
}

/// Every folder worth jumping to, held in memory so a search takes milliseconds.
public final class FolderIndex: @unchecked Sendable {
    struct Entry { let path: String; let key: [UInt8]; let base: Int; let depth: Int }

    public static let skipped: Set<String> = ["node_modules", "Pods", "DerivedData", "__pycache__", "venv", "site-packages", "bower_components"]

    private let lock = NSLock()
    private var entries: [Entry] = []
    private var known: Set<String> = []
    private var late: [Entry] = []
    private let roots: [String]
    private let excluded: Set<String>
    private let cacheFile: URL?
    private let limit = 400_000
    private let home: String
    private let cacheRead = DispatchGroup()

    public init(roots: [String], excluded: [String] = [], cacheFile: URL? = nil, home: String = NSHomeDirectory()) {
        self.roots = roots
        self.excluded = Set(excluded)
        self.cacheFile = cacheFile
        self.home = home
    }

    public var count: Int { cacheRead.wait(); lock.lock(); defer { lock.unlock() }; return entries.count }

    public var paths: [String] { cacheRead.wait(); lock.lock(); defer { lock.unlock() }; return entries.map(\.path) }

    private func entry(_ path: String) -> Entry {
        // Match against "~/Documents/x", so the account name never matches every folder.
        let key = TextKey.fold(Paths.abbreviate(path, home: home))
        let base = (key.lastIndex(of: UInt8(ascii: "/")) ?? -1) + 1
        return Entry(path: path, key: key, base: base, depth: key.reduce(0) { $1 == UInt8(ascii: "/") ? $0 + 1 : $0 })
    }

    private func replace(_ paths: [String]) {
        let fresh = paths.map(entry)
        var set = Set(paths)
        lock.lock(); defer { lock.unlock() }
        // Folders added while this list was being made.
        let added = late.filter { set.insert($0.path).inserted }
        late = []
        entries = fresh + added; known = set
    }

    /// Reads the saved index on another thread; anything that needs it waits for that.
    public func loadCacheInBackground() {
        DispatchQueue.global(qos: .userInitiated).async(group: cacheRead) { self.loadCache() }
    }

    public func loadCache() {
        guard let cacheFile, let data = try? Data(contentsOf: cacheFile) else { return }
        replace(data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) })
    }

    /// Walks the roots breadth-first, one level at a time across all cores.
    public func rebuild() {
        var all = roots.filter(Paths.isDirectory)
        var frontier = all
        while !frontier.isEmpty && all.count < limit {
            var found = [[String]](repeating: [], count: frontier.count)
            let level = frontier
            found.withUnsafeMutableBufferPointer { out in
                let slots = SendableSlots(out)
                DispatchQueue.concurrentPerform(iterations: level.count) { i in
                    let dir = level[i]
                    slots.buffer[i] = DirectoryLoader.subfolders(dir).compactMap { name in
                        if Self.skipped.contains(name) { return nil }
                        let p = Paths.join(dir, name)
                        return self.excluded.contains(p) ? nil : p
                    }
                }
            }
            frontier = found.flatMap { $0 }
            all.append(contentsOf: frontier)
        }
        replace(all)
        if let cacheFile {
            var data = Data()
            for p in all { data.append(contentsOf: p.utf8); data.append(0) }
            try? data.write(to: cacheFile, options: .atomic)
        }
    }

    /// Makes a folder findable immediately, without waiting for the next rebuild.
    public func add(_ path: String) {
        let e = entry(path)
        lock.lock(); defer { lock.unlock() }
        if known.insert(path).inserted { entries.append(e); if late.count < 200 { late.append(e) } }
    }

    public func search(_ query: String, frecency: Frecency, limit: Int = 60) -> [String] {
        let tokens = Matcher.tokens(query)
        if tokens.isEmpty { return frecency.top(limit) }
        cacheRead.wait()
        lock.lock(); let snapshot = entries; lock.unlock()
        if snapshot.isEmpty { return [] }
        let now = Date().timeIntervalSince1970
        let chunk = max(2000, snapshot.count / 16 + 1)
        let chunks = (snapshot.count + chunk - 1) / chunk
        var partial = [[(Int, Int)]](repeating: [], count: chunks)
        partial.withUnsafeMutableBufferPointer { out in
            let slots = SendableSlots(out)
            DispatchQueue.concurrentPerform(iterations: chunks) { c in
                var hits: [(Int, Int)] = []
                for i in (c * chunk)..<min((c + 1) * chunk, snapshot.count) {
                    if let s = Self.score(tokens, snapshot[i]) {
                        hits.append((s + frecency.boost(snapshot[i].path, now: now), i))
                    }
                }
                hits.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
                slots.buffer[c] = Array(hits.prefix(limit))
            }
        }
        var merged = partial.flatMap { $0 }
        merged.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
        return merged.prefix(limit).map { snapshot[$0.1].path }
    }

    /// Every word must match, and at least one must match the folder's own name.
    static func score(_ tokens: [[UInt8]], _ e: Entry) -> Int? {
        e.key.withUnsafeBufferPointer { key in
            let base = Matcher.Bytes(rebasing: key[e.base...])
            let parent = Matcher.Bytes(rebasing: key[..<e.base])
            var total = 0, hitBase = false
            for t in tokens {
                let s: Int? = t.withUnsafeBufferPointer { q in
                    if let s = Matcher.score(q, base) { hitBase = true; return s }
                    return Matcher.substring(q, parent).map { $0.score * 2 / 5 }
                }
                guard let s else { return nil }
                total += s
            }
            return hitBase ? total / tokens.count - e.depth * 8 : nil
        }
    }
}

struct SendableSlots<T>: @unchecked Sendable {
    let buffer: UnsafeMutableBufferPointer<T>
    init(_ b: UnsafeMutableBufferPointer<T>) { buffer = b }
}
