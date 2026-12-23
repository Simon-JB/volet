import Foundation

public struct FileError: LocalizedError, Sendable {
    public let code: Int32
    public let path: String
    public init(_ code: Int32, _ path: String) { self.code = code; self.path = path }
    public var isPermission: Bool { code == EPERM || code == EACCES }
    public var errorDescription: String? {
        switch code {
        case EEXIST, ENOTEMPTY: return "Something named “\(Paths.name(path))” already exists there"
        case EPERM, EACCES: return "No permission for “\(Paths.name(path))”"
        case ENOENT: return "“\(Paths.name(path))” no longer exists"
        case ENOSPC: return "The disk is full"
        case EROFS: return "The disk is read-only"
        default: return "\(Paths.name(path)): \(String(cString: strerror(code)))"
        }
    }
}

public enum DirectoryLoader {
    private static let returnedAttrs: UInt32 = 0x8000_0000
    private static let cmnName: UInt32 = 0x0000_0001
    private static let cmnObjType: UInt32 = 0x0000_0008
    private static let cmnModTime: UInt32 = 0x0000_0400
    private static let cmnFlags: UInt32 = 0x0004_0000
    private static let cmnError: UInt32 = 0x2000_0000
    private static let fileDataLength: UInt32 = 0x0000_0200
    private static let ufHidden: UInt32 = 0x0000_8000
    private static let sfDataless: UInt32 = 0x4000_0000

    /// Reads a whole directory with getattrlistbulk(2): names and metadata arrive in
    /// batches, with no per-file stat call.
    ///
    /// `found` gets each batch as it arrives, for places slow enough to show a folder as it fills.
    public static func load(_ path: String, found: (([FileItem]) -> Void)? = nil) throws -> [FileItem] {
        var items: [FileItem] = [], passed = 0
        try scan(path, capacity: found == nil ? 256 * 1024 : 32 * 1024, onBatch: { if let found { found(Array(items[passed...])); passed = items.count } }) { name, type, flags, size, modified in
            var isDir = type == 2
            let isLink = type == 5
            if isLink { isDir = Paths.isDirectory(Paths.join(path, name)) }
            items.append(FileItem(
                name: name, key: TextKey.fold(name),
                isDirectory: isDir,
                isPackage: isDir && PackageTypes.isPackage(name: name),
                isSymlink: isLink,
                isHidden: name.utf8.first == UInt8(ascii: ".") || flags & ufHidden != 0,
                isDataless: flags & sfDataless != 0,
                size: size, modified: modified))
        }
        return items
    }

    /// Everything inside, as it is on disk: `type` is 1 for files, 2 for folders, 5 for links.
    /// `here` is false for what is only in the cloud.
    static func entries(_ path: String, _ visit: (_ name: String, _ type: UInt32, _ hidden: Bool, _ here: Bool, _ size: Int64, _ modified: TimeInterval) -> Void) throws {
        try scan(path) { name, type, flags, size, modified in visit(name, type, flags & ufHidden != 0, flags & sfDataless == 0, size, modified) }
    }

    /// Names of real, visible subfolders. Used by the folder index.
    public static func subfolders(_ path: String) -> [String] { (try? readableSubfolders(path)) ?? [] }
    static func readableSubfolders(_ path: String) throws -> [String] {
        var out: [String] = []
        try scan(path) { name, type, flags, _, _ in
            if type == 2, flags & ufHidden == 0, name.utf8.first != UInt8(ascii: "."), !PackageTypes.isPackage(name: name) {
                out.append(name)
            }
        }
        return out
    }

    /// Names and dates of visible files, bundles included. Used by file search.
    static func files(_ path: String, _ visit: (String, TimeInterval) -> Void) {
        try? scan(path) { name, type, flags, _, modified in
            guard flags & ufHidden == 0, name.utf8.first != UInt8(ascii: ".") else { return }
            if type != 2 || PackageTypes.isPackage(name: name) { visit(name, modified) }
        }
    }

    /// Subfolders, and the sizes of files held on this disk. Used to add up folders.
    /// A folder that is only in the cloud isn't `isHere`: looking inside would download its list.
    static func sizes(_ path: String, _ visit: (_ name: String, _ isFolder: Bool, _ isHere: Bool, _ size: Int64) -> Void) throws {
        try scan(path) { name, type, flags, size, _ in
            if type == 2 { visit(name, true, flags & sfDataless == 0, 0) } else if flags & sfDataless == 0 { visit("", false, true, size) }
        }
    }

    private static func scan(_ path: String, capacity: Int = 256 * 1024, onBatch: () -> Void = {},
                             _ visit: (_ name: String, _ type: UInt32, _ flags: UInt32, _ size: Int64, _ modified: TimeInterval) -> Void) throws {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if fd < 0 { throw FileError(errno, path) }
        defer { close(fd) }

        var request = attrlist()
        request.bitmapcount = 5
        request.commonattr = returnedAttrs | cmnName | cmnObjType | cmnModTime | cmnFlags | cmnError
        request.fileattr = fileDataLength

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 8)
        defer { buffer.deallocate() }

        while true {
            let count = getattrlistbulk(fd, &request, buffer, capacity, 0)
            if count < 0 {
                if errno == EINTR { continue }
                throw FileError(errno, path)
            }
            if count == 0 { break }
            var entry = buffer
            for _ in 0..<count {
                let length = Int(entry.loadUnaligned(as: UInt32.self))
                defer { entry += length }
                let common = entry.loadUnaligned(fromByteOffset: 4, as: UInt32.self)
                let file = entry.loadUnaligned(fromByteOffset: 16, as: UInt32.self)
                var p = entry + 24 // length + attribute_set_t
                if common & cmnError != 0 { p += 4 }
                guard common & cmnName != 0 else { continue }
                let nameOffset = Int(p.loadUnaligned(as: Int32.self))
                let name = String(cString: (p + nameOffset).assumingMemoryBound(to: CChar.self))
                p += 8
                var type: UInt32 = 0, flags: UInt32 = 0, size: Int64 = 0, modified: TimeInterval = 0
                if common & cmnObjType != 0 { type = p.loadUnaligned(as: UInt32.self); p += 4 }
                if common & cmnModTime != 0 {
                    let sec = p.loadUnaligned(as: Int64.self), nsec = p.loadUnaligned(fromByteOffset: 8, as: Int64.self)
                    modified = TimeInterval(sec) + TimeInterval(nsec) / 1e9
                    p += 16
                }
                if common & cmnFlags != 0 { flags = p.loadUnaligned(as: UInt32.self); p += 4 }
                if file & fileDataLength != 0 { size = p.loadUnaligned(as: Int64.self) }
                visit(name, type, flags, size, modified)
            }
            onBatch()
        }
    }
}
