import AppKit
import FastFinderCore

enum ViewMode: String, Codable { case list, small, big }

/// How one folder is shown.
struct FolderView: Codable, Equatable {
    var mode = ViewMode.list
    var sort = SortOrder()
}

struct SavedState: Codable {
    struct Pane: Codable {
        var tabs: [String]; var active: Int
        /// This pane's own sort orders by folder, and its column when narrow.
        var sorts: [String: FastFinderCore.SortOrder]?, column: SortField?
    }
    var panes: [Pane] = []
    var activePane = 0
    var singlePane = false
    var showSidebar: Bool?
    /// The one column that panes too narrow for two show next to the name: the last one picked, for new panes.
    var narrowColumn: SortField?
    var showHidden = false
    /// Off: folders and files sorted together.
    var foldersFirst: Bool?
    /// Used by folders without their own settings.
    var sort = SortOrder()
    /// Optional so that settings saved by earlier versions still load.
    var views: [String: FolderView]?
    var pins: [String] = []
    var frecency = Frecency()
    /// Files opened, and files and actions chosen in the search panel ("action:" and its title).
    var picks: Frecency?
    var commands: [String] = []
    /// How many copies run at once.
    var simultaneous: Int?
    var servers: [SavedServer]?
    /// Where items trashed from here came from.
    var trashNotes: TrashNotes?
    /// Protected places macOS has already asked about, so checking on them won't bring up a question.
    var askedAccess: [String]?
    /// Shortcut tips already given, so each comes once.
    var tips: [String]?
    /// What was asked lately, for asking again. Kept on this Mac like the rest.
    var requests: [String]?
    /// How far the first launch's guide got: nil once it's over, or for those who knew the app before it.
    var guide: Int?
}

/// Everything remembered between launches.
final class Store {
    static let shared = Store()
    var state: SavedState
    let index: FolderIndex
    private let file: URL
    let folder: String
    private var saveQueued = false
    private let indexQueue = DispatchQueue(label: "index", qos: .utility)
    private var indexedAt = Date.distantPast
    private var indexing = false

    private init() {
        // FF_HOME points the whole app at a sandbox folder, for demos and testing.
        let sandbox = ProcessInfo.processInfo.environment["FF_HOME"]
        if let sandbox { Trash.home = sandbox; Trash.replacement = sandbox + "/.Trash" }
        let home = sandbox ?? NSHomeDirectory()
        let dir = sandbox.map { URL(fileURLWithPath: $0 + "/.fastfinder") }
            ?? URL(fileURLWithPath: Self.ownFolder(in: .applicationSupportDirectory))
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        folder = dir.path
        file = dir.appendingPathComponent("state.json")
        let isNew = !FileManager.default.fileExists(atPath: file.path)
        state = (try? JSONDecoder().decode(SavedState.self, from: Data(contentsOf: file))) ?? SavedState()
        #if !BENCH
        if isNew { state.guide = 0 }
        #endif
        Access.isHeld = state.guide != nil
        if state.pins.isEmpty {
            state.pins = ([home] + ["Desktop", "Documents", "Downloads"].map { Paths.join(home, $0) } + (sandbox == nil ? ["/Applications", home + "/Library/Mobile Documents/com~apple~CloudDocs"] : []))
                .filter { access($0, F_OK) == 0 }
        }
        index = FolderIndex(roots: sandbox.map { [$0] } ?? [home, "/Applications", home + "/Library/Mobile Documents/com~apple~CloudDocs"],
                            excluded: [home + "/Library"], cacheFile: dir.appendingPathComponent("folders"), home: home)
        index.loadCacheInBackground()
    }

    /// The app was called Fast Finder at first. A copy of it that is still open keeps its files until it quits.
    static func ownFolder(in place: FileManager.SearchPathDirectory) -> String {
        let base = FileManager.default.urls(for: place, in: .userDomainMask)[0].path
        return AppFolder.adopt(base + "/FastFinder", as: base + "/Volet", inUse: othersRunning)
    }
    private static let othersRunning = Bundle.main.bundleIdentifier.map { id in
        NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { $0.processIdentifier != getpid() }
    } ?? false

    static var home: String { ProcessInfo.processInfo.environment["FF_HOME"] ?? NSHomeDirectory() }

    /// Rebuilds the folder index in the background, at most every few minutes.
    func refreshIndex(force: Bool = false) {
        guard !Access.isHeld, !indexing, force || -indexedAt.timeIntervalSinceNow > 300 else { return }
        indexing = true
        indexQueue.async {
            self.index.rebuild(full: force)
            // The list that was replaced is of no more use.
            _ = malloc_zone_pressure_relief(nil, 0)
            DispatchQueue.main.async { self.indexing = false; self.indexedAt = Date() }
        }
    }

    func view(_ path: String) -> FolderView { state.views?[path] ?? FolderView(sort: state.sort) }

    func setView(_ path: String, _ change: (inout FolderView) -> Void) {
        var v = view(path)
        change(&v)
        var all = state.views ?? [:]
        all[path] = v == FolderView(sort: state.sort) ? nil : v
        state.views = all
        save()
    }

    /// A moved or renamed folder keeps its view, and so do the folders inside it. Files and folders keep their rank in searches.
    func folderMoved(from: String, to: String) {
        state.views = state.views.map { Self.moved($0, from, to) }
        state.frecency.move(from, to)
        state.picks?.move(from, to)
        save()
    }
    static func moved<T>(_ all: [String: T], _ from: String, _ to: String) -> [String: T] {
        var next: [String: T] = [:]
        for (p, v) in all { next[p == from || p.hasPrefix(from + "/") ? to + p.dropFirst(from.count) : p] = v }
        return next
    }

    func visited(_ path: String) {
        if Trash.root(of: path) != nil || path.hasPrefix(folder + "/Practice") { return }
        if let m = Servers.shared.mount(of: path) { Servers.shared.used(m) }
        state.frecency.visit(path)
        index.add(path)
        save()
    }

    func picked(_ key: String) {
        if key.hasPrefix("/"), Trash.root(of: key) != nil || key.hasPrefix(folder + "/Practice") { return }
        var p = state.picks ?? Frecency()
        p.visit(key)
        state.picks = p
        save()
    }
    static func action(_ title: String) -> String { "action:" + title }

    /// Files and folders used often that match, without searching the disk, and only those still there.
    func usual(_ query: String, files: Bool) -> [(path: String, score: Int)] {
        let all = files ? (state.picks ?? Frecency()).usual(matching: query, name: { $0.hasPrefix("/") ? Paths.name($0) : "" }) : state.frecency.usual(matching: query)
        // A server that has stopped answering would hold up typing, so nothing is asked of it.
        return all.filter { Servers.shared.mount(of: $0.key) != nil || Paths.exists($0.key) }.map { ($0.key, $0.score) }
    }

    func save() {
        guard !saveQueued else { return }
        saveQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.saveQueued = false; self.saveNow() }
    }
    func saveNow() {
        if let data = try? JSONEncoder().encode(state) { try? data.write(to: file, options: .atomic) }
    }
}
