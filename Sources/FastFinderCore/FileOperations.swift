import Foundation

public enum TransferKind: Sendable { case copy, move }
public enum ConflictPolicy: Sendable { case keepBoth, replace, skip }

/// What was physically done, so it can be reversed.
public enum UndoStep: Sendable, Equatable {
    case moved(from: String, to: String)
    case created(String)
    case trashed(original: String, inTrash: String)
    /// A picture turned clockwise.
    case turned(String, quarters: Int)
}

public struct OperationResult: Sendable {
    public var undo: [UndoStep] = []
    /// Final paths of everything that arrived at its destination.
    public var produced: [String] = []
    public var skipped = 0
    public var errors: [String] = []
    /// Sources that did not make it, for trying again.
    public var failed: [String] = []
    /// Steps an interrupted undo did not get to.
    public var remaining: [UndoStep] = []
    public var cancelled = false
    public init() {}
}

/// Live state of one operation, shared between the thread doing it and the interface.
public final class OperationProgress: @unchecked Sendable {
    public struct Snapshot: Sendable {
        public var bytes: Int64 = 0, totalBytes: Int64 = 0
        public var files = 0, totalFiles = 0
        public var current = ""
        /// False when files are cloned, in which case bytes never tick and files are the measure.
        public var copiesData = false
        public var measured = false

        /// 0...1, or nil until the total is known. Each file also counts for a little, so
        /// thousands of tiny files advance smoothly.
        public var fraction: Double? {
            guard measured, totalFiles > 0 else { return nil }
            if !copiesData { return min(1, Double(files) / Double(totalFiles)) }
            let perFile = 65536.0
            return min(1, (Double(bytes) + perFile * Double(files)) / (Double(totalBytes) + perFile * Double(totalFiles)))
        }
    }

    private let condition = NSCondition()
    private var state = Snapshot()
    private var finishedBytes: Int64 = 0
    private var cancelled = false, paused = false
    public init() {}

    private func locked<T>(_ body: () -> T) -> T { condition.lock(); defer { condition.unlock() }; return body() }
    public var snapshot: Snapshot { locked { state } }
    public var fraction: Double? { snapshot.fraction }
    public var isCancelled: Bool { locked { cancelled } }
    public var isPaused: Bool { locked { paused } }
    public func cancel() { locked { cancelled = true; condition.broadcast() } }
    public func setPaused(_ on: Bool) { locked { paused = on; condition.broadcast() } }

    /// Holds the calling thread while paused. False means stop.
    func checkpoint() -> Bool {
        condition.lock(); defer { condition.unlock() }
        while paused && !cancelled { condition.wait() }
        return !cancelled
    }
    func setCurrent(name: String) { locked { state.current = name } }
    func setCurrent(bytes: Int64) { locked { state.copiesData = true; state.bytes = finishedBytes + bytes } }
    func setTotal(bytes: Int64, files: Int) { locked { state.totalBytes = bytes; state.totalFiles = files; state.measured = true } }
    func fileFinished() { locked { finishedBytes = state.bytes; state.files += 1 } }

    /// Counts what is to be copied on a side thread, so copying starts without waiting for it.
    func measure(_ paths: [String]) {
        DispatchQueue.global(qos: .utility).async { [self] in
            var bytes: Int64 = 0, files = 0
            func walk(_ path: String) {
                if isCancelled { return }
                var st = stat()
                guard lstat(path, &st) == 0 else { return }
                guard (st.st_mode & S_IFMT) == S_IFDIR else { bytes += Int64(st.st_size); files += 1; return }
                for item in (try? DirectoryLoader.load(path)) ?? [] {
                    if item.isDirectory && !item.isSymlink { walk(Paths.join(path, item.name)) } else { bytes += item.size; files += 1 }
                }
            }
            paths.forEach(walk)
            locked { state.totalBytes = bytes; state.totalFiles = files; state.measured = true }
        }
    }
}

/// File operations that never overwrite and never delete permanently: replaced items go
/// to the Trash, and copies are staged under a temporary name until complete.
public enum FileOperations {

    // MARK: Transfers

    public static func conflicts(_ sources: [String], into dir: String) -> [String] {
        sources.filter { src in
            let dst = Paths.join(dir, Paths.name(src))
            return Paths.exists(dst) && !sameItem(src, dst)
        }
    }

    public static func transfer(_ kind: TransferKind, _ sources: [String], into dir: String,
                                policy: ConflictPolicy, deletesOnServers: Bool = false, measured: Bool = false, progress: OperationProgress = OperationProgress()) -> OperationResult {
        var result = OperationResult()
        let realDir = Paths.real(dir)
        // A same-disk move is a rename: there is nothing to measure.
        if !measured, kind == .copy || crossesDisks(sources, dir) { progress.measure(sources) }
        for src in sources {
            if !progress.checkpoint() { result.cancelled = true; break }
            progress.setCurrent(name: Paths.name(src))
            do {
                try transferOne(kind, src, into: dir, realDir: realDir, policy: policy, deletesOnServers: deletesOnServers, progress: progress, result: &result)
            } catch let e as FileError where e.code == ECANCELED {
                result.cancelled = true
                break
            } catch {
                result.errors.append(error.localizedDescription)
                result.failed.append(src)
            }
        }
        return result
    }

    /// Whether same-disk copies there are instant clones.
    public static func clones(_ dir: String) -> Bool {
        (try? URL(fileURLWithPath: dir).resourceValues(forKeys: [.volumeSupportsFileCloningKey]).volumeSupportsFileCloning) ?? false
    }

    public static func crossesDisks(_ sources: [String], _ dir: String) -> Bool {
        let target = device(dir)
        return sources.contains { device($0) != target }
    }

    /// Moves a finished copy into place. If another operation took the name meanwhile and both
    /// are to be kept, picks the next free one.
    static func place(_ staging: String, _ dst: String, keepBoth: Bool) throws -> String {
        var target = dst
        for _ in 0..<50 {
            do { try renameExclusive(staging, target); return target }
            catch let e as FileError where e.code == EEXIST && keepBoth { target = uniquePath(dst) }
        }
        throw FileError(EEXIST, dst)
    }

    private static func transferOne(_ kind: TransferKind, _ src: String, into dir: String, realDir: String,
                                    policy: ConflictPolicy, deletesOnServers: Bool, progress: OperationProgress, result: inout OperationResult) throws {
        guard Paths.exists(src) else { throw FileError(ENOENT, src) }
        let name = Paths.name(src)
        var dst = Paths.join(dir, name)
        let isLink = isSymlink(src)

        if !isLink, Paths.isDirectory(src) {
            let realSrc = Paths.real(src)
            if realDir == realSrc || realDir.hasPrefix(realSrc + "/") {
                throw Message("“\(name)” can’t go inside itself")
            }
        }

        var replaced: String?
        if Paths.exists(dst) {
            if sameItem(src, dst) {
                // Same folder: a move changes nothing, a copy is a duplicate.
                if kind == .move { result.skipped += 1; return }
                dst = uniquePath(dst)
            } else {
                switch policy {
                case .skip: result.skipped += 1; return
                case .keepBoth: dst = uniquePath(dst)
                case .replace:
                    if Paths.real(Paths.parent(src)).appending("/").hasPrefix(Paths.real(dst) + "/") {
                        throw Message("“\(name)” can’t replace the folder that contains it")
                    }
                    replaced = dst
                }
            }
        }

        // Cheap path: a move on the same disk is a rename.
        if kind == .move && device(src) == device(dir) {
            if let replaced { try clear(replaced, deletesOnServers, &result) }
            dst = try place(src, dst, keepBoth: policy == .keepBoth)
            result.undo.append(.moved(from: src, to: dst))
            result.produced.append(dst)
            return
        }

        let staging = Paths.join(dir, ".fastfinder-\(UUID().uuidString)")
        do {
            try copyTree(src, staging, progress)
            if let replaced { try clear(replaced, deletesOnServers, &result) }
            dst = try place(staging, dst, keepBoth: policy == .keepBoth || replaced == nil && sameItem(src, Paths.join(dir, name)))
        } catch {
            // Only ever removes the partial copy made above.
            try? FileManager.default.removeItem(atPath: staging)
            throw error
        }
        result.produced.append(dst)
        if kind == .copy {
            result.undo.append(.created(dst))
            return
        }
        do {
            try FileManager.default.removeItem(atPath: src)
            result.undo.append(.moved(from: src, to: dst))
        } catch {
            result.undo.append(.created(dst))
            result.errors.append("“\(name)” was copied, but the original could not be removed")
        }
    }

    // MARK: Single-item operations

    /// Makes room for what replaces it. Servers mostly have no Trash; there it is deleted, but only if that was agreed to.
    private static func clear(_ path: String, _ deletes: Bool, _ result: inout OperationResult) throws {
        do { result.undo.append(try trashOne(path)) }
        catch { guard deletes, isRemote(path) else { throw error }; try FileManager.default.removeItem(atPath: path) }
    }

    public static func trash(_ paths: [String], deletesOnServers: Bool = false, progress: OperationProgress = OperationProgress()) -> OperationResult {
        var result = OperationResult()
        for p in paths {
            if !progress.checkpoint() { result.cancelled = true; break }
            progress.setCurrent(name: Paths.name(p))
            do { try clear(p, deletesOnServers, &result); result.produced.append(p) }
            catch { result.errors.append(error.localizedDescription); result.failed.append(p) }
        }
        return result
    }

    public static func rename(_ path: String, to newName: String) throws -> OperationResult {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        try validate(name)
        let dst = Paths.join(Paths.parent(path), name)
        var result = OperationResult()
        if name == Paths.name(path) { result.produced = [path]; return result }
        if Paths.exists(dst) && sameItem(path, dst) {
            // Changing only letter case on a case-insensitive disk.
            if Darwin.rename(path, dst) != 0 { throw FileError(errno, dst) }
        } else {
            try renameExclusive(path, dst)
        }
        result.undo = [.moved(from: path, to: dst)]
        result.produced = [dst]
        return result
    }

    /// Creates a folder; "a/b/c" creates the whole chain.
    public static func makeFolder(_ name: String, in dir: String) throws -> OperationResult {
        let parts = name.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.isEmpty { throw Message("Type a name for the folder") }
        var result = OperationResult()
        var path = dir
        for (i, part) in parts.enumerated() {
            try validate(part)
            path = Paths.join(path, part)
            if mkdir(path, 0o777) != 0 {
                if errno == EEXIST && i < parts.count - 1 && Paths.isDirectory(path) { continue }
                throw FileError(errno, path)
            }
            if result.undo.isEmpty { result.undo.append(.created(path)) }
        }
        result.produced = [Paths.join(dir, parts[0])]
        return result
    }

    /// Makes a folder for the work that fills it. One undo takes back both, and nothing is left if the work came to nothing.
    public static func making(_ dir: String, _ work: () -> OperationResult) -> OperationResult {
        guard !Paths.exists(dir) else { return work() }
        let base = Paths.nearestExisting(dir), made: OperationResult
        do { made = try makeFolder(String(dir.dropFirst(base.count)), in: base) }
        catch { var r = OperationResult(); r.errors = [error.localizedDescription]; return r }
        var result = work()
        if result.undo.isEmpty {
            // Only ever removes folders that are empty.
            var d = dir
            while d.count > base.count, rmdir(d) == 0 { d = Paths.parent(d) }
            if d.count <= base.count { return result }
        }
        result.undo = made.undo + result.undo
        return result
    }

    /// Moves files to places given relative to `root`, making folders as needed. Never replaces: a taken name
    /// gets a number. Files that swap names go around each other, whatever the order they come in.
    public static func reorganize(_ moves: [(source: String, target: String)], folders: [String] = [], in root: String, progress: OperationProgress = OperationProgress()) -> OperationResult {
        var result = OperationResult()
        func folder(_ parts: [String]) throws -> String {
            var dir = root
            for p in parts {
                guard p != "..", p != "." else { throw Message("“\(parts.joined(separator: "/"))” isn’t a valid place") }
                dir = Paths.join(dir, p)
                if !Paths.exists(dir) {
                    guard mkdir(dir, 0o755) == 0 else { throw FileError(errno, dir) }
                    result.undo.append(.created(dir))
                } else if !Paths.isDirectory(dir) { throw Message("“\(p)” is a file, not a folder") }
            }
            return dir
        }
        for f in folders { do { result.produced.append(try folder(f.split(separator: "/").map(String.init))) } catch { result.errors.append(error.localizedDescription) } }
        func key(_ p: String) -> [UInt8] { TextKey.fold(p.precomposedStringWithCanonicalMapping) }
        // `at` is where the file is now, `source` where the user knows it.
        var todo = moves.map { (at: $0.source, source: $0.source, target: $0.target) }
        var waiting = Dictionary(todo.map { (key($0.at), 1) }, uniquingKeysWith: +), stuck = 0
        while !todo.isEmpty {
            if !progress.checkpoint() { result.cancelled = true; break }
            let (at, source, target) = todo.removeFirst()
            let own = key(at), wanted = key(Paths.join(root, target))
            if wanted != own, waiting[wanted] != nil {
                if stuck <= todo.count { stuck += 1; todo.append((at, source, target)); continue }
                // Only circles are left: this one steps aside.
                do {
                    let aside = try place(at, uniquePath(at), keepBoth: true)
                    result.undo.append(.moved(from: at, to: aside))
                    todo.append((aside, source, target))
                    waiting[own] = nil; waiting[key(aside)] = 1
                    stuck = 0
                    continue
                } catch { result.errors.append(error.localizedDescription); result.failed.append(source); waiting[own] = nil; continue }
            }
            stuck = 0
            waiting[own] = nil
            progress.setCurrent(name: Paths.name(source))
            do {
                guard Paths.exists(at) else { throw FileError(ENOENT, source) }
                let parts = target.split(separator: "/").map(String.init)
                guard let last = parts.last, last != "..", last != "." else { throw Message("“\(target)” isn’t a valid place") }
                var dst = Paths.join(try folder(Array(parts.dropLast())), last)
                if dst == at { continue }
                if sameItem(at, dst) { guard Darwin.rename(at, dst) == 0 else { throw FileError(errno, at) } } else { dst = try place(at, Paths.exists(dst) ? uniquePath(dst) : dst, keepBoth: true) }
                result.undo.append(.moved(from: at, to: dst))
                result.produced.append(dst)
            } catch { result.errors.append(error.localizedDescription); result.failed.append(source) }
        }
        return result
    }

    /// Reverses the steps. The result's own `undo` steps redo them.
    public static func undo(_ steps: [UndoStep], progress: OperationProgress = OperationProgress()) -> OperationResult {
        var result = OperationResult()
        for (i, step) in steps.enumerated().reversed() {
            if !progress.checkpoint() { result.cancelled = true; result.remaining = Array(steps[...i]); break }
            do {
                switch step {
                case .turned(let p, let q):
                    try ImageRotation.turn(p, quarters: -q)
                    result.undo.append(.turned(p, quarters: -q))
                    result.produced.append(p)
                case .created(let p):
                    result.undo.append(try trashOne(p))
                case .trashed(let original, let inTrash):
                    try relocate(inTrash, original, progress)
                    result.undo.append(.moved(from: inTrash, to: original))
                    result.produced.append(original)
                case .moved(let from, let to):
                    try relocate(to, from, progress)
                    result.undo.append(.moved(from: to, to: from))
                    result.produced.append(from)
                }
            } catch let e as FileError where e.code == ECANCELED {
                result.cancelled = true
                result.remaining = Array(steps[...i])
                break
            } catch { result.errors.append(error.localizedDescription) }
        }
        return result
    }

    // MARK: Primitives

    static func relocate(_ src: String, _ dst: String, _ progress: OperationProgress) throws {
        if Paths.exists(dst) && sameItem(src, dst) {
            if Darwin.rename(src, dst) != 0 { throw FileError(errno, dst) }
            return
        }
        do { try renameExclusive(src, dst) }
        catch let e as FileError where e.code == EXDEV {
            let staging = Paths.join(Paths.parent(dst), ".fastfinder-\(UUID().uuidString)")
            do {
                try copyTree(src, staging, progress)
                try renameExclusive(staging, dst)
            } catch {
                try? FileManager.default.removeItem(atPath: staging)
                throw error
            }
            try FileManager.default.removeItem(atPath: src)
        }
    }

    static func validate(_ name: String) throws {
        if name.isEmpty || name == "." || name == ".." { throw Message("Type a name") }
        if name.contains("/") || name.contains("\0") { throw Message("Names can’t contain “/”") }
        if name.utf8.count > 255 * 3 { throw Message("That name is too long") }
    }

    private static func trashOne(_ path: String) throws -> UndoStep {
        if let bin = Trash.replacement {
            guard Paths.exists(path) else { throw FileError(ENOENT, path) }
            // As with the real one, servers have none.
            if isRemote(path) { throw FileError(ENOTSUP, path) }
            mkdir(bin, 0o700)
            let dst = Paths.exists(Paths.join(bin, Paths.name(path))) ? uniquePath(Paths.join(bin, Paths.name(path))) : Paths.join(bin, Paths.name(path))
            try relocate(path, dst, OperationProgress())
            return .trashed(original: path, inTrash: dst)
        }
        var out: NSURL?
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &out)
        guard let landed = out?.path else { return .created(path) }
        return .trashed(original: path, inTrash: landed)
    }

    /// Atomic rename that fails instead of overwriting.
    static func renameExclusive(_ src: String, _ dst: String) throws {
        if renamex_np(src, dst, UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        if code == ENOTSUP || code == EINVAL {
            // Some network and FAT disks lack exclusive rename.
            if Paths.exists(dst) { throw FileError(EEXIST, dst) }
            if Darwin.rename(src, dst) == 0 { return }
            throw FileError(errno, src)
        }
        throw FileError(code, code == EEXIST ? dst : src)
    }

    /// copyfile(3) with cloning: instant on APFS, a real copy elsewhere.
    private static func copyTree(_ src: String, _ dst: String, _ progress: OperationProgress) throws {
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let callback: copyfile_callback_t = { what, stage, state, src, _, ctx in
            guard let ctx else { return Int32(COPYFILE_CONTINUE) }
            let progress = Unmanaged<OperationProgress>.fromOpaque(ctx).takeUnretainedValue()
            if !progress.checkpoint() { errno = ECANCELED; return Int32(COPYFILE_QUIT) }
            if stage == COPYFILE_ERR { return Int32(COPYFILE_QUIT) }
            if what == COPYFILE_COPY_DATA {
                var n: off_t = 0
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &n)
                progress.setCurrent(bytes: n)
            } else if what == COPYFILE_RECURSE_FILE {
                if stage == COPYFILE_FINISH { progress.fileFinished() }
                else if let src { progress.setCurrent(name: Paths.name(String(cString: src))) }
            }
            return Int32(COPYFILE_CONTINUE)
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(progress).toOpaque())
        let filesBefore = progress.snapshot.files
        let flags = copyfile_flags_t(COPYFILE_CLONE) | copyfile_flags_t(COPYFILE_RECURSIVE) | copyfile_flags_t(COPYFILE_NOFOLLOW_SRC)
        if copyfile(src, dst, state, flags) != 0 {
            let code = errno
            // Inside a folder, name the file that failed.
            let culprit = progress.snapshot.current
            throw FileError(progress.isCancelled ? ECANCELED : code, culprit.isEmpty || !Paths.isDirectory(src) ? src : culprit)
        }
        if progress.isCancelled { throw FileError(ECANCELED, src) }
        // A single file isn't reported by the recursive callbacks.
        if progress.snapshot.files == filesBefore, !Paths.isDirectory(src) || isSymlink(src) { progress.fileFinished() }
    }

    // MARK: Helpers

    struct Message: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    private static func device(_ path: String) -> dev_t {
        var st = stat()
        return lstat(path, &st) == 0 ? st.st_dev : -1
    }
    private static func isSymlink(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
    }
    /// Same directory entry, not merely the same inode: hard links are separate items.
    private static func sameItem(_ a: String, _ b: String) -> Bool {
        var x = stat(), y = stat()
        guard lstat(a, &x) == 0, lstat(b, &y) == 0, x.st_dev == y.st_dev, x.st_ino == y.st_ino else { return false }
        return Paths.real(Paths.parent(a)) == Paths.real(Paths.parent(b))
            && TextKey.fold(Paths.name(a)) == TextKey.fold(Paths.name(b))
    }

    /// "a.txt" → "a copy.txt" → "a copy 2.txt"
    static func uniquePath(_ path: String) -> String {
        let dir = Paths.parent(path), name = Paths.name(path)
        let splitExt = !Paths.isDirectory(path) || PackageTypes.isPackage(name: name)
        let ext = splitExt ? (name as NSString).pathExtension : ""
        let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var n = 1
        while true {
            let candidate = stem + (n == 1 ? " copy" : " copy \(n)") + (ext.isEmpty ? "" : "." + ext)
            let p = Paths.join(dir, candidate)
            if !Paths.exists(p) { return p }
            n += 1
        }
    }

    public static func totalSize(_ path: String) -> Int64 {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        if (st.st_mode & S_IFMT) != S_IFDIR { return Int64(st.st_size) }
        var total: Int64 = 0
        for item in (try? DirectoryLoader.load(path)) ?? [] {
            total += item.isDirectory && !item.isSymlink ? totalSize(Paths.join(path, item.name)) : item.size
        }
        return total
    }
}
