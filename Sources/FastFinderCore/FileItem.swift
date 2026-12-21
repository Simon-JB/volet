import Foundation
import UniformTypeIdentifiers

/// One directory entry. Deliberately small: folders with 100k entries are normal.
public struct FileItem: Sendable, Equatable {
    public let name: String
    /// Case- and diacritic-folded UTF-8 name, used for sorting and matching.
    public let key: [UInt8]
    public let isDirectory: Bool
    public let isPackage: Bool
    public let isSymlink: Bool
    public let isHidden: Bool
    /// Cloud placeholder whose contents are not on this disk.
    public let isDataless: Bool
    public private(set) var size: Int64
    public let modified: TimeInterval
    /// For folders: whether `size` is the total of what's inside.
    public private(set) var isMeasured = false

    init(name: String, key: [UInt8], isDirectory: Bool, isPackage: Bool, isSymlink: Bool, isHidden: Bool, isDataless: Bool, size: Int64, modified: TimeInterval) {
        self.name = name; self.key = key; self.isDirectory = isDirectory; self.isPackage = isPackage; self.isSymlink = isSymlink
        self.isHidden = isHidden; self.isDataless = isDataless; self.size = size; self.modified = modified
    }
    public mutating func setMeasured(_ total: Int64) { size = total; isMeasured = true }

    /// Folders you can step into (bundles such as .app behave like files).
    public var isBrowsable: Bool { isDirectory && !isPackage }
    public var ext: String { (name as NSString).pathExtension.lowercased() }
}

public enum SortField: String, Codable, CaseIterable, Sendable {
    case name, modified, size, kind
}

public struct SortOrder: Codable, Equatable, Sendable {
    public var field: SortField
    public var ascending: Bool
    public init(field: SortField = .name, ascending: Bool = true) {
        self.field = field
        self.ascending = ascending
    }

    /// Large lists are sorted in pieces on several cores, then merged.
    static func sort<T>(_ a: inout [T], by less: @escaping (T, T) -> Bool) {
        let n = a.count, parts = min(4, ProcessInfo.processInfo.activeProcessorCount)
        guard n > 3000, parts > 1 else { a.sort(by: less); return }
        func bound(_ i: Int, _ of: Int) -> Int { n * i / of }
        var runs = (0..<parts).map { Array(a[bound($0, parts)..<bound($0 + 1, parts)]) }
        runs.withUnsafeMutableBufferPointer { out in
            let slots = SendableSlots(out)
            DispatchQueue.concurrentPerform(iterations: parts) { slots.buffer[$0].sort(by: less) }
        }
        while runs.count > 1 {
            let source = runs, pairs = (source.count + 1) / 2
            var next = [[T]](repeating: [], count: pairs)
            next.withUnsafeMutableBufferPointer { out in
                let slots = SendableSlots(out)
                DispatchQueue.concurrentPerform(iterations: pairs) { i in
                    guard i * 2 + 1 < source.count else { slots.buffer[i] = source[i * 2]; return }
                    slots.buffer[i] = merge(source[i * 2], source[i * 2 + 1], less)
                }
            }
            runs = next
        }
        a = runs[0]
    }
    private static func merge<T>(_ x: [T], _ y: [T], _ less: (T, T) -> Bool) -> [T] {
        var out: [T] = [], i = 0, j = 0
        out.reserveCapacity(x.count + y.count)
        while i < x.count, j < y.count { if less(y[j], x[i]) { out.append(y[j]); j += 1 } else { out.append(x[i]); i += 1 } }
        out.append(contentsOf: x[i...])
        out.append(contentsOf: y[j...])
        return out
    }

    /// The app's setting: folders before files, or both in one order. Read when sorting, on any thread.
    nonisolated(unsafe) public static var foldersFirst = true

    /// Folders come first unless `foldersFirst` is off. By size, folders not yet measured go to the end of theirs.
    /// Ties fall back to name.
    public func sort(_ items: inout [FileItem], foldersFirst: Bool = SortOrder.foldersFirst) {
        let ascending = self.ascending, first = foldersFirst
        func byName(_ a: FileItem, _ b: FileItem) -> Bool { TextKey.naturalCompare(a.key, b.key) < 0 }
        func ordered(_ primary: @escaping (FileItem, FileItem) -> Int) -> (FileItem, FileItem) -> Bool {
            return { a, b in
                if first, a.isBrowsable != b.isBrowsable { return a.isBrowsable }
                let c = primary(a, b)
                if c == 0 { return byName(a, b) }
                return ascending ? c < 0 : c > 0
            }
        }
        switch field {
        case .name:
            Self.sort(&items, by: ordered { TextKey.naturalCompare($0.key, $1.key) })
        case .modified:
            Self.sort(&items, by: ordered { $0.modified < $1.modified ? -1 : ($0.modified > $1.modified ? 1 : 0) })
        case .size:
            Self.sort(&items) { a, b in
                if first, a.isBrowsable != b.isBrowsable { return a.isBrowsable }
                let x = a.isBrowsable && !a.isMeasured, y = b.isBrowsable && !b.isMeasured
                if x != y { return y }
                if x || a.size == b.size { return byName(a, b) }
                return ascending ? a.size < b.size : a.size > b.size
            }
        case .kind:
            // Extensions are computed once per item rather than once per comparison.
            var decorated = items.map { ($0, Array($0.ext.utf8)) }
            Self.sort(&decorated) { l, r in
                if first, l.0.isBrowsable != r.0.isBrowsable { return l.0.isBrowsable }
                let c = TextKey.naturalCompare(l.1, r.1)
                if c == 0 { return byName(l.0, r.0) }
                return ascending ? c < 0 : c > 0
            }
            items = decorated.map { $0.0 }
        }
    }
}

public enum PackageTypes {
    private static let lock = NSLock()
    private static var cache: [String: Bool] = [:]

    public static func isPackage(name: String) -> Bool {
        guard name.utf8.dropFirst().contains(UInt8(ascii: ".")) else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        if ext.isEmpty { return false }
        lock.lock(); defer { lock.unlock() }
        if let known = cache[ext] { return known }
        let type = UTType(filenameExtension: ext, conformingTo: .directory)
        let result = type?.conforms(to: .package) ?? false
        cache[ext] = result
        return result
    }
}

public enum Paths {
    public static func join(_ dir: String, _ name: String) -> String {
        dir.hasSuffix("/") ? dir + name : dir + "/" + name
    }
    // Plain Swift rather than NSString: these run for every file, and the strings they return are kept.
    public static func parent(_ path: String) -> String {
        guard let n = lastPart(path) else { return path.utf8.first == slash ? "/" : "" }
        var end = n.lowerBound
        while end > path.startIndex, path.utf8[path.utf8.index(before: end)] == slash { end = path.utf8.index(before: end) }
        return end > path.startIndex ? String(path[..<end]) : path.utf8.first == slash ? "/" : ""
    }
    public static func name(_ path: String) -> String {
        lastPart(path).map { String(path[$0]) } ?? (path.isEmpty ? "" : "/")
    }
    private static let slash = UInt8(ascii: "/")
    private static func lastPart(_ path: String) -> Range<String.Index>? {
        let u = path.utf8
        var end = u.endIndex
        while end > u.startIndex, u[u.index(before: end)] == slash { end = u.index(before: end) }
        guard end > u.startIndex else { return nil }
        var start = end
        while start > u.startIndex, u[u.index(before: start)] != slash { start = u.index(before: start) }
        return start..<end
    }

    /// Expands `~` and removes `.`, `..` and trailing slashes without resolving symlinks.
    public static func normalize(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        var parts: [Substring] = []
        for part in expanded.split(separator: "/") {
            if part == "." { continue }
            if part == ".." { _ = parts.popLast(); continue }
            parts.append(part)
        }
        return "/" + parts.joined(separator: "/")
    }

    public static func abbreviate(_ path: String, home: String = NSHomeDirectory()) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    public static func isDirectory(_ path: String) -> Bool {
        var st = stat()
        return stat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    /// True if anything, including a dangling symlink, lives at this path.
    public static func exists(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    public static func real(_ path: String) -> String {
        guard let p = realpath(path, nil) else { return path }
        defer { free(p) }
        return String(cString: p)
    }

    /// The path itself, or the closest ancestor that still exists.
    public static func nearestExisting(_ path: String) -> String {
        var p = path
        while p != "/" && !isDirectory(p) { p = parent(p) }
        return p.isEmpty ? "/" : p
    }
}
