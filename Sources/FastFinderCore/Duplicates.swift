import CryptoKit
import Foundation

/// Handles items on a few threads; handling one may add more. False when stopped early.
enum WorkPool {
    @discardableResult
    static func run<T>(_ first: [T], workers: Int = 6, stop: @escaping () -> Bool, _ handle: @escaping (T) -> [T]) -> Bool {
        let condition = NSCondition()
        var waiting = Array(first.reversed()), working = 0, stopped = false
        DispatchQueue.concurrentPerform(iterations: min(workers, ProcessInfo.processInfo.activeProcessorCount)) { _ in
            condition.lock()
            defer { condition.broadcast(); condition.unlock() }
            while true {
                while waiting.isEmpty, working > 0, !stopped { condition.wait() }
                guard !stopped, let item = waiting.popLast() else { return }
                working += 1
                condition.unlock()
                let halt = stop(), more = halt ? [] : autoreleasepool { handle(item) }
                condition.lock()
                stopped = stopped || halt
                waiting += more.reversed()
                working -= 1
                condition.broadcast()
            }
        }
        return !stopped
    }
}

public struct DuplicateFile: Sendable, Equatable {
    public let path: String, modified: TimeInterval
    /// Room deleting it gives back. Copies made on the same disk often share theirs, and give back nothing.
    public let freed: Int64
}
public struct DuplicateGroup: Sendable, Equatable {
    public let size: Int64
    /// The one to keep, as far as can be guessed, comes first.
    public var files: [DuplicateFile]
    public var freed: Int64 { files.dropFirst().reduce(0) { $0 + $1.freed } }
}

/// Files with the same contents in a folder and everything inside it. Names don't matter.
///
/// Only files of equal size are read: first both ends, then the whole file where the ends agree.
public final class DuplicateSearch: @unchecked Sendable {
    public struct State: Sendable { public var looked = 0, toRead: Int64 = 0, read: Int64 = 0, unreadable = 0, isListing = true }
    private let lock = NSLock()
    private var state = State(), fresh: [DuplicateGroup] = [], cancelled = false
    public init() {}

    public func cancel() { lock.withLock { cancelled = true } }
    public var isCancelled: Bool { lock.withLock { cancelled } }
    public var now: State { lock.withLock { state } }
    /// Groups found since the last call.
    public func take() -> [DuplicateGroup] { lock.withLock { defer { fresh = [] }; return fresh } }

    /// Kept compact, as a home folder easily holds a million files.
    private struct Found { var size: Int64, dir: Int32, name: Int32, modified: Double }
    /// Hidden folders, app bundles and packages of code depend on having their own copies.
    public static func isLeftOut(_ name: String) -> Bool { name.utf8.first == UInt8(ascii: ".") || name == "node_modules" || PackageTypes.isPackage(name: name) }

    /// False when cancelled.
    public func run(_ root: String, home: String = NSHomeDirectory()) -> Bool {
        var found: [Found] = [], dirs: [String] = [], names: [UInt8] = []
        var st = stat()
        let disk = stat(root, &st) == 0 ? st.st_dev : 0
        let done = WorkPool.run([root], stop: { self.isCancelled }) { [self] dir -> [String] in
            var inside: [String] = [], files: [(name: String, size: Int64, modified: Double)] = [], st = stat()
            // Other disks mounted inside are left alone.
            guard stat(dir, &st) == 0, st.st_dev == disk else { return [] }
            do {
                try DirectoryLoader.entries(dir) { name, type, hidden, here, size, modified in
                    if hidden || !here || Self.isLeftOut(name) { return }
                    if type == 2 { inside.append(Paths.join(dir, name)) } else if type == 1, size > 0 { files.append((name, size, modified)) }
                }
            } catch { lock.withLock { state.unreadable += 1 }; return [] }
            lock.lock(); defer { lock.unlock() }
            state.looked += files.count
            if files.isEmpty { return inside }
            let d = Int32(dirs.count)
            dirs.append(dir)
            for f in files {
                found.append(Found(size: f.size, dir: d, name: Int32(names.count), modified: f.modified))
                names.append(contentsOf: f.name.utf8); names.append(0)
            }
            return inside
        }
        guard done else { return false }
        found.sort { $0.size != $1.size ? $0.size > $1.size : $0.name < $1.name }
        // Files of one size, the largest first, so what matters most turns up first.
        var classes: [Range<Int>] = [], i = 0, total: Int64 = 0
        while i < found.count {
            var j = i + 1
            while j < found.count, found[j].size == found[i].size { j += 1 }
            if j - i > 1 { classes.append(i..<j); total += found[i].size * Int64(j - i) }
            i = j
        }
        lock.withLock { state.isListing = false; state.toRead = total }
        func path(_ f: Found) -> String { Paths.join(dirs[Int(f.dir)], names.withUnsafeBufferPointer { String(cString: $0.baseAddress! + Int(f.name)) }) }
        let all = found
        return WorkPool.run(classes, workers: 4, stop: { self.isCancelled }) { [self] range -> [Range<Int>] in
            let size = all[range.lowerBound].size
            var seen: Set<UInt64> = [], files: [(path: String, modified: Double)] = []
            for f in all[range] {
                let p = path(f)
                var st = stat()
                // Hard links are one file under two names.
                guard lstat(p, &st) == 0, Int64(st.st_size) == size, seen.insert(UInt64(st.st_ino)).inserted else { continue }
                files.append((p, f.modified))
            }
            func groups(_ list: [(path: String, modified: Double)], by key: (String) -> Data?) -> [[(path: String, modified: Double)]] {
                guard list.count > 1 else { return [] }
                var by: [Data: [(path: String, modified: Double)]] = [:]
                for f in list { if isCancelled { return [] }; if let k = key(f.path) { by[k, default: []].append(f) } }
                return by.values.filter { $0.count > 1 }
            }
            var same = groups(files) { Self.digest($0, size: size, ends: true, stop: { self.isCancelled }) }
            if size > Int64(2 * Self.end) { same = same.flatMap { groups($0) { Self.digest($0, size: size, ends: false, stop: { self.isCancelled }) } } }
            let out = same.map { g in
                DuplicateGroup(size: size, files: g.sorted { Self.rank($0, home) < Self.rank($1, home) }.map { DuplicateFile(path: $0.path, modified: $0.modified, freed: Self.privateSize($0.path) ?? size) })
            }
            lock.withLock { state.read += size * Int64(range.count); if !cancelled { fresh += out } }
            return []
        }
    }

    // MARK: Reading

    private static let end = 16 * 1024
    private static func digest(_ path: String, size: Int64, ends: Bool, stop: () -> Bool) -> Data? {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var hash = SHA256()
        let capacity = ends ? 2 * end : 1 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16384)
        defer { buffer.deallocate() }
        if ends {
            let head = pread(fd, buffer, end, 0)
            guard head == Int(min(Int64(end), size)) else { return nil }
            hash.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: head))
            if size > Int64(end) {
                let rest = Int(min(Int64(end), size - Int64(end))), tail = pread(fd, buffer, rest, off_t(size) - off_t(rest))
                guard tail == rest else { return nil }
                hash.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: tail))
            }
        } else {
            // Big reads shouldn't push everything else out of memory.
            _ = fcntl(fd, F_NOCACHE, 1)
            var at: Int64 = 0
            while at < size {
                if stop() { return nil }
                let n = read(fd, buffer, capacity)
                if n <= 0 { return nil }
                hash.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: n))
                at += Int64(n)
            }
        }
        return Data(hash.finalize())
    }

    /// What only this file uses, on disks where copies can share. Nil elsewhere.
    static func privateSize(_ path: String) -> Int64? {
        var request = attrlist()
        request.bitmapcount = 5
        request.forkattr = 0x8 // ATTR_CMNEXT_PRIVATESIZE
        var out: (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0)
        guard getattrlist(path, &request, &out, 16, 0x20 | UInt32(FSOPT_NOFOLLOW)) == 0, out.0 >= 12 else { return nil }
        return Int64(out.1) | Int64(out.2) << 32
    }

    // MARK: Which one to keep

    /// Lower is more likely the original: a name without "copy" or "(1)", outside Downloads and the Desktop, higher up, older.
    static func rank(_ f: (path: String, modified: Double), _ home: String) -> (Int, Int, Int, Double, String) {
        let stem = (Paths.name(f.path) as NSString).deletingPathExtension.lowercased()
        let copy = stem.range(of: #"( |-|_)(copy|copie)( \d+)?$|^(copy of|copie de) |\(\d+\)$"#, options: .regularExpression) != nil
        let loose = ["/Downloads/", "/Desktop/"].contains { f.path.hasPrefix(home + $0) }
        return (copy ? 1 : 0, loose ? 1 : 0, f.path.utf8.lazy.filter { $0 == UInt8(ascii: "/") }.count, f.modified, f.path)
    }
}
