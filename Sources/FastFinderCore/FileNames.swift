import Foundation

/// Names of every file in a set of folders, scanned on demand and packed into flat buffers.
/// Meant to live only while a search is open, so it is always fresh and costs nothing after.
public final class FileNames: @unchecked Sendable {
    public struct Hit: Sendable { public let path: String, modified: TimeInterval, score: Int }
    private struct Chunk { var names: [UInt8] = [], keys: [UInt8] = [], files: [File] = [] }
    private struct File { let folder: Int32, name: Int32, nameEnd: Int32, key: Int32, keyEnd: Int32; let modified: Double }
    private let folders: [String]
    private var chunks: [Chunk] = []
    public var count: Int { chunks.reduce(0) { $0 + $1.files.count } }

    /// Stops early, with what it has, once `isCancelled`.
    public init(folders: [String], isCancelled: () -> Bool = { false }) {
        self.folders = folders
        let size = 256, n = (folders.count + size - 1) / size
        chunks = [Chunk](repeating: Chunk(), count: n)
        chunks.withUnsafeMutableBufferPointer { out in
            let slots = SendableSlots(out)
            DispatchQueue.concurrentPerform(iterations: n) { c in
                var chunk = Chunk()
                for f in (c * size)..<min((c + 1) * size, folders.count) {
                    if isCancelled() { break }
                    DirectoryLoader.files(folders[f]) { name, modified in
                        let a = chunk.names.count, k = chunk.keys.count
                        chunk.names.append(contentsOf: name.utf8)
                        chunk.keys.append(contentsOf: TextKey.fold(name))
                        chunk.files.append(File(folder: Int32(f), name: Int32(a), nameEnd: Int32(chunk.names.count), key: Int32(k), keyEnd: Int32(chunk.keys.count), modified: modified))
                    }
                }
                slots.buffer[c] = chunk
            }
        }
    }

    /// The folder and those inside it, for places the folder index doesn't cover.
    public static func folders(under root: String, limit: Int) -> [String] {
        var all = [root], next = 0
        while next < all.count, all.count < limit {
            let dir = all[next]
            next += 1
            all += DirectoryLoader.subfolders(dir).filter { !FolderIndex.skipped.contains($0) }.map { Paths.join(dir, $0) }
        }
        return all
    }

    /// Best matches first. Every word has to match the name.
    public func search(_ query: String, limit: Int = 150, now: TimeInterval = Date().timeIntervalSince1970) -> [Hit] {
        let tokens = Matcher.tokens(query)
        guard !tokens.isEmpty else { return [] }
        var partial = [[Hit]](repeating: [], count: chunks.count)
        partial.withUnsafeMutableBufferPointer { out in
            let slots = SendableSlots(out)
            DispatchQueue.concurrentPerform(iterations: chunks.count) { c in
                let chunk = chunks[c]
                var hits: [(Int, Int)] = []
                chunk.keys.withUnsafeBufferPointer { keys in
                    for (i, f) in chunk.files.enumerated() {
                        let key = Matcher.Bytes(rebasing: keys[Int(f.key)..<Int(f.keyEnd)])
                        var total = 0, ok = true
                        for t in tokens {
                            guard let s = t.withUnsafeBufferPointer({ Matcher.score($0, key) }) else { ok = false; break }
                            total += s
                        }
                        if ok { hits.append((total / tokens.count + Self.recency(f.modified, now), i)) }
                    }
                }
                hits.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
                slots.buffer[c] = hits.prefix(limit).map { score, i in
                    let f = chunk.files[i]
                    let name = String(decoding: chunk.names[Int(f.name)..<Int(f.nameEnd)], as: UTF8.self)
                    return Hit(path: Paths.join(folders[Int(f.folder)], name), modified: f.modified, score: score)
                }
            }
        }
        return Array(partial.flatMap { $0 }.sorted { $0.score != $1.score ? $0.score > $1.score : $0.path < $1.path }.prefix(limit))
    }

    public static func recency(_ modified: TimeInterval, _ now: TimeInterval) -> Int {
        let days = (now - modified) / 86400
        return days < 1 ? 60 : days < 7 ? 45 : days < 31 ? 30 : days < 365 ? 10 : 0
    }
}

/// Reads text files directly, for contents Spotlight has not indexed.
public enum TextSearch {
    /// Files under `folders` containing every word, ignoring ASCII case.
    public static func files(in folders: [String], containing query: String, isText: @escaping (String) -> Bool,
                             maxSize: Int = 2_000_000, limit: Int = 200, isCancelled: @escaping () -> Bool,
                             onFound: ((String) -> Void)? = nil) -> [String] {
        let words = query.split(separator: " ").map { Array($0.lowercased().utf8) }
        guard !words.isEmpty else { return [] }
        let lock = NSLock()
        var found: [String] = []
        DispatchQueue.concurrentPerform(iterations: folders.count) { i in
            if isCancelled() { return }
            var names: [String] = []
            DirectoryLoader.files(folders[i]) { name, _ in if isText(name) { names.append(name) } }
            for name in names {
                if isCancelled() { return }
                lock.lock(); let full = found.count >= limit; lock.unlock()
                if full { return }
                let path = Paths.join(folders[i], name)
                if contains(path, words, maxSize) { lock.lock(); found.append(path); lock.unlock(); onFound?(path) }
            }
        }
        return found
    }

    private static func contains(_ path: String, _ words: [[UInt8]], _ maxSize: Int) -> Bool {
        var st = stat()
        // Skip cloud placeholders: reading one would download it.
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0, st.st_size <= maxSize, st.st_flags & 0x4000_0000 == 0,
              var data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return false }
        return data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> Bool in
            let b = raw.bindMemory(to: UInt8.self)
            for i in 0..<b.count where b[i] >= 65 && b[i] <= 90 { b[i] += 32 }
            return words.allSatisfy { memmem(raw.baseAddress!, raw.count, $0, $0.count) != nil }
        }
    }
}
