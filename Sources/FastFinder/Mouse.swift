import AppKit
import FastFinderCore
import UniformTypeIdentifiers

// Everything the mouse does in a pane: clicks, area selection, dragging out, dropping in.

final class ClosureItem: NSMenuItem {
    private var run: () -> Void
    init(_ title: String, key: String = "", mods: NSEvent.ModifierFlags = [], on: Bool = true, checked: Bool = false, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        keyEquivalentModifierMask = mods
        target = self
        isEnabled = on
        state = checked ? .on : .off
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
}

/// The key written at the start of the hint under `x`, such as "⌘↩" in "⌘↩ open in other pane".
func hintKey(at x: CGFloat, in text: String, from left: CGFloat, font: NSFont, separator: String = "     ") -> String? {
    var before = ""
    for part in text.components(separatedBy: separator) {
        let start = left + textWidth(before, font)
        if x >= start - 6, x <= start + textWidth(part, font) + 6 { return part.split(separator: " ").first.map(String.init) }
        before += part + separator
    }
    return nil
}

/// Draws over a pane without getting in the way of the mouse.
final class OverlayView: DrawnView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
final class PassiveLabel: NSTextField { override func hitTest(_ point: NSPoint) -> NSView? { nil } }

/// Sits on the line between two panes.
final class PaneDivider: NSView {
    var onDrag: ((_ x: CGFloat) -> Void)?, onReset: (() -> Void)?
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with e: NSEvent) { if e.clickCount == 2 { onReset?() } }
    override func mouseDragged(with e: NSEvent) { if let superview { onDrag?(superview.convert(e.locationInWindow, from: nil).x) } }
}

enum DropSpot: Equatable { case folder, item(Int), crumb(String), tab(Int) }

struct MouseState {
    enum Press { case item, blank }
    var press: Press?
    var start = NSPoint.zero
    /// Marks before the latest click, put back if it becomes a double-click.
    var marksBefore: Set<String> = []
    /// Marks that an area selection adds to.
    var base: Set<String> = []
    var area: NSRect?
    /// A press on a marked item only clears the other marks if no drag follows.
    var clearsOnRelease = false
    /// The item under the cursor was chosen by clicking, so ⌘-clicking another keeps it too.
    var clicked = false
    var drop: DropSpot?
    var hovering: DropSpot?
    var spring: Timer?
}

/// What is being dragged, for drops within the app.
enum Dragged {
    static var paths: [String] = []
    private static var outside: (id: Int, paths: [String]) = (-1, [])
    static func paths(_ s: NSDraggingInfo) -> [String] {
        if s.draggingSource is PaneTable { return paths }
        if outside.id != s.draggingSequenceNumber {
            let urls = s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            outside = (s.draggingSequenceNumber, urls.map { Paths.normalize($0.path) })
        }
        return outside.paths
    }
    static func promises(_ s: NSDraggingInfo) -> [NSFilePromiseReceiver] {
        s.draggingSource is PaneTable ? [] : s.draggingPasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
    }
    static let types: [NSPasteboard.PasteboardType] = [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
}

/// Unpacks items dragged from an archive once another app asks for them.
final class ArchivePromises: NSObject, NSFilePromiseProviderDelegate {
    static let shared = ArchivePromises()
    private let queue: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 1; q.qualityOfService = .userInitiated; return q }()
    func filePromiseProvider(_ p: NSFilePromiseProvider, fileNameForType fileType: String) -> String { Paths.name(p.userInfo as? String ?? "") }
    func operationQueue(for p: NSFilePromiseProvider) -> OperationQueue { queue }
    func filePromiseProvider(_ p: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        guard let path = p.userInfo as? String, let a = Archive.locate(path) else { completionHandler(CocoaError(.fileNoSuchFile)); return }
        let r = Unpacked.shared.take(a.file, [a.inner], OperationProgress(), readOnly: false)
        guard let copy = r.produced.first else { completionHandler(NSError(domain: "FastFinder", code: 1, userInfo: [NSLocalizedDescriptionKey: r.errors.first ?? "It couldn’t be extracted"])); return }
        do { try FileManager.default.moveItem(at: URL(fileURLWithPath: copy), to: url); completionHandler(nil) } catch { completionHandler(error) }
    }
}

/// A bar that files can be dropped on.
final class DropBar: DrawnView {
    weak var pane: PaneView?
    var spotAt: ((NSPoint) -> DropSpot?)?
    private func update(_ s: NSDraggingInfo) -> NSDragOperation { pane?.dropMoved(s, to: spotAt?(convert(s.draggingLocation, from: nil))) ?? [] }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { update(s) }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation { update(s) }
    override func draggingExited(_ s: NSDraggingInfo?) { pane?.dropEnded() }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool { pane?.dropped(s) ?? false }
}

final class PaneTable: NSTableView {
    weak var pane: PaneView?
    override func keyDown(with event: NSEvent) {
        if pane?.handleKey(event) != true { super.keyDown(with: event) }
    }
    /// When a click is what brought the keyboard here: that click only switches panes.
    private(set) var focusedAt: TimeInterval = -1
    override func becomeFirstResponder() -> Bool {
        if let e = NSApp.currentEvent, [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(e.type) { focusedAt = e.timestamp }
        if let pane { pane.delegate?.paneBecameActive(pane) }
        return super.becomeFirstResponder()
    }
    override func selectAll(_ sender: Any?) { pane?.markAll() }
    @objc func copy(_ sender: Any?) { pane?.delegate?.performClipboard(.copy) }
    @objc func cut(_ sender: Any?) { pane?.delegate?.performClipboard(.cut) }
    @objc func paste(_ sender: Any?) { pane?.delegate?.performClipboard(.paste) }
    @objc func undo(_ sender: Any?) { pane?.delegate?.performClipboard(.undo) }
    @objc func redo(_ sender: Any?) { pane?.delegate?.performClipboard(.redo) }
    /// Offers the marked files to the Services menu.
    override func validRequestor(forSendType s: NSPasteboard.PasteboardType?, returnType r: NSPasteboard.PasteboardType?) -> Any? {
        if let s, r == nil, s == .fileURL || s.rawValue == "NSFilenamesPboardType", let pane, pane.archive == nil, !pane.targets.isEmpty { return self }
        return super.validRequestor(forSendType: s, returnType: r)
    }
    @objc func writeSelection(to board: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let paths = pane?.targets, !paths.isEmpty else { return false }
        board.clearContents()
        return board.writeObjects(paths.map { URL(fileURLWithPath: $0) as NSURL })
    }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool { true }

    // MARK: Mouse

    /// Files can be dragged straight out of a window that is behind another.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { true }
    override func mouseDown(with e: NSEvent) { window?.makeFirstResponder(self); pane?.pressed(e) }
    override func mouseDragged(with e: NSEvent) { pane?.dragged(e) }
    override func mouseUp(with e: NSEvent) { pane?.released(e) }
    override func otherMouseDown(with e: NSEvent) { window?.makeFirstResponder(self); pane?.otherPressed(e) }
    override func menu(for e: NSEvent) -> NSMenu? { window?.makeFirstResponder(self); return pane?.contextMenu(e) }

    override func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        if Dragged.paths.first.map({ Archive.locate($0) != nil }) == true { return .copy }
        return context == .withinApplication ? [.copy, .move, .generic] : [.copy, .move, .generic, .link, .delete]
    }
    override func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let paths = Dragged.paths
        Dragged.paths = []
        // Dropped on the Trash in the Dock.
        if operation == .delete { pane?.delegate?.paneTrashed(paths) }
    }

    private func update(_ s: NSDraggingInfo) -> NSDragOperation {
        guard let pane else { return [] }
        let p = convert(s.draggingLocation, from: nil), seen = visibleRect
        if numberOfRows > 0, p.y < seen.minY + 22 || p.y > seen.maxY - 22 {
            let y = max(0, min(bounds.height - seen.height, seen.minY + (p.y < seen.midY ? -9 : 9)))
            if y != seen.minY { scroll(NSPoint(x: seen.minX, y: y)) }
        }
        return pane.dropMoved(s, to: pane.dropSpot(at: p, Dragged.paths(s)))
    }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { update(s) }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation { update(s) }
    override func draggingExited(_ s: NSDraggingInfo?) { pane?.dropEnded() }
    override func prepareForDragOperation(_ s: NSDraggingInfo) -> Bool { true }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool { pane?.dropped(s) ?? false }
    override func concludeDragOperation(_ s: NSDraggingInfo?) {}
}

extension PaneView {
    // MARK: Clicks and area selection

    func pressed(_ e: NSEvent) {
        let p = table.convert(e.locationInWindow, from: nil), mods = e.modifierFlags
        let adding = mods.contains(.command) || mods.contains(.shift)
        mouse.start = p
        mouse.clearsOnRelease = false
        // Coming back to a pane keeps what was marked in it.
        let focusing = table.focusedAt == e.timestamp && !marks.isEmpty
        guard let i = index(at: p), let item = item(i) else {
            if !adding, !focusing, !marks.isEmpty { clearMarks() }
            mouse.base = marks
            mouse.press = .blank
            return
        }
        if e.clickCount == 1 { mouse.marksBefore = marks }
        if e.clickCount == 2, !mods.contains(.shift) {
            mouse.press = nil
            // The first of the two clicks marked the item.
            if adding { setMarks(mouse.marksBefore, cursor: nil) }
            moveCursor(to: i)
            if adding { delegate?.perform(.openNextPane) } else { openCurrent() }
            return
        }
        let chosen = marks.isEmpty ? i == cursor : marks.contains(item.name)
        let draggable = chosen || contentRect(of: i).contains(p)
        if mods.contains(.shift) { moveCursor(to: i, extend: true) }
        else if mods.contains(.command) {
            if marks.isEmpty, mouse.clicked, i != cursor { toggleMark(advance: false) }
            moveCursor(to: i)
            toggleMark(advance: false)
        } else {
            if focusing {} else if marks.contains(item.name) { mouse.clearsOnRelease = true } else if !marks.isEmpty { clearMarks() }
            moveCursor(to: i)
        }
        mouse.clicked = true
        mouse.base = adding ? marks : []
        mouse.press = draggable ? .item : .blank
    }

    func dragged(_ e: NSEvent) {
        guard let press = mouse.press else { return }
        let p = table.convert(e.locationInWindow, from: nil)
        if mouse.area == nil, hypot(p.x - mouse.start.x, p.y - mouse.start.y) < 4 { return }
        mouse.clearsOnRelease = false
        if press == .item { mouse.press = nil; NSApp.preventWindowOrdering(); startDrag(e); return }
        table.autoscroll(with: e)
        let area = NSRect(x: min(p.x, mouse.start.x), y: min(p.y, mouse.start.y), width: max(1, abs(p.x - mouse.start.x)), height: max(1, abs(p.y - mouse.start.y)))
        mouse.area = area
        var names = mouse.base
        let rows = table.rows(in: area)
        for i in rows.location * perRow..<max(rows.location * perRow, NSMaxRange(rows) * perRow) {
            if let item = item(i), perRow == 1 || contentRect(of: i).intersects(area) { names.insert(item.name) }
        }
        setMarks(names, cursor: index(at: p))
        refreshOverlay()
    }

    func released(_ e: NSEvent) {
        if mouse.clearsOnRelease { clearMarks() }
        mouse.clearsOnRelease = false
        mouse.press = nil
        if mouse.area != nil { mouse.area = nil; refreshOverlay() }
    }

    /// Side buttons go back and forward; the middle one opens a folder in a new tab.
    func otherPressed(_ e: NSEvent) {
        switch e.buttonNumber {
        case 3: delegate?.perform(.back)
        case 4: delegate?.perform(.forward)
        case 2:
            guard let i = index(at: table.convert(e.locationInWindow, from: nil)), let item = item(i), canEnter(item) else { return }
            moveCursor(to: i)
            delegate?.perform(.openInTab)
        default: break
        }
    }

    func contextMenu(_ e: NSEvent) -> NSMenu? {
        let i = index(at: table.convert(e.locationInWindow, from: nil))
        if let i, let item = item(i) {
            if !marks.contains(item.name), !marks.isEmpty { clearMarks() }
            moveCursor(to: i)
            mouse.clicked = true
        } else if !marks.isEmpty { clearMarks() }
        return delegate?.paneMenu(self, onItem: i != nil)
    }

    // MARK: Dragging out

    private func startDrag(_ e: NSEvent) {
        let paths = targets
        guard !paths.isEmpty else { return }
        Dragged.paths = paths
        let inside = archive != nil, at = table.convert(e.locationInWindow, from: nil)
        var where_: [String: Int] = [:]
        let rows = table.rows(in: table.visibleRect)
        for i in rows.location * perRow..<NSMaxRange(rows) * perRow { if let n = item(i)?.name { where_[n] = i } }
        var shown = 0
        let items = paths.map { path -> NSDraggingItem in
            let name = Paths.name(path), index = where_[name], file = index.flatMap(item)
            let writer: NSPasteboardWriting
            if inside {
                let type = file?.isDirectory == true ? UTType.folder : UTType(filenameExtension: (name as NSString).pathExtension) ?? .data
                let promise = NSFilePromiseProvider(fileType: type.identifier, delegate: ArchivePromises.shared)
                promise.userInfo = path
                writer = promise
            } else { writer = URL(fileURLWithPath: path, isDirectory: file?.isDirectory ?? Paths.isDirectory(path)) as NSURL }
            let d = NSDraggingItem(pasteboardWriter: writer)
            if let index, let file, shown < 12 {
                shown += 1
                let r = contentRect(of: index)
                d.setDraggingFrame(r, contents: dragImage(file, path, r.size))
            } else { d.setDraggingFrame(NSRect(x: at.x, y: at.y, width: 1, height: 1), contents: nil) }
            return d
        }
        let session = table.beginDraggingSession(with: items, event: e, source: table)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    private func dragImage(_ item: FileItem, _ path: String, _ size: NSSize) -> NSImage {
        let grid = perRow > 1 || size.height > 40, side: CGFloat = grid ? size.height - 37 : 18
        let icon = Icons.shared.icon(item, path: path, size: grid ? side : 18, onDisk: archive == nil)
        return NSImage(size: size, flipped: true) { b in
            if grid { icon.drawFitted(in: NSRect(x: b.midX - side / 2, y: 0, width: side, height: side), alpha: 0.85); return true }
            Theme.panel.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: b, xRadius: 6, yRadius: 6).fill()
            icon.drawFitted(in: NSRect(x: 4, y: (b.height - 18) / 2, width: 18, height: 18))
            drawText(item.name, in: NSRect(x: 30, y: 0, width: b.width - 34, height: b.height), font: Theme.name, color: Theme.text, mode: .byTruncatingMiddle)
            return true
        }
    }

    // MARK: Dropping in

    /// Folders take the drop themselves; anywhere else it goes to the folder on screen.
    func dropSpot(at p: NSPoint, _ paths: [String]) -> DropSpot {
        guard archive == nil, let i = index(at: p), let item = item(i), item.isBrowsable, !paths.contains(Paths.join(path, item.name)) else { return .folder }
        return .item(i)
    }
    private func folder(of spot: DropSpot) -> String? {
        switch spot {
        case .folder: path
        case .item(let i): item(i).map { Paths.join(path, $0.name) }
        case .crumb(let p): p
        case .tab(let i): tabs.indices.contains(i) ? tabs[i].path : nil
        }
    }

    /// As in Finder: moves on the same disk and copies to another, ⌥ copies, ⌘ moves.
    private func operation(_ s: NSDraggingInfo, into dir: String) -> (kind: TransferKind, shown: NSDragOperation)? {
        let paths = Dragged.paths(s), allowed = s.draggingSourceOperationMask, mods = NSEvent.modifierFlags
        guard delegate?.acceptsDrops == true, Archive.locate(dir) == nil else { return nil }
        if paths.isEmpty { return allowed.contains(.copy) ? (.copy, .copy) : nil }
        if paths.contains(where: { dir == $0 || dir.hasPrefix($0 + "/") }) { return nil }
        // Dropping on the Trash is always a move to the Trash.
        if Trash.root(of: dir) != nil { return Trash.root(of: dir) == dir && Archive.locate(paths[0]) == nil && Trash.root(of: paths[0]) == nil && !allowed.isDisjoint(with: [.move, .generic]) ? (.move, allowed.contains(.move) ? .move : .generic) : nil }
        var move = !mods.contains(.option) && (mods.contains(.command) || !Browser.crossesDisks(Array(paths.prefix(20)), dir))
        if Archive.locate(paths[0]) != nil || allowed.isDisjoint(with: [.move, .generic]) { move = false }
        if !move { return allowed.contains(.copy) ? (.copy, .copy) : nil }
        if paths.allSatisfy({ Paths.parent($0) == dir }) { return nil }
        return (.move, allowed.contains(.move) ? .move : .generic)
    }

    func dropMoved(_ s: NSDraggingInfo, to spot: DropSpot?) -> NSDragOperation {
        // Staying over a folder or tab opens it, to reach what's inside.
        if spot != mouse.hovering {
            mouse.hovering = spot
            mouse.spring?.invalidate()
            mouse.spring = nil
            if let spot, spot != .folder, delegate?.acceptsDrops == true {
                let t = Timer(timeInterval: 0.75, repeats: false) { [weak self] _ in self?.springOpen(spot) }
                RunLoop.main.add(t, forMode: .common)
                mouse.spring = t
            }
        }
        let op = spot.flatMap(folder).flatMap { operation(s, into: $0) }
        let now = op == nil ? nil : spot
        if mouse.drop != now { mouse.drop = now; refreshOverlay() }
        return op?.shown ?? []
    }
    private func springOpen(_ spot: DropSpot) {
        if case .tab(let i) = spot { selectTab(i) } else if let dir = folder(of: spot), dir != path { navigate(dir) }
        mouse.drop = nil
        mouse.hovering = nil
        refreshOverlay()
    }
    func dropEnded() {
        mouse.spring?.invalidate()
        mouse.spring = nil
        mouse.hovering = nil
        if mouse.drop != nil { mouse.drop = nil; refreshOverlay() }
    }
    func dropped(_ s: NSDraggingInfo) -> Bool {
        defer { dropEnded() }
        guard let spot = mouse.drop, let dir = folder(of: spot) else { return false }
        return drop(s, into: dir)
    }
    /// For drops elsewhere, such as the sidebar, by the same rules.
    func dropOperation(_ s: NSDraggingInfo, into dir: String) -> NSDragOperation { operation(s, into: dir)?.shown ?? [] }
    func drop(_ s: NSDraggingInfo, into dir: String) -> Bool {
        guard let op = operation(s, into: dir) else { return false }
        let paths = Dragged.paths(s), promises = paths.isEmpty ? Dragged.promises(s) : []
        guard !paths.isEmpty || !promises.isEmpty else { return false }
        let outside = !(s.draggingSource is PaneTable)
        // Lets the drag finish before any question is asked.
        DispatchQueue.main.async {
            if outside { self.window?.makeKeyAndOrderFront(nil); NSApp.activate(); self.focus() }
            if paths.isEmpty { self.delegate?.paneReceived(promises, in: dir) } else { self.delegate?.paneReceived(paths, in: dir, op.kind) }
        }
        return true
    }
}
