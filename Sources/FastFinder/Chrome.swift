import AppKit
import FastFinderCore

/// The search field in the title bar: one place to go to a folder, find a file or run an action.
final class SearchPill: DrawnView {
    var onOpen: (() -> Void)?
    override init(frame: NSRect) {
        super.init(frame: frame)
        onDraw = { [weak self] b in self?.paint(b) }
        onClick = { [weak self] _ in self?.onOpen?() }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Go to, find or do, \(Action.actions.shortcut)")
        toolTip = "Go to a folder, find a file or run any action  \(Action.actions.shortcut)"
    }
    required init?(coder: NSCoder) { fatalError() }
    override func accessibilityPerformPress() -> Bool { onOpen?(); return true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    private func paint(_ b: NSRect) {
        let shape = NSBezierPath(roundedRect: b.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        Theme.key.setFill(); shape.fill()
        Theme.border.setStroke(); shape.stroke()
        let glass = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        let tinted = glass.map { g in NSImage(size: g.size, flipped: false) { r in g.draw(in: r); Theme.dim.set(); r.fill(using: .sourceAtop); return true } }
        let narrow = b.width < 150
        let iconX = narrow ? (b.width - 13) / 2 : 10
        tinted?.draw(in: NSRect(x: iconX, y: (b.height - 13) / 2, width: 13, height: 13))
        guard !narrow else { return }
        let key = Action.actions.shortcut, kw = textWidth(key, Theme.small)
        drawText("Go to, find or do…", in: NSRect(x: 29, y: 0, width: b.width - 29 - kw - 16, height: b.height), font: Theme.small, color: Theme.dim)
        drawText(key, in: NSRect(x: b.width - kw - 10, y: 0, width: kw + 2, height: b.height), font: Theme.small, color: Theme.faint)
    }
}

/// Shown only while files are marked: what can be done with them, and the keys for it.
final class SelectionBar: DrawnView {
    var onAction: ((Action) -> Void)?, onClear: (() -> Void)?
    private var summary = "", actions: [Action] = [], spots: [(NSRect, Action?)] = []
    private static let titles: [Action: String] = [.copyTo: "Copy to…", .moveTo: "Move to…", .compress: "Compress", .trash: "Trash", .putBack: "Put back", .deleteForGood: "Delete…"]

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.borderWidth = 1
        shadow = NSShadow()
        layer?.shadowOpacity = 0.35
        layer?.shadowRadius = 14
        layer?.shadowOffset = CGSize(width: 0, height: -5)
        onDraw = { [weak self] b in self?.paint(b) }
        onClick = { [weak self] p in
            guard let self, let hit = self.spots.first(where: { $0.0.contains(p) }) else { return }
            if let a = hit.1 { self.onAction?(a) } else { self.onClear?() }
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(count: Int, size: Int64, readOnly: Bool, inTrash: Bool) {
        guard count > 0 else { isHidden = true; return }
        summary = "\(Format.count(count, "item")) marked" + (size > 0 ? "  ·  \(Format.size(size))" : "")
        actions = inTrash ? [.putBack, .moveTo, .deleteForGood] : readOnly ? [.copyTo] : [.copyTo, .moveTo, .compress, .trash]
        setAccessibilityLabel(summary)
        isHidden = false
        needsDisplay = true
    }
    var preferredWidth: CGFloat {
        actions.reduce(textWidth(summary, Theme.nameBold) + 30 + 34) { $0 + itemWidth($1) }
    }
    private func itemWidth(_ a: Action) -> CGFloat { textWidth(Self.titles[a] ?? a.spec.title, Theme.name) + textWidth(a.shortcut, Theme.small) + 30 }

    private func paint(_ b: NSRect) {
        layer?.backgroundColor = Theme.panel.cgColor
        layer?.borderColor = Theme.border.cgColor
        spots = []
        var x: CGFloat = 16
        let sw = textWidth(summary, Theme.nameBold)
        drawText(summary, in: NSRect(x: x, y: 0, width: sw + 2, height: b.height), font: Theme.nameBold, color: Theme.mark)
        x += sw + 14
        for a in actions {
            let w = itemWidth(a), r = NSRect(x: x, y: 5, width: w - 6, height: b.height - 10)
            Theme.key.setFill(); NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
            let title = Self.titles[a] ?? a.spec.title, tw = textWidth(title, Theme.name)
            drawText(title, in: NSRect(x: r.minX + 9, y: r.minY, width: tw + 2, height: r.height), font: Theme.name, color: a == .trash || a == .deleteForGood ? Theme.error : Theme.text)
            drawText(a.shortcut, in: NSRect(x: r.minX + 9 + tw + 7, y: r.minY, width: r.width - tw - 16, height: r.height), font: Theme.small, color: Theme.faint)
            spots.append((r, a))
            x += w
        }
        let close = NSRect(x: b.width - 30, y: 0, width: 22, height: b.height)
        drawText("×", in: close, font: .systemFont(ofSize: 16), color: Theme.dim, align: .center)
        spots.append((close, nil))
    }
}

/// Every shortcut on one page. Any key or click closes it.
final class ShortcutSheet: DrawnView {
    var onClose: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        onDraw = { [weak self] b in self?.paint(b) }
        onClick = { [weak self] _ in self?.close() }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Keyboard shortcuts")
    }
    required init?(coder: NSCoder) { fatalError() }
    override func keyDown(with event: NSEvent) { close() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { guard !isHidden else { return false }; close(); return true }
    func show() { isHidden = false; needsDisplay = true; window?.makeFirstResponder(self) }
    func close() { guard !isHidden else { return }; isHidden = true; onClose?() }

    private var groups: [(String, [(String, String)])] {
        func k(_ a: Action) -> String { a.shortcut }
        return [
            ("Move around", [("↑ ↓", "Move"), ("↩  →", "Open"), ("←  ⌫", "Parent folder"), ("Type", "Filter this folder"), ("⇥  ⇧⇥", "Next, previous pane"),
                             (k(.openNextPane), "Open in the next pane (or ⌘ double-click)"), ("\(k(.back))  \(k(.forward))", "Back, forward"), ("⌘1 – ⌘9", "Pinned folders")]),
            ("Go, find, do", [(k(.actions), "Go to, find or do anything"), (k(.goTo) + "  /", "Go to a folder"), (k(.findFiles), "Find files"), (k(.findActions), "Find actions"), (k(.connect), "Connect to a server"), (k(.trashFolder), "Go to the Trash"), (k(.commandLine), "Command line"), (k(.operations), "File operations"), ("?", "This page")]),
            ("Select", [("⇧Space", "Mark or unmark"), ("⇧↑  ⇧↓", "Mark a range"), ("⌘A", "Mark all"), (k(.invert), "Invert marks"), ("esc", "Clear filter, then marks")]),
            ("Files", [("Space", "Quick Look"), (k(.rename) + "  F2", "Rename"), (k(.newFolder) + "  F7", "New folder"), (k(.newFile), "New file"), (k(.info), "Info"), ("⌘C  ⌘X  ⌘V", "Copy, cut, paste"),
                       (k(.copyTo) + " ↩  F5", "Copy to the other pane"), (k(.moveTo) + " ↩  F6", "Move to the other pane"), (k(.duplicate), "Duplicate"), (k(.trash) + "  F8", "Trash, or put back"), (k(.emptyTrash), "Empty the Trash"),
                       ("\(k(.extract))  \(k(.compress))", "Extract, compress"), (k(.folderSizes), "Size again"), ("⌘Z  ⇧⌘Z", "Undo, redo")]),
            ("View", [("\(k(.viewList)) – \(k(.viewBig))", "List, small grid, big grid"), ("⌥⌘1 – ⌥⌘4", "Sort by name, date, size, type"), (k(.hidden), "Hidden files"), (k(.foldersFirst), "Folders on top or mixed"),
                      ("\(k(.newTab))  \(k(.closeTab))", "New, close tab"), (k(.newPane), "New pane"), (k(.sidebar), "Sidebar"), (k(.closePane), "Close pane"), (k(.singlePane), "One or all panes")]),
        ]
    }

    private func paint(_ b: NSRect) {
        NSColor.black.withAlphaComponent(0.2).setFill(); b.fill()
        let columns: [[Int]] = [[0, 1], [2, 4], [3]], colW: CGFloat = 300, lineH: CGFloat = 23
        let heights = columns.map { $0.reduce(CGFloat(0)) { $0 + 34 + CGFloat(groups[$1].1.count) * lineH + 14 } }
        let w = min(b.width - 40, colW * 3 + 40), h = min(b.height - 40, heights.max()! + 70)
        let box = NSRect(x: ((b.width - w) / 2).rounded(), y: ((b.height - h) / 2).rounded(), width: w, height: h)
        Theme.panel.setFill(); NSBezierPath(roundedRect: box, xRadius: 14, yRadius: 14).fill()
        Theme.border.setStroke(); NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 14, yRadius: 14).stroke()
        drawText("Keyboard shortcuts", in: NSRect(x: box.minX + 24, y: box.minY + 16, width: 300, height: 22), font: .systemFont(ofSize: 15, weight: .semibold), color: Theme.text)
        drawText("Any key closes", in: NSRect(x: box.maxX - 224, y: box.minY + 18, width: 200, height: 20), font: Theme.small, color: Theme.faint, align: .right)
        let cw = (w - 40) / 3
        for (c, ids) in columns.enumerated() {
            var y = box.minY + 56
            let x = box.minX + 20 + CGFloat(c) * cw
            for i in ids {
                drawText(groups[i].0, in: NSRect(x: x + 4, y: y, width: cw, height: 20), font: Theme.smallBold, color: Theme.match)
                y += 26
                for (key, what) in groups[i].1 {
                    drawText(key, in: NSRect(x: x + 4, y: y, width: 108, height: lineH), font: Theme.smallBold, color: Theme.text, mode: .byTruncatingTail)
                    drawText(what, in: NSRect(x: x + 116, y: y, width: cw - 124, height: lineH), font: Theme.small, color: Theme.dim, mode: .byTruncatingTail)
                    y += lineH
                }
                y += 14
            }
        }
    }
}
