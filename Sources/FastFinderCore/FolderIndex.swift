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
    /// `changed` is when the folder last gained, lost or renamed something, 0 when that can't be relied on.
    struct Entry { let path: String; let key: [UInt8]; let base: Int; let depth: Int; var changed: Int64 = 0 }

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
    /// The first of the entries, which are as `rebuild` found them: the roots, then what each holds, in the same order.
    private var walked = 0
    private var fullAt: TimeInterval = 0
    /// How many folders the last rebuild had to read.
    private(set) var readLast = 0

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

    private func replace(_ fresh: [Entry]) {
        var set = Set(fresh.map(\.path))
        lock.lock(); defer { lock.unlock() }
        // Folders added while this list was being made.
        let added = late.filter { set.insert($0.path).inserted }
        late = []
        entries = fresh + added; walked = fresh.count; known = set
    }

    /// Reads the saved index on another thread; anything that needs it waits for that.
    public func loadCacheInBackground() {
        DispatchQueue.global(qos: .userInitiated).async(group: cacheRead) { self.loadCache() }
    }

    public func loadCache() {
        guard let cacheFile, let data = try? Data(contentsOf: cacheFile) else { return }
        var all = data.split(separator: 0).map { entry(String(decoding: $0, as: UTF8.self)) }
        // Without the dates, or with those of another list, everything is read again.
        if let d = datesFile.flatMap({ try? Data(contentsOf: $0) }), d.count == (all.count + 1) * 8 {
            d.withUnsafeBytes { b in
                fullAt = TimeInterval(b.loadUnaligned(as: Int64.self))
                for i in all.indices { all[i].changed = b.loadUnaligned(fromByteOffset: (i + 1) * 8, as: Int64.self) }
            }
        }
        replace(all)
    }
    private var datesFile: URL? { cacheFile.map { $0.appendingPathExtension("dates") } }
    private func save(_ all: [Entry]) {
        guard let cacheFile, let datesFile else { return }
        var data = Data(), dates = Data()
        withUnsafeBytes(of: Int64(fullAt)) { dates.append(contentsOf: $0) }
        for e in all { data.append(contentsOf: e.path.utf8); data.append(0); withUnsafeBytes(of: e.changed) { dates.append(contentsOf: $0) } }
        try? data.write(to: cacheFile, options: .atomic)
        try? dates.write(to: datesFile, options: .atomic)
    }

    /// 0 for a folder that is only in the cloud, whose list may arrive without a trace.
    private static func changed(_ path: String) -> Int64 {
        var st = stat()
        guard stat(path, &st) == 0, st.st_flags & 0x4000_0000 == 0 else { return 0 }
        return Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
    }
    /// Where the subfolders of each are in the list. Nil if it isn't in the order they were found.
    private static func inside(_ all: ArraySlice<Entry>, roots: [String]) -> [Range<Int>]? {
        guard all.count >= roots.count, zip(all, roots).allSatisfy({ $0.path == $1 }) else { return nil }
        var next = roots.count, out: [Range<Int>] = []
        out.reserveCapacity(all.count)
        for e in all {
            let from = next
            while next < all.count, all[next].depth == e.depth + 1, all[next].path.utf8.count > e.path.utf8.count + 1, all[next].path.utf8.starts(with: e.path.utf8) { next += 1 }
            out.append(from..<next)
        }
        return next == all.count ? out : nil
    }

    /// Walks the roots breadth-first, one level at a time across all cores. Only folders that changed since the last
    /// time are read. Once a day, or if `full`, all of them are: being hidden, for one, leaves no trace in a date.
    public func rebuild(full: Bool = false) {
        cacheRead.wait()
        lock.lock(); let old = entries, count = walked, hadLate = !late.isEmpty; lock.unlock()
        let now = Date().timeIntervalSince1970, tops = roots.filter(Paths.isDirectory), ranges = Self.inside(old[..<count], roots: tops)
        let isFull = full || ranges == nil || abs(now - fullAt) > 86_400
        typealias Found = (entry: Entry, old: Int)
        var level: [Found] = tops.enumerated().map { ranges == nil ? (entry($1), -1) : (old[$0], $0) }, all: [Entry] = [], read = 0
        while !level.isEmpty && all.count + level.count < limit {
            var found = [(dir: Entry, inside: [Found], wasRead: Bool)?](repeating: nil, count: level.count)
            let these = level
            found.withUnsafeMutableBufferPointer { out in
                let slots = SendableSlots(out)
                DispatchQueue.concurrentPerform(iterations: these.count) { i in
                    // The date before the list: a change in between is then seen the next time.
                    var dir = these[i].entry
                    let date = Self.changed(dir.path), had = these[i].old < 0 ? 0..<0 : ranges![these[i].old]
                    if !isFull, these[i].old >= 0, date != 0, date == dir.changed { slots.buffer[i] = (dir, had.map { (old[$0], $0) }, false); return }
                    let names = try? DirectoryLoader.readableSubfolders(dir.path)
                    // One that couldn't be read may be allowed later.
                    dir.changed = names == nil ? 0 : date
                    let before = Dictionary(had.map { (old[$0].path, $0) }, uniquingKeysWith: { a, _ in a })
                    slots.buffer[i] = (dir, (names ?? []).compactMap { name in
                        if Self.skipped.contains(name) { return nil }
                        let p = Paths.join(dir.path, name)
                        return self.excluded.contains(p) ? nil : before[p].map { (old[$0], $0) } ?? (self.entry(p), -1)
                    }, true)
                }
            }
            all.append(contentsOf: found.map { $0!.dir })
            read += found.reduce(0) { $0 + ($1!.wasRead ? 1 : 0) }
            level = found.flatMap { $0!.inside }
        }
        all.append(contentsOf: level.map { var e = $0.entry; e.changed = 0; return e })
        readLast = read
        if isFull { fullAt = now }
        else if !hadLate, all.count == count, zip(all, old).allSatisfy({ $0.changed == $1.changed && $0.path == $1.path }) { return }
        replace(all)
        save(all)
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
