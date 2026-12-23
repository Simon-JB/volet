import AppKit
import FastFinderCore
import Quartz

final class RootView: NSView {
    override var isFlipped: Bool { true }
    var onLayout: ((NSRect) -> Void)?
    override func layout() { super.layout(); onLayout?(bounds) }
    override func draw(_ dirtyRect: NSRect) { Theme.border.setFill(); bounds.fill() }
}

final class Browser: NSWindowController, NSWindowDelegate, PaneDelegate, SidebarHost, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    private let root = RootView()
    private(set) var panes: [PaneView] = []
    private var activeIndex: Int { get { store.state.activePane } set { store.state.activePane = newValue } }
    let palette = PaletteView(frame: .zero), toast = ToastView(frame: .zero), commandLine = CommandLineView(frame: .zero)
    let store = Store.shared
    private var cutChangeCount = -1

    var active: PaneView { panes[activeIndex] }
    /// The pane to the right, or to the left from the last one.
    var other: PaneView {
        // Beside a tool, the pane it was opened from, which comes back once the tool closes.
        if let origin = toolOrigin, let first = companions.first, first === active, companions.count == 1 { return origin }
        return panes[activeIndex + 1 < panes.count ? activeIndex + 1 : activeIndex - 1]
    }
    private let minPaneWidth: CGFloat = 240
    private(set) var preview: PreviewPane?
    /// Where Finder says trashed items came from, for each Trash.
    var finderOrigins: [String: [String: String]] = [:]
    var otherTrashes: [String] = []
    private let viewControl = NSSegmentedControl()
    private let inboxButton = InboxButton(frame: NSRect(x: 0, y: 4, width: 46, height: 22))
    private let badge = OperationsBadge(frame: NSRect(x: 0, y: 5, width: 104, height: 19))
    let center: OperationCenter
    private let operationsView: OperationsView
    private let fileSearch: FileSearch
    let sidebar = Sidebar(frame: .zero)
    private var sidebarButton: NSButton?
    private let pill = SearchPill(frame: .zero), selectionBar = SelectionBar(frame: .zero), sheet = ShortcutSheet(frame: .zero)

    init() {
        center = OperationCenter(limit: Store.shared.state.simultaneous ?? 3)
        SortOrder.foldersFirst = Store.shared.state.foldersFirst != false
        operationsView = OperationsView(center: center)
        fileSearch = FileSearch(home: Store.home, index: Store.shared.index)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 700), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Theme.chrome
        window.minSize = NSSize(width: 620, height: 380)
        window.tabbingMode = .disallowed
        window.isRestorable = false
        window.delegate = self
        window.contentView = root
        window.center()
        window.setFrameAutosaveName("main")
        viewControl.segmentCount = 3
        viewControl.trackingMode = .selectOne
        addViewControl(to: window)
        addNavigation(to: window)
        window.standardWindowButton(.closeButton)?.superview?.addSubview(pill)
        pill.onOpen = { [weak self] in self?.perform(.actions) }

        for i in 0..<max(2, store.state.panes.count) {
            let saved = store.state.panes.indices.contains(i) ? store.state.panes[i] : nil
            let tabs = (saved?.tabs ?? []).map { Servers.shared.mount(of: $0) != nil || Servers.shared.away($0) != nil || Archive.locate($0) != nil ? $0 : Paths.nearestExisting($0) }
            let pane = PaneView(tabs: tabs.isEmpty ? [i == 0 || Access.isHeld ? Store.home : store.state.pins.last(where: { $0.hasSuffix("Downloads") }) ?? Store.home] : tabs, active: saved?.active ?? 0)
            if let s = saved?.sorts { pane.sorts = s }
            if let c = saved?.column { pane.narrowColumn = c }
            pane.delegate = self
            panes.append(pane)
            root.addSubview(pane)
        }
        if !panes.indices.contains(activeIndex) { activeIndex = 0 }
        panesChanged()
        [sidebar, operationsView, commandLine, selectionBar, toast, palette, sheet].forEach(root.addSubview)
        sidebar.browser = self
        sidebar.isHidden = store.state.showSidebar != true
        sidebar.reload()
        root.onLayout = { [weak self] in self?.layout($0) }
        selectionBar.onAction = { [weak self] in self?.perform($0) }
        selectionBar.onClear = { [weak self] in self?.active.clearMarks(); self?.refocus() }
        sheet.onClose = { [weak self] in self?.refocus() }
        palette.onClose = { [weak self] in self?.refocus() }
        commandLine.onClose = { [weak self] in self?.root.needsLayout = true; self?.refocus() }
        commandLine.onLayoutChange = { [weak self] in self?.root.needsLayout = true }
        commandLine.onFinished = { [weak self] in self?.panes.forEach { $0.reload() } }
        commandLine.onChangeFolder = { [weak self] p in
            self?.active.navigate(p)
        }
        center.onChange = { [weak self] in self?.operationsChanged() }
        operationsView.onClose = { [weak self] in self?.root.needsLayout = true }
        operationsView.onLeave = { [weak self] in self?.refocus() }
        operationsView.onLayoutChange = { [weak self] in self?.root.needsLayout = true }
        operationsView.onLimit = { [weak self] n in
            guard let self else { return }
            self.center.limit = n
            self.store.state.simultaneous = self.center.limit
            self.store.save()
        }
        operationsView.onReveal = { [weak self] op in
            guard let self, let dir = op.destination, Paths.isDirectory(dir) else { NSSound.beep(); return }
            self.active.navigate(dir, select: op.result.produced.first.map(Paths.name))
            self.active.focus()
        }
        watchSizes()
        watchServers()
        findOtherTrashes()
        toast.onHint = { [weak self] key in
            guard let self else { return }
            switch key {
            case "⌘Z": self.performClipboard(.undo)
            case "⇧⌘Z": self.performClipboard(.redo)
            case "⌘V": self.performClipboard(.paste)
            default: if let a = Action.allCases.first(where: { $0.shortcut == key }) { self.perform(a) }
            }
        }
        badge.onClick = { [weak self] _ in self?.perform(.operations) }
        inboxButton.onClick = { [weak self] _ in if let self, self.isAvailable(.inbox) { self.perform(.inbox) } }
        Inbox.shared.onCount = { [weak self] in self?.inboxButton.show(Inbox.shared.fresh.count); self?.sidebar.redraw() }
        // Once the window is there and the panes are full.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { Inbox.shared.start() }
        Icons.shared.onUpdate = { [weak self] in self?.panes.forEach { $0.redrawRows() }; self?.palette.redrawRows(); self?.tool?.iconsChanged() }
        panes.forEach { $0.reload() }
        active.isActive = true
        active.focus()
        paneChanged(active)
        if let step = store.state.guide { showGuide(step) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.warmUp() }
    }

    /// The first panel of a session is slow because macOS sets up text editing for it. Opening
    /// and closing one unseen, within a single frame, gets that out of the way.
    private func warmUp() {
        guard let window, !isTyping, operationsView.isHidden, window.attachedSheet == nil, window.firstResponder is PaneTable else { return }
        palette.alphaValue = 0
        showEverything(.folders)
        root.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        palette.close(fades: false)
        palette.alphaValue = 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { FileServices.shared.refresh() }
    }
    required init?(coder: NSCoder) { fatalError() }

    private func layout(_ b: NSRect) {
        let hintHeight: CGFloat = 0
        placePill()
        let cl = commandLine.isHidden ? 0 : min(commandLine.height, b.height * 0.5)
        commandLine.frame = NSRect(x: 0, y: b.height - hintHeight - cl, width: b.width, height: cl)
        let ol = operationsView.isHidden ? 0 : min(operationsView.height, (b.height - hintHeight - cl) * 0.5)
        operationsView.frame = NSRect(x: 0, y: b.height - hintHeight - cl - ol, width: b.width, height: ol)
        let h = b.height - hintHeight - cl - ol
        let left: CGFloat = sidebar.isHidden ? 0 : Sidebar.width, wide = b.width - left
        sidebar.frame = NSRect(x: 0, y: 0, width: left, height: h)
        updateTabBars()
        let slots = self.slots
        for v in panes as [NSView] + (preview.map { [$0] } ?? []) { v.isHidden = !slots.contains(v) }
        let total = slots.reduce(0) { $0 + weight($1) }
        var x: CGFloat = left
        while dividers.count < slots.count - 1 { let d = PaneDivider(); dividers.append(d); root.addSubview(d, positioned: .below, relativeTo: operationsView) }
        for (i, d) in dividers.enumerated() { d.isHidden = i >= slots.count - 1 }
        for (i, v) in slots.enumerated() {
            let end = i == slots.count - 1 ? b.width + 1 : (x + (wide + 1) * weight(v) / total).rounded()
            v.frame = NSRect(x: x, y: 0, width: end - x - 1, height: h)
            x = end
            guard i < slots.count - 1 else { continue }
            let d = dividers[i], next = slots[i + 1]
            d.frame = NSRect(x: end - 4, y: 0, width: 7, height: h)
            d.onReset = { [weak self] in self?.weights = self?.startingWeights ?? [:]; self?.root.needsLayout = true }
            d.onDrag = { [weak self, weak v, weak next] x in
                guard let self, let v, let next else { return }
                // Only the two panes beside the line change.
                let both = v.frame.width + next.frame.width
                func least(_ v: NSView) -> CGFloat { v is ToolView ? min(360, both - 160) : min(160, both / 2) }
                let left = max(least(v), min(both - least(next), x - v.frame.minX)), sum = self.weight(v) + self.weight(next)
                self.weights[ObjectIdentifier(v)] = sum * left / both
                self.weights[ObjectIdentifier(next)] = sum * (1 - left / both)
                self.root.needsLayout = true
            }
        }
        let tw = min(toast.preferredWidth, b.width - 40)
        if let guide {
            let w = min(640, b.width - 24)
            guide.frame = guide.isCover ? b : NSRect(x: ((b.width - w) / 2).rounded(), y: b.height - cl - ol - guide.height - 38, width: w, height: guide.height)
        }
        let bottom = b.height - cl - ol - 38 - (guide.map { $0.isCover ? 0 : $0.height + 10 } ?? 0)
        let sw = min(selectionBar.preferredWidth, b.width - 24)
        selectionBar.frame = NSRect(x: ((b.width - sw) / 2).rounded(), y: bottom - 40, width: sw, height: 38)
        toast.frame = NSRect(x: ((b.width - tw) / 2).rounded(), y: bottom - 44 - (selectionBar.isHidden ? 0 : 46), width: tw, height: 38)
        palette.frame = b
        sheet.frame = b
    }

    /// Centred in the title bar when there is room, else in the space between the buttons.
    private func placePill() {
        guard let window, let bar = pill.superview else { return }
        let left = navigation.last.map { $0.convert($0.bounds, to: nil).maxX } ?? 80
        let right = viewControl.superview.map { $0.convert($0.bounds, to: nil).minX } ?? window.frame.width - 280
        let room = right - left - 24, w = room >= 150 ? min(380, room) : 30
        let x = max(left + 12, min(right - 12 - w, (window.frame.width - w) / 2))
        pill.isHidden = room < 30
        pill.frame = NSRect(x: x.rounded(), y: ((bar.bounds.height - 24) / 2).rounded(), width: w, height: 24)
        pill.needsDisplay = true
    }
    func windowDidResize(_ notification: Notification) { placePill() }

    func setFoldersFirst(_ on: Bool) {
        store.state.foldersFirst = on
        store.save()
        SortOrder.foldersFirst = on
        Listings.shared.forget()
        panes.forEach { $0.resort() }
        toast.show(on ? "Folders on top" : "Folders and files sorted together", hint: "\(Action.foldersFirst.shortcut) switch", seconds: 2)
    }
    private lazy var settings = SettingsWindow()

    // MARK: The guide

    private(set) var guide: GuideView?
    /// What the two panes showed before the tour borrowed them.
    private var borrowed: [(pane: PaneView, tabs: [Tab], active: Int)] = []
    private var ownPanes: [PaneView] = []
    private var tourTimer: Timer?, tourPane: PaneView?, wentIn: (pane: PaneView, from: String)?, wasSingle = false
    /// Kept apart, so that undoing during the tour can't reach the user's own work.
    private var ownUndo: (undo: [Done], redo: [Done]) = ([], [])

    private func showGuide(_ step: Int) {
        if guide != nil { endGuide() }
        closeTool()
        let g = GuideView()
        guide = g
        g.onMove = { [weak self] in self?.tourMoved(to: $0) }
        g.onEnd = { [weak self] in self?.endGuide() }
        g.onReopen = { [weak self] in self?.reopen() }
        g.isBusy = { [weak self] in self?.palette.isOpen == true || self?.sheetIsOpen == true || QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }
        root.addSubview(g, positioned: .below, relativeTo: palette)
        g.show(step)
        root.needsLayout = true
        if step > 0 { tourMoved(to: step) } else { window?.makeFirstResponder(g) }
    }
    private var sheetIsOpen: Bool { !sheet.isHidden }

    private func tourMoved(to step: Int) {
        guard let guide else { return }
        if store.state.guide != nil { store.state.guide = step; store.save() }
        // The lessons only play in front.
        if guide.isCover { root.needsLayout = true; refocus(); return }
        if borrowed.isEmpty {
            // Without permission, macOS is left alone until the tour is over.
            if guide.allowed { releaseAccess() }
            Practice.make()
            wasSingle = store.state.singlePane
            store.state.singlePane = false
            closePreview()
            ownUndo = (undoStack, redoStack)
            undoStack = []; redoStack = []
            let left = panes[0], right = panes[1]
            ownPanes = panes
            borrowed = [left, right].map { ($0, $0.tabs, $0.activeTab) }
            for (p, dir) in [(left, Practice.start), (right, Practice.side)] {
                let old = p.replaceTabs([Tab(path: dir)], active: 0)
                if let i = borrowed.firstIndex(where: { $0.pane === p }) { borrowed[i].tabs = old.tabs; borrowed[i].active = old.active }
            }
            left.focus()
            // Before the window is up, the keyboard can't have moved there yet.
            paneBecameActive(left)
            tourTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in self?.watchTour() }
            warmUp()
        }
        // Each step starts on the practice files, wherever the last one led.
        for (b, dir) in zip(borrowed, [Practice.start, Practice.side]) where panes.contains(b.pane) {
            if b.pane.path != dir { b.pane.navigate(dir) } else if !b.pane.filter.isEmpty { b.pane.setFilter("") }
        }
        if !borrowed.contains(where: { $0.pane === active }) { borrowed[0].pane.focus() }
        wentIn = nil
        tourPane = active
        root.needsLayout = true
        refocus()
    }
    /// Most of what the tour asks for shows in the window itself, whichever way it was done.
    private func watchTour() {
        guard let guide, !guide.isCover, !borrowed.isEmpty else { return }
        for (p, home) in zip(borrowed.map(\.pane), [Practice.start, Practice.side]) {
            if p.path.hasPrefix(home + "/") {
                guide.saw(.enter)
                if wentIn == nil { wentIn = (p, p.path) }
            } else if let w = wentIn, w.pane === p { wentIn = nil; guide.saw(.leave) }
        }
        guide.isAway = !Practice.holds(active.path)
        if !active.filter.isEmpty { guide.saw(.filter) }
        if palette.isOpen, everything != nil, palette.alphaValue > 0 { guide.saw(.search) }
        if let tourPane, active !== tourPane { guide.saw(.pane) }
        if preview != nil || QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible { guide.saw(.look) }
    }
    private func endGuide() {
        guard let g = guide else { return }
        g.stop()
        guide = nil
        tourTimer?.invalidate(); tourTimer = nil; tourPane = nil; wentIn = nil
        let isFirst = store.state.guide != nil, back = borrowed
        store.state.guide = nil
        releaseAccess()
        if !back.isEmpty {
            closePreview()
            if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { QLPreviewPanel.shared().orderOut(nil) }
            borrowed = []
            store.state.singlePane = wasSingle
            for b in back where panes.contains(b.pane) { b.pane.replaceTabs(b.tabs, active: b.active) }
            // Panes added on the way go too.
            for p in panes where !ownPanes.contains(where: { $0 === p }) && panes.count > 2 { p.focus(); paneBecameActive(p); closePane() }
            ownPanes = []
            for p in panes where p.tabs.contains(where: { Practice.holds($0.path) }) { p.replaceTabs([Tab(path: Store.home)], active: 0) }
            undoStack = ownUndo.undo + undoStack.filter { !$0.steps.contains(where: Self.isPractice) }
            redoStack = ownUndo.redo
            ownUndo = ([], [])
            clearPractice()
        }
        if isFirst, let p = store.state.pins.last(where: { $0.hasSuffix("Downloads") }) { panes[1].navigate(p) }
        Motion.leave(g)
        store.save()
        root.needsLayout = true
        if panes.indices.contains(0) { panes[0].focus() }
    }
    /// Once nothing is being copied there any more.
    private func clearPractice() {
        guard borrowed.isEmpty else { return }
        if hasUnfinishedFiles { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.clearPractice() } } else { Practice.remove() }
    }
    private static func isPractice(_ s: UndoStep) -> Bool {
        switch s {
        case .moved(let from, let to): Practice.holds(from) || Practice.holds(to)
        case .created(let p), .turned(let p, _), .trashed(let p, _): Practice.holds(p)
        }
    }
    private func releaseAccess() {
        guard Access.isHeld else { return }
        Access.isHeld = false
        panes.forEach { $0.reload() }
        findOtherTrashes()
        store.refreshIndex()
    }
    /// Full Disk Access only counts from the next launch.
    private func reopen() {
        store.saveNow()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \(getpid()) 2>/dev/null; do sleep 0.1; done; open \"$0\"", Bundle.main.bundlePath]
        do { try p.run(); NSApp.terminate(nil) } catch { toast.show("Quit and reopen Volet to finish", error: true) }
    }

    func columnsChanged() { savePanes(); panes.forEach { $0.redraw() } }
    func paneRedrawn(_ pane: PaneView) {
        if pane === active { updateSelectionBar() }
        if preview?.source === pane { preview?.follow() }
    }
    private func updateSelectionBar() {
        let pane = active, wasHidden = selectionBar.isHidden, marks = isCovered(pane) ? 0 : pane.marks.count
        selectionBar.update(count: marks, size: marks == 0 ? 0 : pane.targetSize, readOnly: pane.archive != nil, inTrash: trashRoot != nil)
        if wasHidden != selectionBar.isHidden || !selectionBar.isHidden { root.needsLayout = true }
        tool?.panesMoved()
    }

    /// Something done with the mouse a second time is a good moment to mention its key, once.
    private var mouseUses: [Action: Int] = [:]
    private func suggestKey(_ a: Action) {
        guard let e = NSApp.currentEvent, [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseUp].contains(e.type) else { return }
        let key = a == .copyOther ? "\(Action.copyTo.shortcut) then ↩" : a == .moveOther ? "\(Action.moveTo.shortcut) then ↩" : a.shortcut
        guard !key.isEmpty, a != .actions, a != .shortcuts else { return }
        mouseUses[a, default: 0] += 1
        var given = store.state.tips ?? []
        guard mouseUses[a] == 2, !given.contains(a.rawValue) else { return }
        given.append(a.rawValue)
        store.state.tips = given
        store.save()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.toast.show("Tip: \(a.spec.title.replacingOccurrences(of: "…", with: "")) is \(key)", hint: "? all keys", seconds: 6)
        }
    }

    /// Relative widths, changed by dragging the line between panes.
    private var weights: [ObjectIdentifier: CGFloat] = [:]
    private var dividers: [PaneDivider] = []
    private func weight(_ v: NSView) -> CGFloat { weights[ObjectIdentifier(v)] ?? 1 }
    /// A tool is given as much room as two panes, but for one that works beside them.
    private var startingWeights: [ObjectIdentifier: CGFloat] {
        guard let tool else { return [:] }
        guard isBeside else { return [ObjectIdentifier(tool): 2] }
        let others = CGFloat(slots.count - 1), room = root.bounds.width - (sidebar.isHidden ? 0 : Sidebar.width)
        return [ObjectIdentifier(tool): others * Self.besideWidth / max(Self.besideWidth, room - Self.besideWidth)]
    }
    private static let besideWidth: CGFloat = 400

    // MARK: Adding and removing panes

    /// What is on screen, left to right. The preview sits just after the pane it follows.
    private var slots: [NSView] {
        var out: [NSView]
        if let tool {
            if isBeside { out = (store.state.singlePane ? [active] : panes.filter { !covered.contains($0) }) + [tool] as [NSView] }
            else if covered.isEmpty { out = [tool] + companions as [NSView] }
            else if store.state.singlePane { out = [tool] }
            else {
                out = panes.filter { !covered.contains($0) }
                out.insert(tool, at: panes.firstIndex { covered.contains($0) } ?? 0)
            }
        } else { out = store.state.singlePane ? [active] : panes }
        if let preview, let source = preview.source, let i = out.firstIndex(of: source) { out.insert(preview, at: i + 1) }
        return out
    }

    /// ⌘I opens it, switches a preview to it, and closes it again.
    private func toggleInfo() {
        if let p = preview, p.source === active, p.mode == .info { closePreview(); return }
        showPreview(of: active, .info)
    }
    private func toggleLock(_ paths: [String]) {
        guard !paths.isEmpty else { NSSound.beep(); return }
        // A mix becomes all locked.
        let lock = paths.contains { !InfoView.isLocked($0) }
        operate(lock ? "Locking \(Format.items(paths))" : "Unlocking \(Format.items(paths))", writes: paths) { _ in
            var r = OperationResult()
            for p in paths { do { try FileManager.default.setAttributes([.immutable: lock], ofItemAtPath: p); r.produced.append(p) } catch { r.errors.append(error.localizedDescription); r.failed.append(p) } }
            return r
        } done: { r in
            if !r.produced.isEmpty { self.toast.show("\(lock ? "Locked" : "Unlocked") \(Format.items(r.produced))", seconds: 2) }
            self.preview?.follow(force: true)
        }
    }

    private func showPreview(of pane: PaneView, _ mode: PreviewPane.Mode = .preview) {
        if let p = preview, p.source === pane { p.mode = mode; return }
        closePreview()
        guard makeRoomForPane() else { noRoom(); return }
        let p = PreviewPane(source: pane, mode: mode)
        p.host = self
        p.onClose = { [weak self] in self?.closePreview() }
        preview = p
        root.addSubview(p, positioned: .below, relativeTo: commandLine)
        panesChanged()
        root.layoutSubtreeIfNeeded()
        Motion.enter(p)
        p.follow()
    }
    @discardableResult private func closePreview() -> Bool {
        guard let p = preview else { return false }
        preview = nil
        p.shutDown()
        panesChanged()
        refocus()
        return true
    }
    func paneEscaped(_ pane: PaneView) { if !closePreview(), let tool { window?.makeFirstResponder(tool) } }
    private func noRoom() { toast.show("No room for another pane on this screen", hint: "⇧⌘W close one", error: true) }

    private func panesChanged() {
        let live = Set(panes.map { ObjectIdentifier($0) } + [preview, tool].compactMap { $0.map(ObjectIdentifier.init) })
        // Once a pane is gone, the rest share the room equally again.
        if !weights.keys.allSatisfy(live.contains) { weights = startingWeights }
        panes.forEach { $0.redraw() }
        window?.minSize.width = max(620, CGFloat(slots.count) * 200)
        updateTarget()
        root.needsLayout = true
    }
    private func updateTabBars() {
        let on = slots.contains { (($0 as? PaneView)?.tabs.count ?? 0) > 1 }
        panes.forEach { $0.showsTabs = on }
    }
    private func updateTarget() {
        for p in panes { p.isTarget = p === other && slots.filter { $0 is PaneView }.count > (tool == nil ? store.state.singlePane ? 0 : 2 : 1) && panes.count > 2 }
    }

    /// Widens the window if needed. False when the screen has no room for one more.
    private func makeRoomForPane() -> Bool {
        let needed = CGFloat(slots.count + (tool == nil || isBeside ? 1 : 2)) * (minPaneWidth + 1)
        return makeRoom(needed)
    }
    private func makeRoom(_ needed: CGFloat) -> Bool {
        guard let window else { return false }
        if root.bounds.width >= needed { return true }
        guard !window.styleMask.contains(.fullScreen), let screen = window.screen?.visibleFrame, screen.width >= needed else { return false }
        var f = window.frame
        f.size.width = needed
        f.origin.x = max(screen.minX, min(f.origin.x, screen.maxX - needed))
        window.setFrame(f, display: true)
        return true
    }

    /// Opens the selected folder in the pane to the right and moves there, adding a pane when
    /// already in the last one. A selected file is previewed in a pane of its own instead.
    private func openInNextPane() {
        guard let item = active.current, let path = active.currentPath else { NSSound.beep(); return }
        guard active.canEnter(item) else { showPreview(of: active); return }
        // The keyboard goes along with the folder, which the tour doesn't count as switching panes.
        tourPane = nil
        defer { if guide != nil { tourPane = active; guide?.saw(.nextDoor) } }
        closePreview()
        if activeIndex + 1 == panes.count || isCovered(panes[activeIndex + 1]) {
            // Holding the key walks across existing panes but doesn't spawn a row of new ones.
            if let e = NSApp.currentEvent, e.type == .keyDown, e.isARepeat { return }
            guard addPane(path) else { return }
        } else {
            let next = panes[activeIndex + 1]
            next.navigate(path)
            next.focus()
        }
        if tool == nil || isBeside, store.state.singlePane { store.state.singlePane = false; root.needsLayout = true }
    }

    /// Adds a pane to the right of the active one and moves there.
    @discardableResult private func addPane(_ path: String, select: String? = nil, focus: Bool = true) -> Bool {
        guard makeRoomForPane() else { noRoom(); return false }
        if tool == nil || isBeside, store.state.singlePane { store.state.singlePane = false }
        let pane = PaneView(tabs: [path], active: 0)
        // Beside the map and the duplicates, for as long as they are open.
        if tool != nil, covered.isEmpty, !isBeside {
            companions.insert(pane, at: (companions.firstIndex(of: active) ?? companions.count - 1) + 1)
            if companions.count == 1 { activeIndex = panes.count - 1 }
        }
        pane.delegate = self
        root.addSubview(pane, positioned: .below, relativeTo: dividers.first ?? commandLine)
        panes.insert(pane, at: activeIndex + 1)
        panesChanged()
        root.layoutSubtreeIfNeeded()
        if pane.archive == nil { store.visited(path) }
        pane.reload(select: select)
        Motion.enter(pane)
        if focus { pane.focus() } else { activeIndex = panes.firstIndex(of: pane)!; tool?.redraw(); updateTarget() }
        paneChanged(pane)
        return true
    }

    private func closePane() {
        if closePreview() { return }
        guard panes.count > 2 else { toast.show("Two panes is the minimum", hint: "\(Action.singlePane.shortcut) shows just one", seconds: 2.5); return }
        let closing = active, i = activeIndex
        // Focus the neighbour first, so the pane being removed never holds the keyboard.
        if let tool, !isBeside {
            companions.removeAll { $0 === closing }
            window?.makeFirstResponder(tool)
            activeIndex = panes.firstIndex { $0 === companions.last ?? covered.first ?? toolOrigin } ?? 0
        } else if let next = panes.indices.filter({ $0 != i && !isCovered(panes[$0]) }).min(by: { abs($0 - i) < abs($1 - i) }) { panes[next].focus() } else { panes[i > 0 ? i - 1 : 1].focus() }
        panes.remove(at: i)
        if activeIndex > i { activeIndex -= 1 }
        closing.delegate = nil
        retire(closing)
        panesChanged()
        paneChanged(active)
    }

    /// Duplicates, comparison or the map, placed among the panes.
    private(set) var tool: ToolView?
    /// The tool, rather than a pane, has the keyboard or gets it back once a panel closes.
    private var toolFocused = false
    var focusedTool: ToolView? { toolFocused ? tool : nil }
    /// The panes whose place the comparison takes. Empty for the other tools, which take the place of all.
    private var covered: [PaneView] = []
    /// Panes opened beside the map or the duplicates. They go when it does.
    private var companions: [PaneView] = []
    private var toolOrigin: PaneView?, toolOriginPath = "", weightsBefore: [ObjectIdentifier: CGFloat] = [:]
    var hasPaneBesideTool: Bool { tool != nil && slots.contains { $0 is PaneView } }
    func isCovered(_ pane: PaneView) -> Bool { isBeside ? covered.contains(pane) : tool != nil && !slots.contains(pane) }
    /// The tool sits at the right of the panes, which stay in use.
    private(set) var isBeside = false
    /// Panes a tool beside them has to cover, when neither the window nor the screen has room for all.
    func coveredBeside() -> [PaneView] {
        let shown = slots.filter { !($0 is PreviewPane) }.count, left = sidebar.isHidden ? 0 : Sidebar.width
        if makeRoom(left + Self.besideWidth + CGFloat(shown) * (minPaneWidth + 1)) || shown < 2 { return [] }
        return panes.filter { $0 !== active }
    }

    func show(tool t: ToolView, over pair: [PaneView], beside: Bool = false) {
        weightsBefore = weights
        tool = t; covered = pair; isBeside = beside; toolOrigin = active; toolOriginPath = active.path
        weights = startingWeights
        if beside { for p in panes { weights[ObjectIdentifier(p)] = nil } }
        else if !pair.isEmpty { weights[ObjectIdentifier(t)] = pair.reduce(0) { $0 + (weightsBefore[ObjectIdentifier($1)] ?? 1) } ; for p in panes where !pair.contains(p) { weights[ObjectIdentifier(p)] = weightsBefore[ObjectIdentifier(p)] } }
        root.addSubview(t, positioned: .below, relativeTo: dividers.first ?? operationsView)
        // Before the panes hide, or macOS hands the keyboard to one of them.
        window?.makeFirstResponder(t)
        updateSelectionBar()
        panesChanged()
        root.layoutSubtreeIfNeeded()
        Motion.enter(t)
    }
    func toolBecameActive() {
        toolFocused = true
        for p in panes { p.isActive = false }
        tool?.isActive = true
        updateSelectionBar()
        refreshPreview()
    }
    /// Shows a folder, or the folder an item is in, in the pane beside the map or the duplicates.
    /// False when the tool in front is not one of those.
    @discardableResult func showBeside(_ path: String, select: String? = nil, focus: Bool = false) -> Bool {
        if isBeside {
            // In the pane that is already there, else in the one next to the folder that is worked on.
            let shown = slots.compactMap { $0 as? PaneView }
            let pane = shown.first { $0.path == path } ?? shown.first { $0 !== active } ?? active
            pane.navigate(path, select: select)
            if focus { pane.focus() }
            return true
        }
        guard tool != nil, covered.isEmpty else { return false }
        if let pane = companions.contains(active) ? active : companions.first {
            activeIndex = panes.firstIndex(of: pane)!
            pane.navigate(path, select: select)
            if focus { pane.focus() }
        } else { addPane(path, select: select, focus: focus) }
        return true
    }
    func closeTool() { if removeTool() { active.focus() } }
    @discardableResult private func removeTool() -> Bool {
        guard let t = tool else { return false }
        let beside = companions, origin = toolOrigin
        if let p = preview, beside.contains(where: { $0 === p.source }) { preview = nil; p.shutDown() }
        tool = nil; toolFocused = false; companions = []; covered = []; isBeside = false; toolOrigin = nil
        t.stop()
        t.isActive = false
        retire(t)
        if !beside.isEmpty {
            activeIndex = panes.firstIndex { $0 === origin } ?? 0
            panes.removeAll(where: beside.contains)
            for p in beside { p.delegate = nil; retire(p) }
        }
        weights = weightsBefore
        panesChanged()
        root.layoutSubtreeIfNeeded()
        if !beside.isEmpty { paneChanged(active) }
        for (i, p) in panes.enumerated() { p.isActive = i == activeIndex }
        updateSelectionBar()
        return true
    }
    func toolCursorMoved() { refreshPreview(); tidyMemory() }
    func closePreviewForTool() { closePreview() }
    /// Fades away. Should a click give it the keyboard meanwhile, that goes back where it belongs.
    private func retire(_ v: NSView) {
        Motion.leave(v) { [weak self] in
            guard let self, let window = self.window, window.firstResponder === window else { return }
            self.refocus()
        }
    }
    /// Gives the keyboard back to whatever is in front.
    private func refocus() { if let guide, guide.isCover { window?.makeFirstResponder(guide) } else if let tool = focusedTool { window?.makeFirstResponder(tool) } else { active.focus() } }

    func cyclePane(_ by: Int) {
        guard let tool else { panes[(activeIndex + by + panes.count) % panes.count].focus(); return }
        let stops = slots.filter { !($0 is PreviewPane) }, now: NSView = toolFocused ? tool : active
        guard stops.count > 1, let i = stops.firstIndex(of: now) else { NSSound.beep(); return }
        focus(slot: stops[(i + by + stops.count) % stops.count])
    }
    private func focus(slot: NSView) { if let p = slot as? PaneView { p.focus() } else { window?.makeFirstResponder(slot) } }
    private func focusPrevious() {
        if preview?.source === active { closePreview(); return }
        let stops: [NSView] = tool == nil ? panes : slots.filter { !($0 is PreviewPane) }
        guard let i = stops.firstIndex(of: active), i > 0 else { NSSound.beep(); return }
        focus(slot: stops[i - 1])
    }

    // MARK: Pane events

    func paneBecameActive(_ pane: PaneView) {
        guard panes.contains(pane) else { return }
        // A pane that the tool hides can only be wanted in its place.
        if isCovered(pane) { removeTool() }
        guard let i = panes.firstIndex(of: pane) else { return }
        toolFocused = false
        tool?.isActive = false
        if i != activeIndex {
            activeIndex = i
            paneChanged(pane)
        }
        for p in panes { p.isActive = p === pane }
        updateTarget()
        updateSelectionBar()
        sidebar.redraw()
        if store.state.singlePane { root.needsLayout = true }
        refreshPreview()
    }
    /// Once browsing pauses, in a pane or a tool, hands memory left over from big folders back to macOS.
    func tidyMemory() {
        tidy.forEach { $0.cancel() }
        let soon = DispatchWorkItem { _ = malloc_zone_pressure_relief(nil, 0) }
        // After a longer pause, lists kept only to make going back instant are dropped too.
        let later = DispatchWorkItem {
            Listings.shared.forget()
            Archive.forget(olderThan: 20)
            DispatchQueue.global(qos: .utility).async(execute: { _ = malloc_zone_pressure_relief(nil, 0) })
        }
        tidy = [soon, later]
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2, execute: soon)
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: later)
    }
    private var tidy: [DispatchWorkItem] = []

    private func savePanes() {
        // The practice files are not where anyone left off.
        guard borrowed.isEmpty else { return }
        store.state.panes = panes.filter { !companions.contains($0) }.map { .init(tabs: $0.tabs.map(\.path), active: $0.activeTab, sorts: $0.sorts, column: $0.narrowColumn) }
        store.save()
    }
    func paneChanged(_ pane: PaneView) {
        // Taken elsewhere from a search or the command line while the tool hides it.
        if pane === active, pane === toolOrigin, pane.path != toolOriginPath, isCovered(pane) { closeTool(); return }
        tool?.panesMoved()
        tidyMemory()
        watchTour()
        updateTabBars()
        savePanes()
        if !sidebar.isHidden { sidebar.reload() }
        if let root = Trash.root(of: pane.path) { loadOrigins(root) }
        if pane === active {
            // The window server takes a few milliseconds over this, so the folder is shown first.
            DispatchQueue.main.async { [weak self] in self.map { $0.window?.title = $0.active.title($0.active.path) } }
            commandLine.path = pane.folder
            updateViewControl()
            for (b, on) in zip(navigation, [!pane.tabs[pane.activeTab].backStack.isEmpty, !pane.tabs[pane.activeTab].forwardStack.isEmpty, pane.path != "/"]) { b.isEnabled = on }
        }
    }
    func paneCursorMoved(_ pane: PaneView) { 
        if pane === active { refreshPreview() }
        if preview?.source === pane { preview?.follow() }
    }

    // MARK: Actions

    var isTyping: Bool { guide?.isCover == true || focusedTool != nil || palette.isOpen || window?.firstResponder is NSText }

    func isAvailable(_ a: Action) -> Bool {
        if guide?.isCover == true { return false }
        if a == .cancel { return isBusy || Servers.shared.connecting != nil }
        if !applies(a) { return false }
        if a == .singlePane, tool != nil { return false }
        // With the keyboard in a tool, only what doesn't act on the files of a pane.
        if focusedTool != nil { return !palette.isOpen && !(window?.firstResponder is NSText) && (a.isTool || a.isSearch || a.worksWhileTyping || [.sidebar, .preview, .shortcuts, .makeDefault, .closePane, .closeTab, .switchPane].contains(a)) }
        if a.isSearch, everything != nil || findingFiles { return true }
        if a.actsOnFiles, operationsView.isFocused { return false }
        return !isTyping || (a.worksWhileTyping && !palette.isOpen)
    }

    /// Actions that only exist somewhere, and so are left out elsewhere.
    func applies(_ a: Action) -> Bool { a == .putBack || a == .deleteForGood ? trashRoot != nil : !a.isQuickAction || QuickAction.applies(a, targetKinds) }

    func perform(_ action: Action) {
        if guide?.isCover == true { NSSound.beep(); return }
        if action == .singlePane, tool != nil { NSSound.beep(); return }
        if focusedTool != nil, action == .closePane || action == .closeTab { closeTool(); return }
        let pane = active
        suggestKey(action)
        if trashRoot != nil, action.isBlockedInTrash { toast.show("Not in the Trash", hint: "\(Action.putBack.shortcut) puts items back"); return }
        if action.changesFolder, pane.archive != nil { readOnly(); return }
        switch action {
        case .goTo: openSearch(.folders)
        case .findFiles: openFileSearch()
        case .findActions: openSearch(.actions)
        case .back: pane.goBack()
        case .forward: pane.goForward()
        case .parent: pane.goParent()
        case .home: pane.navigate(Store.home)
        case .pin: togglePin()
        case .open: openTargets()
        case .openWith: showOpenWith()
        case .preview: togglePreview()
        case .info: toggleInfo()
        case .lock: toggleLock(pane.targets)
        case .trashFolder: openTrash()
        case .connect: showConnect()
        case .eject: ejectCurrent()
        case .putBack: putBack()
        case .deleteForGood: deleteTargets()
        case .emptyTrash: emptyTrash()
        case .newFile: showNewFile()
        case .newFolder: showNewFolder()
        case .rename: pane.beginRename()
        case .duplicate: transfer(.copy, pane.targets, to: pane.path)
        case .copyOther: transfer(.copy, pane.targets, to: other.path)
        case .moveOther: transfer(.move, pane.targets, to: other.path)
        case .copyTo: showDestination(.copy)
        case .moveTo: showDestination(.move)
        case .pasteMove: paste(move: true)
        case .trash: trashRoot == nil ? trash() : putBack()
        case .extract: extract()
        case .rotateLeft, .rotateRight, .createPDF, .convertImage, .removeBackground: quickAction(action)
        case .ask: showAsk()
        case .inbox: showInbox()
        case .duplicates: showDuplicates()
        case .compare: showCompare()
        case .spaceMap: showSpaceMap()
        case .compress: compress(pane.targets)
        case .folderSizes: measure(pane.measurable(all: false), "Select a folder to work out its size")
        case .allSizes: measure(pane.measurable(all: true), "No folders here")
        case .copyPath:
            let paths = pane.targets.isEmpty ? [pane.path] : pane.targets
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
            toast.show("Copied path of \(Format.items(paths))")
        case .reveal: DefaultManager.showInFinder(pane.archive.map { [$0.file] } ?? (pane.targets.isEmpty ? [pane.path] : pane.targets))
        case .terminal: openTerminal()
        case .mark: pane.toggleMark(advance: true)
        case .invert: pane.invertMarks()
        case .newTab: pane.newTab()
        case .newPane: addPane(pane.path)
        case .openInTab:
            guard let item = pane.current, pane.canEnter(item), let path = pane.currentPath else { NSSound.beep(); return }
            pane.newTab()
            pane.navigate(path)
        case .closeTab: if !pane.closeTab() { panes.count > 2 ? closePane() : window?.performClose(nil) }
        case .openNextPane: openInNextPane()
        case .previousPane: focusPrevious()
        case .closePane: closePane()
        case .nextTab: pane.cycleTab(1)
        case .previousTab: pane.cycleTab(-1)
        case .switchPane: cyclePane(1)
        case .sendToOther: other.navigate(pane.current.map(pane.canEnter) == true ? pane.currentPath! : pane.path)
        case .swapPanes: pane.swapContents(with: other)
        case .singlePane: store.state.singlePane.toggle(); store.save(); root.needsLayout = true
        case .viewList, .viewSmall, .viewBig: setMode(action.viewMode!)
        case .sortName: sort(.name)
        case .sortModified: sort(.modified)
        case .sortSize: sort(.size)
        case .sortKind: sort(.kind)
        case .sidebar: toggleSidebar()
        case .foldersFirst: setFoldersFirst(store.state.foldersFirst == false)
        case .settings: settings.show()
        case .hidden:
            store.state.showHidden.toggle(); store.save()
            panes.forEach { $0.recompute() }
            toast.show(store.state.showHidden ? "Showing hidden files" : "Hiding hidden files", seconds: 1.5)
        case .refresh: panes.forEach { $0.reload() }; store.refreshIndex(force: true)
        case .commandLine:
            if !commandLine.isHidden { commandLine.hide(); return }
            commandLine.path = pane.folder
            commandLine.open()
            root.needsLayout = true
        case .actions: openSearch(.all)
        case .shortcuts: palette.close(); sheet.show()
        case .tour: showGuide(0)
        case .operations: operationsView.isHidden ? operationsView.open() : operationsView.close(); root.needsLayout = true; failuresSeen()
        case .makeDefault: toggleDefault()
        case .cancel:
            if Servers.shared.connecting != nil { Servers.shared.cancel(); toast.show("Not connected", seconds: 1.5); return }
            guard let op = center.active.last(where: \.isListed) ?? center.active.last else { return }
            toast.show("Cancelling: \(op.label)", seconds: 2)
            center.cancel(op)
        }
    }

    private func sort(_ f: SortField) {
        let pane = active, path = pane.path
        var order = pane.sortOrder(path)
        if order.field == f { order.ascending.toggle() } else { order = SortOrder(field: f, ascending: f == .name || f == .kind) }
        // Others with this folder open stay as they are.
        for p in panes where p !== pane && p.sorts[path] == nil && p.tabs.contains(where: { $0.path == path }) { p.sorts[path] = p.sortOrder(path) }
        pane.sorts[path] = order
        // Where a pane that hasn't sorted this folder starts from.
        store.setView(path) { $0.sort = order }
        savePanes()
        pane.resort()
    }

    private func setMode(_ mode: ViewMode) {
        let path = active.path
        store.setView(path) { $0.mode = mode }
        for p in panes where p.path == path { p.viewChanged() }
        updateViewControl()
    }
    private func updateViewControl() {
        viewControl.selectedSegment = [.list: 0, .small: 1, .big: 2][store.view(active.path).mode]!
    }
    @objc private func viewControlChanged() {
        setMode([.list, .small, .big][viewControl.selectedSegment])
        active.focus()
    }
    private func addViewControl(to window: NSWindow) {
        for (i, (symbol, action)) in [("list.bullet", Action.viewList), ("square.grid.3x3", .viewSmall), ("square.grid.2x2", .viewBig)].enumerated() {
            viewControl.setImage(NSImage(systemSymbolName: symbol, accessibilityDescription: action.spec.title), forSegment: i)
            viewControl.setToolTip("\(action.spec.title)  \(action.shortcut)", forSegment: i)
            viewControl.setWidth(34, forSegment: i)
        }
        viewControl.target = self
        viewControl.action = #selector(viewControlChanged)
        viewControl.refusesFirstResponder = true
        viewControl.controlSize = .small
        viewControl.sizeToFit()
        let size = viewControl.frame.size, displayX = badge.frame.width + 8 + inboxButton.frame.width + 6, viewX = displayX + 26 + 8
        let box = NSView(frame: NSRect(x: 0, y: 0, width: viewX + size.width + 10, height: 28))
        box.addSubview(badge)
        inboxButton.setFrameOrigin(NSPoint(x: badge.frame.width + 6, y: 4))
        box.addSubview(inboxButton)
        let display = NSButton(image: NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: "Display") ?? NSImage(), target: self, action: #selector(displayClicked(_:)))
        display.isBordered = false
        display.refusesFirstResponder = true
        display.toolTip = "Display: sorting, hidden files, folders on top"
        display.frame = NSRect(x: displayX, y: 4, width: 26, height: 22)
        display.sendAction(on: .leftMouseDown)
        box.addSubview(display)
        viewControl.setFrameOrigin(NSPoint(x: viewX, y: (28 - size.height) / 2))
        viewControl.autoresizingMask = [.minYMargin, .maxYMargin]
        box.addSubview(viewControl)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = box
        accessory.layoutAttribute = .trailing
        window.addTitlebarAccessoryViewController(accessory)
    }

    /// What is shown and in which order. Sorting is for the active pane, the rest for all of them.
    @objc private func displayClicked(_ sender: NSButton) {
        let now = active.sortOrder(active.path).field
        let sorts: [(Action, String, SortField)] = [(.sortName, "Name", .name), (.sortModified, "Date Modified", .modified), (.sortSize, "Size", .size), (.sortKind, "Type", .kind)]
        let m = menu([[.sectionHeader(title: "Sort This Pane By")] + sorts.map { entry($0.0, $0.1, checked: now == $0.2) } + [submenu("Column in Narrow Panes", active.columnMenu())],
                      [.sectionHeader(title: "Show"), entry(.foldersFirst, "Folders on Top", checked: store.state.foldersFirst != false), entry(.hidden, "Hidden Files", checked: store.state.showHidden),
                       entry(.sidebar, "Sidebar", checked: store.state.showSidebar == true), entry(.singlePane, "One Pane Only", checked: store.state.singlePane)]])
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.isFlipped ? sender.bounds.maxY + 5 : -5), in: sender)
    }

    private var navigation: [NSButton] = []
    private var navigationActions: [Action] { [.back, .forward, .parent, .newTab, .newPane, .commandLine] }
    private func addNavigation(to window: NSWindow) {
        let box = NSView()
        var x: CGFloat = 6
        for (i, symbol) in ["chevron.left", "chevron.right", "chevron.up", "plus", "rectangle.split.2x1", "terminal"].enumerated() {
            let a = navigationActions[i]
            let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: a.spec.title) ?? NSImage(), target: self, action: #selector(navigationClicked(_:)))
            b.tag = i
            b.isBordered = false
            b.refusesFirstResponder = true
            b.toolTip = "\(a.spec.title)  \(a.shortcut)"
            if i == 3 { x += 8 }
            b.frame = NSRect(x: x, y: 3, width: 26, height: 22)
            x += 27
            box.addSubview(b)
            navigation.append(b)
        }
        box.frame = NSRect(x: 0, y: 0, width: x + 4, height: 28)
        addSidebarButton(to: box)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = box
        accessory.layoutAttribute = .leading
        window.addTitlebarAccessoryViewController(accessory)
    }
    /// First in the row, so everything else moves along to make room.
    private func addSidebarButton(to box: NSView) {
        let a = Action.sidebar
        let b = NSButton(image: NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: a.spec.title) ?? NSImage(), target: self, action: #selector(sidebarClicked))
        b.isBordered = false
        b.refusesFirstResponder = true
        b.toolTip = "\(a.spec.title)  \(a.shortcut)"
        b.frame = NSRect(x: 6, y: 3, width: 26, height: 22)
        b.contentTintColor = store.state.showSidebar == true ? .controlAccentColor : nil
        for v in box.subviews { v.frame.origin.x += 35 }
        box.frame.size.width += 35
        box.addSubview(b)
        sidebarButton = b
    }
    @objc private func sidebarClicked() { perform(.sidebar) }
    private func toggleSidebar() {
        let show = sidebar.isHidden
        store.state.showSidebar = show
        store.save()
        sidebar.isHidden = !show
        if show { sidebar.reload() }
        sidebarButton?.contentTintColor = show ? .controlAccentColor : nil
        root.needsLayout = true
    }

    // MARK: Sidebar

    var activePath: String { active.path }
    func displayName(_ path: String) -> String { active.title(path) }
    func sidebarPerform(_ a: Action) { if isAvailable(a) { perform(a) } else { NSSound.beep() } }
    func sidebarOpen(_ path: String, how: SidebarList.Open) {
        let pane = active, other = self.other
        whenReachable(path) { [weak self] p in
            if let self, self.isCovered(pane), self.showBeside(p, focus: true) { return }
            switch how {
            case .here: pane.navigate(p)
            case .otherPane: other.navigate(p)
            case .newTab: pane.newTab(); pane.navigate(p)
            }
            pane.focus()
        }
    }
    func sidebarMenu(for row: Sidebar.Row) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        m.allowsContextMenuPlugIns = false
        m.addItem(ClosureItem("Open in New Tab") { [weak self] in self?.sidebarOpen(row.path, how: .newTab) })
        m.addItem(ClosureItem("Open in Other Pane") { [weak self] in self?.sidebarOpen(row.path, how: .otherPane) })
        if Trash.root(of: row.path) != nil {
            m.addItem(.separator())
            m.addItem(ClosureItem("Empty Trash…") { [weak self] in self?.emptyTrash() })
            return m
        }
        if let url = row.away {
            m.addItem(.separator())
            m.addItem(ClosureItem("Forget “\(row.title)”") { Servers.shared.forget(url) })
            return m
        }
        m.addItem(ClosureItem("Show in Finder") { DefaultManager.showInFinder([row.path]) })
        m.addItem(.separator())
        let pinned = store.state.pins.contains(row.path)
        m.addItem(ClosureItem(pinned ? "Unpin" : "Pin") { [weak self] in self?.togglePin(row.path) })
        if row.isDrive { m.addItem(ClosureItem("\(Servers.shared.mount(of: row.path) == nil ? "Eject" : "Disconnect") “\(row.title)”") { [weak self] in self?.eject(row.path) }) }
        else if !pinned { m.addItem(ClosureItem("Remove from Recent") { [weak self] in self?.store.state.frecency.forget(row.path); self?.store.save(); self?.sidebar.reload() }) }
        return m
    }
    func sidebarDropOperation(_ s: NSDraggingInfo, into dir: String) -> NSDragOperation { active.dropOperation(s, into: dir) }
    func sidebarDropped(_ s: NSDraggingInfo, into dir: String) -> Bool { active.drop(s, into: dir) }

    /// Panes leave the drive first, or macOS refuses because it's in use.
    func eject(_ path: String) {
        let name = Paths.name(path), server = Servers.shared.mount(of: path) != nil
        for p in panes where p.path == path || p.path.hasPrefix(path + "/") { p.navigate(Store.home) }
        toast.show("\(server ? "Disconnecting" : "Ejecting") “\(name)”…", seconds: nil)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var failure: Error?
            do { try NSWorkspace.shared.unmountAndEjectDevice(at: URL(fileURLWithPath: path)) } catch { failure = error }
            DispatchQueue.main.async {
                if let failure { self?.toast.show("“\(name)” couldn’t be \(server ? "disconnected" : "ejected"): \(failure.localizedDescription)", error: true) }
                else { self?.toast.show("\(server ? "Disconnected" : "Ejected") “\(name)”", seconds: 2) }
                self?.sidebar.reload()
            }
        }
    }

    @objc private func navigationClicked(_ b: NSButton) {
        let a = navigationActions[b.tag]
        if isAvailable(a) { perform(a) }
    }

    // MARK: Mouse

    var canClosePane: Bool { panes.count > 2 && !store.state.singlePane || !companions.isEmpty }
    func showsFreeSpace(_ pane: PaneView) -> Bool { slots.last { ($0 as? PaneView)?.volume == pane.volume && $0.bounds.width > 280 } === pane }
    func freeSpaceMoved() { panes.forEach { $0.redrawStatus() } }
    var acceptsDrops: Bool { guide?.isCover != true && !palette.isOpen && window?.attachedSheet == nil }
    func paneReceived(_ paths: [String], in dir: String, _ kind: TransferKind) { transfer(kind, paths, to: dir) }
    func paneTrashed(_ paths: [String]) { if !paths.isEmpty { trash(paths) } }

    /// Files that the other app only writes once they are dropped, such as mail attachments.
    func paneReceived(_ promises: [NSFilePromiseReceiver], in dir: String) {
        let staging = Unpacked.shared.newFolder(), queue = OperationQueue()
        var arrived: [String] = [], problem: String?, waiting = Set(promises.indices), finish: DispatchWorkItem?
        for (i, p) in promises.enumerated() {
            p.receivePromisedFiles(atDestination: URL(fileURLWithPath: staging), options: [:], operationQueue: queue) { url, error in
                DispatchQueue.main.async {
                    if let error { problem = error.localizedDescription } else { arrived.append(url.path) }
                    waiting.remove(i)
                    guard waiting.isEmpty else { return }
                    // One promise can bring several files without saying how many.
                    finish?.cancel()
                    let work = DispatchWorkItem { done() }
                    finish = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
                }
            }
        }
        func done() {
            if let problem { toast.show(problem, error: true) }
            guard !arrived.isEmpty else { return }
            let files = arrived
            self.operate("Copying \(Format.items(files)) to \(self.active.title(dir))", kind: .copy, writes: files.map { Paths.join(dir, Paths.name($0)) }, destination: dir) { progress in
                var r = FileOperations.transfer(.move, files, into: dir, policy: .keepBoth, progress: progress)
                // Undoing puts them in the Trash, not back in the temporary folder.
                r.undo = r.undo.map { if case .moved(_, let to) = $0 { return .created(to) } else { return $0 } }
                return r
            } done: { r in
                for p in self.panes where p.path == dir { p.reload(select: r.produced.first.map(Paths.name)) }
                self.record("Copied \(Format.items(r.produced)) to \(self.active.title(dir))", r)
            }
        }
    }

    private func menu(_ groups: [[NSMenuItem]]) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        // Or macOS adds a second Services menu to right-click menus.
        m.allowsContextMenuPlugIns = false
        for g in groups where !g.isEmpty {
            if m.numberOfItems > 0 { m.addItem(.separator()) }
            g.forEach(m.addItem)
        }
        return m
    }
    private func entry(_ a: Action, _ title: String? = nil, checked: Bool = false) -> NSMenuItem {
        let s = a.spec
        // Shown in these menus only: in the menu bar, a bare space would be taken from whatever is being typed.
        let space = a == .preview
        return ClosureItem(title ?? s.title, key: space ? " " : s.key, mods: space ? [] : s.mods, on: !(a.changesFolder && active.archive != nil), checked: checked) { [weak self] in self?.perform(a) }
    }
    private func entry(_ title: String, _ key: String, _ a: ClipboardAction, on: Bool = true) -> NSMenuItem {
        ClosureItem(title, key: key, mods: .command, on: on) { [weak self] in self?.performClipboard(a) }
    }
    private func submenu(_ title: String, _ m: NSMenu) -> NSMenuItem { let i = NSMenuItem(title: title, action: nil, keyEquivalent: ""); i.submenu = m; return i }

    func paneMenu(_ pane: PaneView, onItem: Bool) -> NSMenu {
        let inside = pane.archive != nil
        guard onItem, let item = pane.current else {
            let mode = store.view(pane.path).mode
            if trashRoot != nil { return menu([[entry(.emptyTrash)], [submenu("Sort By", pane.sortMenu()), entry(.refresh)]]) }
            return menu([[entry(.newFolder), entry(.newFile), entry("Paste", "v", .paste, on: !inside), entry(.pasteMove)],
                         [submenu("View", menu([[entry(.viewList, "List", checked: mode == .list), entry(.viewSmall, "Small Grid", checked: mode == .small), entry(.viewBig, "Big Grid", checked: mode == .big)]])),
                          submenu("Sort By", pane.sortMenu()), entry(.hidden, store.state.showHidden ? "Hide Hidden Files" : "Show Hidden Files"), entry(.refresh)],
                         [entry(.ask), entry(.inbox), entry(.allSizes), entry(.spaceMap), entry(.duplicates), entry(.compare), entry(.terminal), entry(.pin, store.state.pins.contains(pane.path) ? "Unpin This Folder" : "Pin This Folder"), entry(.reveal)]])
        }
        if trashRoot != nil {
            return menu([[entry(.putBack), entry(.moveTo), entry(.copyTo)], [entry(.open), entry(.preview), entry(.info), entry(.reveal)], [entry(.deleteForGood), entry(.emptyTrash)]])
        }
        let folder = pane.marks.isEmpty && pane.canEnter(item), archives = !inside && pane.targets.contains { Archive.isArchive($0) }
        return menu([[entry(.open)] + (folder ? [entry(.openInTab)] : []) + [entry(.openNextPane, folder ? "Open in Next Pane" : "Preview in Next Pane"), entry(.openWith), entry(.preview), entry(.info)],
                     [entry("Cut", "x", .cut, on: !inside), entry("Copy", "c", .copy), entry(.copyPath), entry(.duplicate)],
                     [entry(.copyOther), entry(.moveOther), entry(.copyTo), entry(.moveTo)],
                     [entry(.rename)] + (archives || inside ? [entry(.extract, inside ? "Extract Whole Archive" : nil)] : []) + [entry(.compress)] + (inside ? [] : [entry(.ask)])
                        + (item.isDirectory && !inside ? [entry(.folderSizes)] : []),
                     inside ? [] : quickMenu(pane),
                     [entry(.reveal), entry(.trash)]])
    }

    /// Quick actions that fit the marked files, and the services other apps offer for them.
    private func quickMenu(_ pane: PaneView) -> [NSMenuItem] {
        FileServices.shared.refresh()
        let kinds = targetKinds, paths = pane.targets, fitting = FileServices.shared.matching(kinds)
        func item(_ s: FileService) -> NSMenuItem { ClosureItem(s.title) { [weak self] in self?.run(s, on: paths) } }
        let own = Self.quickActions.filter { QuickAction.applies($0, kinds) }.map { entry($0) }, flows = fitting.filter { $0.workflow != nil }.map(item), others = fitting.filter { $0.workflow == nil }.map(item)
        let cuts = FileServices.shared.shortcuts.map { n in ClosureItem(n) { [weak self] in self?.run(shortcut: n, on: paths) } }
        return [("Quick Actions", own + flows), ("Services", others), ("Shortcuts", cuts)].filter { !$0.1.isEmpty }.map { submenu($0.0, menu([$0.1])) }
    }

    /// For tabs and the folders in the path.
    func paneBarMenu(_ pane: PaneView, folder: String) -> NSMenu {
        let several = pane.tabs.count > 1, pinned = store.state.pins.contains(folder)
        return menu([[ClosureItem("Open “\(pane.title(folder))” in New Tab") { pane.newTab(); pane.navigate(folder) },
                      ClosureItem("Open “\(pane.title(folder))” in New Pane") { [weak self] in self?.addPane(folder) }],
                     [ClosureItem("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(folder, forType: .string) },
                      ClosureItem(pinned ? "Unpin" : "Pin") { [weak self] in self?.togglePin(folder) }],
                     (several ? [entry(.closeTab)] : []) + (canClosePane ? [entry(.closePane)] : [])])
    }

    private func togglePin(_ folder: String? = nil) {
        let p = folder ?? active.path
        if let i = store.state.pins.firstIndex(of: p) { store.state.pins.remove(at: i); toast.show("Unpinned “\(active.title(p))”") }
        else {
            store.state.pins.append(p)
            let n = store.state.pins.count
            toast.show("Pinned “\(active.title(p))”", hint: n <= 9 ? "⌘\(n)" : "")
        }
        store.save()
        sidebar.reload()
    }
    func goToPin(_ i: Int) {
        guard store.state.pins.indices.contains(i) else { NSSound.beep(); return }
        go(store.state.pins[i], in: active)
    }

    private func go(_ path: String, in pane: PaneView) {
        whenReachable(path) { [weak self] in
            if let self, self.isCovered(pane), self.showBeside($0, focus: true) { return }
            pane.navigate($0)
        }
    }

    /// From the search panel: a pane or tab already on the folder comes forward; otherwise it opens in `pane`.
    /// `only` keeps to that pane, for when it was asked for by name.
    private func goOrSwitch(_ path: String, in pane: PaneView, only: Bool = false) {
        guard Servers.shared.mount(of: path) != nil || Servers.shared.away(path) == nil && (Paths.isDirectory(path) || Archive.locate(path) != nil) else { go(path, in: pane); return }
        if isCovered(pane), covered.isEmpty { go(path, in: pane); return }
        let others = only ? [] : panes.filter { $0 !== pane && !isCovered($0) }
        // What's on screen comes before tabs in the background.
        let shown = ([pane] + others).first { $0.path == path }
        guard let hit = shown ?? ([pane] + others).first(where: { $0.tabs.contains { $0.path == path } }) else { go(path, in: pane); return }
        if hit.path != path, let i = hit.tabs.firstIndex(where: { $0.path == path }) { hit.selectTab(i) }
        store.visited(path)
        if !only { hit.focus() }
    }


    /// Items sent by other apps: folders open, anything else is selected in its folder.
    func receive(_ paths: [String]) {
        if palette.isOpen { palette.close() }
        var shown: Set<String> = []
        for p in paths.map(Paths.normalize) {
            guard Paths.exists(p) else { toast.show("“\(Paths.name(p))” no longer exists", error: true); continue }
            let opens = Paths.isDirectory(p) && !NSWorkspace.shared.isFilePackage(atPath: p)
            let dir = opens || p == "/" ? p : Paths.parent(p)
            // One tab per folder, however many of its files were sent.
            guard shown.insert(dir).inserted else { continue }
            showInTab(dir, select: dir == p ? nil : Paths.name(p))
        }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        // A plan being reviewed stays in front.
        active.focus()
    }
    private func showInTab(_ dir: String, select: String?) {
        let pane = active
        if let i = pane.tabs.firstIndex(where: { $0.path == dir }) {
            pane.selectTab(i)
            if let select { pane.navigate(dir, select: select) }
        } else {
            pane.newTab()
            pane.navigate(dir, select: select)
        }
    }

    private func toggleDefault() {
        let on = !DefaultManager.isDefault
        DefaultManager.set(on) { [weak self] error in
            if let error { self?.toast.show(error.localizedDescription, error: true, seconds: 7); return }
            self?.toast.show(on ? "Folders now open in Volet" : "Folders now open in Finder", hint: "reopen other apps to apply everywhere", seconds: 6)
        }
    }

    private func openTargets() {
        let t = active.targets
        if t.count == 1, active.marks.isEmpty, active.current.map(active.canEnter) == true { active.openCurrent(); return }
        if active.archive != nil { unpack(t) { self.open($0) } } else { open(t) }
    }
    private func open(_ t: [String]) {
        for p in t {
            if !NSWorkspace.shared.open(URL(fileURLWithPath: p)) { toast.show("No app could open “\(Paths.name(p))”", error: true) }
            else if active.archive == nil { store.picked(p) }
        }
    }

    private func openTerminal() {
        let known = ["com.mitchellh.ghostty", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "com.apple.Terminal"]
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let id = known.first(where: running.contains) ?? "com.apple.Terminal"
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        NSWorkspace.shared.open([URL(fileURLWithPath: active.folder)], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Panel uses

    /// Pins, then recent folders; or a live listing for typed paths; or an index search.
    /// Typed text is a path to complete rather than words to look for.
    static func isPath(_ text: String) -> Bool { text.hasPrefix("/") || text.hasPrefix("~") || text.contains("/") }

    /// Folder for names such as ["dev", "fast"]: the first here or anywhere in the index, the rest inside it.
    private func resolve(_ parts: [String]) -> String? {
        guard let first = parts.first?.trimmingCharacters(in: .whitespaces), !first.isEmpty else { return nil }
        func child(_ dir: String, _ name: String) -> String? {
            let key = TextKey.fold(name), hidden = name.hasPrefix(".") || store.state.showHidden
            let dirs = listing(dir).filter { $0.isBrowsable && (hidden || !$0.isHidden) }
            if let exact = dirs.first(where: { $0.key == key }) { return Paths.join(dir, exact.name) }
            return dirs.compactMap { i in Matcher.score(key, i.key).map { ($0, i) } }.max { $0.0 < $1.0 }.map { Paths.join(dir, $0.1.name) }
        }
        let here = active.path
        let key = TextKey.fold(first)
        var dir = listing(here).first(where: { $0.isBrowsable && $0.key == key }).map { Paths.join(here, $0.name) }
            ?? store.index.search(first, frecency: store.state.frecency, limit: 1).first
        for part in parts.dropFirst() where !part.isEmpty {
            guard let d = dir else { return nil }
            dir = child(d, part)
        }
        return dir
    }

    /// What to do with a folder that isn't there yet. A name without a path is for one in `base`.
    private struct NewFolder { var base: String, run: (String) -> Void, alternate: ((String) -> Void)? }
    private func newFolderItem(_ text: String, _ new: NewFolder) -> PaletteItem? {
        let typed = text.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty, typed != "~" else { return nil }
        let path = Paths.normalize(typed.hasPrefix("~/") ? Store.home + typed.dropFirst(1) : typed.hasPrefix("/") ? typed : Paths.join(new.base, typed))
        guard Archive.locate(path) == nil, Trash.root(of: path) == nil else { return nil }
        if Servers.shared.mount(of: path) != nil {
            // Asking a server could take a while: goes by what it already listed.
            let there = listing(Paths.parent(path)), key = TextKey.fold(Paths.name(path))
            guard !there.isEmpty, !there.contains(where: { $0.key == key }) else { return nil }
        } else {
            let from = Paths.nearestExisting(path)
            guard from != path, Paths.isDirectory(from), access(from, W_OK) == 0 else { return nil }
        }
        return PaletteItem(title: "New folder “\(Paths.name(path))”", detail: "in \(Paths.abbreviate(Paths.parent(path), home: Store.home))", icon: NSWorkspace.shared.icon(for: .folder),
                           run: { new.run(path) }, alternate: new.alternate.map { f in { f(path) } })
    }
    private func folderItems(_ text: String, first: [(String, String)] = [], new: NewFolder? = nil, run: @escaping (String) -> Void, alternate: ((String) -> Void)? = nil) -> [PaletteItem] {
        /// After the best few, so that it can be seen without being what ↩ does when a folder fits.
        func withNew(_ items: [PaletteItem]) -> [PaletteItem] {
            guard let item = new.flatMap({ newFolderItem(text, $0) }) else { return items }
            var out = items
            out.insert(item, at: min(4, out.count))
            return out
        }
        func make(_ p: String, title: String? = nil, shortcut: String = "") -> PaletteItem {
            let short = Paths.abbreviate(p, home: Store.home)
            return PaletteItem(title: title ?? active.title(p), detail: title != nil || p == Store.home || p == "/" ? short : Paths.abbreviate(Paths.parent(p), home: Store.home), icon: Icons.shared.icon(path: p), shortcut: shortcut,
                               run: { run(p) }, alternate: alternate.map { f in { f(p) } }, completion: short.hasSuffix("/") ? short : short + "/")
        }
        // “desktop/” or “dev/fast/”: the first part is any folder by name, or one here.
        if !text.hasPrefix("/"), !text.hasPrefix("~"), text.contains("/"), let base = resolve(text.split(separator: "/", omittingEmptySubsequences: false).dropLast().map(String.init)) {
            let tail = text.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
            let short = Paths.abbreviate(base, home: Store.home)
            return folderItems((short.hasSuffix("/") ? short : short + "/") + tail, first: first, new: new, run: run, alternate: alternate)
        }
        if text.hasPrefix("/") || text.hasPrefix("~") {
            let typed = text == "~" ? "~/" : text
            let expanded = typed.hasPrefix("~/") ? Store.home + typed.dropFirst(1) : typed
            let full = Paths.normalize(expanded)
            let dir = expanded.hasSuffix("/") ? full : Paths.parent(full)
            let tail = expanded.hasSuffix("/") ? "" : Paths.name(full)
            var out: [PaletteItem] = []
            if tail.isEmpty, Servers.shared.mount(of: full) != nil || Paths.isDirectory(full) { out.append(make(full, title: "Go to this folder")) }
            let key = TextKey.fold(tail), hidden = tail.hasPrefix(".") || store.state.showHidden
            var found = listing(dir).filter { $0.isBrowsable && (hidden || !$0.isHidden) }.compactMap { i -> (Int, FileItem)? in
                tail.isEmpty ? (0, i) : Matcher.score(key, i.key).map { ($0, i) }
            }
            found.sort { $0.0 != $1.0 ? $0.0 > $1.0 : TextKey.naturalCompare($0.1.key, $1.1.key) < 0 }
            return withNew(out + found.prefix(200).map { make(Paths.join(dir, $0.1.name)) })
        }
        let query = text.trimmingCharacters(in: .whitespaces)
        if query.isEmpty {
            var seen = Set(first.map(\.0)), out = first.map { make($0.0, title: $0.1) }
            for (i, p) in store.state.pins.enumerated() where seen.insert(p).inserted { out.append(make(p, shortcut: i < 9 ? "⌘\(i + 1)" : "")) }
            for p in store.state.frecency.top(30) where p != active.path && (Servers.shared.mount(of: p) != nil || Paths.isDirectory(p)) && seen.insert(p).inserted { out.append(make(p)) }
            return out
        }
        return withNew(folders(matching: query).map { make($0) })
    }
    /// Folders by name. iCloud Drive goes by the name it is shown under: nobody would type its real one.
    private func folders(matching query: String, limit: Int? = nil) -> [String] {
        let found = limit.map { store.index.search(query, frecency: store.state.frecency, limit: $0) } ?? store.index.search(query, frecency: store.state.frecency)
        guard query.count > 1, (Matcher.score(TextKey.fold(query), TextKey.fold(ICloud.name)) ?? 0) >= 500, Paths.isDirectory(ICloud.drive) else { return found }
        return [ICloud.drive] + found.filter { $0 != ICloud.drive }
    }

    private var listed: (path: String, items: [FileItem]) = ("", [])
    /// Directory listing for path completion; a slow disk fills in late instead of blocking.
    private func listing(_ dir: String) -> [FileItem] {
        if listed.path == dir { return listed.items }
        listed = (dir, [])
        final class Box { var items: [FileItem]? }
        let box = Box(), done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInteractive).async {
            let items = (try? DirectoryLoader.load(dir)) ?? []
            box.items = items
            done.signal()
            DispatchQueue.main.async {
                guard self.listed.path == dir, self.listed.items.count != items.count else { return }
                self.listed.items = items
                self.palette.refresh()
            }
        }
        if done.wait(timeout: .now() + .milliseconds(80)) == .success { listed.items = box.items ?? [] }
        return listed.items
    }

    /// The search panels hand over to each other, keeping what was typed.
    private func openSearch(_ kinds: Kinds) {
        if let everything { everything.switchTo(kinds); return }
        let text = palette.text
        palette.close()
        showEverything(kinds, text: text)
    }
    private func openFileSearch() {
        if findingFiles { return }
        let text = palette.text
        palette.close()
        showFindFiles(text: text)
    }
    private var findingFiles = false
    private var everything: EverythingState?
    final class EverythingState { var kinds = Kinds.all, text = "", switchTo: (Kinds) -> Void = { _ in } }

    private func showFindFiles(text: String = "") {
        store.refreshIndex()
        findingFiles = true
        let pane = active, other = self.other, here = active.folder, search = fileSearch
        func label() -> String { "\(Kinds.files.label)  ·  \(search.scope.title)  ·  \(search.folder == nil ? "Everywhere" : "In \(pane.title(here))")" }
        search.begin()
        search.prepare()
        search.onUpdate = { [weak self] in self?.palette.refresh(live: true) }
        func show(_ path: String, in p: PaneView) {
            guard Paths.exists(path) else { store.state.picks?.forget(path); toast.show("“\(Paths.name(path))” no longer exists", error: true); return }
            store.picked(path)
            if self.isCovered(p), self.showBeside(Paths.parent(path), select: Paths.name(path), focus: true) { return }
            p.navigate(Paths.parent(path), select: Paths.name(path))
        }
        var config = PaletteConfig(label: label(), placeholder: Kinds.files.placeholder, hint: "↩ show     ⌘↩ show in other pane     ⌥↩ open     ⇥ names or contents     ⇧⇥ this folder only", empty: "") { text in
            search.search(text)
            return search.results.map { r in
                PaletteItem(title: Paths.name(r.path), detail: Paths.abbreviate(Paths.parent(r.path), home: Store.home), icon: Icons.shared.icon(file: r.path), shortcut: r.inText ? "in text" : "",
                            run: { show(r.path, in: pane) }, alternate: { show(r.path, in: other) },
                            open: { [weak self] in self?.open([r.path]) }, id: r.path)
            }
        }
        config.status = { search.status }
        config.emptyText = { text in text.trimmingCharacters(in: .whitespaces).isEmpty ? "Type part of a name, or 3 letters or more to look inside files" : search.status.isEmpty ? "No files found" : "Searching…" }
        config.onTab = { back in
            if back { search.setFolder(search.folder == nil ? here : nil) } else {
                let all = FileSearch.Scope.allCases
                search.setScope(all[(all.firstIndex(of: search.scope)! + 1) % all.count])
            }
            return label()
        }
        config.text = text
        config.onClose = { [weak self] in search.end(); self?.findingFiles = false; self?.tidyMemory() }
        palette.show(config)
    }

    /// Folders open in other panes, as destinations. The target of F5 and F6 comes first, then the nearest ones.
    private var paneChoices: [(String, String)] {
        let here = activeIndex, target = panes.firstIndex { $0 === other } ?? here
        var seen: Set<String> = [active.path]
        return panes.indices.filter { $0 != here }
            .sorted { ($0 == target ? 0 : abs($0 - here), $0) < ($1 == target ? 0 : abs($1 - here), $1) }
            .filter { seen.insert(panes[$0].path).inserted }
            .map { (panes[$0].path, panes.count == 2 ? "Other pane" : $0 == here + 1 ? "Next pane" : $0 == here - 1 ? "Previous pane" : "Pane \($0 + 1)") }
    }

    /// Any folder, for a tool to do something with. With `base`, also one that has yet to be made, which `then` is told.
    func chooseFolder(_ label: String, hint: String = "↩ choose     ⇥ complete path     esc cancel", items: (() -> [PaletteItem])? = nil, recent: [String] = [], base: String? = nil, then: @escaping (String, Bool) -> Void) {
        listed.path = ""
        let here = recent.map { ($0, DatedFolders.shown($0) ?? displayName($0)) } + ([(active.path, "This pane")] + paneChoices).filter { !recent.contains($0.0) }
        palette.show(PaletteConfig(label: label, placeholder: "Folder", hint: hint, empty: "No folder found") { [unowned self] text in if text.isEmpty, let items { return items() }; return folderItems(text, first: here, new: base.map { NewFolder(base: $0, run: { then($0, true) }, alternate: nil) }, run: { then($0, false) }) })
    }
    func showDestination(_ kind: TransferKind) {
        let sources = active.targets
        guard !sources.isEmpty else { NSSound.beep(); return }
        listed.path = ""
        let verb = kind == .copy ? "Copy" : "Move", places = paneChoices, here = active.archive.map { Paths.parent($0.file) } ?? active.path
        palette.show(PaletteConfig(label: "\(verb) \(Format.items(sources)) to", placeholder: "Destination folder", hint: "↩ \(verb.lowercased())     ⌘↩ \(verb.lowercased()) and go there     ⇥ complete path     esc cancel", empty: "No folder found") { [unowned self] text in
            folderItems(text, first: places, new: NewFolder(base: here, run: { self.transfer(kind, sources, to: $0, making: true) }, alternate: { self.transfer(kind, sources, to: $0, goThere: true, making: true) }), run: { self.transfer(kind, sources, to: $0) },
                        alternate: { self.transfer(kind, sources, to: $0, goThere: true) })
        })
    }

    /// Folders, files and actions in one list.
    /// What ⌘K lists; ⇥ goes through them.
    enum Kinds: Int, CaseIterable {
        case all, folders, files, actions
        var title: String { ["Everything", "Folders", "Files", "Actions"][rawValue] }
        var label: String { "Search \(title.lowercased())" }
        var placeholder: String { ["Folder, file or action", "Folder name or path", "File name or words inside the file", "Action name"][rawValue] }
    }

    private func showEverything(_ kinds: Kinds = .all, text: String = "") {
        store.refreshIndex()
        findOtherTrashes()
        FileServices.shared.refresh { [weak self] in if self?.everything != nil { self?.palette.refresh(live: true) } }
        listed.path = ""
        let pane = active, other = self.other, search = fileSearch
        // Always everywhere, names and contents, whatever ⇧⌘P was last set to.
        if search.scope != .all { search.setScope(.all) }
        if search.folder != nil { search.setFolder(nil) }
        search.begin()
        search.onUpdate = { [weak self] in self?.palette.refresh(live: true) }
        let state = EverythingState()
        state.kinds = kinds
        state.text = text
        everything = state
        func show(_ path: String, in p: PaneView) {
            guard Paths.exists(path) else { store.state.picks?.forget(path); toast.show("“\(Paths.name(path))” no longer exists", error: true); return }
            store.picked(path)
            if self.isCovered(p), self.showBeside(Paths.parent(path), select: Paths.name(path), focus: true) { return }
            p.navigate(Paths.parent(path), select: Paths.name(path))
        }
        func fileItem(_ r: FileSearch.Result) -> PaletteItem {
            PaletteItem(title: Paths.name(r.path), detail: Paths.abbreviate(Paths.parent(r.path), home: Store.home), icon: Icons.shared.icon(file: r.path), shortcut: r.inText ? "in text" : "",
                        run: { show(r.path, in: pane) }, alternate: { show(r.path, in: other) },
                        open: { [weak self] in self?.open([r.path]) }, id: r.path)
        }
        func hint() -> String {
            let next = Kinds(rawValue: (state.kinds.rawValue + 1) % Kinds.allCases.count)!
            let open = state.kinds == .actions ? "↩ run" : state.kinds == .files ? "↩ show     ⌘↩ in other pane     ⌥↩ open" : "↩ open     ⌘↩ in other pane"
            let path = state.kinds != .files && state.kinds != .actions && Self.isPath(state.text)
            return "\(open)     \(path ? "⇥ or → complete path     ⇧⇥ \(Kinds(rawValue: (state.kinds.rawValue + 3) % 4)!.title.lowercased())" : "\(state.kinds == .all || state.kinds == .folders ? "/ or → into folder     " : "")⇥ \(next == .all ? "everything" : next.title.lowercased() + " only")")     esc close"
        }
        var config = PaletteConfig(label: kinds.label, placeholder: kinds.placeholder, hint: hint(), empty: "Nothing found") { [unowned self] text in
            if state.text != text { state.text = text; self.palette.setHint(hint()) }
            if state.kinds != .files, state.kinds != .actions, Self.looksLikeServer(text) { search.search(""); return addressItem(text).map { [$0] } ?? [] }
            let query = text.trimmingCharacters(in: .whitespaces), path = Self.isPath(text)
            func folders(_ text: String) -> [PaletteItem] { folderItems(text, run: { self.goOrSwitch($0, in: pane) }, alternate: { self.goOrSwitch($0, in: other, only: true) }) }
            switch state.kinds {
            case .folders: search.search(""); return (query.isEmpty || path ? [] : serverItems(query)) + folders(text)
            case .files: search.prepare(); search.search(text); return search.results.map(fileItem)
            case .actions: search.search(""); return actionItems(text)
            case .all: search.prepare()
            }
            if query.isEmpty || path { search.search(""); return folders(text) }
            let actions = actionItems(text), folded = TextKey.fold(query)
            // An action whose name starts with what was typed is most likely what's wanted.
            let direct = actions.prefix(3).filter { a in TextKey.fold(a.title).split(separator: UInt8(ascii: " ")).contains { $0.starts(with: folded.prefix(max(2, min(folded.count, 4)))) } || TextKey.fold(a.title).starts(with: folded) }
            func folderItem(_ p: String) -> PaletteItem {
                PaletteItem(title: pane.title(p), detail: Paths.abbreviate(Paths.parent(p), home: Store.home), icon: Icons.shared.icon(path: p),
                            run: { self.goOrSwitch(p, in: pane) }, alternate: { self.goOrSwitch(p, in: other, only: true) }, completion: Paths.abbreviate(p, home: Store.home) + "/", id: p)
            }
            // What gets used often comes first, whatever its kind.
            var usual = (store.state.picks ?? Frecency()).usual(matching: query, name: { $0.hasPrefix("/") ? "" : String($0.dropFirst(Store.action("").count)) })
                .compactMap { u in actions.first { $0.id == u.key }.map { (u.score, $0) } }
            usual += store.usual(query, files: false).filter { $0.path != pane.path }.map { ($0.score, folderItem($0.path)) }
            usual += store.usual(query, files: true).map { ($0.score, fileItem(.init(path: $0.path, inText: false))) }
            let first = usual.sorted { $0.0 > $1.0 }.prefix(3).map(\.1), taken = Set(first.compactMap(\.id))
            let found = self.folders(matching: query, limit: 5).filter { !taken.contains($0) }.map(folderItem)
            search.search(text)
            let shown = taken.union(found.compactMap(\.id))
            let files = search.results.filter { !shown.contains($0.path) }.prefix(8).map(fileItem)
            let rest = actions.filter { a in !direct.contains { $0.id == a.id } }.prefix(direct.isEmpty ? 4 : 2)
            func left(_ a: some Sequence<PaletteItem>) -> [PaletteItem] { a.filter { !taken.contains($0.id ?? "") } }
            return first + left(direct) + serverItems(query).prefix(3) + found + files + left(rest)
        }
        config.status = {
            // Before anything is typed, only the list of files has something to say about files.
            let blank = state.text.trimmingCharacters(in: .whitespaces).isEmpty
            return state.kinds == .files || (state.kinds == .all && !blank && !Self.isPath(state.text)) ? search.status : ""
        }
        config.emptyText = { text in
            let blank = text.trimmingCharacters(in: .whitespaces).isEmpty
            switch state.kinds {
            case .files: return blank ? "Type part of a name, or 3 letters or more to look inside files" : search.status.isEmpty ? "No files found" : "Searching…"
            case .folders: return "No folder found"
            case .actions: return "No such action"
            case .all: return search.status.isEmpty ? "Nothing found" : "Searching…"
            }
        }
        config.onTab = { [unowned self] back in
            // A path being typed completes, as in ⌘P.
            if !back, state.kinds != .files, state.kinds != .actions, Self.isPath(state.text) { return nil }
            let n = Kinds.allCases.count
            state.kinds = Kinds(rawValue: (state.kinds.rawValue + (back ? n - 1 : 1)) % n)!
            self.palette.setHint(hint())
            self.palette.setPlaceholder(state.kinds.placeholder)
            return state.kinds.label
        }
        state.switchTo = { [unowned self] k in
            guard k != state.kinds else { return }
            state.kinds = k
            self.palette.setHint(hint())
            self.palette.setLabel(k.label)
            self.palette.setPlaceholder(k.placeholder)
            self.palette.refresh()
        }
        config.text = text
        config.onClose = { [weak self] in search.end(); self?.everything = nil; self?.tidyMemory() }
        palette.show(config)
    }

    private func actionItems(_ text: String) -> [PaletteItem] {
        let actions = Action.allCases.filter { !$0.isSearch && ($0 != .cancel || isBusy) && applies($0) && !($0 == .trash && trashRoot != nil) }
        do {
            let tokens = Matcher.tokens(text)
            let extras: [(String, String, () -> Void)] = [("Undo", "⌘Z", { self.performClipboard(.undo) }), ("Redo", "⇧⌘Z", { self.performClipboard(.redo) }),
                                                          ("Copy", "⌘C", { self.performClipboard(.copy) }), ("Cut", "⌘X", { self.performClipboard(.cut) }), ("Paste", "⌘V", { self.performClipboard(.paste) }),
                                                          ("Mark All", "⌘A", { self.active.markAll() })]
            var scored: [(Int, PaletteItem)] = []
            let picks = store.state.picks ?? Frecency()
            func consider(_ title: String, _ group: String, _ shortcut: String, _ run: @escaping () -> Void) {
                var total = 0
                for t in tokens {
                    if let s = Matcher.score(t, TextKey.fold(title)) { total += s } else if let s = Matcher.score(t, TextKey.fold(group)) { total += s / 3 } else { return }
                }
                let id = Store.action(title)
                scored.append((total + picks.usual(id), PaletteItem(title: title, detail: "Action  ·  \(group)", icon: Self.actionIcon, selectedIcon: Self.selectedActionIcon, shortcut: shortcut,
                                                                    run: { [weak self] in self?.store.picked(id); run() }, id: id)))
            }
            // Those for the marked files come first when nothing is typed, as they only show when they fit.
            for a in actions.filter(\.isQuickAction) + actions.filter({ !$0.isQuickAction }) { consider(a.spec.title, a.isQuickAction ? "Quick Actions" : a.spec.menu, a.shortcut) { self.perform(a) } }
            for e in extras { consider(e.0, "Edit", e.1, e.2) }
            for o in outsideActions() { consider(o.title, o.group, "", o.run) }
            for t in otherTrashes { consider("Go to \(active.title(t))", "Go", "") { self.openTrash(t) } }
            return scored.enumerated().sorted { $0.element.0 != $1.element.0 ? $0.element.0 > $1.element.0 : $0.offset < $1.offset }.map(\.element.1)
        }
    }
    private static let actionIcon = commandIcon(Theme.dim), selectedActionIcon = commandIcon(.white)
    private static func commandIcon(_ color: NSColor) -> NSImage? {
        guard let s = NSImage(systemSymbolName: "command", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 13, weight: .regular)) else { return nil }
        return NSImage(size: NSSize(width: 20, height: 20), flipped: false) { r in
            s.draw(in: NSRect(x: (r.width - s.size.width) / 2, y: (r.height - s.size.height) / 2, width: s.size.width, height: s.size.height))
            color.set(); r.fill(using: .sourceAtop); return true
        }
    }

    private func showOpenWith() {
        if active.archive != nil, !active.targets.isEmpty { unpack(active.targets) { self.showOpenWith($0) } } else { showOpenWith(active.targets) }
    }
    private func showOpenWith(_ targets: [String]) {
        guard let first = targets.first else { NSSound.beep(); return }
        let url = URL(fileURLWithPath: first), preferred = NSWorkspace.shared.urlForApplication(toOpen: url)
        var apps = NSWorkspace.shared.urlsForApplications(toOpen: url)
        apps.sort { ($0 == preferred ? 0 : 1, $0.lastPathComponent) < ($1 == preferred ? 0 : 1, $1.lastPathComponent) }
        palette.show(PaletteConfig(label: "Open \(Format.items(targets)) with", placeholder: "App name", hint: "↩ open     esc cancel", empty: "No app can open this") { text in
            let q = TextKey.fold(text.trimmingCharacters(in: .whitespaces))
            return apps.compactMap { app in
                let name = app.deletingPathExtension().lastPathComponent
                if !q.isEmpty, Matcher.score(q, TextKey.fold(name)) == nil { return nil }
                return PaletteItem(title: name, detail: app == preferred ? "Default" : "", icon: Icons.shared.icon(path: app.path)) {
                    NSWorkspace.shared.open(targets.map { URL(fileURLWithPath: $0) }, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
                }
            }
        })
    }

    private func showNewFolder() {
        let pane = active, dir = active.path, marked = active.marks.isEmpty ? [] : active.targets
        palette.show(PaletteConfig(label: "New folder in \(pane.title(dir))", placeholder: "Name (a/b/c makes nested folders)", hint: marked.isEmpty ? "↩ create     ⌘↩ create and open     esc cancel" : "↩ create     ⌘↩ create and move marked items in     esc cancel", empty: "Type a name") { [unowned self] text in
            let name = text.trimmingCharacters(in: .whitespaces)
            if name.isEmpty { return [] }
            func create(_ then: @escaping (String) -> Void) {
                operate("Creating folder", writes: [Paths.normalize(Paths.join(dir, name))]) { _ in
                    do { return try FileOperations.makeFolder(name, in: dir) } catch { var r = OperationResult(); r.errors = [error.localizedDescription]; return r }
                } done: { r in
                    guard let made = r.produced.first else { return }
                    self.store.index.add(made)
                    self.record("Created “\(name)”", r)
                    then(made)
                }
            }
            return [PaletteItem(title: "Create “\(name)”", icon: NSWorkspace.shared.icon(for: .folder),
                                run: { create { if pane.path == dir { pane.reload(select: Paths.name($0)) } } },
                                alternate: { create { made in
                                    let deepest = Paths.normalize(Paths.join(dir, name))
                                    if marked.isEmpty { pane.navigate(deepest) } else { pane.reload(select: Paths.name(made)); self.transfer(.move, marked, to: deepest) }
                                } })]
        })
    }

    // MARK: File operations

    private struct Done { let label: String; let steps: [UndoStep] }
    private var undoStack: [Done] = [], redoStack: [Done] = []
    var isBusy: Bool { !center.active.isEmpty }
    /// Working out sizes can be dropped at any time; these can't.
    var hasUnfinishedFiles: Bool { center.active.contains { $0.kind != .measure } }
    private var ticker: Timer?
    private var announced: Set<ObjectIdentifier> = []
    private var unseenFailures = 0

    /// Queues work. Operations on unrelated files run side by side.
    @discardableResult
    func operate(_ label: String, kind: FileOperation.Kind = .other, reads: [String] = [], writes: [String], destination: String? = nil, heavy: Bool = false, sources: [String] = [],
                         _ work: @escaping (OperationProgress) -> OperationResult, retry: (([String]) -> Void)? = nil, done: @escaping (OperationResult) -> Void) -> FileOperation {
        let op = FileOperation(kind: kind, label: label, reads: reads, writes: writes, destination: destination, isHeavy: heavy, work: work) { [weak self] op in
            guard let self else { return }
            let result = op.result
            for case .moved(let from, let to) in result.undo { Inbox.shared.moved(from, to); self.store.folderMoved(from: from, to: to); self.panes.forEach { $0.sorts = Store.moved($0.sorts, from, to) } }
            if result.undo.contains(where: { if case .trashed = $0 { true } else { false } }) {
                var notes = self.store.state.trashNotes ?? TrashNotes()
                notes.add(result.undo)
                self.store.state.trashNotes = notes
                self.store.save()
            }
            if kind != .measure { FolderSizes.shared.index.touch(writes) }
            self.panes.forEach { $0.reload() }
            if let retry {
                if !result.failed.isEmpty { op.retry = { retry(result.failed) } }
                else if result.cancelled, result.undo.isEmpty { op.retry = { retry(sources) } }
            }
            done(result)
            if kind != .measure { self.tool?.filesChanged() }
            // An open preview keeps showing the picture as it was.
            if result.undo.contains(where: { if case .turned = $0 { true } else { false } }), QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { QLPreviewPanel.shared().refreshCurrentPreviewItem() }
            if let first = result.errors.first {
                if self.operationsView.isHidden { self.unseenFailures += 1 }
                self.toast.show(first + (result.errors.count > 1 ? "  (and \(result.errors.count - 1) more)" : ""), hint: "\(Action.operations.shortcut) details", error: true, seconds: 7)
            }
        }
        center.add(op)
        return op
    }

    private func operationsChanged() {
        if isBusy, ticker == nil {
            let t = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(t, forMode: .common)
            ticker = t
        } else if !isBusy { ticker?.invalidate(); ticker = nil; announced = [] }
        operationsView.refresh()
        updateBadge()
    }
    private func tick() {
        let now = Date()
        for op in center.active {
            op.sample(now: now)
            // Anything that isn't instant is mentioned once; the title bar shows it from then on.
            guard operationsView.isHidden, op.isListed, let start = op.startedAt, now.timeIntervalSince(start) > 0.5, announced.insert(ObjectIdentifier(op)).inserted else { continue }
            toast.show(op.label + "…", hint: "\(Action.operations.shortcut) progress   ⌘. cancel")
        }
        operationsView.refresh()
        updateBadge()
    }
    private func updateBadge() {
        // Not for work that is over in a blink.
        let shown = center.active.filter { $0.isListed && ($0.state == .queued || -($0.startedAt?.timeIntervalSinceNow ?? 0) > 0.3) }
        if !shown.isEmpty {
            let known = shown.compactMap(\.progress.fraction)
            let f = known.isEmpty ? nil : known.reduce(0, +) / Double(shown.count)
            let percent = f.map { "\(Int($0 * 100))%" } ?? "…"
            badge.show(shown.allSatisfy(\.isPaused) ? "Paused \(percent)" : shown.count == 1 ? percent : "\(shown.count) jobs  \(percent)", fraction: f)
        } else if unseenFailures > 0 { badge.show("\(unseenFailures) failed", color: Theme.error) } else { badge.show("") }
    }
    private func failuresSeen() { unseenFailures = 0; updateBadge() }

    /// Asks on the window, so copies and their progress carry on behind the question.
    func askToQuit() {
        guard let window, window.attachedSheet == nil else { return }
        let n = center.active.filter { $0.kind != .measure }.count, alert = NSAlert()
        alert.messageText = n == 1 ? "A file operation is still running" : "\(n) file operations are still running"
        alert.informativeText = "Quitting stops \(n == 1 ? "it" : "them") and removes unfinished copies. Files already finished stay where they are."
        alert.addButton(withTitle: "Keep Running")
        alert.addButton(withTitle: "Quit")
        alert.beginSheetModal(for: window) { [weak self] answer in
            alert.window.orderOut(nil)
            if answer == .alertSecondButtonReturn { self?.stopOperations { NSApp.terminate(nil) } } else { self?.refocus() }
        }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if hasUnfinishedFiles { askToQuit(); return false }
        return true
    }

    /// Cancels everything and calls back once unfinished copies are cleaned up.
    func stopOperations(then: @escaping () -> Void) {
        center.cancelAll()
        let start = Date()
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] t in
            // macOS ignores a request to quit while a sheet is still closing.
            guard let self, self.isBusy || self.window?.attachedSheet != nil, -start.timeIntervalSinceNow < 10 else { t.invalidate(); then(); return }
        }
        RunLoop.main.add(t, forMode: .common)
    }

    /// Shows where files ended up, in the panes that have them on screen.
    private func highlight(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        let places = Dictionary(grouping: paths, by: Paths.parent)
        for p in panes where !isCovered(p) { if let here = places[p.path] { p.highlight(Set(here.map(Paths.name))) } }
    }
    func record(_ label: String, _ r: OperationResult) {
        highlight(r.produced)
        if r.undo.contains(where: { if case .created(let p) = $0 { Paths.parent(p) != active.path } else { false } }) { guide?.saw(.copy) }
        if !r.undo.isEmpty {
            undoStack.append(Done(label: label, steps: r.undo))
            if undoStack.count > 100 { undoStack.removeFirst() }
            redoStack = []
            toast.show(label, hint: "⌘Z undo")
        }
    }

    func transfer(_ kind: TransferKind, _ sources: [String], to dir: String, goThere: Bool = false, making: Bool = false) {
        guard !sources.isEmpty else { NSSound.beep(); return }
        if Archive.locate(dir) != nil || kind == .move && Archive.locate(sources[0]) != nil { readOnly(); return }
        if kind == .move, sources.allSatisfy({ Paths.parent($0) == dir }) { toast.show("Already in that folder"); return }
        if Trash.root(of: dir) != nil {
            if kind == .move, Trash.root(of: sources[0]) == nil { trash(sources) } else { toast.show("Things are moved to the Trash, not copied into it") }
            return
        }
        guard ([dir] + sources).contains(where: { Servers.shared.mount(of: $0) != nil }) else { transfer(kind, sources, to: dir, goThere: goThere, making: making, clashes: FileOperations.conflicts(sources, into: dir)); return }
        // A server may take its time to say what's already there.
        let slow = DispatchWorkItem { [weak self] in self?.toast.show("Checking what’s in \(Paths.name(dir))…", seconds: nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: slow)
        DispatchQueue.global(qos: .userInitiated).async {
            let clashes = FileOperations.conflicts(sources, into: dir)
            DispatchQueue.main.async { [weak self] in
                slow.cancel()
                self?.toast.isHidden = true
                self?.transfer(kind, sources, to: dir, goThere: goThere, making: making, clashes: clashes)
            }
        }
    }
    private func transfer(_ kind: TransferKind, _ sources: [String], to dir: String, goThere: Bool, making: Bool, clashes: [String]) {
        guard !clashes.isEmpty else { run(kind, sources, to: dir, policy: .keepBoth, goThere: goThere, making: making); return }
        let verb = kind == .copy ? "Copy" : "Move", what = clashes.count == 1 ? "it" : "them"
        let label = clashes.count == 1 ? "“\(Paths.name(clashes[0]))” already exists in \(active.title(dir))" : "\(clashes.count) of \(sources.count) items already exist in \(active.title(dir))"
        palette.show(PaletteConfig(label: label, placeholder: "Choose, or type k, r or s", hint: "↩ choose     esc cancel everything", empty: "Type k, r or s") { [unowned self] text in
            let q = TextKey.fold(text.trimmingCharacters(in: .whitespaces))
            func option(_ t: String, _ d: String, _ p: ConflictPolicy) -> PaletteItem { PaletteItem(title: t, detail: d) { self.run(kind, sources, to: dir, policy: p, goThere: goThere, making: making) } }
            var all = [option("Keep both", "\(verb) \(what) under a new name", .keepBoth), option("Replace", "The existing \(clashes.count == 1 ? "item goes" : "items go") to the Trash", .replace)]
            all.append(option("Skip", sources.count > clashes.count ? "\(verb) only the others" : "Leave \(what) alone", .skip))
            return q.isEmpty ? all : all.filter { TextKey.fold($0.title).starts(with: q) }
        })
    }

    private func run(_ kind: TransferKind, _ sources: [String], to dir: String, policy: ConflictPolicy, goThere: Bool, making: Bool) {
        let pane = active, archive = Archive.locate(sources[0]), disk = making ? Paths.nearestExisting(dir) : dir
        // Renames and clones are near instant; only real copying counts towards the limit.
        let heavy = archive != nil || Self.crossesDisks(sources, disk) || kind == .copy && (Servers.shared.mount(of: dir) != nil || !FileOperations.clones(disk))
        pane.clearMarks()
        // A folder that has yet to be made can only be gone to afterwards.
        let goesFirst = heavy && !making
        if goThere, goesFirst { pane.navigate(dir) }
        let targets = sources.map { Paths.join(dir, Paths.name($0)) }, started = Date()
        operate("\(kind == .copy ? "Copying" : "Moving") \(Format.items(sources)) to \(pane.title(dir))", kind: kind == .copy ? .copy : .move,
                reads: archive.map { [$0.file] } ?? (kind == .copy ? sources : []), writes: kind == .copy ? targets : sources + targets, destination: dir, heavy: heavy, sources: sources) { p in
            func work() -> OperationResult {
                if let archive { return FileOperations.extract(archive.file, items: sources.compactMap { Archive.locate($0)?.inner }, into: dir, policy: policy, progress: p) }
                return FileOperations.transfer(kind, sources, into: dir, policy: policy, progress: p)
            }
            return making ? FileOperations.making(dir, work) : work()
        } retry: { [weak self] failed in
            self?.run(kind, failed, to: dir, policy: policy, goThere: false, making: making)
        } done: { r in
            if making, Paths.isDirectory(dir) { self.store.index.add(dir) }
            // Only moves the cursor if the user is still waiting for it.
            if -started.timeIntervalSinceNow < 1.5, let first = r.produced.first.map(Paths.name) {
                if goThere, !goesFirst { pane.navigate(dir, select: first) }
                else { for p in self.panes where p.path == dir { p.reload(select: first) } }
            }
            let same = kind == .copy && sources.allSatisfy { Paths.parent($0) == dir }
            self.record((same ? "Duplicated \(Format.items(sources))" : "\(kind == .copy ? "Copied" : "Moved") \(Format.items(r.produced)) to \(self.active.title(dir))") + (r.skipped > 0 ? ", skipped \(r.skipped)" : ""), r)
            if r.undo.isEmpty, r.errors.isEmpty { self.toast.show(r.cancelled ? "Cancelled" : "Nothing to do, skipped \(r.skipped)") }
            else if r.cancelled { self.toast.show("Cancelled after \(Format.count(r.produced.count, "item"))", hint: "⌘Z undo") }
        }
    }

    // MARK: Archives and folder sizes

    private func readOnly() { toast.show("Archives can only be read here", hint: "\(Action.copyTo.shortcut) copy out   \(Action.extract.shortcut) extract all", error: true, seconds: 4) }

    /// Each archive is extracted next to itself, as an operation of its own.
    private func extract() {
        let pane = active
        let files = pane.archive.map { [$0.file] } ?? pane.targets.filter { Archive.isArchive($0) && !Paths.isDirectory($0) }
        guard !files.isEmpty else { toast.show("Select an archive to extract", error: true); return }
        pane.clearMarks()
        files.forEach(extract)
    }
    private func extract(_ file: String) {
        let dir = Paths.parent(file), name = Paths.name(file), started = Date()
        operate("Extracting “\(name)”", kind: .copy, reads: [file], writes: [Paths.join(dir, Archive.stem(name))], destination: dir, heavy: true, sources: [file]) { p in
            FileOperations.extract(file, items: [], into: dir, policy: .keepBoth, progress: p)
        } retry: { [weak self] _ in self?.extract(file) } done: { r in
            if -started.timeIntervalSinceNow < 1.5, let made = r.produced.first { for p in self.panes where p.path == dir { p.reload(select: Paths.name(made)) } }
            if r.cancelled { self.toast.show("Cancelled") }
            self.record("Extracted “\(name)”", r)
        }
    }

    private func compress(_ sources: [String]) {
        guard let first = sources.first else { NSSound.beep(); return }
        let dir = Paths.parent(first), started = Date()
        active.clearMarks()
        operate("Compressing \(Format.items(sources))", kind: .copy, reads: sources, writes: [Paths.join(dir, (sources.count == 1 ? Paths.name(first) : "Archive") + ".zip")], destination: dir, heavy: true, sources: sources) { p in
            FileOperations.compress(sources, into: dir, progress: p)
        } retry: { [weak self] in self?.compress($0) } done: { r in
            if r.cancelled { self.toast.show("Cancelled") }
            guard let made = r.produced.first else { return }
            if -started.timeIntervalSinceNow < 1.5 { for p in self.panes where p.path == dir { p.reload(select: Paths.name(made)) } }
            self.record("Made “\(Paths.name(made))”", r)
        }
    }

    /// Takes items out of the archive on screen into a temporary place, then hands them over.
    private func unpack(_ targets: [String], then: @escaping ([String]) -> Void) {
        guard let first = targets.first, let a = Archive.locate(first) else { return }
        let single = targets.count == 1 ? active.current : nil, size = active.targetSize
        if let single, let copy = Unpacked.shared.known(first, single) { then([copy]); return }
        let inner = targets.compactMap { Archive.locate($0)?.inner }
        operate("Unpacking \(Format.items(targets))", kind: size > Unpacked.automatic ? .copy : .other, reads: [a.file], writes: [], heavy: size > Unpacked.automatic, sources: targets) { p in
            Unpacked.shared.take(a.file, inner, p)
        } done: { r in
            guard !r.produced.isEmpty else { return }
            if let single { Unpacked.shared.remember(first, single, r.produced[0]) }
            then(r.produced)
        }
    }

    /// Sizes come in while folders are measured, and change whenever something inside does.
    private func watchSizes() {
        let sizes = FolderSizes.shared
        sizes.index.onChange = { [weak self] dirs in
            self?.tool?.sizesChanged()
            for p in self?.panes ?? [] where p.archive == nil && dirs.contains(Paths.real(p.path)) { p.sizesChanged(done: !sizes.filling.contains(p.path)) }
        }
        sizes.index.onFinished = { [weak self] dir, complete in
            let shown = (self?.panes ?? []).filter { $0.path == dir }
            shown.forEach { $0.sizesChanged(done: true) }
            sizes.filled(dir, unmeasured: shown.first?.unmeasured ?? [], complete: complete && !shown.isEmpty)
            // Folders may have been added meanwhile.
            shown.forEach { $0.sizesChanged(done: true); $0.fillSizes() }
            self?.tool?.sizesChanged()
        }
        for (name, on) in [(NSApplication.didBecomeActiveNotification, true), (NSApplication.didResignActiveNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                sizes.index.isWatched = on
                if !on { self?.tidyMemory() }
            }
        }
    }

    private func measure(_ folders: [String], _ nothing: String) {
        let sizes = FolderSizes.shared, folders = folders.filter { !sizes.measuring.contains($0) }
        guard active.archive == nil else { toast.show("Sizes inside an archive are already shown"); return }
        guard let first = folders.first else { toast.show(nothing, error: true); return }
        let dir = Paths.parent(first)
        sizes.begin(folders)
        panes.forEach { $0.redrawRows() }
        var total: Int64 = 0, unreadable = 0
        operate("Working out the size of \(Format.items(folders))", kind: .measure, writes: [], destination: dir, sources: folders) { p in
            let r = FolderSize.measure(folders, into: sizes.index, progress: p) { path, bytes in
                DispatchQueue.main.async {
                    total += bytes
                    sizes.end([path])
                    for p in self.panes where p.path == dir { p.sizesChanged(done: false) }
                }
            }
            DispatchQueue.main.async { unreadable = r.unreadable }
            return r.result
        } done: { r in
            sizes.end(folders)
            for p in self.panes where p.path == dir { p.sizesChanged(done: true) }
            if r.cancelled { self.toast.show("Cancelled"); return }
            let hidden = unreadable > 0 ? ", without \(Format.count(unreadable, "folder")) macOS won’t let it read" : ""
            self.toast.show("\(Format.items(folders)): \(Format.size(total))" + hidden, seconds: unreadable > 0 ? 6 : 3)
        }
    }

    private func trash() {
        let t = active.targets
        guard !t.isEmpty else { NSSound.beep(); return }
        trash(t)
    }
    func trash(_ t: [String]) {
        active.clearMarks()
        final class Refused: @unchecked Sendable { var paths: [String] = [] }
        let refused = Refused(), onServer = Servers.shared.mount(of: t[0]) != nil
        operate("Moving \(Format.items(t)) to Trash", kind: .trash, writes: t, sources: t) { p in
            var r = FileOperations.trash(t, progress: p)
            // What a server can't trash is asked about instead of reported.
            if onServer { refused.paths = r.failed; r.failed = []; r.errors = [] }
            return r
        } retry: { [weak self] in self?.trash($0) } done: { r in
            self.record("Moved \(Format.items(t.filter { !r.failed.contains($0) && !refused.paths.contains($0) })) to Trash", r)
            self.offerDelete(onServer: refused.paths)
        }
    }

    func renameItem(_ path: String, to name: String) {
        let pane = active
        operate("Renaming “\(Paths.name(path))”", writes: [path, Paths.join(Paths.parent(path), name)]) { _ in
            do { return try FileOperations.rename(path, to: name) } catch { var r = OperationResult(); r.errors = [error.localizedDescription]; return r }
        } done: { r in
            guard let p = r.produced.first else { return }
            if pane.path == Paths.parent(p) { pane.reload(select: Paths.name(p)) }
            self.record("Renamed to “\(Paths.name(p))”", r)
        }
    }

    private func reverse(redo: Bool) {
        guard let item = redo ? redoStack.popLast() : undoStack.popLast() else { toast.show(redo ? "Nothing to redo" : "Nothing to undo", seconds: 1.5); return }
        var touched: [String] = [], heavy = false
        for s in item.steps {
            switch s {
            case .moved(let from, let to): touched += [from, to]; heavy = heavy || Self.crossesDisks([to], Paths.parent(from))
            case .created(let p), .turned(let p, _): touched.append(p)
            case .trashed(let original, _): touched.append(original)
            }
        }
        operate((redo ? "Redoing: " : "Undoing: ") + item.label, writes: touched, heavy: heavy) { p in FileOperations.undo(item.steps, progress: p) } done: { r in
            // What a cancelled undo didn't reach can still be undone later.
            if !r.remaining.isEmpty {
                let rest = Done(label: item.label, steps: r.remaining)
                if redo { self.redoStack.append(rest) } else { self.undoStack.append(rest) }
            }
            let back = Done(label: item.label, steps: r.undo)
            if !r.undo.isEmpty { if redo { self.undoStack.append(back) } else { self.redoStack.append(back) } }
            for p in self.panes { if let hit = r.produced.first(where: { Paths.parent($0) == p.path }) { p.reload(select: Paths.name(hit)) } }
            if !redo, !r.cancelled { self.guide?.saw(.undo) }
            self.toast.show(r.cancelled ? "Cancelled" : (redo ? "Redid: " : "Undid: ") + item.label, hint: redo ? "⌘Z undo" : "⇧⌘Z redo")
        }
    }

    func performClipboard(_ a: ClipboardAction) {
        let board = NSPasteboard.general
        switch a {
        case .copy, .cut:
            let t = active.targets
            guard !t.isEmpty else { NSSound.beep(); return }
            if active.archive != nil {
                if a == .cut { readOnly(); return }
                // These aren't files yet, so other apps get nothing; pasting here extracts them.
                board.clearContents()
                board.setString(t.joined(separator: "\n"), forType: .init("com.simonjoliveau.volet.archive-items"))
                toast.show("Copied \(Format.items(t))", hint: "⌘V extracts here")
                return
            }
            board.clearContents()
            board.writeObjects(t.map { URL(fileURLWithPath: $0) as NSURL })
            cutChangeCount = a == .cut ? board.changeCount : -1
            toast.show(a == .cut ? "Cut \(Format.items(t))" : "Copied \(Format.items(t))", hint: a == .cut ? "⌘V moves it here" : "⌘V paste   ⌥⌘V move")
        case .paste: paste(move: board.changeCount == cutChangeCount)
        case .undo: reverse(redo: false)
        case .redo: reverse(redo: true)
        }
    }
    private func paste(move: Bool) {
        if let inside = NSPasteboard.general.string(forType: .init("com.simonjoliveau.volet.archive-items")) {
            transfer(.copy, inside.components(separatedBy: "\n").filter { Archive.locate($0) != nil }, to: active.path)
            return
        }
        let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { toast.show("No files on the clipboard", seconds: 1.5); return }
        transfer(move ? .move : .copy, urls.map { Paths.normalize($0.path) }, to: active.path)
        if move { cutChangeCount = -1 }
    }

    // MARK: Quick Look

    private var previewItems: [URL] = []
    private func togglePreview() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists(), panel.isVisible { panel.orderOut(nil); return }
        if focusedTool == nil { guard let item = active.current, active.archive == nil || !item.isBrowsable else { NSSound.beep(); return } } else if focusedTool?.selectedPath == nil { NSSound.beep(); return }
        panel.makeKeyAndOrderFront(nil)
    }
    private func refreshPreview() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible, panel.currentController as AnyObject? === self else { return }
        loadPreview()
        panel.reloadData()
    }
    private func loadPreview() {
        if let tool = focusedTool { previewItems = tool.selectedPath.map { [URL(fileURLWithPath: $0)] } ?? []; return }
        previewItems = active.currentPath.map { [URL(fileURLWithPath: $0)] } ?? []
        guard let item = active.current, let path = active.currentPath, active.archive != nil else { return }
        previewItems = []
        if item.isBrowsable { return }
        guard item.size <= Unpacked.automatic || Unpacked.shared.known(path, item) != nil else { toast.show("\(Format.size(item.size)) inside an archive", hint: "↩ unpack and open"); return }
        Unpacked.shared.preview(path, item) { [weak self] copy, problem in
            guard let self, self.active.currentPath == path else { return }
            if let problem { self.toast.show(problem, error: true) }
            self.previewItems = copy.map { [URL(fileURLWithPath: $0)] } ?? []
            if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { QLPreviewPanel.shared().reloadData() }
        }
    }
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        loadPreview()
        panel.dataSource = self
        panel.delegate = self
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = nil; panel.delegate = nil }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewItems.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { previewItems[index] as NSURL }
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        // Arrows keep driving the list while the preview is up.
        if let tool = focusedTool {
            guard event.type == .keyDown, [123, 124, 125, 126, 115, 116, 119, 121].contains(event.keyCode) else { return false }
            return tool.press(ToolView.name(event))
        }
        guard event.type == .keyDown, [123, 124, 125, 126, 36, 49, 115, 116, 119, 121].contains(event.keyCode) else { return false }
        return active.handleKey(event)
    }

    // MARK: Window

    /// Handles position-based shortcuts before the menus see them.
    func handle(_ e: NSEvent) -> Bool {
        guard e.window === window else { return false }
        if let guide, !guide.isCover, !isTyping, e.modifierFlags.intersection([.command, .option, .control, .shift]) == .option, e.keyCode == 124 || e.keyCode == 123 {
            guide.move(e.keyCode == 124 ? 1 : -1)
            return true
        }
        // Where “.” itself needs Shift, ⌘. and ⇧⌘. are the same key press.
        if e.modifierFlags.intersection([.command, .option, .control, .shift]) == [.command, .shift], e.charactersIgnoringModifiers == "." {
            let a: Action = isBusy ? .cancel : .hidden
            if isAvailable(a) { perform(a); return true }
        }
        guard let c = Keyboard.command(e) else { return false }
        if focusedTool != nil, case .action(let a) = c, a.isTool || a.isSearch, isAvailable(a) { perform(a); return true }
        guard !isTyping else { return false }
        switch c {
        case .action(let a): perform(a)
        case .pin(let i): goToPin(i)
        }
        return true
    }

    #if BENCH
    func closePanels() { palette.close() }
    #endif
    func windowDidBecomeKey(_ notification: Notification) { store.refreshIndex(); refreshServers(olderThan: 4) }
    func shutDown() { if !borrowed.isEmpty { store.state.singlePane = wasSingle }; Practice.remove(); removeTool(); LocalModel.shared.quit(); Inbox.shared.quit(); commandLine.stop(); store.saveNow() }
}
