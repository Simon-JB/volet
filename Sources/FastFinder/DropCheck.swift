#if BENCH
import AppKit
import FastFinderCore

/// Plays drops through the panes' own handlers: FF_DROP=1. Modifier keys can't be simulated.
final class FakeDrag: NSObject, NSDraggingInfo {
    let source: Any?, board: NSPasteboard, mask: NSDragOperation
    var at = NSPoint.zero
    init(source: Any?, files: [String], mask: NSDragOperation) {
        self.source = source; self.mask = mask
        board = NSPasteboard(name: .init("drop-check-\(UUID().uuidString)"))
        board.clearContents()
        board.writeObjects(files.map { URL(fileURLWithPath: $0) as NSURL })
        if source != nil { Dragged.paths = files }
        Self.n += 1; draggingSequenceNumber = Self.n
    }
    static var n = 5000
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { mask }
    var draggingLocation: NSPoint { at }
    var draggedImageLocation: NSPoint { at }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { board }
    var draggingSource: Any? { source }
    let draggingSequenceNumber: Int
    func slideDraggedImage(to p: NSPoint) {}
    var draggingFormation = NSDraggingFormation.default, animatesToDestination = false, numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}

enum DropCheck {
    /// Picks each column from the narrow pane's menu and pictures the result.
    static func columns(_ b: Browser) {
        b.perform(.newPane); Bench.wait(0.5)
        for i in [1, 2, 0] {
            let m = b.active.columnMenu()
            print(m.items.map { ($0.state == .on ? "✓" : " ") + $0.title }.joined(separator: " | "))
            m.performActionForItem(at: i); Bench.wait(0.3)
            let v = b.window!.contentView!, r = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
            v.cacheDisplay(in: v.bounds, to: r)
            try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: Store.home + "/.fastfinder/columns\(i).png"))
        }
        exit(0)
    }

    static func run(_ b: Browser) {
        let h = Store.home, l = b.panes[0], r = b.panes[1], fm = FileManager.default
        func there(_ p: String) -> Bool { fm.fileExists(atPath: h + "/" + p) }
        func say(_ what: String, _ ok: Bool) { print(ok ? "ok    " : "FAILED", what) }
        func point(_ pane: PaneView, _ name: String?) -> NSPoint {
            let i = name.flatMap { n in (0..<pane.items).first { pane.item($0)?.name == n } }
            let p = i.map { NSPoint(x: pane.contentRect(of: $0).midX, y: pane.contentRect(of: $0).midY) } ?? NSPoint(x: 100, y: pane.table.bounds.maxY - 30)
            return pane.table.convert(p, to: nil)
        }
        let all: NSDragOperation = [.copy, .move, .generic]
        func drop(_ files: [String], from: PaneView?, on pane: PaneView, _ name: String?, mask: NSDragOperation? = nil) -> NSDragOperation {
            let d = FakeDrag(source: from?.table, files: files.map { h + "/" + $0 }, mask: mask ?? all)
            d.at = point(pane, name)
            let op = pane.table.draggingEntered(d)
            if op != [] { _ = pane.table.performDragOperation(d) } else { pane.table.draggingExited(d) }
            Bench.wait(0.5)
            return op
        }
        say("move to the other pane", drop(["L/a.txt"], from: l, on: r, nil) == .move && there("R/a.txt") && !there("L/a.txt"))
        say("onto a folder in the list", drop(["L/b.txt"], from: l, on: l, "Sub") == .move && there("L/Sub/b.txt"))
        say("same folder does nothing", drop(["L/c.txt"], from: l, on: l, nil) == [] && there("L/c.txt"))
        say("folder into itself refused", drop(["L/Sub"], from: l, on: l, "Sub") == [])
        say("several at once", drop(["L/c.txt", "L/d.txt"], from: l, on: r, nil) == .move && there("R/c.txt") && there("R/d.txt"))
        say("from an app that only allows copying", drop(["L/e.txt"], from: nil, on: r, nil, mask: .copy) == .copy && there("R/e.txt") && there("L/e.txt"))
        say("from Finder", drop(["L/f.txt"], from: nil, on: r, nil) == .move && there("R/f.txt"))
        say("out of a zip", drop(["L/p.zip/in.txt"], from: l, on: r, nil) == .copy && there("R/in.txt"))
        l.navigate(h + "/L/p.zip"); Bench.wait(0.2)
        say("into a zip refused", drop(["R/a.txt"], from: r, on: l, nil) == [] && there("R/a.txt"))
        l.navigate(h + "/L"); Bench.wait(0.2)
        func titles(_ m: NSMenu, _ indent: String = "      ") { for i in m.items { print(indent + (i.isSeparatorItem ? "--" : "\(i.title)  \(i.keyEquivalent)\(i.isEnabled ? "" : "  (off)")")); if let s = i.submenu { titles(s, indent + "    ") } } }
        l.moveCursor(to: (0..<l.items).first { l.item($0)?.name == "Sub" }!)
        print("menu on a folder"); titles(b.paneMenu(l, onItem: true))
        print("menu on empty space"); titles(b.paneMenu(l, onItem: false))
        print("menu on a path"); titles(b.paneBarMenu(l, folder: h))
        // Resting over a folder opens it.
        let d = FakeDrag(source: r.table, files: [h + "/R/a.txt"], mask: all)
        d.at = point(l, "Sub")
        _ = l.table.draggingEntered(d); Bench.wait(1)
        say("resting on a folder opens it", l.path == h + "/L/Sub")
        d.at = point(l, nil); _ = l.table.draggingUpdated(d); _ = l.table.performDragOperation(d); Bench.wait(0.5)
        say("and the drop lands inside", there("L/Sub/a.txt") && !there("R/a.txt"))
        b.performClipboard(.undo); Bench.wait(0.5)
        say("undo", there("R/a.txt") && !there("L/Sub/a.txt"))
        say("clash asks first", drop(["L/e.txt"], from: l, on: r, nil) == .move && there("L/e.txt") && b.isTyping)
        say("no drops while a question is open", drop(["L/e.txt"], from: l, on: r, nil) == [])
        exit(0)
    }
}
#endif
