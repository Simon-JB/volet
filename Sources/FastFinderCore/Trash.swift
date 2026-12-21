import Foundation

/// Where macOS keeps trashed items, and where each one came from.
public enum Trash {
    /// The home folder whose Trash is used.
    nonisolated(unsafe) public static var home = NSHomeDirectory()
    /// Set for sandboxes and tests: items go to this folder instead of the real Trash.
    nonisolated(unsafe) public static var replacement: String?

    public static var folder: String { replacement ?? home + "/.Trash" }

    /// The Trash a path is, or is inside. Goes by the path alone, without touching the disk.
    public static func root(of path: String) -> String? {
        guard path.contains("/.Trash") else { return nil }
        func inside(_ r: String) -> Bool { path == r || path.hasPrefix(r + "/") }
        for r in [folder] + cloudFolders where inside(r) { return r }
        // Other disks: /Volumes/<name>/.Trashes/<user id>
        let parts = path.split(separator: "/")
        if parts.count >= 4, parts[0] == "Volumes", parts[2] == ".Trashes", parts[3] == "\(getuid())" { return "/" + parts.prefix(4).joined(separator: "/") }
        return nil
    }
    private static var cloudFolders: [String] {
        ["/Library/Mobile Documents/com~apple~CloudDocs/.Trash", "/Library/Mobile Documents/.Trash"].map { home + $0 }
    }

    /// Trashes besides the main one that hold something. Reads the disks: not for the main thread.
    public static func others(volumes: [String]) -> [String] {
        (cloudFolders + volumes.map { $0 + "/.Trashes/\(getuid())" }).filter { dir in
            ((try? DirectoryLoader.load(dir)) ?? []).contains { !$0.isHidden }
        }
    }

    /// Original places that Finder noted in the folder's .DS_Store, by the name in the Trash.
    public static func origins(in root: String) -> [String: String] {
        guard let data = FileManager.default.contents(atPath: root + "/.DS_Store") else { return [:] }
        var volume = "/"
        if root.hasPrefix("/Volumes/") { volume = "/" + root.split(separator: "/").prefix(2).joined(separator: "/") + "/" }
        return parse([UInt8](data)).mapValues { Paths.normalize(volume + $0) }
    }

    /// Reads just the “put back” records: item name, “ptbL” (folder) or “ptbN” (name), “ustr”, text.
    static func parse(_ b: [UInt8]) -> [String: String] {
        func int(_ i: Int) -> Int { i >= 0 && i + 4 <= b.count ? Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3]) : -1 }
        func text(_ i: Int, _ units: Int) -> String? {
            guard units > 0, units < 4096, i >= 0, i + units * 2 <= b.count else { return nil }
            return String(decoding: (0..<units).map { UInt16(b[i + $0 * 2]) << 8 | UInt16(b[i + $0 * 2 + 1]) }, as: UTF16.self)
        }
        let mark = Array("ptb".utf8), kind = Array("ustr".utf8)
        var folders: [String: String] = [:], names: [String: String] = [:], i = 0
        while i + 12 <= b.count {
            guard b[i] == mark[0], b[i + 1] == mark[1], b[i + 2] == mark[2], Array(b[i + 4..<i + 8]) == kind, let value = text(i + 12, int(i + 8)) else { i += 1; continue }
            // The name ends right before, and starts after its own length.
            if let n = (1...255).first(where: { int(i - $0 * 2 - 4) == $0 }), let name = text(i - n * 2, n) {
                if b[i + 3] == UInt8(ascii: "L") { folders[name] = value } else if b[i + 3] == UInt8(ascii: "N") { names[name] = value }
            }
            i += 12
        }
        var out: [String: String] = [:]
        for (name, folder) in folders { out[name] = Paths.join(folder, names[name] ?? name) }
        return out
    }
}

/// Notes where the app's own trashed items came from. macOS only tells Finder.
public struct TrashNotes: Codable, Sendable {
    struct Note: Codable, Sendable { var from: String, inode: UInt64 }
    var notes: [String: Note] = [:]
    public init() {}
    private static func inode(_ p: String) -> UInt64? { var st = stat(); return lstat(p, &st) == 0 ? UInt64(st.st_ino) : nil }

    public mutating func add(_ steps: [UndoStep]) {
        for case .trashed(let original, let inTrash) in steps { if let i = Self.inode(inTrash) { notes[inTrash] = Note(from: original, inode: i) } }
        if notes.count > 3000 { notes = notes.filter { Self.inode($0.key) == $0.value.inode } }
    }
    /// Only if it is still the same item, not another one that took its name.
    public func origin(_ inTrash: String) -> String? {
        notes[inTrash].flatMap { Self.inode(inTrash) == $0.inode ? $0.from : nil }
    }
}

extension FileOperations {
    /// Returns items to where they were, making the folder again if it's gone. A taken name gets a number.
    public static func putBack(_ items: [(inTrash: String, original: String)], progress: OperationProgress = OperationProgress()) -> OperationResult {
        var result = OperationResult()
        for (src, original) in items {
            if !progress.checkpoint() { result.cancelled = true; break }
            progress.setCurrent(name: Paths.name(original))
            do {
                guard Paths.exists(src) else { throw FileError(ENOENT, src) }
                try FileManager.default.createDirectory(atPath: Paths.parent(original), withIntermediateDirectories: true)
                let dst = Paths.exists(original) ? uniquePath(original) : original
                try relocate(src, dst, progress)
                result.undo.append(.moved(from: src, to: dst))
                result.produced.append(dst)
            } catch let e as FileError where e.code == ECANCELED { result.cancelled = true; break }
            catch { result.errors.append(error.localizedDescription); result.failed.append(src) }
        }
        return result
    }

    /// The only permanent deletion there is. Refuses anything that isn't inside a Trash, unless it's on a
    /// server, which has none.
    public static func deleteForGood(_ paths: [String], onServer: Bool = false, progress: OperationProgress = OperationProgress()) -> OperationResult {
        var result = OperationResult()
        for p in paths {
            if !progress.checkpoint() { result.cancelled = true; break }
            progress.setCurrent(name: Paths.name(p))
            do {
                let root = Trash.root(of: p)
                // The folder holding it must really be there, not reached through a link.
                let inTrash = root.map { r in p != r && (Paths.real(Paths.parent(p)) + "/").hasPrefix(Paths.real(r) + "/") } ?? false
                guard Paths.normalize(p) == p, inTrash || onServer && isRemote(p) else { throw Message("“\(Paths.name(p))” isn’t in the Trash, so it was left alone") }
                guard Paths.exists(p) else { throw FileError(ENOENT, p) }
                try FileManager.default.removeItem(atPath: p)
                result.produced.append(p)
            } catch { result.errors.append(error.localizedDescription); result.failed.append(p) }
        }
        return result
    }
    static func isRemote(_ p: String) -> Bool {
        var fs = statfs()
        return statfs(Paths.parent(p), &fs) == 0 && fs.f_flags & UInt32(MNT_LOCAL) == 0
    }

    /// Creates a file, never replacing one. "a/b/c.txt" makes the folders too.
    public static func makeFile(_ name: String, contents: Data = Data(), in dir: String) throws -> OperationResult {
        let parts = name.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let last = parts.last, !name.hasSuffix("/") else { throw Message("Type a name for the file") }
        try validate(last)
        var result = OperationResult(), folder = dir
        if parts.count > 1 {
            folder = parts.dropLast().reduce(dir) { Paths.join($0, $1) }
            if !Paths.isDirectory(folder) { result = try makeFolder(parts.dropLast().joined(separator: "/"), in: dir) }
        }
        let path = Paths.join(folder, last)
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
        guard fd >= 0 else { throw FileError(errno, path) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do { try handle.write(contentsOf: contents); try handle.close() } catch { unlink(path); throw error }
        if result.undo.isEmpty { result.undo = [.created(path)] }
        // What to select: the file, or the first new folder on the way to it.
        result.produced = [parts.count == 1 ? path : Paths.join(dir, parts[0])]
        return result
    }
}
