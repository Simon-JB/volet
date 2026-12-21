import Foundation

/// One difference between two folders, by its place inside both.
public struct CompareEntry: Sendable, Equatable {
    public enum State: Sendable { case onlyLeft, onlyRight, leftNewer, rightNewer, different, unreadable }
    public struct Side: Sendable, Equatable { public let size: Int64, modified: TimeInterval, isFolder: Bool }
    public let path: String, state: State
    public let left: Side?, right: Side?
    public var isFolder: Bool { (left ?? right)?.isFolder == true }
}

public struct FolderComparison: Sendable {
    /// In reading order, a folder before what's inside it. A folder missing on one side counts as one.
    public var entries: [CompareEntry] = []
    public var same = 0
    public var isComplete = true
    public init() {}
}

public enum FolderCompare {
    /// How far apart two dates can be and still count as one: some disks round to 2 seconds.
    static let tolerance: TimeInterval = 2.01

    /// What macOS and Finder keep for themselves in a folder.
    static func isLeftOut(_ name: String) -> Bool {
        [".DS_Store", ".localized", ".Trashes", ".Trash", ".Spotlight-V100", ".fseventsd", ".TemporaryItems", ".DocumentRevisions-V100", "Icon\r"].contains(name)
            || name.hasPrefix("._") || name.hasPrefix(".fastfinder-")
    }

    /// Files of equal size and date count as the same; those that differ only by date are read to
    /// make sure, unless `slow`. `exact` reads every pair of equal size.
    public static func run(_ left: String, _ right: String, exact: Bool = false, slow: Bool = false, progress: OperationProgress = OperationProgress()) throws -> FolderComparison {
        _ = try list(left); _ = try list(right)
        let loose = [left, right].contains { !isCaseSensitive($0) }, lock = NSLock()
        var out = FolderComparison(), looked = 0
        out.isComplete = WorkPool.run([""], stop: { !progress.checkpoint() }) { dir -> [String] in
            let l = Paths.join(left, dir), r = Paths.join(right, dir)
            guard let a = try? list(l), let b = try? list(r) else {
                // Never mistaken for an empty folder, which would look as if everything had been deleted.
                lock.withLock { out.entries.append(CompareEntry(path: dir, state: .unreadable, left: .init(size: 0, modified: 0, isFolder: true), right: .init(size: 0, modified: 0, isFolder: true))) }
                return []
            }
            var others: [String: Item] = [:], inside: [String] = [], found: [CompareEntry] = [], same = 0
            for i in b { others[key(i.name, loose)] = i }
            func add(_ name: String, _ s: CompareEntry.State, _ x: Item?, _ y: Item?) { found.append(CompareEntry(path: dir.isEmpty ? name : dir + "/" + name, state: s, left: x?.side, right: y?.side)) }
            for x in a {
                if progress.isCancelled { return [] }
                guard let y = others.removeValue(forKey: key(x.name, loose)) else { add(x.name, .onlyLeft, x, nil); continue }
                if x.type != y.type { add(x.name, .different, x, y); continue }
                if x.type == 2 { inside.append(dir.isEmpty ? x.name : dir + "/" + x.name); continue }
                let p = Paths.join(l, x.name), q = Paths.join(r, y.name)
                if x.type == 5 { if link(p) == link(q) { same += 1 } else { add(x.name, .different, x, y) }; continue }
                let gap = x.side.modified - y.side.modified, near = abs(gap) <= tolerance
                if x.side.size == y.side.size {
                    // Comparing what's in the cloud would download it.
                    let readable = x.here && y.here
                    if exact, readable { if equal(p, q, progress) { same += 1; continue } } else if near { same += 1; continue } else if !slow, readable, equal(p, q, progress) { same += 1; continue }
                }
                add(x.name, near ? .different : gap > 0 ? .leftNewer : .rightNewer, x, y)
            }
            for y in others.values { add(y.name, .onlyRight, nil, y) }
            lock.withLock { out.entries += found; out.same += same; looked += a.count; progress.setCurrent(name: "\(looked)") }
            return inside
        } && !progress.isCancelled
        out.entries.sort { compare($0.path, $1.path) }
        return out
    }

    // MARK: Reading

    private struct Item { let name: String, type: UInt32, here: Bool, side: CompareEntry.Side }
    private static func list(_ dir: String) throws -> [Item] {
        var out: [Item] = []
        try DirectoryLoader.entries(dir) { name, type, _, here, size, modified in
            if !isLeftOut(name) { out.append(Item(name: name, type: type, here: here, side: .init(size: type == 2 ? 0 : size, modified: modified, isFolder: type == 2))) }
        }
        return out
    }
    private static func key(_ name: String, _ loose: Bool) -> String { let n = name.precomposedStringWithCanonicalMapping; return loose ? n.lowercased() : n }
    private static func isCaseSensitive(_ dir: String) -> Bool { pathconf(dir, _PC_CASE_SENSITIVE) == 1 }
    private static func link(_ p: String) -> String? { try? FileManager.default.destinationOfSymbolicLink(atPath: p) }
    private static func compare(_ a: String, _ b: String) -> Bool {
        // By folder, so that what's inside one stays together.
        let x = a.split(separator: "/"), y = b.split(separator: "/")
        for (i, j) in zip(x, y) where i != j { let o = i.localizedStandardCompare(j); return o == .orderedSame ? i < j : o == .orderedAscending }
        return x.count < y.count
    }
    static func equal(_ a: String, _ b: String, _ progress: OperationProgress) -> Bool {
        let x = open(a, O_RDONLY | O_CLOEXEC), y = open(b, O_RDONLY | O_CLOEXEC)
        defer { if x >= 0 { close(x) }; if y >= 0 { close(y) } }
        guard x >= 0, y >= 0 else { return false }
        let size = 1 << 18, p = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16384), q = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16384)
        defer { p.deallocate(); q.deallocate() }
        func fill(_ fd: Int32, _ to: UnsafeMutableRawPointer) -> Int {
            var n = 0
            while n < size { let k = read(fd, to + n, size - n); if k < 0 { return -1 }; if k == 0 { break }; n += k }
            return n
        }
        while true {
            if !progress.checkpoint() { return false }
            let n = fill(x, p), m = fill(y, q)
            if n < 0 || n != m || memcmp(p, q, n) != 0 { return false }
            if n < size { return true }
        }
    }
}

public struct SyncStep: Sendable, Equatable {
    public enum Kind: Sendable { case toRight, toLeft, trashLeft, trashRight }
    public let path: String, kind: Kind
    public init(_ path: String, _ kind: Kind) { self.path = path; self.kind = kind }
}

public enum SyncMode: CaseIterable, Sendable {
    /// Copies what's missing either way, and the newer of two files over the older.
    case both, right, left, mirrorRight, mirrorLeft

    /// What it would do about one difference. Nil leaves it alone.
    public func step(_ e: CompareEntry) -> SyncStep.Kind? {
        switch (self, e.state) {
        case (_, .unreadable): return nil
        case (.both, .onlyLeft), (.both, .leftNewer), (.right, .onlyLeft), (.right, .leftNewer): return .toRight
        case (.both, .onlyRight), (.both, .rightNewer), (.left, .onlyRight), (.left, .rightNewer): return .toLeft
        case (.mirrorRight, .onlyRight): return .trashRight
        case (.mirrorLeft, .onlyLeft): return .trashLeft
        case (.mirrorRight, _): return .toRight
        case (.mirrorLeft, _): return .toLeft
        default: return nil
        }
    }
}

extension FileOperations {
    /// Copies come first, so nothing goes before its replacement is there. What is replaced goes to the Trash.
    public static func sync(_ steps: [SyncStep], _ left: String, _ right: String, deletesOnServers: Bool = false, progress: OperationProgress = OperationProgress()) -> OperationResult {
        var result = OperationResult()
        let copies = steps.filter { $0.kind == .toLeft || $0.kind == .toRight }, gone = steps.filter { $0.kind == .trashLeft || $0.kind == .trashRight }
        progress.measure(copies.map { Paths.join($0.kind == .toRight ? left : right, $0.path) })
        for s in copies {
            let to = s.kind == .toRight ? right : left, src = Paths.join(s.kind == .toRight ? left : right, s.path)
            let part = transfer(.copy, [src], into: Paths.parent(Paths.join(to, s.path)), policy: .replace, deletesOnServers: deletesOnServers, measured: true, progress: progress)
            result.add(part)
            if part.cancelled { return result }
        }
        for s in gone {
            let part = trash([Paths.join(s.kind == .trashLeft ? left : right, s.path)], deletesOnServers: deletesOnServers, progress: progress)
            result.add(part)
            if part.cancelled { return result }
        }
        return result
    }
}

extension OperationResult {
    mutating func add(_ o: OperationResult) {
        undo += o.undo; produced += o.produced; skipped += o.skipped; errors += o.errors; failed += o.failed
        cancelled = cancelled || o.cancelled
    }
}
