import AppKit
import FastFinderCore

protocol PaneDelegate: AnyObject {
    func paneBecameActive(_ pane: PaneView)
    func paneChanged(_ pane: PaneView)
    func paneCursorMoved(_ pane: PaneView)
    func perform(_ action: Action)
    func cyclePane(_ by: Int)
    /// Esc with no filter or marks left to clear.
    func paneEscaped(_ pane: PaneView)
    func performClipboard(_ action: ClipboardAction)
    func renameItem(_ path: String, to name: String)
    var acceptsDrops: Bool { get }
    func paneReceived(_ paths: [String], in dir: String, _ kind: TransferKind)
    func paneReceived(_ promises: [NSFilePromiseReceiver], in dir: String)
    func paneTrashed(_ paths: [String])
    func paneMenu(_ pane: PaneView, onItem: Bool) -> NSMenu
    func paneBarMenu(_ pane: PaneView, folder: String) -> NSMenu
    var canClosePane: Bool { get }
    /// Free space is shown once for each disk.
    func showsFreeSpace(_ pane: PaneView) -> Bool
    func freeSpaceMoved()
    /// Marks changed, or the tab did.
    func paneRedrawn(_ pane: PaneView)
    func paneReconnect(_ pane: PaneView, _ server: SavedServer)
    /// Where an item in the Trash was, if known. Asked while drawing, so it must be quick.
    func origin(inTrash path: String) -> String?
    /// Another column was picked for narrow panes.
    func columnsChanged()
}
enum ClipboardAction { case copy, cut, paste, undo, redo }

/// One tab's memory of where it is.
struct Tab {
    var path: String
    var cursorName: String?
    var marks: Set<String> = []
    var backStack: [String] = []
    var forwardStack: [String] = []
}

final class PaneView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    override var isFlipped: Bool { true }
    weak var delegate: PaneDelegate?
    let table = PaneTable()
    private let scroll = NSScrollView()
    private let tabBar = DropBar(), pathBar = DropBar(), overlay = OverlayView(), columns = DrawnView(), status = DrawnView()
    private let emptyLabel = PassiveLabel(wrappingLabelWithString: "")
    var mouse = MouseState()
    private var renameField: KeyField?
    private var renameName = ""

    private(set) var tabs: [Tab] {
        didSet { if settling { return }; if oldValue.count != tabs.count || !tabs.indices.contains(activeTab) || oldValue[activeTab].marks != tabs[activeTab].marks { delegate?.paneRedrawn(self) } }
    }
    private(set) var activeTab: Int { didSet { if oldValue != activeTab, !settling { delegate?.paneRedrawn(self) } } }
    private var settling = false
    /// Both at once: whoever hears of a change may ask for the active tab right away.
    private func set(_ t: [Tab], active i: Int) {
        settling = true
        tabs = t; activeTab = min(max(i, 0), t.count - 1)
        settling = false
        delegate?.paneRedrawn(self)
    }
    private var all: [FileItem] = []
    /// Indexes into `all` that pass the filter and hidden-file setting.
    private var visible: [Int] = []
    private(set) var cursor = 0
    private var anchor: Int?
    private var marksBeforeRange: Set<String> = []
    private(set) var filter = ""
    private var tokens: [[UInt8]] = []
    private var message: String?
    private(set) var loading = false
    private var generation = 0
    private var watcher: DirectoryWatcher?
    private var freeSpace = ""
    /// The disk it is about, which several panes may share.
    private(set) var volume = "" { didSet { if volume != oldValue { delegate?.freeSpaceMoved() } } }
    func redrawStatus() { status.needsDisplay = true }
    private var crumbs: [(NSRect, String)] = []
    /// The "…" standing for folders that don't fit.
    private var pathMore: NSRect?
    /// The path being shown in full after clicking "…"; it can be scrolled sideways.
    private var expandedPath: String?
    private var pathScroll: CGFloat = 0, pathOverflow: CGFloat = 0

    var path: String { tabs[activeTab].path }
    var marks: Set<String> { tabs[activeTab].marks }
    /// Set while showing the inside of an archive, where nothing can be changed.
    var archive: (file: String, inner: String)? {
        if located?.path != path { located = (path, Archive.locate(path)) }
        return located?.place
    }
    private var located: (path: String, place: (file: String, inner: String)?)?
    /// The folder itself, or the one holding the archive.
    var folder: String { archive.map { Paths.parent($0.file) } ?? path }
    /// Folders, and archives, which open like one.
    func canEnter(_ i: FileItem) -> Bool { i.isBrowsable || archive == nil && !i.isDirectory && !i.isDataless && Archive.isArchive(i.name) }
    /// With three or more panes, marks where copy and move to the "other" pane will land.
    var isTarget = false { didSet { if oldValue != isTarget { pathBar.needsDisplay = true } } }
    /// On as soon as any pane on screen has several tabs, so that the lists line up.
    var showsTabs = false { didSet { if oldValue != showsTabs { needsLayout = true } } }
    static let tabHeight: CGFloat = 30
    var isActive = false { didSet { if oldValue != isActive { redraw() } } }

    /// Sort orders picked in this pane. Another pane on the same folder keeps its own.
    var sorts: [String: FastFinderCore.SortOrder] = [:]
    /// The column shown next to the name when there's room for one.
    var narrowColumn = Store.shared.state.narrowColumn ?? .size
    /// A folder not sorted here yet starts as it was last sorted anywhere.
    func sortOrder(_ dir: String) -> FastFinderCore.SortOrder { sorts[dir] ?? Store.shared.view(dir).sort }

    init(tabs paths: [String], active: Int) {
        tabs = paths.map { Tab(path: $0) }
        activeTab = min(max(active, 0), paths.count - 1)
        super.init(frame: .zero)
        table.pane = self
        table.addTableColumn(NSTableColumn(identifier: .init("main")))
        table.headerView = nil
        table.rowHeight = Theme.rowHeight
        table.intercellSpacing = .zero
        table.style = .plain
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.focusRingType = .none
        table.dataSource = self
        table.delegate = self
        table.target = self
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.background
        emptyLabel.alignment = .center
        emptyLabel.textColor = Theme.dim
        emptyLabel.font = Theme.name
        emptyLabel.isSelectable = false
        [scroll, emptyLabel, tabBar, pathBar, columns, status, loadingBar, overlay].forEach(addSubview)
        overlay.isHidden = true
        overlay.onDraw = { [weak self] _ in self?.drawOverlay() }
        table.registerForDraggedTypes(Dragged.types)
        for bar in [tabBar, pathBar] { bar.pane = self; bar.registerForDraggedTypes(Dragged.types) }
        tabBar.spotAt = { [weak self] p in self?.tab(at: p).map { .tab($0) } }
        pathBar.spotAt = { [weak self] p in self?.crumb(at: p).map { .crumb($0) } }
        tabBar.onMiddleClick = { [weak self] p in if let self, let i = self.tab(at: p) { self.closeTab(i) } }
        tabBar.onMenu = { [weak self] p in
            guard let self else { return nil }
            self.focus()
            if let i = self.tab(at: p) { self.selectTab(i) }
            return self.delegate?.paneBarMenu(self, folder: self.path)
        }
        pathBar.onMenu = { [weak self] p in
            guard let self else { return nil }
            self.focus()
            return self.delegate?.paneBarMenu(self, folder: self.crumb(at: p) ?? self.path)
        }
        columns.onMenu = { [weak self] _ in
            guard let self else { return nil }
            self.focus()
            return self.sortMenu()
        }
        tabBar.onDraw = { [weak self] in self?.drawTabs($0) }
        tabBar.onClick = { [weak self] p in
            guard let self else { return }
            self.focus()
            guard let i = self.tab(at: p) else { self.newTab(); return }
            if self.tabs.count > 1, self.closeBox(i).insetBy(dx: -3, dy: -3).contains(p) { self.closeTab(i) } else { self.selectTab(i) }
        }
        pathBar.onDraw = { [weak self] in self?.drawPath($0) }
        pathBar.onClick = { [weak self] p in
            guard let self else { return }
            self.focus()
            if self.delegate?.canClosePane == true, p.x > self.pathBar.bounds.width - 28 { self.delegate?.perform(.closePane); return }
            if self.pathMore?.contains(p) == true { self.expandedPath = self.path; self.pathScroll = 0; self.pathBar.needsDisplay = true; return }
            if let hit = self.crumb(at: p) { self.expandedPath = nil; if hit != self.path { self.navigate(hit, select: self.child(of: hit)) } else { self.pathBar.needsDisplay = true } }
            else { self.collapsePath() }
        }
        pathBar.onScroll = { [weak self] d in
            guard let self, self.expandedPath != nil, self.pathOverflow > 0 else { return false }
            self.pathScroll = max(0, min(self.pathOverflow, self.pathScroll - d))
            self.pathBar.needsDisplay = true
            return true
        }
        columns.onDraw = { [weak self] in self?.drawColumns($0) }
        columns.onClick = { [weak self] p in
            guard let self else { return }
            let l = self.columnLayout(self.columns.bounds.width)
            self.focus()
            if let more = l.moreX, p.x >= more {
                self.columnMenu().popUp(positioning: nil, at: NSPoint(x: more, y: self.columns.bounds.height), in: self.columns)
                return
            }
            switch l.columns.last(where: { p.x >= $0.x })?.field {
            case .modified?: self.delegate?.perform(.sortModified)
            case .size?: self.delegate?.perform(.sortSize)
            case .kind?: self.delegate?.perform(.sortKind)
            default: self.delegate?.perform(.sortName)
            }
        }
        status.onDraw = { [weak self] in self?.drawStatus($0) }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Back to the short path. False if it wasn't expanded.
    @discardableResult private func collapsePath() -> Bool {
        guard expandedPath != nil else { return false }
        expandedPath = nil
        pathBar.needsDisplay = true
        return true
    }
    /// The folder on the way from `up` to here, to stay on when going up several levels.
    private func child(of up: String) -> String? {
        let base = up == "/" ? "/" : up + "/"
        return path.hasPrefix(base) ? path.dropFirst(base.count).split(separator: "/").first.map(String.init) : nil
    }

    func focus() { window?.makeFirstResponder(table) }

    /// Files that just arrived, until the list has them.
    private var arrived: (names: Set<String>, at: Date) = ([], .distantPast)
    func highlight(_ names: Set<String>) { arrived = (names, Date()); showArrived() }
    /// A tint over their rows that fades away by itself, without drawing the list again.
    private func showArrived() {
        guard !arrived.names.isEmpty else { return }
        guard -arrived.at.timeIntervalSinceNow < 2 else { arrived.names = []; return }
        guard Motion.isOn, let host = table.layer else { arrived.names = []; return }
        let rows = table.rows(in: table.visibleRect), first = rows.location * perRow, end = min(visible.count, (rows.location + rows.length) * perRow)
        guard first < end else { return }
        var found = false
        for i in first..<end where i != cursor || !isActive {
            guard arrived.names.contains(all[visible[i]].name) else { continue }
            found = true
            let l = CALayer()
            l.frame = mode == .list ? rect(of: i).insetBy(dx: 5, dy: 0) : rect(of: i).insetBy(dx: 4, dy: 3)
            l.cornerRadius = 6
            effectiveAppearance.performAsCurrentDrawingAppearance { l.backgroundColor = Theme.cursor.withAlphaComponent(0.28).cgColor }
            l.opacity = 0
            l.zPosition = 1
            host.addSublayer(l)
            Motion.add("opacity", from: 1, to: 0, on: l, seconds: 0.7 * Motion.slower)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7 * Motion.slower) { l.removeFromSuperlayer() }
        }
        if found { arrived.names = [] }
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        // The path bar, which closes the whole pane, sits above the tabs in it.
        let y = showsTabs ? Self.tabHeight : 0
        pathBar.frame = NSRect(x: 0, y: 0, width: w, height: 32)
        tabBar.isHidden = !showsTabs
        tabBar.frame = NSRect(x: 0, y: 32, width: w, height: Self.tabHeight)
        columns.frame = NSRect(x: 0, y: y + 32, width: w, height: 24)
        loadingBar.frame = NSRect(x: 0, y: y + 54, width: w, height: 2)
        status.frame = NSRect(x: 0, y: bounds.height - 26, width: w, height: 26)
        let cursorRow = table.numberOfRows > 0 ? table.rect(ofRow: min(cursor / perRow, table.numberOfRows - 1)) : .zero
        let wasSeen = table.visibleRect.intersects(cursorRow), heightBefore = scroll.frame.height
        scroll.frame = NSRect(x: 0, y: y + 56, width: w, height: max(0, bounds.height - y - 56 - 26))
        table.tableColumns[0].width = w
        let columnsBefore = perRow
        applyMode()
        if perRow != columnsBefore { table.reloadData(); syncSelection() }
        if perRow != columnsBefore || wasSeen && scroll.frame.height < heightBefore { table.tile(); scrollToCursor() }
        let labelWidth = min(340, w - 40)
        emptyLabel.frame = NSRect(x: (w - labelWidth) / 2, y: scroll.frame.minY + scroll.frame.height * 0.36, width: labelWidth, height: 90)
        overlay.frame = bounds
        redraw()
    }

    func redraw() {
        [tabBar, pathBar, columns, status].forEach { $0.needsDisplay = true }
        redrawRows()
    }
    func redrawRows() {
        table.enumerateAvailableRowViews { view, row in
            guard let cell = view.subviews.first else { return }
            cell.needsDisplay = true
            describe(cell, row)
        }
    }

    // MARK: Contents

    var items: Int { visible.count }
    func item(_ row: Int) -> FileItem? { visible.indices.contains(row) ? all[visible[row]] : nil }
    var current: FileItem? { item(cursor) }
    var currentPath: String? { current.map { Paths.join(path, $0.name) } }

    /// What a command acts on: the marked items, or the one under the cursor.
    var targets: [String] {
        if marks.isEmpty { return currentPath.map { [$0] } ?? [] }
        return all.filter { marks.contains($0.name) }.map { Paths.join(path, $0.name) }
    }

    var targetItems: [FileItem] { marks.isEmpty ? current.map { [$0] } ?? [] : all.filter { marks.contains($0.name) } }

    enum History { case record, back, forward, none }

    func navigate(_ newPath: String, select: String? = nil, history: History = .record) {
        endRename()
        if newPath != path {
            if history == .record {
                tabs[activeTab].backStack.append(path)
                tabs[activeTab].forwardStack = []
            }
            tabs[activeTab].path = newPath
            tabs[activeTab].marks = []
            all = []
            if archive == nil { Store.shared.visited(newPath) }
        }
        setFilterText("")
        tabs[activeTab].cursorName = select
        centering = select
        load()
        delegate?.paneChanged(self)
    }

    func goBack() {
        guard let p = tabs[activeTab].backStack.popLast() else { NSSound.beep(); return }
        let from = path
        tabs[activeTab].forwardStack.append(from)
        navigate(p, select: Paths.parent(from) == p ? Paths.name(from) : nil, history: .back)
    }
    func goForward() {
        guard let p = tabs[activeTab].forwardStack.popLast() else { NSSound.beep(); return }
        tabs[activeTab].backStack.append(path)
        navigate(p, history: .forward)
    }
    func goParent() {
        guard path != "/" else { NSSound.beep(); return }
        if Trash.root(of: path) == path {
            // The folders above it are macOS's own.
            navigate(path.hasPrefix("/Volumes/") ? "/" + path.split(separator: "/").prefix(2).joined(separator: "/") : Store.home)
            return
        }
        navigate(Paths.parent(path), select: Paths.name(path))
    }

    func reload(select: String? = nil) {
        if let select { tabs[activeTab].cursorName = select }
        else { rememberCursor() }
        reloading = true
        load()
        reloading = false
    }

    private func rememberCursor() { if let c = current { tabs[activeTab].cursorName = c.name } }

    /// Reads off the main thread but waits briefly, so ordinary folders appear in the same
    /// frame as the key press and only slow disks ever show a loading state.
    private func load() {
        generation += 1
        located = nil
        stopWaiting()
        if archive == nil, let server = Servers.shared.mount(of: path) { loadRemote(server); return }
        if archive == nil, let server = Servers.shared.away(path) {
            loading = false
            all = []
            watcher = nil
            message = "“\(server.name)” isn’t connected."
            onEmpty = ("Press ↩ to connect.", { [weak self] in self.map { $0.delegate?.paneReconnect($0, server) } })
            recompute()
            return
        }
        onEmpty = nil
        let gen = generation, dir = path, sort = sortOrder(path), archive = archive
        final class Box { var result: Result<[FileItem], Error>?; var applied = false }
        let box = Box(), done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInteractive).async {
            let result = Result { () throws -> [FileItem] in
                var items = try archive.map { try Archive.open($0.file).items($0.inner) } ?? DirectoryLoader.load(dir)
                if archive == nil { FolderSizes.apply(to: &items, in: dir) }
                sort.sort(&items)
                return items
            }
            box.result = result
            done.signal()
            DispatchQueue.main.async {
                if !box.applied, gen == self.generation { self.apply(result, dir) }
            }
        }
        // A big folder seen recently shows at once, then is brought up to date.
        if all.isEmpty, let known = Listings.shared.recall(dir, sort) {
            apply(.success(known), dir, fromMemory: true)
            return
        }
        if done.wait(timeout: .now() + .milliseconds(80)) == .success, let r = box.result {
            box.applied = true
            apply(r, dir)
        } else if all.isEmpty {
            loading = true
            recompute()
        }
    }

    private func apply(_ result: Result<[FileItem], Error>, _ dir: String, fromMemory: Bool = false) {
        // Nothing changed since the list shown from memory.
        if !fromMemory, shownFromMemory, case .success(let items) = result, items == all { shownFromMemory = false; return }
        shownFromMemory = fromMemory
        loading = false
        switch result {
        case .success(let items):
            message = nil
            all = items
            Listings.shared.keep(dir, sortOrder(dir), items)
            if !fromMemory { fillSizes() }
            let names = Set(items.lazy.map(\.name))
            tabs[activeTab].marks.formIntersection(names)
            let watched = folder
            onEmpty = nil
            if watcher == nil || watchedPath != watched {
                watchedPath = watched
                watcher = DirectoryWatcher(path: watched) { [weak self] in self?.folderChanged() }
            }
        case .failure(let error):
            all = []
            let e = error as? FileError
            if e?.code == ENOENT || e?.code == ENOTDIR {
                let up = Paths.nearestExisting(dir)
                if up != dir { navigate(up, history: .none); return }
            }
            if e?.isPermission == true, Trash.root(of: dir) != nil {
                message = "macOS keeps the Trash private until you allow this app to see it. Turn on Full Disk Access for Volet, then reopen it."
                onEmpty = ("Press ↩ to open that setting.", { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!) })
                recompute()
                return
            }
            message = e?.isPermission == true
                ? "macOS isn’t letting Volet read this folder. Allow it in System Settings › Privacy & Security › Full Disk Access."
                : error.localizedDescription
        }
        var fs = statfs()
        if statfs(folder, &fs) == 0, fs.f_blocks > 0 {
            let free = Int64(fs.f_bavail) * Int64(fs.f_bsize)
            freeSpace = "\(Format.size(free)) free"
            volume = "\(fs.f_fsid.val.0),\(fs.f_fsid.val.1)"
        }
        recompute()
    }
    private var watchedPath = ""
    private var shownFromMemory = false

    /// Reads the folder under the cursor ahead of time, so even a huge one opens at once.
    private func loadAhead() {
        ahead?.cancel()
        guard archive == nil, let item = current, item.isBrowsable, !item.isSymlink, !item.isDataless else { return }
        // Not where merely looking could bring up a permission question, or wake a slow disk.
        guard path != Store.home, path != "/", !path.hasPrefix("/Volumes") else { return }
        let dir = Paths.join(path, item.name), sort = sortOrder(dir)
        guard Listings.shared.recall(dir, sort) == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard self?.currentPath == dir else { return }
            DispatchQueue.global(qos: .utility).async {
                guard var items = try? DirectoryLoader.load(dir) else { return }
                FolderSizes.apply(to: &items, in: dir)
                sort.sort(&items)
                DispatchQueue.main.async { Listings.shared.keep(dir, sort, items) }
            }
        }
        ahead = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }
    private var ahead: DispatchWorkItem?

    private func folderChanged() {
        // Leave the list still while a name is being edited.
        if renameField != nil { changedDuringRename = true; return }
        reload()
    }
    private var changedDuringRename = false

    func resort() {
        rememberCursor()
        sortOrder(path).sort(&all)
        recompute()
    }

    /// Shows sizes as they come in. The order only changes once all are known.
    func sizesChanged(done: Bool) {
        guard archive == nil else { return }
        FolderSizes.apply(to: &all, in: path)
        if done, renameField == nil, sortOrder(path).field == .size { resort() } else { redraw() }
        delegate?.paneRedrawn(self)
    }
    // MARK: Folders on servers

    /// Shows what is already known at once, and reads the folder in the background. The load is the
    /// folder's own: it goes on if this pane moves elsewhere.
    private func loadRemote(_ server: Servers.Mount) {
        let folders = Servers.shared.folders, again = reloading
        watcher = nil
        onEmpty = nil
        message = nil
        if let known = folders.listing(path) {
            if all.isEmpty || remoteDate != known.loaded { show(known) }
            // Fresh enough when just coming back, the more so where reading takes long. A reload always reads again.
            if !again, -known.loaded.timeIntervalSinceNow < min(60, max(3, known.took * 3)) { return }
        } else if all.isEmpty { loading = true; freeSpace = ""; recompute() }
        folders.load(path, server: server.path, again: again)
        startWaiting()
    }
    func remoteEvent(_ event: RemoteFolders.Event) {
        switch event {
        case .partial(let items):
            // While refreshing, the full list stays up until the new one is complete.
            guard loading || partial else { status.needsDisplay = true; return }
            loading = false
            partial = true
            fill(items)
        case .done(let l):
            if Servers.shared.folders.progress(path) == nil { stopWaiting() }
            show(l)
        case .failed(let error):
            stopWaiting()
            loading = false
            partial = false
            all = []
            message = (error as? FileError)?.isPermission == true ? "The server doesn’t let you open this folder." : error.localizedDescription + "."
            onEmpty = ("Press ↩ to try again.", { [weak self] in self?.reload() })
            recompute()
        }
    }
    private func show(_ l: RemoteFolders.Listing) {
        loading = false
        message = nil
        freeSpace = l.free.map { "\(Format.size($0.bytes)) free" } ?? ""
        volume = Servers.shared.mount(of: path)?.path ?? ""
        remoteDate = l.loaded
        let names = Set(l.items.lazy.map(\.name))
        if !tabs[activeTab].marks.isSubset(of: names) { tabs[activeTab].marks.formIntersection(names) }
        partial = false
        fill(l.items)
    }
    private func fill(_ items: [FileItem]) {
        var items = items
        sortOrder(path).sort(&items)
        guard items != all || items.isEmpty else { status.needsDisplay = true; return }
        // A name being edited keeps its row.
        if renameField != nil { changedDuringRename = true; return }
        all = items
        recompute()
    }
    private var remoteDate: Date?, partial = false, reloading = false
    /// What ↩ does when there is nothing to list.
    private(set) var onEmpty: (hint: String, run: () -> Void)?
    /// Keeps the bar and the words about it up to date while a server is being waited for.
    private var waiting: Timer?
    private func startWaiting() {
        loadingBar.isOn = true
        guard waiting == nil else { return }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.superview == nil { self.stopWaiting(); return }
            if Servers.shared.folders.progress(self.path) == nil { self.stopWaiting() }
            self.status.needsDisplay = true
            if self.loading { self.showEmptyMessage() }
        }
        RunLoop.main.add(t, forMode: .common)
        waiting = t
    }
    private func stopWaiting() {
        waiting?.invalidate()
        waiting = nil
        loadingBar.isOn = false
        partial = false
        status.needsDisplay = true
    }
    /// “Loading… 3,200 items”, and plain words when the server goes quiet.
    private var waitingText: String? {
        guard waiting != nil, let p = Servers.shared.folders.progress(path) else { return nil }
        let quiet = -p.lastNews.timeIntervalSinceNow
        if quiet > 8 { return "\(Servers.shared.mount(of: path)?.name ?? "The server") hasn’t answered for \(Int(quiet)) s" }
        if !loading && !partial { return "Updating…" }
        return "Loading…" + (p.count > 0 ? " \(Format.count(p.count, "item")) so far" : "")
    }
    private func showEmptyMessage() {
        let text = emptyMessage
        emptyLabel.stringValue = text ?? ""
        emptyLabel.isHidden = text == nil
    }
    private let loadingBar = LoadingBar(frame: .zero)

    /// Has missing sizes worked out, once the folder has been on screen for a moment.
    func fillSizes() {
        filling?.cancel()
        guard !Access.isHeld, archive == nil, Servers.shared.mount(of: path) == nil, !FolderSizes.shared.filling.contains(path) else { return }
        let without = FolderSizes.shared.without[path] ?? [], names = unmeasured.filter { !without.contains($0) }, dir = path
        guard !names.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.path == dir else { return }
            FolderSizes.shared.fill(dir, names)
            self.redrawRows()
        }
        filling = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }
    private var filling: DispatchWorkItem?
    var unmeasured: [String] { all.filter { $0.isDirectory && !$0.isMeasured && !$0.isSymlink && !$0.isDataless }.map(\.name) }

    /// Folders whose size can be worked out: those marked or under the cursor, or all of them.
    func measurable(all every: Bool) -> [String] {
        let chosen = every ? visible.map { all[$0] } : marks.isEmpty ? current.map { [$0] } ?? [] : all.filter { marks.contains($0.name) }
        return chosen.filter { $0.isDirectory && !$0.isDataless && !(every && $0.isSymlink) }.map { Paths.join(path, $0.name) }
    }
    /// What the targets add up to, as far as known.
    var targetSize: Int64 { marks.isEmpty ? current?.size ?? 0 : all.reduce(0) { marks.contains($1.name) ? $0 + $1.size : $0 } }

    /// Applies hidden-file setting and filter, then puts the cursor back by name.
    func recompute(keepCursor: Bool = true) {
        let showHidden = Store.shared.state.showHidden
        if !showHidden, !marks.isEmpty {
            for i in all where i.isHidden { tabs[activeTab].marks.remove(i.name) }
        }
        if tokens.isEmpty {
            visible = all.indices.filter { showHidden || !all[$0].isHidden }
        } else {
            var hits: [(score: Int, i: Int)] = []
            for i in all.indices where showHidden || !all[i].isHidden {
                var total = 0, ok = true
                for t in tokens {
                    guard let s = Matcher.score(t, all[i].key) else { ok = false; break }
                    total += s
                }
                if ok { hits.append((total / tokens.count / 100, i)) }
            }
            // Looser initials-style matches only matter when nothing contains the text.
            if hits.contains(where: { $0.score >= 5 }) { hits.removeAll { $0.score < 5 } }
            hits.sort { $0.score != $1.score ? $0.score > $1.score : $0.i < $1.i }
            visible = hits.map(\.i)
        }
        var row = keepCursor ? cursor : 0
        if keepCursor, let name = tabs[activeTab].cursorName {
            if let found = visible.firstIndex(where: { all[$0].name == name }) { row = found }
            else if all.isEmpty == false, cursorPath != path { row = 0 }
        } else if cursorPath != path { row = 0 }
        if !all.isEmpty { cursorPath = path }
        cursor = max(0, min(visible.count - 1, row))
        anchor = nil
        applyMode()
        // Rows draw whatever is at their position, so they are kept rather than rebuilt.
        table.noteNumberOfRowsChanged()
        syncSelection()
        if let c = centering, current?.name == c { centerCursor() } else { scrollToCursor() }
        if !loading { centering = nil }
        showEmptyMessage()
        redraw()
        delegate?.paneCursorMoved(self)
        loadAhead()
        showArrived()
    }
    private var cursorPath = ""

    // MARK: Tabs

    func newTab() {
        rememberCursor()
        var t = Tab(path: path)
        t.cursorName = tabs[activeTab].cursorName
        tabs.insert(t, at: activeTab + 1)
        switchTo(activeTab + 1)
    }
    func closeTab() -> Bool {
        guard tabs.count > 1 else { return false }
        endRename()
        var t = tabs
        t.remove(at: activeTab)
        set(t, active: activeTab)
        switchTo(activeTab)
        return true
    }
    func closeTab(_ i: Int) {
        guard tabs.count > 1, tabs.indices.contains(i) else { return }
        if i == activeTab { _ = closeTab(); return }
        var t = tabs
        t.remove(at: i)
        set(t, active: i < activeTab ? activeTab - 1 : activeTab)
        redraw()
        delegate?.paneChanged(self)
    }
    func selectTab(_ i: Int) {
        guard tabs.indices.contains(i), i != activeTab else { return }
        rememberCursor()
        switchTo(i)
    }
    func cycleTab(_ by: Int) { selectTab((activeTab + by + tabs.count) % tabs.count) }
    private func switchTo(_ i: Int) {
        endRename()
        activeTab = i
        all = []
        cursor = 0
        setFilterText("")
        needsLayout = true
        load()
        delegate?.paneChanged(self)
    }
    /// Shows other tabs, and gives back those that were there.
    @discardableResult func replaceTabs(_ t: [Tab], active i: Int) -> (tabs: [Tab], active: Int) {
        rememberCursor()
        endRename()
        let old = (tabs, activeTab)
        set(t, active: min(max(i, 0), t.count - 1))
        switchTo(activeTab)
        return old
    }
    /// Exchanges all tabs with another pane.
    func swapContents(with other: PaneView) {
        rememberCursor(); other.rememberCursor()
        endRename(); other.endRename()
        let mine = (tabs, activeTab), theirs = (other.tabs, other.activeTab)
        // How things are shown goes with them.
        (sorts, other.sorts) = (other.sorts, sorts)
        (narrowColumn, other.narrowColumn) = (other.narrowColumn, narrowColumn)
        set(theirs.0, active: theirs.1); other.set(mine.0, active: mine.1)
        switchTo(activeTab); other.switchTo(other.activeTab)
    }

    // MARK: Cursor and marks

    private func syncSelection() {
        // Keeps VoiceOver in step with our own cursor.
        table.selectRowIndexes(visible.isEmpty ? [] : [cursor / perRow], byExtendingSelection: false)
    }

    func moveCursor(to row: Int, extend: Bool = false) {
        guard !visible.isEmpty else { return }
        let target = max(0, min(visible.count - 1, row))
        if extend {
            if anchor == nil { anchor = cursor; marksBeforeRange = marks }
            let a = anchor!
            let range = min(a, target)...max(a, target)
            tabs[activeTab].marks = marksBeforeRange.union(range.map { all[visible[$0]].name })
        } else { anchor = nil }
        cursor = target
        centering = nil
        tabs[activeTab].cursorName = current?.name
        syncSelection()
        scrollToCursor()
        redrawRows()
        status.needsDisplay = true
        delegate?.paneCursorMoved(self)
        loadAhead()
    }

    func toggleMark(advance: Bool) {
        guard let name = current?.name else { return }
        if tabs[activeTab].marks.remove(name) == nil { tabs[activeTab].marks.insert(name) }
        anchor = nil
        if advance { moveCursor(to: cursor + 1) } else { redraw() }
    }
    func markAll() {
        let names = Set(visible.map { all[$0].name })
        tabs[activeTab].marks = names.isSubset(of: marks) ? marks.subtracting(names) : marks.union(names)
        redraw()
    }
    func invertMarks() {
        tabs[activeTab].marks = marks.symmetricDifference(visible.map { all[$0].name })
        redraw()
    }
    func clearMarks() { tabs[activeTab].marks = []; anchor = nil; redraw() }

    /// For area selection. The cursor follows without scrolling the list.
    func setMarks(_ names: Set<String>, cursor row: Int?) {
        tabs[activeTab].marks = names
        anchor = nil
        if let row, row != cursor { cursor = row; tabs[activeTab].cursorName = current?.name; syncSelection(); delegate?.paneCursorMoved(self) }
        redraw()
    }

    /// The icon and name of an item, as opposed to the empty space beside them.
    func contentRect(of index: Int) -> NSRect {
        let r = rect(of: index)
        guard mode == .list, let item = item(index) else { return r.insetBy(dx: max(6, (r.width - iconSize - 24) / 2), dy: 7) }
        return NSRect(x: 8, y: r.minY, width: min(36 + textWidth(item.name, Theme.name), columnLayout(r.width).nameEnd - 12), height: r.height)
    }

    func refreshOverlay() {
        overlay.isHidden = mouse.area == nil && mouse.drop == nil
        overlay.needsDisplay = true
    }
    private func drawOverlay() {
        func box(_ r: NSRect, _ radius: CGFloat, _ width: CGFloat, _ fill: CGFloat) {
            let b = NSBezierPath(roundedRect: r.insetBy(dx: width / 2, dy: width / 2), xRadius: radius, yRadius: radius)
            b.lineWidth = width
            Theme.match.withAlphaComponent(fill).setFill(); b.fill()
            Theme.match.setStroke(); b.stroke()
        }
        if let a = mouse.area { box(convert(a, from: table).intersection(scroll.frame), 2, 1, 0.14) }
        switch mouse.drop {
        case .folder: box(scroll.frame, 4, 2, 0.06)
        case .item(let i): box(convert(rect(of: i), from: table).intersection(scroll.frame).insetBy(dx: 2, dy: 0), 5, 2, 0.18)
        case .crumb(let p): if let c = crumbs.first(where: { $0.1 == p }) { box(convert(c.0, from: pathBar).insetBy(dx: -5, dy: 4), 5, 2, 0.18) }
        case .tab(let i): box(convert(tabRect(i), from: tabBar), 4, 2, 0.18)
        case nil: break
        }
    }
    private func tab(at p: NSPoint) -> Int? { tabs.indices.first { tabRect($0).contains(p) } }
    /// The last stretch of the bar holds the "+".
    private func tabRect(_ i: Int) -> NSRect {
        let w = (tabBar.bounds.width - 30) / CGFloat(tabs.count)
        return NSRect(x: CGFloat(i) * w, y: 0, width: w, height: tabBar.bounds.height)
    }
    private func closeBox(_ i: Int) -> NSRect { let r = tabRect(i); return NSRect(x: r.maxX - 22, y: r.midY - 8, width: 16, height: 16) }
    private func crumb(at p: NSPoint) -> String? { crumbs.first { $0.0.insetBy(dx: -4, dy: -10).contains(p) }?.1 }

    func sortMenu() -> NSMenu {
        let m = NSMenu(), now = sortOrder(path).field
        m.autoenablesItems = false
        m.allowsContextMenuPlugIns = false
        for (title, field, action) in [("Name", SortField.name, Action.sortName), ("Date Modified", .modified, .sortModified), ("Size", .size, .sortSize), ("Type", .kind, .sortKind)] {
            m.addItem(ClosureItem(title, checked: now == field) { [weak self] in self?.delegate?.perform(action) })
        }
        return m
    }

    func openCurrent() {
        guard let item = current, let p = currentPath else { onEmpty?.run(); return }
        if canEnter(item) { navigate(p) } else { delegate?.perform(.open) }
    }

    // MARK: Typing

    private func setFilterText(_ s: String) {
        filter = s
        tokens = Matcher.tokens(s)
    }
    func setFilter(_ s: String) {
        let wasEmpty = filter.isEmpty
        if wasEmpty { rememberCursor(); beforeFilter = current?.name }
        setFilterText(s)
        if s.isEmpty { tabs[activeTab].cursorName = current?.name ?? beforeFilter }
        recompute(keepCursor: s.isEmpty)
        if !s.isEmpty { tabs[activeTab].cursorName = current?.name }
    }
    private var beforeFilter: String?

    func handleKey(_ e: NSEvent) -> Bool {
        mouse.clicked = false
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        let shift = mods.contains(.shift)
        if let action = Action.functionKeys[e.keyCode] { delegate?.perform(action); return true }
        if mods.contains(.command) || mods.contains(.control) { return false }
        let page = max(1, Int(scroll.contentView.bounds.height / table.rowHeight) - 1) * perRow, grid = mode != .list
        let option = mods.contains(.option)
        switch e.keyCode {
        case 125: moveCursor(to: option ? visible.count - 1 : down(), extend: shift)
        case 126: moveCursor(to: option ? 0 : cursor >= perRow ? cursor - perRow : cursor, extend: shift)
        case 121: moveCursor(to: cursor + page, extend: shift)
        case 116: moveCursor(to: cursor - page, extend: shift)
        case 115: moveCursor(to: 0, extend: shift)
        case 119: moveCursor(to: visible.count - 1, extend: shift)
        case 123 where grid: moveCursor(to: cursor - 1, extend: shift)
        case 124 where grid: moveCursor(to: cursor + 1, extend: shift)
        case 123: goParent()
        case 124: if let i = current, canEnter(i) { openCurrent() } else { NSSound.beep() }
        case 36, 76: openCurrent()
        case 48: delegate?.cyclePane(shift ? -1 : 1)
        case 49: if shift { toggleMark(advance: true) } else { delegate?.perform(.preview) }
        case 51: if filter.isEmpty { goParent() } else { setFilter(String(filter.dropLast())) }
        case 53:
            if collapsePath() {} else if !filter.isEmpty { setFilter("") } else if !marks.isEmpty { clearMarks() } else { delegate?.paneEscaped(self) }
        default:
            guard let chars = e.characters, let u = chars.unicodeScalars.first, u.value >= 32, u.value != 127, !(0xF700...0xF8FF).contains(u.value) else { return false }
            if chars == "/" || chars == "~", filter.isEmpty { delegate?.perform(.goTo); return true }
            if chars == "?", filter.isEmpty { delegate?.perform(.shortcuts); return true }
            setFilter(filter + chars)
        }
        return true
    }

    // MARK: Rename in place

    func beginRename() {
        guard let item = current, renameField == nil else { return }
        scrollToCursor()
        let f = KeyField.plain(font: Theme.name)
        f.stringValue = item.name
        f.drawsBackground = true
        f.backgroundColor = Theme.panel
        f.delegate = self
        // Sits above the list rather than inside it, so VoiceOver can reach it.
        let cell = convert(rect(of: cursor), from: table)
        if mode == .list {
            f.frame = NSRect(x: 36, y: cell.minY + 4, width: max(120, columnLayout(bounds.width).nameEnd - 44), height: 18)
        } else {
            f.alignment = .center
            f.frame = NSRect(x: cell.minX + 6, y: cell.minY + 14 + iconSize, width: cell.width - 12, height: 18)
        }
        f.setAccessibilityLabel("New name")
        addSubview(f)
        renameField = f
        renameName = item.name
        window?.makeFirstResponder(f)
        let stem = item.isBrowsable ? item.name : (item.name as NSString).deletingPathExtension
        f.currentEditor()?.selectedRange = NSRange(location: 0, length: (stem as NSString).length)
    }
    private func endRename(refocus: Bool = true) {
        guard let f = renameField else { return }
        renameField = nil
        f.delegate = nil
        f.removeFromSuperview()
        if refocus { focus() }
        if changedDuringRename { changedDuringRename = false; reload() }
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(insertNewline(_:)) || sel == #selector(insertTab(_:)) {
            let new = control.stringValue, old = renameName
            endRename()
            if new != old { delegate?.renameItem(Paths.join(path, old), to: new) }
            return true
        }
        if sel == #selector(cancelOperation(_:)) { endRename(); return true }
        return false
    }
    func controlTextDidEndEditing(_ obj: Notification) {
        // Focus went elsewhere: abandon the edit and leave focus where it went.
        guard let ending = renameField else { return }
        DispatchQueue.main.async { if self.renameField === ending { self.endRename(refocus: false) } }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { (visible.count + perRow - 1) / perRow }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { true }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("row")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? DrawnView ?? {
            let c = DrawnView()
            c.identifier = id
            c.setAccessibilityElement(true)
            c.setAccessibilityRole(.staticText)
            c.onDraw = { [weak self, weak c] b in
                guard let self, let c else { return }
                let row = self.table.row(for: c)
                self.mode == .list ? self.drawRow(row, b) : self.drawGridRow(row, b)
            }
            return c
        }()
        describe(cell, row)
        cell.needsDisplay = true
        return cell
    }

    /// A grid row speaks the item under the cursor, or else everything in it.
    private func describe(_ cell: NSView, _ row: Int) {
        func label(_ i: FileItem) -> String { i.name + (i.isBrowsable ? ", folder" : "") + (marks.contains(i.name) ? ", marked" : "") }
        if cursor / perRow == row, let i = current { cell.setAccessibilityLabel(label(i)); return }
        cell.setAccessibilityLabel((row * perRow..<(row + 1) * perRow).compactMap { item($0).map(label) }.joined(separator: "; "))
    }

    // MARK: Grid
    // Each table row holds several items, so scrolling, reuse and keyboard focus are shared with the list.

    private var mode: ViewMode { Store.shared.view(path).mode }
    private var iconSize: CGFloat { mode == .big ? 144 : 56 }
    private(set) var perRow = 1

    private func applyMode() {
        let minWidth: CGFloat = mode == .big ? 180 : 108
        perRow = mode == .list ? 1 : max(1, Int(scroll.bounds.width / minWidth))
        let height = mode == .list ? Theme.rowHeight : iconSize + 54
        if table.rowHeight != height { table.rowHeight = height }
    }
    func viewChanged() {
        rememberCursor()
        recompute()
    }
    /// The item to put in the middle once the folder is read, such as the folder just left.
    private var centering: String?
    private func centerCursor() {
        guard !visible.isEmpty else { return }
        table.tile()
        let row = table.rect(ofRow: cursor / perRow), clip = scroll.contentView
        let y = max(0, min(table.frame.height - clip.bounds.height, row.midY - clip.bounds.height / 2))
        clip.scroll(to: NSPoint(x: 0, y: y.rounded()))
        scroll.reflectScrolledClipView(clip)
    }
    private func scrollToCursor() { if !visible.isEmpty { table.scrollRowToVisible(cursor / perRow) } }

    /// One row down; from the row above a short last row, the last item.
    private func down() -> Int {
        let next = cursor + perRow
        return next < visible.count ? next : cursor / perRow < (visible.count - 1) / perRow ? visible.count - 1 : cursor
    }
    private func rect(of index: Int) -> NSRect {
        let r = table.rect(ofRow: index / perRow), w = r.width / CGFloat(perRow)
        return NSRect(x: CGFloat(index % perRow) * w, y: r.minY, width: w, height: r.height)
    }
    func index(at p: NSPoint) -> Int? {
        let row = table.row(at: p)
        guard row >= 0 else { return nil }
        let i = row * perRow + min(perRow - 1, max(0, Int(p.x / (table.bounds.width / CGFloat(perRow)))))
        return i < visible.count ? i : nil
    }

    private func drawGridRow(_ row: Int, _ b: NSRect) {
        let w = b.width / CGFloat(perRow)
        for c in 0..<perRow {
            let index = row * perRow + c
            guard let item = item(index) else { return }
            let cell = NSRect(x: CGFloat(c) * w, y: 0, width: w, height: b.height).insetBy(dx: 4, dy: 3)
            let marked = marks.contains(item.name), onCursor = index == cursor, white = onCursor && isActive
            let shape = NSBezierPath(roundedRect: cell, xRadius: 8, yRadius: 8)
            if onCursor { (isActive ? Theme.cursor : Theme.cursorInactive).setFill(); shape.fill() }
            else if marked { Theme.markFill.setFill(); shape.fill() }
            if marked {
                let ring = NSBezierPath(roundedRect: cell.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
                ring.lineWidth = 2
                Theme.mark.setStroke(); ring.stroke()
            }
            let fade: CGFloat = item.isHidden ? 0.55 : 1
            let box = NSRect(x: cell.midX - iconSize / 2, y: cell.minY + 7, width: iconSize, height: iconSize)
            let image = Icons.shared.icon(item, path: Paths.join(path, item.name), size: iconSize, onDisk: archive == nil)
            if image.accessibilityDescription == Icons.thumbnailMark, image.size.width > 0, image.size.height > 0 {
                let k = min(iconSize / image.size.width, iconSize / image.size.height, 1)
                let size = NSSize(width: image.size.width * k, height: image.size.height * k)
                let r = NSRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height)
                let frame = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
                NSGraphicsContext.saveGraphicsState()
                frame.addClip()
                image.drawFitted(in: r, alpha: fade)
                NSGraphicsContext.restoreGraphicsState()
                Theme.faint.withAlphaComponent(0.35).setStroke()
                frame.lineWidth = 1
                frame.stroke()
            } else { image.drawFitted(in: box, alpha: fade) }
            drawCaption(item.name, in: NSRect(x: cell.minX + 5, y: box.maxY + 4, width: cell.width - 10, height: 33),
                        color: white ? .white : marked ? Theme.mark : Theme.text.withAlphaComponent(fade), highlightColor: white ? .white : Theme.match)
        }
    }

    /// Up to two centred lines under an icon.
    private func drawCaption(_ name: String, in rect: NSRect, color: NSColor, highlightColor: NSColor) {
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        p.lineBreakMode = .byWordWrapping
        let a = NSMutableAttributedString(string: name, attributes: [.font: Theme.small, .foregroundColor: color, .paragraphStyle: p])
        for r in tokens.isEmpty ? [] : Matcher.highlights(tokens, in: name) where NSMaxRange(r) <= a.length {
            a.addAttributes([.foregroundColor: highlightColor, .font: Theme.smallBold], range: r)
        }
        a.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    // MARK: Drawing

    private struct ColumnLayout {
        /// Each column's text goes from `x` to `end`.
        var nameEnd: CGFloat, columns: [(field: SortField, x: CGFloat, end: CGFloat)], moreX: CGFloat?
    }
    /// Size and date when there's room. Otherwise the column that was picked, and “…” to pick another.
    private func columnLayout(_ w: CGFloat) -> ColumnLayout {
        if w > 430 { return ColumnLayout(nameEnd: w - 214, columns: [(.size, w - 214, w - 150), (.modified, w - 134, w - 8)], moreX: nil) }
        guard w > 220 else { return ColumnLayout(nameEnd: w, columns: [], moreX: nil) }
        let field = narrowColumn, end = w - 28, x = end - (field == .modified ? 104 : 64)
        // The name keeps some room; “…” stays, to pick a narrower column.
        guard x >= 120 else { return ColumnLayout(nameEnd: end, columns: [], moreX: end + 2) }
        return ColumnLayout(nameEnd: x, columns: [(field, x, end)], moreX: end + 2)
    }
    func columnMenu() -> NSMenu {
        let m = NSMenu(), now = narrowColumn
        m.autoenablesItems = false
        m.allowsContextMenuPlugIns = false
        for (title, field) in [("Size", SortField.size), ("Date Modified", .modified), ("Type", .kind)] {
            m.addItem(ClosureItem(title, checked: now == field) { [weak self] in
                guard let self else { return }
                self.narrowColumn = field
                Store.shared.state.narrowColumn = field
                self.delegate?.columnsChanged()
            })
        }
        return m
    }

    private func drawRow(_ row: Int, _ b: NSRect) {
        guard let item = item(row) else { return }
        let marked = marks.contains(item.name)
        let onCursor = row == cursor
        if onCursor { fillRow(b, isActive ? Theme.cursor : Theme.cursorInactive) }
        else {
            // Only where the eye has far to go from a name to its date.
            if row % 2 == 1, b.width > 430 { fillRow(b, Theme.stripe) }
            if marked { fillRow(b, Theme.markFill) }
        }
        if marked { Theme.mark.setFill(); NSBezierPath(roundedRect: NSRect(x: 5, y: 4, width: 3, height: b.height - 8), xRadius: 1.5, yRadius: 1.5).fill() }
        let white = onCursor && isActive
        let fade: CGFloat = item.isHidden ? 0.55 : 1
        let icon = Icons.shared.icon(item, path: Paths.join(path, item.name), onDisk: archive == nil)
        (white ? Glyphs.onSelection(icon) : icon).drawFitted(in: NSRect(x: 12, y: (b.height - 18) / 2, width: 18, height: 18), alpha: fade)
        let l = columnLayout(b.width)
        let nameColor = white ? NSColor.white : marked ? Theme.mark : Theme.text.withAlphaComponent(fade)
        let detailColor = white ? NSColor.white.withAlphaComponent(0.85) : Theme.dim.withAlphaComponent(fade)
        drawText(item.name, in: NSRect(x: 38, y: 0, width: l.nameEnd - 46, height: b.height), font: Theme.name, color: nameColor, mode: .byTruncatingMiddle,
                 highlight: tokens.isEmpty ? [] : Matcher.highlights(tokens, in: item.name), highlightColor: white ? .white : Theme.match)
        for c in l.columns {
            let s: String
            switch c.field {
            case .size: s = sizeText(item)
            case .kind: s = item.isBrowsable ? "Folder" : item.ext.isEmpty ? "–" : item.ext
            default: s = Format.date(item.modified)
            }
            drawText(s, in: NSRect(x: c.x, y: 0, width: c.end - c.x, height: b.height), font: Theme.detail, color: detailColor, align: rightAligned(c.field, b.width) ? .right : .left)
        }
    }
    /// Dates line up on the left when they have a column of their own at the edge.
    private func rightAligned(_ f: SortField, _ w: CGFloat) -> Bool { f != .modified || w <= 430 }
    private func sizeText(_ item: FileItem) -> String {
        let sizes = FolderSizes.shared
        return item.isDirectory && (!item.isMeasured && !item.isSymlink && sizes.filling.contains(path)
                || !sizes.measuring.isEmpty && sizes.measuring.contains(Paths.join(path, item.name))) ? "…"
                : item.isDataless ? "in cloud" : item.isDirectory && !item.isMeasured ? "–" : Format.size(item.size)
    }

    private func line(_ b: NSRect, y: CGFloat) { Theme.border.setFill(); NSRect(x: 0, y: y, width: b.width, height: 1).fill() }

    private func drawTabs(_ b: NSRect) {
        Theme.chrome.setFill(); b.fill()
        let w = tabRect(0).width, rest = b.width - w * CGFloat(tabs.count)
        Theme.border.setFill(); NSRect(x: b.width - rest, y: b.maxY - 1, width: rest, height: 1).fill()
        drawText("+", in: NSRect(x: b.width - rest, y: -1, width: rest, height: b.height), font: .systemFont(ofSize: 16), color: Theme.dim, align: .center)
        for (i, t) in tabs.enumerated() {
            let r = tabRect(i)
            if i == activeTab {
                Theme.background.setFill(); r.fill()
            } else { Theme.border.setFill(); NSRect(x: r.minX, y: b.maxY - 1, width: w, height: 1).fill() }
            if i > 0 { Theme.border.setFill(); NSRect(x: r.minX, y: 0, width: 1, height: b.height).fill() }
            if tabs.count > 1, w > 60 { drawClose(in: closeBox(i), beside: Theme.small, size: 6, color: Theme.faint) }
            drawText(title(t.path), in: r.insetBy(dx: tabs.count > 1 ? 22 : 10, dy: 0), font: i == activeTab ? Theme.smallBold : Theme.small,
                     color: i == activeTab ? Theme.text : Theme.dim, align: .center, mode: .byTruncatingMiddle)
        }
        line(b, y: 0)
    }
    func title(_ p: String) -> String {
        if let t = Trash.root(of: p), t == p { return t == Trash.folder ? "Trash" : t.hasPrefix("/Volumes/") ? "Trash on \(Paths.name(Paths.parent(Paths.parent(t))))" : "iCloud Trash" }
        return p == Store.home ? "Home" : p == ICloud.drive ? ICloud.name : p == "/" ? "/" : Paths.name(p)
    }
    /// Said of the item under the cursor while in the Trash.
    private var trashOrigin: String? {
        guard Trash.root(of: path) == path, let p = currentPath, let from = delegate?.origin(inTrash: p) else { return nil }
        return "From \(Paths.abbreviate(Paths.parent(from), home: Store.home))"
    }

    private struct PathPart { let title: String, path: String, width: CGFloat }
    private static let pathGap: CGFloat = 18
    /// Draws folders in a row with "›" between them. Gives back where the row ends.
    @discardableResult private func drawParts(_ parts: [PathPart], from start: CGFloat, to end: CGFloat = .infinity, _ b: NSRect) -> CGFloat {
        var x = start
        for (i, part) in parts.enumerated() {
            if i > 0 { drawText("›", in: NSRect(x: x, y: 0, width: Self.pathGap, height: b.height), font: Theme.name, color: Theme.faint, align: .center); x += Self.pathGap }
            let r = NSRect(x: x, y: 0, width: min(part.width, end - x), height: b.height)
            drawText(part.title, in: r, font: Theme.name, color: Theme.faint, mode: .byTruncatingMiddle)
            crumbs.append((r, part.path))
            x += r.width
        }
        return x
    }

    private func drawPath(_ b: NSRect) {
        Theme.background.setFill(); b.fill()
        var room = b.width, tips: [(rect: NSRect, text: String)] = []
        if delegate?.canClosePane == true {
            let box = NSRect(x: b.width - 28, y: 0, width: 20, height: b.height)
            drawClose(in: box, beside: Theme.name, size: 7, color: Theme.dim)
            tips.append((NSRect(x: box.minX, y: 0, width: 28, height: b.height), "\(Action.closePane.spec.title)  \(Action.closePane.shortcut)"))
            room -= 22
        }
        if isTarget {
            let box = NSRect(x: room - 28, y: 0, width: 18, height: b.height)
            Glyphs.image("tray.and.arrow.down", Theme.dim, tone: "dim").drawFitted(in: box)
            tips.append((box.insetBy(dx: -5, dy: 0), "Copy and move land here"))
            room -= 26
        }
        var parts: [PathPart] = []
        func add(_ title: String, _ p: String) { parts.insert(PathPart(title: title, path: p, width: textWidth(title, p == path ? Theme.nameBold : Theme.name) + 2), at: 0) }
        var p = path
        while true {
            if Trash.root(of: p) == p { add(title(p), p); break }
            if let m = Servers.shared.mount(of: p), m.path == p { add(m.name, p); break }
            if p == Store.home { add(p == path ? "Home" : "~", p); break }
            if p == ICloud.drive { add(ICloud.name, p); break }
            if p == "/" { add("/", p); break }
            add(Paths.name(p), p)
            p = Paths.parent(p)
        }
        crumbs = []
        pathMore = nil
        // The folder's name comes first, being what tells panes apart, then where it is.
        let name = parts.removeLast(), nameBox = NSRect(x: 14, y: 0, width: min(name.width, max(40, room - 26)), height: b.height)
        drawText(name.title, in: nameBox, font: Theme.nameBold, color: isActive ? Theme.text : Theme.dim, mode: .byTruncatingMiddle)
        crumbs.append((nameBox, name.path))
        let start = nameBox.maxX + 12, end = room - 12
        func total() -> CGFloat { parts.reduce(-Self.pathGap) { $0 + $1.width + Self.pathGap } }
        let whole = total()
        if expandedPath != path || whole <= end - start { expandedPath = nil }
        if expandedPath != nil {
            // All of it, sliding under both ends of its room.
            let shown = NSRect(x: start, y: 0, width: max(0, end - start), height: b.height), named = crumbs
            pathOverflow = max(0, whole - shown.width)
            pathScroll = max(0, min(pathOverflow, pathScroll))
            NSGraphicsContext.saveGraphicsState()
            shown.clip()
            drawParts(parts, from: start - pathScroll, b)
            crumbs = named + crumbs.dropFirst().compactMap { let seen = $0.0.intersection(shown); return seen.width > 3 ? (seen, $0.1) : nil }
            let fade = NSGradient(starting: Theme.background, ending: Theme.background.withAlphaComponent(0))
            if pathScroll > 0 { fade?.draw(in: NSRect(x: shown.minX, y: 0, width: 26, height: b.height), angle: 0) }
            if pathScroll < pathOverflow { fade?.draw(in: NSRect(x: shown.maxX - 26, y: 0, width: 26, height: b.height), angle: 180) }
            NSGraphicsContext.restoreGraphicsState()
        } else if !parts.isEmpty {
            // Middle folders go until the path fits, the far ones first.
            var hidden = false, x = start
            while parts.count > 1, total() + (hidden ? 32 : 0) > end - start { parts.remove(at: parts.count > 2 ? 1 : 0); hidden = true }
            let first = parts.count > 1 ? [parts.removeFirst()] : []
            if hidden {
                if !first.isEmpty { x = drawParts(first, from: x, b); drawText("›", in: NSRect(x: x, y: 0, width: Self.pathGap, height: b.height), font: Theme.name, color: Theme.faint, align: .center); x += Self.pathGap }
                if end - x > 14 {
                    let dots = NSRect(x: x - 2, y: 0, width: 16, height: b.height)
                    drawText("…", in: dots, font: Theme.name, color: Theme.dim, align: .center)
                    pathMore = dots.insetBy(dx: -5, dy: 0)
                    tips.append((dots.insetBy(dx: -5, dy: 0), Paths.abbreviate(path, home: Store.home)))
                    x = dots.maxX - 2
                }
                if end - x > 44 { drawText("›", in: NSRect(x: x, y: 0, width: Self.pathGap, height: b.height), font: Theme.name, color: Theme.faint, align: .center); x += Self.pathGap; drawParts(parts, from: x, to: end, b) }
            } else if end - x > 14 { drawParts(first + parts, from: x, to: end, b) }
        }
        pathBar.tips = tips
        if isActive { Theme.cursor.setFill(); NSRect(x: 0, y: 0, width: b.width, height: 2).fill() }
    }

    private func drawColumns(_ b: NSRect) {
        Theme.background.setFill(); b.fill()
        line(b, y: b.height - 1)
        let l = columnLayout(b.width), sort = sortOrder(path)
        func head(_ s: String, _ f: SortField, _ r: NSRect, _ a: NSTextAlignment = .left) {
            let on = sort.field == f
            drawText(on ? s + (sort.ascending ? "  ↑" : "  ↓") : s, in: r, font: Theme.small, color: on ? Theme.text : Theme.dim, align: a)
        }
        let byKind = sort.field == .kind && !l.columns.contains { $0.field == .kind }
        head(byKind ? "Name, by type" : "Name", byKind ? .kind : .name, NSRect(x: 14, y: 0, width: l.nameEnd - 20, height: b.height))
        for c in l.columns {
            head(c.field == .size ? "Size" : c.field == .kind ? "Type" : "Modified", c.field, NSRect(x: c.x, y: 0, width: c.end - c.x, height: b.height), rightAligned(c.field, b.width) ? .right : .left)
        }
        if let more = l.moreX { drawText("•••", in: NSRect(x: more, y: 0, width: b.width - more - 2, height: b.height), font: .systemFont(ofSize: 8), color: Theme.dim, align: .center) }
    }

    private func drawStatus(_ b: NSRect) {
        let filtering = !filter.isEmpty
        (filtering ? Theme.panel : Theme.background).setFill(); b.fill()
        line(b, y: 0)
        if filtering {
            drawText("Filter", in: NSRect(x: 14, y: 0, width: 50, height: b.height), font: Theme.small, color: Theme.dim)
            let w = textWidth(filter, Theme.nameBold)
            drawText(filter, in: NSRect(x: 52, y: 0, width: min(w + 4, b.width - 150), height: b.height), font: Theme.nameBold, color: Theme.match)
            Theme.match.setFill()
            NSRect(x: min(53 + w, b.width - 98), y: 6, width: 1.5, height: b.height - 12).fill()
            let total = Store.shared.state.showHidden ? all.count : all.reduce(0) { $1.isHidden ? $0 : $0 + 1 }
            let count = "\(visible.count.formatted()) of \(total.formatted())" + (marks.isEmpty ? "" : "  ·  \(marks.count.formatted()) marked")
            let cw = textWidth(count, Theme.small) + 4
            drawText(count, in: NSRect(x: b.width - cw - 12, y: 0, width: cw, height: b.height), font: Theme.small, color: visible.isEmpty ? Theme.error : Theme.dim, align: .right)
            return
        }
        let showFree = b.width > 280 && message == nil && !freeSpace.isEmpty && delegate?.showsFreeSpace(self) == true, textRoom = b.width - (showFree ? 150 : 26)
        if !marks.isEmpty {
            let chosen = all.filter { marks.contains($0.name) }
            let size = chosen.reduce(Int64(0)) { $0 + $1.size }
            let folders = chosen.contains { $0.isDirectory && !$0.isMeasured }
            drawText(Format.count(chosen.count, "item") + " marked" + (size > 0 ? ", " + Format.size(size) + (folders ? " plus folders" : "") : ""),
                     in: NSRect(x: 14, y: 0, width: textRoom, height: b.height), font: Theme.smallBold, color: Theme.mark)
        } else {
            var dirs = 0, files = 0, size: Int64 = 0, unmeasured = 0, inside: Int64 = 0
            for i in visible { if all[i].isBrowsable { dirs += 1; inside += all[i].size; unmeasured += all[i].isMeasured ? 0 : 1 } else { files += 1; size += all[i].size } }
            var parts: [String] = []
            if archive != nil { parts.append("Read-only archive") }
            if dirs > 0 { parts.append(Format.count(dirs, "folder") + (unmeasured == 0 ? ", " + Format.size(inside) : "")) }
            if files > 0 { parts.append(Format.count(files, "file") + ", " + Format.size(size)) }
            if let from = trashOrigin { parts = [from] }
            drawText(waitingText ?? (loading ? (archive == nil ? "Loading…" : "Reading archive…") : message != nil ? "" : parts.isEmpty ? "Empty folder" : parts.joined(separator: "  ·  ")), in: NSRect(x: 14, y: 0, width: textRoom, height: b.height), font: Theme.small, color: Theme.dim)
        }
        if showFree { drawText(freeSpace, in: NSRect(x: b.width - 142, y: 0, width: 130, height: b.height), font: Theme.small, color: Theme.dim, align: .right) }
    }

    override func draw(_ dirtyRect: NSRect) { Theme.background.setFill(); bounds.fill() }

    /// Centred explanation shown over an empty list.
    var emptyMessage: String? {
        if let message { return message + (onEmpty.map { "\n" + $0.hint } ?? "") }
        if loading, let p = Servers.shared.folders.progress(path), -p.since.timeIntervalSinceNow > 1 {
            return (-p.lastNews.timeIntervalSinceNow > 8 ? waitingText ?? "" : "Waiting for \(Servers.shared.mount(of: path)?.name ?? "the server")…") + "\nYou can go elsewhere: this goes on, and will be ready when you come back."
        }
        if loading || partial || !visible.isEmpty { return nil }
        if Trash.root(of: path) == path { return "The Trash is empty." }
        if !filter.isEmpty { return "Nothing here matches “\(filter)”.\nPress ⌘P to look for a folder everywhere, or esc to clear." }
        if !all.isEmpty { return "Only hidden files here. Press ⇧⌘. to show them." }
        return "This folder is empty."
    }
}

/// The last few big folders, so returning to one is instant. Small ones load in under a
/// millisecond and aren't kept.
final class Listings {
    static let shared = Listings()
    private var kept: [(path: String, sort: FastFinderCore.SortOrder, items: [FileItem])] = []
    private let limit = 60_000

    func keep(_ path: String, _ sort: FastFinderCore.SortOrder, _ items: [FileItem]) {
        kept.removeAll { $0.path == path }
        guard items.count > 1500, items.count <= limit else { return }
        kept.append((path, sort, items))
        while kept.count > 4 || kept.reduce(0, { $0 + $1.items.count }) > limit { kept.removeFirst() }
    }
    func forget() { kept = [] }
    func recall(_ path: String, _ sort: FastFinderCore.SortOrder) -> [FileItem]? { kept.first { $0.path == path && $0.sort == sort }?.items }
}
