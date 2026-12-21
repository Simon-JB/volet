import CArchive
import Foundation

/// The contents of a zip, tar, 7z or rar file, shown as folders without unpacking it.
/// A place inside one is written as an ordinary path that goes through the archive:
/// "/Users/me/photos.zip/2026/beach.jpg".
public final class Archive: @unchecked Sendable {
    public let file: String
    /// Contents of each folder inside; "" is the top.
    private var folders: [String: [FileItem]] = [:]
    private var totals: [String: (bytes: Int64, files: Int)] = [:]
    public private(set) var isEncrypted = false

    private static let extensions: Set<String> = ["zip", "jar", "cbz", "tar", "tgz", "tbz", "tbz2", "txz", "7z", "rar", "cbr"]
    private static let compressions: Set<String> = ["gz", "bz2", "xz", "zst", "lzma"]

    public static func isArchive(_ name: String) -> Bool {
        guard name.utf8.contains(UInt8(ascii: ".")) else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        if extensions.contains(ext) { return true }
        return compressions.contains(ext) && ((name as NSString).deletingPathExtension as NSString).pathExtension.lowercased() == "tar"
    }
    /// "photos.tar.gz" → "photos"
    public static func stem(_ name: String) -> String {
        let s = (name as NSString).deletingPathExtension
        let t = s.lowercased().hasSuffix(".tar") ? String(s.dropLast(4)) : s
        return t.isEmpty ? name : t
    }

    /// Splits a path that goes into an archive. Nil for ordinary paths.
    public static func locate(_ path: String) -> (file: String, inner: String)? {
        guard path.utf8.contains(UInt8(ascii: ".")) else { return nil }
        var so = ""
        let parts = path.split(separator: "/")
        for (i, p) in parts.enumerated() {
            so += "/" + p
            guard isArchive(String(p)) else { continue }
            var st = stat()
            guard stat(so, &st) == 0 else { return nil }
            if (st.st_mode & S_IFMT) == S_IFREG { return (so, parts[(i + 1)...].joined(separator: "/")) }
        }
        return nil
    }

    // MARK: Reading the list

    private final class Slot { let lock = NSLock(); var stamp = "", archive: Archive?; var used = Date() }
    private static let cacheLock = NSLock()
    private static var cache: [String: Slot] = [:]

    /// The last few archives stay in memory, so moving around inside one doesn't read it again.
    public static func open(_ file: String) throws -> Archive {
        var st = stat()
        guard stat(file, &st) == 0 else { throw FileError(errno, file) }
        let stamp = "\(st.st_size)|\(st.st_mtimespec.tv_sec)|\(st.st_mtimespec.tv_nsec)|\(st.st_ino)"
        let slot = cacheLock.withLock { () -> Slot in
            let s = cache[file] ?? Slot()
            s.used = Date()
            cache[file] = s
            if cache.count > 4, let oldest = cache.filter({ $0.key != file }).min(by: { $0.value.used < $1.value.used }) { cache[oldest.key] = nil }
            return s
        }
        return try slot.lock.withLock {
            if let a = slot.archive, slot.stamp == stamp { return a }
            let a = try Archive(file)
            slot.archive = a
            slot.stamp = stamp
            return a
        }
    }

    /// Lets go of archives nobody has looked into for a while.
    public static func forget(olderThan seconds: TimeInterval) {
        cacheLock.withLock { cache = cache.filter { -$0.value.used.timeIntervalSinceNow < seconds } }
    }

    private init(_ file: String) throws {
        self.file = file
        var found: [String: [String: FileItem]] = ["": [:]]
        func addFolder(_ path: String, _ modified: TimeInterval) {
            guard !path.isEmpty, found[path] == nil else { return }
            found[path] = [:]
            let parent = Self.parent(path), name = Paths.name(path)
            addFolder(parent, modified)
            found[parent]![name] = Self.item(name, isDirectory: true, isLink: false, size: 0, modified: modified)
        }
        try Self.each(file) { e, _ in
            isEncrypted = isEncrypted || e.isEncrypted
            if e.isFolder {
                if found[e.path] == nil { addFolder(e.path, e.modified) }
                return true
            }
            let parent = Self.parent(e.path), name = Paths.name(e.path)
            addFolder(parent, e.modified)
            let replaced = found[parent]!.updateValue(Self.item(name, isDirectory: false, isLink: e.symlink != nil, size: e.size, modified: e.modified), forKey: name)
            var up = parent
            while true {
                let t = totals[up] ?? (0, 0)
                totals[up] = (t.bytes + e.size - (replaced?.size ?? 0), t.files + (replaced == nil ? 1 : 0))
                if up.isEmpty { break }
                up = Self.parent(up)
            }
            return true
        }
        folders = found.reduce(into: [:]) { out, f in
            out[f.key] = f.value.values.map { i in
                guard i.isDirectory else { return i }
                var i = i
                i.setMeasured(totals[f.key.isEmpty ? i.name : f.key + "/" + i.name]?.bytes ?? 0)
                return i
            }
        }
    }

    private static func item(_ name: String, isDirectory: Bool, isLink: Bool, size: Int64, modified: TimeInterval) -> FileItem {
        FileItem(name: name, key: TextKey.fold(name), isDirectory: isDirectory, isPackage: isDirectory && PackageTypes.isPackage(name: name), isSymlink: isLink,
                 isHidden: name.hasPrefix("."), isDataless: false, size: size, modified: modified)
    }
    private static func parent(_ p: String) -> String { p.lastIndex(of: "/").map { String(p[..<$0]) } ?? "" }

    public func items(_ inner: String) throws -> [FileItem] {
        guard let f = folders[inner] else { throw FileError(ENOENT, Paths.join(file, inner)) }
        return f
    }
    public func item(_ inner: String) -> FileItem? { folders[Self.parent(inner)]?.first { $0.name == Paths.name(inner) } }
    /// Size once unpacked. An empty list means everything.
    public func total(_ inner: [String]) -> (bytes: Int64, files: Int) {
        (inner.isEmpty ? [""] : inner).reduce((0, 0)) { sum, p in
            if let t = totals[p] { return (sum.0 + t.bytes, sum.1 + t.files) }
            guard let i = item(p), !i.isDirectory else { return sum }
            return (sum.0 + i.size, sum.1 + 1)
        }
    }
    /// Zips can be read from any point; the others have to be read from the start.
    public var isSeekable: Bool { ["zip", "jar", "cbz", "7z"].contains((file as NSString).pathExtension.lowercased()) }

    // MARK: Walking entries

    struct Entry {
        let path: String, isFolder: Bool, size: Int64, modified: TimeInterval, mode: mode_t, symlink: String?, hardlink: String?, isEncrypted: Bool
    }

    /// Visits entries in file order until `visit` returns false. Names that would escape the
    /// archive, and the Mac's own "__MACOSX" bookkeeping, are left out.
    static func each(_ file: String, _ visit: (Entry, OpaquePointer) throws -> Bool) throws {
        guard let a = archive_read_new() else { throw FileError(ENOMEM, file) }
        defer { archive_read_free(a) }
        archive_read_support_filter_all(a)
        archive_read_support_format_all(a)
        func failure() -> Error {
            let why = archive_error_string(a).map { String(cString: $0) } ?? "unknown problem"
            return FileOperations.Message(why.localizedCaseInsensitiveContains("encrypt") || why.localizedCaseInsensitiveContains("passphrase")
                ? "“\(Paths.name(file))” is password-protected" : "“\(Paths.name(file))” can’t be read as an archive (\(why))")
        }
        guard archive_read_open_filename(a, file, 1 << 18) == FF_ARCHIVE_OK else { throw failure() }
        while true {
            var e: OpaquePointer?
            let r = archive_read_next_header(a, &e)
            if r == FF_ARCHIVE_EOF { return }
            guard r >= FF_ARCHIVE_WARN, let e else { throw failure() }
            guard let raw = text(archive_entry_pathname_utf8(e), archive_entry_pathname(e)), let path = clean(raw) else { continue }
            let type = archive_entry_filetype(e)
            let entry = Entry(path: path, isFolder: type == S_IFDIR || raw.hasSuffix("/"), size: max(0, archive_entry_size(e)), modified: TimeInterval(archive_entry_mtime(e)),
                              mode: archive_entry_perm(e), symlink: type == S_IFLNK ? text(archive_entry_symlink_utf8(e), archive_entry_symlink(e)) ?? "" : nil,
                              hardlink: text(archive_entry_hardlink_utf8(e), archive_entry_hardlink(e)).flatMap(clean), isEncrypted: archive_entry_is_encrypted(e) != 0)
            if try !visit(entry, a) { return }
        }
    }

    /// Old zips made on Windows carry names in an unlabelled DOS encoding.
    private static func text(_ utf8: UnsafePointer<CChar>?, _ raw: UnsafePointer<CChar>?) -> String? {
        if let raw, let s = String(validatingUTF8: raw) { return s }
        if let utf8 { return String(cString: utf8) }
        guard let raw else { return nil }
        let dos = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatin1.rawValue)))
        return String(data: Data(bytes: raw, count: strlen(raw)), encoding: dos) ?? String(cString: raw)
    }

    static func clean(_ raw: String) -> String? {
        let s = raw.contains("/") ? raw : raw.replacingOccurrences(of: "\\", with: "/")
        let parts = s.split(separator: "/").filter { $0 != "." }
        guard let last = parts.last, !parts.contains(".."), parts[0] != "__MACOSX", !last.hasPrefix("._") else { return nil }
        return parts.joined(separator: "/")
    }
}

extension FileOperations {
    /// Unpacks items of an archive, or all of it when `items` is empty: then into a folder named
    /// after the archive, unless it holds a single item. Only complete items appear in `dir`.
    public static func extract(_ file: String, items: [String], into dir: String, policy: ConflictPolicy, progress: OperationProgress = OperationProgress()) -> OperationResult {
        var result = OperationResult()
        let staging = Paths.join(dir, ".fastfinder-\(UUID().uuidString)")
        do {
            let archive = try Archive.open(file), total = archive.total(items)
            progress.setTotal(bytes: total.bytes, files: total.files)
            var fs = statfs()
            if statfs(dir, &fs) == 0 {
                let free = Int64(fs.f_bavail) * Int64(fs.f_bsize)
                if total.bytes + 50_000_000 > free, total.bytes > 1_000_000 {
                    func gb(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
                    throw Message("Not enough room: this unpacks to \(gb(total.bytes)) and \(gb(free)) is free")
                }
            }
            guard mkdir(staging, 0o755) == 0 else { throw FileError(errno, dir) }
            defer { try? FileManager.default.removeItem(atPath: staging) }
            var base = staging
            if items.isEmpty, try archive.items("").count != 1 {
                base = Paths.join(staging, Archive.stem(Paths.name(file)))
                guard mkdir(base, 0o755) == 0 else { throw FileError(errno, base) }
            }
            try unpack(file, items, into: base, progress, &result)
            if progress.isCancelled { result.cancelled = true; return result }
            let ready = try DirectoryLoader.load(staging).map { Paths.join(staging, $0.name) }.sorted()
            let placed = transfer(.move, ready, into: dir, policy: policy, progress: progress)
            result.undo = placed.undo.map { if case .moved(let from, let to) = $0, from.hasPrefix(staging) { return .created(to) } else { return $0 } }
            result.produced = placed.produced
            result.skipped = placed.skipped
            result.errors += placed.errors
            result.cancelled = placed.cancelled
        } catch { result.errors.append(error.localizedDescription) }
        return result
    }

    private static func unpack(_ file: String, _ items: [String], into base: String, _ progress: OperationProgress, _ result: inout OperationResult) throws {
        let wanted = Set(items)
        /// Where an entry goes, or nil when it wasn't asked for.
        func target(_ path: String) -> String? {
            if items.isEmpty { return path }
            var p = path
            while true {
                if wanted.contains(p) { return p == path ? Paths.name(p) : Paths.name(p) + path.dropFirst(p.count) }
                guard let cut = p.lastIndex(of: "/") else { return nil }
                p = String(p[..<cut])
            }
        }
        var made: Set<String> = [], links: [(String, String)] = [], errors: [String] = [], folderDates: [(String, TimeInterval, mode_t)] = []
        func folder(_ rel: String) throws {
            guard !rel.isEmpty, !made.contains(rel) else { return }
            try folder(rel.lastIndex(of: "/").map { String(rel[..<$0]) } ?? "")
            let p = Paths.join(base, rel)
            if mkdir(p, 0o755) != 0, errno != EEXIST { throw FileError(errno, p) }
            made.insert(rel)
        }
        // What macOS recorded about a downloaded archive also goes for what comes out of it.
        var mark = [UInt8](repeating: 0, count: 1024)
        let markSize = getxattr(file, "com.apple.quarantine", &mark, mark.count, 0, 0)
        // A request for single files can stop as soon as they have been found.
        let archive = try Archive.open(file)
        var left = items.isEmpty || items.contains { archive.item($0)?.isDirectory != false } ? Int.max : items.count

        try Archive.each(file) { e, a in
            guard progress.checkpoint() else { return false }
            guard let rel = target(e.path) else { return true }
            let dst = Paths.join(base, rel)
            progress.setCurrent(name: Paths.name(rel))
            if e.isFolder { try folder(rel); folderDates.append((dst, e.modified, e.mode)); return true }
            try folder(rel.lastIndex(of: "/").map { String(rel[..<$0]) } ?? "")
            defer { progress.fileFinished() }
            left -= 1
            // Links are made last, so nothing can be written through one.
            if let to = e.symlink { links.append((dst, to)); return left > 0 }
            if let source = e.hardlink, e.size == 0 {
                if let from = target(source), copyfile(Paths.join(base, from), dst, nil, copyfile_flags_t(COPYFILE_CLONE)) == 0 { return left > 0 }
                errors.append("“\(Paths.name(rel))” is a link to a file that wasn’t extracted")
                return left > 0
            }
            if e.isEncrypted { throw Message("“\(Paths.name(file))” is password-protected") }
            let fd = Darwin.open(dst, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { errors.append(FileError(errno, dst).localizedDescription); return left > 0 }
            defer { close(fd) }
            var written: Int64 = 0
            while true {
                var block: UnsafeRawPointer?, size = 0, offset: Int64 = 0
                let r = archive_read_data_block(a, &block, &size, &offset)
                if r == FF_ARCHIVE_EOF { break }
                guard r >= FF_ARCHIVE_WARN else {
                    let why = archive_error_string(a).map { String(cString: $0) } ?? "damaged"
                    unlink(dst)
                    if r <= FF_ARCHIVE_FATAL { throw Message("“\(Paths.name(rel))” couldn’t be extracted (\(why))") }
                    errors.append("“\(Paths.name(rel))” couldn’t be extracted (\(why))")
                    return left > 0
                }
                var done = 0
                while done < size {
                    let n = pwrite(fd, block! + done, size - done, offset + Int64(done))
                    if n < 0 { if errno == EINTR { continue }; throw FileError(errno, dst) }
                    done += n
                }
                written = max(written, offset + Int64(size))
                progress.setCurrent(bytes: written)
                if !progress.checkpoint() { return false }
            }
            ftruncate(fd, max(written, e.size))
            if markSize > 0 { fsetxattr(fd, "com.apple.quarantine", mark, markSize, 0, 0) }
            fchmod(fd, e.mode & 0o777 == 0 ? 0o644 : (e.mode & 0o755) | 0o600)
            if e.modified > 0 { var t = [timeval(tv_sec: Int(e.modified), tv_usec: 0), timeval(tv_sec: Int(e.modified), tv_usec: 0)]; futimes(fd, &t) }
            return left > 0
        }
        if progress.isCancelled { return }
        for (path, to) in links {
            // Only links that stay among the extracted files.
            var depth = path.dropFirst(base.count).split(separator: "/").count - 1
            let safe = !to.isEmpty && !to.hasPrefix("/") && to.split(separator: "/").allSatisfy { depth += $0 == ".." ? -1 : $0 == "." ? 0 : 1; return depth >= 0 }
            if !safe || symlink(to, path) != 0 { errors.append("The link “\(Paths.name(path))” was left out: it points outside the archive") }
        }
        for (path, date, mode) in folderDates.reversed() {
            if mode & 0o777 != 0 { chmod(path, (mode & 0o755) | 0o700) }
            if date > 0 { var t = [timeval(tv_sec: Int(date), tv_usec: 0), timeval(tv_sec: Int(date), tv_usec: 0)]; utimes(path, &t) }
        }
        result.errors += errors
    }

    /// Files that are already compressed are stored as they are: trying again only costs time.
    private static let packed: Set<String> = ["jpg", "jpeg", "png", "heic", "gif", "webp", "mp4", "mov", "m4v", "mkv", "webm", "mp3", "m4a", "aac", "flac", "zip", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "pkg", "docx", "xlsx", "pptx", "jar", "epub"]

    /// Makes "name.zip" in `dir`, or "Archive.zip" for several items. Never replaces a file.
    public static func compress(_ sources: [String], into dir: String, progress: OperationProgress = OperationProgress()) -> OperationResult {
        var result = OperationResult()
        let staging = Paths.join(dir, ".fastfinder-\(UUID().uuidString)")
        progress.measure(sources)
        do {
            guard let a = archive_write_new() else { throw FileError(ENOMEM, dir) }
            defer { archive_write_free(a) }
            archive_write_set_format_zip(a)
            archive_write_set_options(a, "hdrcharset=UTF-8")
            func check(_ r: Int32) throws { if r < FF_ARCHIVE_WARN { throw Message("The archive couldn’t be written (\(archive_error_string(a).map { String(cString: $0) } ?? "unknown problem"))") } }
            try check(archive_write_open_filename(a, staging))
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: 1 << 20, alignment: 16)
            defer { buffer.deallocate() }

            func add(_ path: String, _ name: String) throws {
                guard progress.checkpoint() else { throw FileError(ECANCELED, path) }
                var st = stat()
                guard lstat(path, &st) == 0 else { result.errors.append(FileError(errno, path).localizedDescription); return }
                let type = st.st_mode & S_IFMT
                guard [S_IFREG, S_IFDIR, S_IFLNK].contains(type) else { return }
                progress.setCurrent(name: Paths.name(path))
                guard let e = archive_entry_new() else { throw FileError(ENOMEM, path) }
                defer { archive_entry_free(e) }
                // Composed accents, which other systems expect.
                archive_entry_set_pathname_utf8(e, name.precomposedStringWithCanonicalMapping + (type == S_IFDIR ? "/" : ""))
                archive_entry_set_filetype(e, UInt32(type))
                archive_entry_set_perm(e, st.st_mode & 0o777)
                archive_entry_set_mtime(e, st.st_mtimespec.tv_sec, 0)
                if type == S_IFDIR {
                    archive_entry_set_size(e, 0)
                    try check(archive_write_header(a, e))
                    let items: [FileItem]
                    do { items = try DirectoryLoader.load(path) } catch { result.errors.append(error.localizedDescription); return }
                    for i in items.sorted(by: { TextKey.naturalCompare($0.key, $1.key) < 0 }) where i.name != ".DS_Store" { try add(Paths.join(path, i.name), name + "/" + i.name) }
                    return
                }
                defer { progress.fileFinished() }
                if type == S_IFLNK {
                    archive_entry_set_size(e, 0)
                    archive_entry_set_symlink_utf8(e, (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) ?? "")
                    try check(archive_write_header(a, e))
                    return
                }
                let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC)
                guard fd >= 0 else { result.errors.append(FileError(errno, path).localizedDescription); return }
                defer { close(fd) }
                archive_entry_set_size(e, st.st_size)
                _ = packed.contains((path as NSString).pathExtension.lowercased()) ? archive_write_zip_set_compression_store(a) : archive_write_zip_set_compression_deflate(a)
                try check(archive_write_header(a, e))
                var done: Int64 = 0
                while done < st.st_size {
                    let n = read(fd, buffer, 1 << 20)
                    if n < 0 { if errno == EINTR { continue }; throw FileError(errno, path) }
                    if n == 0 { throw Message("“\(Paths.name(path))” changed while it was being compressed") }
                    guard archive_write_data(a, buffer, n) >= 0 else { try check(Int32(FF_ARCHIVE_FATAL)); return }
                    done += Int64(n)
                    progress.setCurrent(bytes: done)
                    guard progress.checkpoint() else { throw FileError(ECANCELED, path) }
                }
                try check(archive_write_finish_entry(a))
            }
            for s in sources { try add(s, Paths.name(s)) }
            try check(archive_write_close(a))
            let name = sources.count == 1 ? Paths.name(sources[0]) : "Archive"
            var n = 1, placed: String?
            while placed == nil {
                let p = Paths.join(dir, n == 1 ? name + ".zip" : "\(name) \(n).zip")
                do { try renameExclusive(staging, p); placed = p } catch let e as FileError where e.code == EEXIST { n += 1 }
            }
            chmod(placed!, 0o644)
            result.produced = [placed!]
            result.undo = [.created(placed!)]
        } catch {
            // Only ever the unfinished archive made above.
            unlink(staging)
            if progress.isCancelled { result.cancelled = true; result.errors = [] } else { result.errors.append(error.localizedDescription) }
        }
        return result
    }
}

public enum FolderSize {
    /// Adds up a folder using several threads. Nil when cancelled.
    public static func measure(_ path: String, into index: SizeIndex? = nil, isCancelled: @escaping () -> Bool = { false }) -> (bytes: Int64, unreadable: Int)? {
        let walk = FolderWalk(Paths.real(path))
        index?.begin(walk)
        guard walk.run(stop: isCancelled) else { index?.forget(walk); return nil }
        index?.record(walk)
        return (walk.total, walk.unreadable)
    }

    /// Measures folders one after the other, reporting each as it is known.
    public static func measure(_ paths: [String], into index: SizeIndex? = nil, progress: OperationProgress, found: @escaping (String, Int64) -> Void) -> (result: OperationResult, unreadable: Int) {
        var result = OperationResult(), unreadable = 0
        progress.setTotal(bytes: 0, files: paths.count)
        for p in paths {
            guard progress.checkpoint() else { result.cancelled = true; break }
            progress.setCurrent(name: Paths.name(p))
            guard let r = measure(p, into: index, isCancelled: { progress.isCancelled }) else { result.cancelled = true; break }
            unreadable += r.unreadable
            found(p, r.bytes)
            progress.fileFinished()
        }
        return (result, unreadable)
    }
}
