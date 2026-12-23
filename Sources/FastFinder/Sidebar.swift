import AppKit
import FastFinderCore

/// Pinned folders, drives and recent folders down the left. Optional, and for the mouse:
/// the keyboard has ⌘1–⌘9 and ⌘P for the same places.
final class Sidebar: NSView {
    struct Row { var title: String, path: String, symbol: String, key: String = "", isDrive = false
        /// Address of a server that isn't connected.
        var away: String?
        /// Opens a tool rather than a folder.
        var action: Action?
    }
    struct Section { var title: String, rows: [Row], empty: String? = nil }

    weak var browser: SidebarHost?
    static let width: CGFloat = 212
    private let list = SidebarList()
    private let scroll = NSScrollView()
    private(set) var sections: [Section] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        list.sidebar = self
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        addSubview(scroll)
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel("Sidebar")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        Theme.chrome.setFill(); bounds.fill()
        Theme.border.setFill(); NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
    }
    override func layout() {
        super.layout()
        scroll.frame = NSRect(x: 0, y: 0, width: bounds.width - 1, height: bounds.height)
        list.frame.size = NSSize(width: scroll.contentSize.width, height: max(list.contentHeight, scroll.contentSize.height))
    }

    /// Folders that other systems keep on disks for themselves.
    private static func isSystem(_ p: String) -> Bool { p.hasSuffix("/$RECYCLE.BIN") || p.contains("/$RECYCLE.BIN/") || p.hasSuffix("/System Volume Information") }

    /// Builds the lists again. Cheap: a few dozen paths.
    func reload() {
        guard let browser else { return }
        let store = Store.shared, pins = store.state.pins
        func row(_ p: String, key: String = "") -> Row { Row(title: browser.displayName(p), path: p, symbol: Trash.root(of: p) == p ? "trash" : Servers.shared.mount(of: p)?.path == p || Servers.shared.away(p) != nil ? "network" : Glyphs.place(p), key: key) }
        var out: [Section] = []
        out.append(Section(title: "", rows: [Row(title: "Inbox", path: "", symbol: "tray", key: Action.inbox.shortcut, action: .inbox)]))
        out.append(Section(title: "Pinned", rows: pins.enumerated().map { row($0.element, key: $0.offset < 9 ? "⌘\($0.offset + 1)" : "") },
                           empty: "\(Action.pin.shortcut) pins the folder you're in"))
        let servers = Servers.shared
        let drives = servers.drives.map { Row(title: Paths.name($0), path: $0, symbol: "externaldrive", isDrive: true) }
        if !drives.isEmpty { out.append(Section(title: "Drives", rows: drives)) }
        let online = servers.mounts.filter { $0.path.hasPrefix("/Volumes/") }.map { Row(title: $0.name, path: $0.path, symbol: "network", isDrive: true) }
        let away = servers.saved.compactMap { s in s.mount.flatMap { m in servers.away(m) == nil ? nil : Row(title: s.name, path: m, symbol: "network", away: s.url) } }.prefix(5)
        if !online.isEmpty || !away.isEmpty { out.append(Section(title: "Servers", rows: online + away)) }
        let shown = Set(pins), listed = Set((drives + online + away).map(\.path))
        let recent = store.state.frecency.entries.sorted { $0.value.last > $1.value.last }.lazy
            .map(\.key).filter { !Self.isSystem($0) && !shown.contains($0) && !listed.contains($0) && $0 != Store.home && (Servers.shared.mount(of: $0) != nil || Servers.shared.away($0) != nil || Paths.isDirectory($0)) }.prefix(8)
        out.append(Section(title: "Recent", rows: recent.map { row($0) }, empty: "Folders you open show up here"))
        out.append(Section(title: "", rows: [Row(title: "Trash", path: Trash.folder, symbol: "trash", key: Action.trashFolder.shortcut)]))
        sections = out
        list.contentHeight = list.measure()
        needsLayout = true
        list.needsDisplay = true
    }
    func redraw() { list.needsDisplay = true }
}

/// What the sidebar asks of the window.
protocol SidebarHost: AnyObject {
    var activePath: String { get }
    func displayName(_ path: String) -> String
    func sidebarPerform(_ a: Action)
    func sidebarOpen(_ path: String, how: SidebarList.Open)
    func sidebarMenu(for row: Sidebar.Row) -> NSMenu
    func sidebarDropOperation(_ s: NSDraggingInfo, into dir: String) -> NSDragOperation
    func sidebarDropped(_ s: NSDraggingInfo, into dir: String) -> Bool
}

final class SidebarList: DrawnView {
    enum Open { case here, otherPane, newTab }
    weak var sidebar: Sidebar?
    var contentHeight: CGFloat = 0
    private let rowHeight: CGFloat = 28, headerHeight: CGFloat = 30
    private var hover: String?, dropOn: String?
    private var hits: [(NSRect, Sidebar.Row)] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        onDraw = { [weak self] in self?.paint($0) }
        onClick = { [weak self] p in
            guard let self, let row = self.row(at: p) else { return }
            if let a = row.action { self.sidebar?.browser?.sidebarPerform(a); return }
            let mods = NSApp.currentEvent?.modifierFlags ?? []
            self.sidebar?.browser?.sidebarOpen(row.path, how: mods.contains(.command) ? .otherPane : .here)
        }
        onMiddleClick = { [weak self] p in
            guard let self, let row = self.row(at: p), row.action == nil else { return }
            self.sidebar?.browser?.sidebarOpen(row.path, how: .newTab)
        }
        onMenu = { [weak self] p in
            guard let self, let row = self.row(at: p), row.action == nil else { return nil }
            return self.sidebar?.browser?.sidebarMenu(for: row)
        }
        registerForDraggedTypes([.fileURL, .URL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) { setHover(row(at: convert(event.locationInWindow, from: nil))?.path) }
    override func mouseExited(with event: NSEvent) { setHover(nil) }
    private func setHover(_ p: String?) { if hover != p { hover = p; needsDisplay = true } }

    private func row(at p: NSPoint) -> Sidebar.Row? { hits.first { $0.0.contains(p) }?.1 }

    func measure() -> CGFloat {
        (sidebar?.sections ?? []).reduce(CGFloat(10)) { $0 + ($1.title.isEmpty ? 0 : headerHeight) + CGFloat(max($1.rows.count, $1.empty == nil ? 0 : 1)) * rowHeight + 8 }
    }

    private func paint(_ b: NSRect) {
        hits = []
        guard let sidebar else { return }
        let current = sidebar.browser?.activePath
        var y: CGFloat = 10
        for s in sidebar.sections {
            drawText(s.title, in: NSRect(x: 18, y: y + 8, width: b.width - 36, height: 18), font: Theme.smallBold, color: Theme.faint)
            if !s.title.isEmpty { y += headerHeight }
            if s.rows.isEmpty, let empty = s.empty {
                drawText(empty, in: NSRect(x: 18, y: y, width: b.width - 30, height: rowHeight), font: Theme.small, color: Theme.faint)
                y += rowHeight
            }
            for r in s.rows {
                let rect = NSRect(x: 8, y: y + 1, width: b.width - 16, height: rowHeight - 2)
                let waiting = r.action == .inbox ? Inbox.shared.fresh.count : 0, selected = r.action == nil ? r.path == current : Inbox.shared.isOpen, dropping = r.path == dropOn
                if selected || dropping || r.path == hover {
                    (dropping ? Theme.cursor.withAlphaComponent(0.35) : selected ? Theme.cursorInactive : Theme.cursorInactive.withAlphaComponent(0.5)).setFill()
                    NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
                }
                if dropping {
                    Theme.cursor.setStroke()
                    let edge = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6); edge.lineWidth = 1.5; edge.stroke()
                }
                Glyphs.image(r.symbol, selected ? Theme.cursor : Theme.dim, tone: selected ? "cursor" : "dim").drawFitted(in: NSRect(x: rect.minX + 7, y: rect.midY - 9, width: 18, height: 18), alpha: r.away == nil ? 1 : 0.6)
                var right = rect.maxX - 8
                if r.isDrive {
                    let eject = NSRect(x: right - 16, y: rect.midY - 8, width: 16, height: 16)
                    if r.path == hover, let img = NSImage(systemSymbolName: "eject.fill", accessibilityDescription: "Eject") {
                        let tinted = NSImage(size: img.size, flipped: false) { q in img.draw(in: q); Theme.dim.set(); q.fill(using: .sourceAtop); return true }
                        tinted.draw(in: eject.insetBy(dx: 2, dy: 2), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                    }
                    right -= 22
                } else if waiting > 0 {
                    let t = waiting > 99 ? "99+" : "\(waiting)", w = max(20, textWidth(t, Theme.smallBold) + 12)
                    let pill = NSRect(x: right - w, y: rect.midY - 8, width: w, height: 16)
                    Theme.cursor.setFill(); NSBezierPath(roundedRect: pill, xRadius: 8, yRadius: 8).fill()
                    drawText(t, in: pill, font: Theme.smallBold, color: .white, align: .center)
                    right -= w + 8
                } else if !r.key.isEmpty {
                    let w = textWidth(r.key, Theme.small)
                    drawText(r.key, in: NSRect(x: right - w, y: rect.minY, width: w + 2, height: rect.height), font: Theme.small, color: Theme.faint)
                    right -= w + 8
                }
                drawText(r.title, in: NSRect(x: rect.minX + 32, y: rect.minY, width: right - rect.minX - 32, height: rect.height),
                         font: selected ? Theme.nameBold : Theme.name, color: r.away == nil ? Theme.text : Theme.faint, mode: .byTruncatingMiddle)
                hits.append((rect, r))
                y += rowHeight
            }
            y += 8
        }
    }

    /// The eject symbol at the right of a drive row.
    func isEject(_ p: NSPoint) -> Bool {
        guard let hit = hits.first(where: { $0.0.contains(p) }), hit.1.isDrive else { return false }
        return p.x > hit.0.maxX - 30
    }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if isEject(p), let row = row(at: p) { (sidebar?.browser as? Browser)?.eject(row.path); return }
        super.mouseDown(with: event)
    }

    // MARK: Drops onto a row

    private func dropTarget(_ s: NSDraggingInfo) -> (String, NSDragOperation)? {
        guard let row = row(at: convert(s.draggingLocation, from: nil)), row.action == nil, let host = sidebar?.browser else { return nil }
        let op = host.sidebarDropOperation(s, into: row.path)
        return op.isEmpty ? nil : (row.path, op)
    }
    private func update(_ s: NSDraggingInfo) -> NSDragOperation {
        let t = dropTarget(s)
        if dropOn != t?.0 { dropOn = t?.0; needsDisplay = true }
        return t?.1 ?? []
    }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { update(s) }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation { update(s) }
    override func draggingExited(_ s: NSDraggingInfo?) { dropOn = nil; needsDisplay = true }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        defer { dropOn = nil; needsDisplay = true }
        guard let t = dropTarget(s) else { return false }
        return sidebar?.browser?.sidebarDropped(s, into: t.0) ?? false
    }
}
