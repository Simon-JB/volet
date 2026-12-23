import AppKit
import FastFinderCore

struct PaletteItem {
    var title: String
    var detail = ""
    var icon: NSImage?
    /// For icons too dark to show on the selected row.
    var selectedIcon: NSImage?
    var shortcut = ""
    var run: () -> Void
    /// ⌘↩
    var alternate: (() -> Void)?
    /// ⌥↩
    var open: (() -> Void)?
    /// Text that ⇥ puts in the field.
    var completion: String?
    /// Keeps the selection on the same item when results change by themselves.
    var id: String?
}

struct PaletteConfig {
    var label: String
    var placeholder: String
    var text = ""
    var hint = ""
    var empty = "No matches"
    var emptyText: ((String) -> String)?
    /// Shown at the right of the label.
    var status: (() -> String)?
    /// ⇥ and ⇧⇥, when they don't complete a path. Returns the new label.
    /// Returning nil leaves ⇥ to complete a path.
    var onTab: ((_ back: Bool) -> String?)?
    var onClose: (() -> Void)?
    var items: (String) -> [PaletteItem]
}

/// Text field that keeps editing keys away from the menu bar.
final class KeyField: NSTextField {
    var onCommandReturn: (() -> Void)?, onFocus: (() -> Void)?
    override func becomeFirstResponder() -> Bool { let yes = super.becomeFirstResponder(); if yes { onFocus?() }; return yes }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if let editor = currentEditor(), event.keyCode == 123 || event.keyCode == 124, mods.contains(.command), mods.isSubset(of: [.command, .shift]) {
            let select = mods.contains(.shift)
            editor.doCommand(by: event.keyCode == 123
                ? (select ? #selector(NSResponder.moveToLeftEndOfLineAndModifySelection(_:)) : #selector(NSResponder.moveToLeftEndOfLine(_:)))
                : (select ? #selector(NSResponder.moveToRightEndOfLineAndModifySelection(_:)) : #selector(NSResponder.moveToRightEndOfLine(_:))))
            return true
        }
        if let editor = currentEditor(), event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
            if event.keyCode == 51 { editor.doCommand(by: #selector(NSResponder.deleteToBeginningOfLine(_:))); return true }
            if event.keyCode == 36, let onCommandReturn { onCommandReturn(); return true }
        }
        return super.performKeyEquivalent(with: event)
    }
    static func plain(font: NSFont) -> KeyField {
        let f = KeyField()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = font
        f.textColor = Theme.text
        f.usesSingleLineMode = true
        f.cell?.isScrollable = true
        f.cell?.wraps = false
        return f
    }
}

/// The one floating panel: folder jump, actions, destinations, names and choices.
final class PaletteView: NSView, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    override var isFlipped: Bool { true }
    var onClose: (() -> Void)?
    private let panel = DrawnView()
    private let field = KeyField.plain(font: .systemFont(ofSize: 18))
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private var config: PaletteConfig?
    private var items: [PaletteItem] = []
    private var query: [[UInt8]] = []
    private let rowHeight: CGFloat = 40, maxRows = 9

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 14
        panel.layer?.cornerCurve = .continuous
        panel.layer?.borderWidth = 1
        panel.shadow = NSShadow()
        panel.layer?.shadowOpacity = 0.45
        panel.layer?.shadowRadius = 34
        panel.layer?.shadowOffset = CGSize(width: 0, height: -14)
        panel.onDraw = { [weak self] b in self?.drawPanel(b) }
        panel.onClick = { [weak self] in self?.panelClicked($0) }
        field.delegate = self
        field.onCommandReturn = { [weak self] in self?.accept(alternate: true) }
        table.addTableColumn(NSTableColumn(identifier: .init("c")))
        table.headerView = nil
        table.rowHeight = rowHeight
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .plain
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        table.refusesFirstResponder = true
        table.target = self
        table.action = #selector(clicked)
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        addSubview(panel)
        panel.addSubview(field)
        panel.addSubview(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ c: PaletteConfig) {
        config?.onClose?()
        config = c
        isOpen = true
        fading += 1
        layer?.removeAllAnimations()
        isHidden = false
        field.stringValue = c.text
        lastText = c.text
        setPlaceholder(c.placeholder)
        refresh()
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: (c.text as NSString).length, length: 0)
    }

    func setHint(_ h: String) { config?.hint = h; panel.needsDisplay = true }
    func setLabel(_ l: String) { config?.label = l; panel.needsDisplay = true }
    func setPlaceholder(_ p: String) {
        config?.placeholder = p
        field.placeholderAttributedString = NSAttributedString(string: p, attributes: [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: Theme.faint])
    }
    var text: String { !isOpen ? "" : field.stringValue }

    /// While it fades out it is closed already, to the keyboard and the mouse alike.
    private(set) var isOpen = false
    private var fading = 0
    override func hitTest(_ point: NSPoint) -> NSView? { isOpen ? super.hitTest(point) : nil }

    func close(fades: Bool = true) {
        guard isOpen else { return }
        // Let go of the keyboard first, or AppKit hands it to whichever pane it likes.
        window?.makeFirstResponder(nil)
        isOpen = false
        fading += 1
        if fades, Motion.isOn, let layer {
            let turn = fading
            Motion.add("opacity", from: 1, to: 0, on: layer, seconds: 0.09 * Motion.slower, stays: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09 * Motion.slower) { [weak self] in
                guard let self, self.fading == turn else { return }
                self.isHidden = true
                layer.removeAllAnimations()
            }
        } else { isHidden = true }
        config?.onClose?()
        config = nil
        items = []
        onClose?()
    }

    /// `live` is for results that arrive on their own: the selection stays on its item.
    func refresh(live: Bool = false) {
        guard let config else { return }
        let kept = live && table.selectedRow > 0 && items.indices.contains(table.selectedRow) ? items[table.selectedRow].id : nil
        query = Matcher.tokens(field.stringValue.split(separator: "/").last.map(String.init) ?? "")
        items = config.items(field.stringValue)
        table.reloadData()
        if !items.isEmpty {
            let row = kept.flatMap { k in items.firstIndex { $0.id == k } } ?? 0
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
        needsLayout = true
        panel.needsDisplay = true
    }

    override func layout() {
        super.layout()
        guard isOpen else { return }
        let w = min(640, bounds.width - 60)
        let rows = CGFloat(min(max(items.count, 1), maxRows))
        let h = 84 + rows * rowHeight + 8 + 28
        panel.frame = NSRect(x: ((bounds.width - w) / 2).rounded(), y: max(20, min(90, bounds.height * 0.12)).rounded(), width: w, height: min(h, bounds.height - 40))
        panel.layer?.shadowPath = CGPath(roundedRect: panel.bounds, cornerWidth: 14, cornerHeight: 14, transform: nil)
        field.frame = NSRect(x: 18, y: 38, width: w - 36, height: 26)
        scroll.frame = NSRect(x: 8, y: 80, width: w - 16, height: panel.frame.height - 80 - 32)
        table.tableColumns[0].width = scroll.frame.width
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); panel.needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        NSColor.black.withAlphaComponent(dark ? 0.24 : 0.10).setFill()
        bounds.fill()
    }
    override func mouseDown(with event: NSEvent) { close() }

    private func drawPanel(_ b: NSRect) {
        panel.layer?.backgroundColor = Theme.panel.cgColor
        panel.layer?.borderColor = Theme.border.cgColor
        drawText(config?.label ?? "", in: NSRect(x: 20, y: 12, width: b.width - 40, height: 18), font: Theme.smallBold, color: Theme.match)
        if let s = config?.status?() { drawText(s, in: NSRect(x: b.width - 170, y: 12, width: 150, height: 18), font: Theme.small, color: Theme.dim, align: .right) }
        Theme.border.setFill()
        NSRect(x: 0, y: 74, width: b.width, height: 1).fill()
        if items.isEmpty {
            drawText(config?.emptyText?(field.stringValue) ?? config?.empty ?? "", in: NSRect(x: 20, y: 84, width: b.width - 40, height: rowHeight), font: Theme.name, color: Theme.dim)
        }
        drawText(config?.hint ?? "", in: NSRect(x: 20, y: b.height - 28, width: b.width - 40, height: 22), font: Theme.small, color: Theme.dim)
    }

    // MARK: Keys

    private var lastText = ""
    func controlTextDidChange(_ obj: Notification) {
        let text = field.stringValue
        // “/” typed after a folder's name steps into the folder that's selected.
        if text == lastText + "/", !lastText.isEmpty, !lastText.contains("/"), !lastText.hasPrefix("~"), let c = selectedCompletion { complete(c); return }
        lastText = text
        refresh()
    }
    private var selectedCompletion: String? { items.indices.contains(table.selectedRow) ? items[table.selectedRow].completion : nil }
    private func complete(_ c: String) {
        field.stringValue = c
        field.currentEditor()?.selectedRange = NSRange(location: (c as NSString).length, length: 0)
        lastText = c
        refresh()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool { run(sel) }
    @discardableResult private func run(_ sel: Selector) -> Bool {
        switch sel {
        case #selector(moveDown(_:)): move(1)
        case #selector(moveUp(_:)): move(-1)
        case #selector(scrollPageDown(_:)), #selector(pageDown(_:)): move(maxRows - 1, wrap: false)
        case #selector(scrollPageUp(_:)), #selector(pageUp(_:)): move(1 - maxRows, wrap: false)
        case #selector(insertNewline(_:)): accept(alternate: false)
        case #selector(moveRight(_:)):
            // At the end of the text, → steps into the selected folder.
            let length = (field.stringValue as NSString).length
            guard let r = field.currentEditor()?.selectedRange, r.location == length, r.length == 0, let c = selectedCompletion, c != field.stringValue else { return false }
            complete(c)
        case #selector(cancelOperation(_:)): close()
        case #selector(insertNewlineIgnoringFieldEditor(_:)):
            guard items.indices.contains(table.selectedRow), let open = items[table.selectedRow].open else { NSSound.beep(); break }
            close()
            open()
        case #selector(insertTab(_:)), #selector(insertBacktab(_:)):
            // The handler refreshes this panel, so it has to finish before `config` is written.
            if let onTab = config?.onTab, let label = onTab(sel == #selector(insertBacktab(_:))) {
                config?.label = label
                refresh()
                break
            }
            if sel == #selector(insertBacktab(_:)) { break }
            if let c = selectedCompletion { complete(c) }
        default: return false
        }
        return true
    }

    /// Icons have loaded; live results pick them up by being rebuilt.
    func redrawRows() {
        guard isOpen else { return }
        if config?.status != nil { refresh(live: true); return }
        table.enumerateAvailableRowViews { v, _ in (v.view(atColumn: 0) as? NSView)?.needsDisplay = true }
    }

    private func move(_ by: Int, wrap: Bool = true) {
        guard !items.isEmpty else { return }
        let next = table.selectedRow + by
        let row = wrap ? (next + items.count) % items.count : max(0, min(items.count - 1, next))
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private func accept(alternate: Bool) {
        guard items.indices.contains(table.selectedRow) else { NSSound.beep(); return }
        let item = items[table.selectedRow]
        if alternate, item.alternate == nil { NSSound.beep(); return }
        close()
        alternate ? item.alternate?() : item.run()
    }

    @objc private func clicked() {
        guard table.clickedRow >= 0 else { return }
        table.selectRowIndexes([table.clickedRow], byExtendingSelection: false)
        // The same keys as with ↩.
        let mods = NSApp.currentEvent?.modifierFlags ?? []
        if mods.contains(.option), items[table.clickedRow].open != nil { run(#selector(insertNewlineIgnoringFieldEditor(_:))) }
        else { accept(alternate: mods.contains(.command) && items[table.clickedRow].alternate != nil) }
    }

    /// The hints at the bottom work as buttons, and so does the scope in the label.
    private func panelClicked(_ p: NSPoint) {
        if p.y < 34, config?.onTab != nil, let label = config?.label {
            let parts = label.components(separatedBy: "  ·  "), last = parts.last ?? "", edge = 20 + textWidth(label, Theme.smallBold)
            // With three parts the last is a separate switch (⇧⇥); otherwise the label is one switch.
            if p.x < edge + 6 { run(parts.count > 2 && p.x > edge - textWidth(last, Theme.smallBold) - 8 ? #selector(insertBacktab(_:)) : #selector(insertTab(_:))) }
            return
        }
        guard p.y > panel.bounds.height - 32 else { return }
        switch hintKey(at: p.x, in: config?.hint ?? "", from: 20, font: Theme.small) {
        case "↩": accept(alternate: false)
        case "⌘↩": accept(alternate: true)
        case "⌥↩": run(#selector(insertNewlineIgnoringFieldEditor(_:)))
        case "⇥": run(#selector(insertTab(_:)))
        case "⇧⇥": run(#selector(insertBacktab(_:)))
        case "esc": close()
        default: break
        }
    }

    // MARK: List

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }
    func tableViewSelectionDidChange(_ notification: Notification) {
        table.enumerateAvailableRowViews { v, row in (v.view(atColumn: 0) as? NSView)?.needsDisplay = true }
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? DrawnView ?? { let c = DrawnView(); c.identifier = id; return c }()
        guard items.indices.contains(row) else { return cell }
        let item = items[row]
        cell.setAccessibilityElement(true)
        cell.setAccessibilityRole(.staticText)
        cell.setAccessibilityLabel([item.title, item.detail, item.shortcut].filter { !$0.isEmpty }.joined(separator: ", "))
        cell.onDraw = { [weak self, weak cell] b in
            guard let self, let cell else { return }
            let selected = self.table.row(for: cell) == self.table.selectedRow
            if selected {
                Theme.cursor.setFill()
                NSBezierPath(roundedRect: b.insetBy(dx: 0, dy: 1), xRadius: 8, yRadius: 8).fill()
            }
            var x: CGFloat = 12
            if let icon = selected ? item.selectedIcon ?? item.icon.map(Glyphs.onSelection) : item.icon { icon.drawFitted(in: NSRect(x: x, y: b.midY - 10, width: 20, height: 20)); x += 30 }
            var right = b.maxX - 14
            if !item.shortcut.isEmpty {
                let w = textWidth(item.shortcut, Theme.detail)
                drawText(item.shortcut, in: NSRect(x: right - w, y: 0, width: w + 2, height: b.height), font: Theme.detail, color: selected ? .white : Theme.dim)
                right -= w + 14
            }
            let titleWidth = min(textWidth(item.title, Theme.nameBold) + 4, (right - x) * (item.detail.isEmpty ? 1 : 0.6))
            drawText(item.title, in: NSRect(x: x, y: 0, width: titleWidth, height: b.height), font: Theme.name, color: selected ? .white : Theme.text,
                     highlight: Matcher.highlights(self.query, in: item.title), highlightColor: selected ? .white : Theme.match)
            if !item.detail.isEmpty {
                drawText(item.detail, in: NSRect(x: x + titleWidth + 10, y: 0, width: right - x - titleWidth - 10, height: b.height), font: Theme.small,
                         color: selected ? NSColor.white.withAlphaComponent(0.8) : Theme.dim, mode: .byTruncatingHead)
            }
        }
        cell.needsDisplay = true
        return cell
    }
}
