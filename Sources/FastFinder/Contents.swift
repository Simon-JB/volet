import Foundation
import FastFinderCore

/// Folder sizes as shown in the panes. Main thread only, except `apply`.
final class FolderSizes {
    static let shared = FolderSizes()
    let index: SizeIndex
    private(set) var measuring: Set<String> = []
    /// Folders shown whose missing sizes are being worked out.
    private(set) var filling: Set<String> = []

    private init() {
        let home = Store.home, library = home + "/Library", cloud = library + "/Mobile Documents/com~apple~CloudDocs"
        let all = Access.atLaunch
        index = SizeIndex(file: Store.shared.folder + "/sizes", identity: all ? "all" : "limited") { p in
            // Without it, macOS would ask about each of these while merely adding up.
            guard !all else { return false }
            if p.hasPrefix(library) {
                if p == library { return true }
                let up = Paths.parent(p)
                return up == library || (up == Paths.parent(cloud) && p != cloud)
            }
            return ["photoslibrary", "musiclibrary", "tvlibrary", "aplibrary", "migratedphotolibrary"].contains { p.hasSuffix("." + $0) }
        }
    }

    func begin(_ paths: [String]) { measuring.formUnion(paths) }
    func end(_ paths: [String]) { measuring.subtract(paths) }
    func fill(_ dir: String, _ names: [String]) { filling.insert(dir); asked[dir] = Set(names); index.want(dir, names) }
    func filled(_ dir: String, unmeasured: [String], complete: Bool) {
        filling.remove(dir)
        if let names = asked.removeValue(forKey: dir), complete { without[dir] = names.intersection(unmeasured) }
    }
    private var asked: [String: Set<String>] = [:]
    /// Folders inside that have no size even after trying, so they aren't tried at every change.
    private(set) var without: [String: Set<String>] = [:]

    static func apply(to items: inout [FileItem], in dir: String) {
        guard items.contains(where: \.isDirectory) else { return }
        let sizes = shared.index.sizes(in: dir)
        guard !sizes.isEmpty else { return }
        for i in items.indices where items[i].isDirectory { if let s = sizes[items[i].name] { items[i].setMeasured(s) } }
    }
}

/// Copies of single items taken out of an archive so they can be opened or previewed. They are
/// read-only, so nobody edits one thinking it changes the archive.
final class Unpacked {
    static let shared = Unpacked()
    /// Up to this size, a preview is unpacked without asking.
    static let automatic: Int64 = 50_000_000
    private let root: String
    private var ready: [String: String] = [:]
    private var current: OperationProgress?
    private let queue = DispatchQueue(label: "unpack", qos: .userInitiated)

    private init() {
        root = ProcessInfo.processInfo.environment["FF_HOME"].map { $0 + "/.fastfinder/opened" }
            ?? Store.ownFolder(in: .cachesDirectory) + "/Opened"
        // Older copies go; recent ones may still be open in another app.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { [root] in
            for name in (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? [] {
                let p = Paths.join(root, name)
                var st = stat()
                if lstat(p, &st) == 0, Date().timeIntervalSince1970 - TimeInterval(st.st_mtimespec.tv_sec) > 86400 { try? FileManager.default.removeItem(atPath: p) }
            }
        }
    }

    private func key(_ path: String, _ item: FileItem) -> String {
        var st = stat()
        if let a = Archive.locate(path) { stat(a.file, &st) }
        return path + "|\(item.size)|\(item.modified)|\(st.st_mtimespec.tv_sec)"
    }
    func known(_ path: String, _ item: FileItem) -> String? { ready[key(path, item)].flatMap { Paths.exists($0) ? $0 : nil } }
    func remember(_ path: String, _ item: FileItem, _ copy: String) { ready[key(path, item)] = copy }

    /// An empty folder that is cleared away a day later.
    func newFolder() -> String {
        let dir = Paths.join(root, UUID().uuidString)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Unpacks into a folder of its own. Call off the main thread.
    func take(_ file: String, _ items: [String], _ progress: OperationProgress, readOnly: Bool = true) -> OperationResult {
        let dir = newFolder()
        var r = FileOperations.extract(file, items: items, into: dir, policy: .keepBoth, progress: progress)
        r.undo = []
        for p in r.produced where readOnly && !Paths.isDirectory(p) { chmod(p, 0o444) }
        if r.produced.isEmpty { rmdir(dir) }
        return r
    }

    /// For previews: only the latest request matters, so an earlier one is dropped.
    func preview(_ path: String, _ item: FileItem, done: @escaping (_ copy: String?, _ problem: String?) -> Void) {
        current?.cancel()
        if let k = known(path, item) { done(k, nil); return }
        guard let a = Archive.locate(path) else { done(nil, nil); return }
        let progress = OperationProgress()
        current = progress
        queue.async {
            guard !progress.isCancelled else { return }
            let r = self.take(a.file, [a.inner], progress)
            DispatchQueue.main.async {
                if let p = r.produced.first { self.remember(path, item, p) }
                if !progress.isCancelled { done(r.produced.first, r.errors.first) }
            }
        }
    }
}
