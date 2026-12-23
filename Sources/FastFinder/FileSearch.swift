import AppKit
import CoreServices
import FastFinderCore
import UniformTypeIdentifiers

/// Finds files for the search panel from three sources at once: names scanned from disk,
/// the Spotlight index, and the text of files read directly. Spotlight alone misses whatever
/// it hasn't indexed; scanning alone can't read inside PDFs and Office documents.
/// Main thread only; `onUpdate` fires as results arrive.
final class FileSearch {
    enum Scope: CaseIterable { case all, names, contents
        var title: String { self == .all ? "Names and contents" : self == .names ? "Names" : "Contents" }
    }
    struct Result { let path: String, inText: Bool }

    private final class Token: @unchecked Sendable {
        private let lock = NSLock(); private var off = false
        func cancel() { lock.lock(); off = true; lock.unlock() }
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return off }
    }

    var onUpdate: (() -> Void)?
    private let home: String, index: FolderIndex
    private(set) var scope = Scope.all
    /// Folder to search in, or nil for everywhere.
    private(set) var folder: String?
    private var query = ""
    private var names: FileNames?, folders: [String] = []
    private var token = Token(), session = Token()
    private var nameHits: [FileNames.Hit] = [], spotNames: [String] = [], spotText: [String] = [], readText: [String] = []
    private var usual: [String] = []
    private var busy = 0
    private let fast = DispatchQueue(label: "search names", qos: .userInteractive)
    private let spotlight = DispatchQueue(label: "search spotlight", qos: .userInitiated, attributes: .concurrent)
    private let reading = DispatchQueue(label: "search text", qos: .utility, attributes: .concurrent)

    init(home: String, index: FolderIndex) { self.home = home; self.index = index }

    func begin() {
        session.cancel(); session = Token()
        scope = .all; folder = nil; query = ""; names = nil; isScanning = false
        clear()
    }
    /// Reads the names of all files, unless that was done. It is a lot of work, so only for a search that lists files.
    func prepare() { if names == nil, !isScanning { scan() } }
    private var isScanning = false
    /// Stops everything and frees the list of names.
    func end() { session.cancel(); token.cancel(); names = nil; folders = []; isScanning = false; clear(); onUpdate = nil }

    func setScope(_ s: Scope) { scope = s; restart() }
    func setFolder(_ f: String?) { folder = f; names = nil; session.cancel(); session = Token(); scan(); restart() }

    private func clear() { nameHits = []; spotNames = []; spotText = []; readText = []; usual = []; busy = 0 }
    private func inFolder(_ p: String) -> Bool { folder.map { p == $0 || p.hasPrefix($0 == "/" ? "/" : $0 + "/") } ?? true }

    private func scan() {
        let s = session, f = folder, index = index
        isScanning = true
        fast.async {
            if s.isCancelled { return }
            var paths = index.paths
            if let f {
                paths = paths.filter { $0 == f || $0.hasPrefix(f == "/" ? "/" : f + "/") }
                // A folder outside the index, such as another disk.
                if paths.isEmpty { paths = FileNames.folders(under: f, limit: 50_000) }
            }
            if s.isCancelled { return }
            let n = FileNames(folders: paths, isCancelled: { s.isCancelled })
            DispatchQueue.main.async {
                guard !s.isCancelled, self.folder == f else { return }
                self.names = n; self.isScanning = false
                self.folders = paths
                if self.query.isEmpty { self.onUpdate?() } else { self.restart() }
            }
        }
    }

    func search(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard q != query else { return }
        query = q
        restart()
    }

    var status: String {
        if query.isEmpty { return names.map { Format.count($0.count, "file") } ?? "Reading names…" }
        return busy > 0 || names == nil ? "Searching…" : ""
    }

    private func restart() {
        token.cancel()
        let t = Token(), q = query
        token = t
        guard !q.isEmpty else { clear(); onUpdate?(); return }
        busy = 0
        let root = folder ?? home, wantsNames = scope != .contents, wantsText = scope != .names && q.count >= 3
        usual = wantsNames ? Store.shared.usual(q, files: true).map(\.path).filter(inFolder) : []
        if !wantsNames { nameHits = []; spotNames = [] }
        if !wantsText { spotText = []; readText = [] }

        func job<T>(_ queue: DispatchQueue, after: Double = 0, _ work: @escaping () -> T, _ apply: @escaping (T) -> Void) {
            busy += 1
            queue.asyncAfter(deadline: .now() + after) {
                if t.isCancelled { return }
                let r = work()
                DispatchQueue.main.async {
                    guard !t.isCancelled else { return }
                    self.busy -= 1
                    apply(r)
                    self.onUpdate?()
                }
            }
        }
        if wantsNames {
            if let names { job(fast, { names.search(q) }) { self.nameHits = $0 } } else { nameHits = [] }
            job(spotlight, after: 0.12, { Spotlight.find(Spotlight.nameQuery(q), under: root) }) { self.spotNames = $0.filter(self.isWanted) }
        }
        if wantsText {
            job(spotlight, after: 0.2, { Spotlight.find(Spotlight.textQuery(q), under: root) }) { self.spotText = $0.filter(self.isWanted) }
            // Folders used most recently come first, so likely files show up soonest.
            let near = Store.shared.state.frecency.top(12), list = folders
            let isText = TextTypes.shared.isText
            readText = []
            job(reading, after: 0.35, {
                let ordered = list.filter { f in near.contains(f) } + list.filter { f in !near.contains(f) }
                _ = TextSearch.files(in: ordered, containing: q, isText: isText, isCancelled: { t.isCancelled }) { path in
                    DispatchQueue.main.async {
                        guard !t.isCancelled else { return }
                        self.readText.append(path)
                        self.scheduleUpdate()
                    }
                }
            }) { _ in }
        }
        onUpdate?()
    }

    private var updateQueued = false
    private func scheduleUpdate() {
        guard !updateQueued else { return }
        updateQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.updateQueued = false; self.onUpdate?() }
    }

    /// Spotlight also returns app internals nobody looks for by hand.
    private func isWanted(_ p: String) -> Bool {
        guard inFolder(p) else { return false }
        if folder == nil, p.hasPrefix(home + "/Library/"), !p.hasPrefix(home + "/Library/Mobile Documents/") { return false }
        var parts = p.split(separator: "/")
        parts.removeFirst(min(parts.count, (folder ?? home).split(separator: "/").count))
        return !parts.contains { $0.hasPrefix(".") || FolderIndex.skipped.contains(String($0)) }
    }

    /// Files used often, solid name matches, then files containing the text, then looser name matches.
    var results: [Result] {
        guard !query.isEmpty else { return [] }
        var seen = Set<String>(), out: [Result] = []
        func add(_ p: String, inText: Bool) { if seen.insert(p).inserted { out.append(Result(path: p, inText: inText)) } }
        usual.forEach { add($0, inText: false) }
        let solid = nameHits.prefix { $0.score >= 500 }
        solid.prefix(60).forEach { add($0.path, inText: false) }
        spotNames.prefix(40).forEach { add($0, inText: false) }
        spotText.prefix(150).forEach { add($0, inText: true) }
        readText.prefix(200).forEach { add($0, inText: true) }
        nameHits.forEach { add($0.path, inText: false) }
        return out
    }
}

enum Spotlight {
    private static func escape(_ s: Substring) -> String {
        s.reduce(into: "") { if "\\\"'*".contains($1) { $0.append("\\") }; $0.append($1) }
    }
    static func nameQuery(_ q: String) -> String {
        q.split(separator: " ").map { "kMDItemFSName == \"*\(escape($0))*\"cd" }.joined(separator: " && ") + " && kMDItemContentType != \"public.folder\""
    }
    /// Code is left out: installed packages would crowd out documents, and `TextSearch` reads it anyway.
    static func textQuery(_ q: String) -> String {
        q.split(separator: " ").map { "kMDItemTextContent == \"\(escape($0))*\"cdw" }.joined(separator: " && ")
            + " && kMDItemContentTypeTree != \"public.source-code\""
    }

    /// Paths, most recently changed first. Blocks; call off the main thread.
    static func find(_ query: String, under root: String, limit: Int = 600) -> [String] {
        guard let q = MDQueryCreate(nil, query as CFString, [kMDItemPath, kMDItemContentModificationDate] as CFArray, nil) else { return [] }
        MDQuerySetSearchScope(q, [root] as CFArray, 0)
        MDQuerySetMaxCount(q, limit)
        guard MDQueryExecute(q, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        var out: [(String, Date)] = []
        for i in 0..<MDQueryGetResultCount(q) {
            guard let raw = MDQueryGetResultAtIndex(q, i) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String else { continue }
            out.append((path, MDItemCopyAttribute(item, kMDItemContentModificationDate) as? Date ?? .distantPast))
        }
        return out.sorted { $0.1 > $1.1 }.map(\.0)
    }
}

/// Which files are plain text, by extension.
final class TextTypes: @unchecked Sendable {
    static let shared = TextTypes()
    private let lock = NSLock()
    private var known: [String: Bool] = ["env": true, "log": true, "toml": true, "lock": false, "map": false, "svg": false]
    private let bare: Set<String> = ["makefile", "dockerfile", "readme", "license", "gemfile", "rakefile", "procfile"]
    func isText(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        if ext.isEmpty { return bare.contains(name.lowercased()) }
        lock.lock(); defer { lock.unlock() }
        if let k = known[ext] { return k }
        let type = UTType(filenameExtension: ext)
        let yes = type.map { $0.conforms(to: .text) || $0.conforms(to: .sourceCode) || $0.conforms(to: .json) || $0.conforms(to: .yaml) || $0.conforms(to: .propertyList) || $0.conforms(to: .script) } ?? false
        // TypeScript shares its extension with a video format.
        known[ext] = yes || ["ts", "tsx", "jsx", "vue", "svelte", "go", "rs", "kt", "scss", "graphql", "prisma", "tf", "ini", "cfg", "conf", "srt", "vtt", "tex", "bib"].contains(ext)
        return known[ext]!
    }
}
