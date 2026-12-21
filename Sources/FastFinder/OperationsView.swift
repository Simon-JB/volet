import AppKit
import FastFinderCore

extension FileOperation {
    /// Instant housekeeping (renames, new folders) only shows up when it fails.
    var isListed: Bool { kind != .other || state == .failed || (state == .running && isHeavy) }
}

/// Docked list of file operations: what runs, what waits, and how the rest ended.
final class OperationsView: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    var onClose: (() -> Void)?, onLeave: (() -> Void)?, onLayoutChange: (() -> Void)?, onLimit: ((Int) -> Void)?
    var onReveal: ((FileOperation) -> Void)?
    private let center: OperationCenter
    private let list = DrawnView(), scroll = NSScrollView()
    private var rows: [FileOperation] = []
    private var selected: FileOperation?
    private let rowHeight: CGFloat = 46, header: CGFloat = 30, maxRows = 5
    var height: CGFloat { header + CGFloat(max(1, min(rows.count, maxRows))) * rowHeight + 6 }
    var isFocused: Bool { window?.firstResponder === self }

    init(center: OperationCenter) {
        self.center = center
        super.init(frame: .zero)
        isHidden = true
        list.onDraw = { [weak self] _ in self?.drawRows() }
        list.onClick = { [weak self] p in
            guard let self else { return }
            self.window?.makeFirstResponder(self)
            let i = Int(p.y / self.rowHeight)
            if self.rows.indices.contains(i) { self.select(i) }
        }
        list.onDoubleClick = { [weak self] _ in if let self, let op = self.selected, op.destination != nil { self.onReveal?(op) } }
        list.onMenu = { [weak self] p in
            guard let self else { return nil }
            self.list.onClick?(p)
            return self.menu()
        }
        list.setAccessibilityElement(true)
        list.setAccessibilityRole(.list)
        list.setAccessibilityLabel("File operations")
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        addSubview(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }

    func open() {
        isHidden = false
        selected = nil
        refresh()
        window?.makeFirstResponder(self)
    }
    func close() {
        guard !isHidden else { return }
        // Hand the keyboard back first, or AppKit gives it to whichever pane it likes.
        if isFocused { onLeave?() }
        isHidden = true
        onClose?()
    }

    /// Cheap enough to call several times a second.
    func refresh() {
        guard !isHidden else { return }
        let before = rows.count
        // Running first, then waiting in order, then finished with the latest on top.
        let all = center.operations.filter(\.isListed)
        rows = all.filter { $0.state == .running } + all.filter { $0.state == .queued } + all.filter { !$0.isActive }.sorted { $0.finishedAt! > $1.finishedAt! }
        if !rows.contains(where: { $0 === selected }) { selected = rows.first }
        if rows.count != before { onLayoutChange?(); needsLayout = true }
        needsDisplay = true
        list.needsDisplay = true
        list.setAccessibilityValue(rows.map { "\($0.label), \(status($0))" }.joined(separator: "; "))
    }

    override func layout() {
        super.layout()
        scroll.frame = NSRect(x: 0, y: header, width: bounds.width, height: max(0, bounds.height - header))
        list.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(scroll.frame.height, CGFloat(rows.count) * rowHeight + 6))
    }
    override func becomeFirstResponder() -> Bool { list.needsDisplay = true; needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { list.needsDisplay = true; needsDisplay = true; return true }
    /// The hints in the header work as buttons.
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil), focused = isFocused, text = hints
        window?.makeFirstResponder(self)
        guard p.y < header, let key = hintKey(at: p.x, in: text, from: max(hintsFrom, bounds.width - 14 - textWidth(text, Theme.small)), font: Theme.small) else { return }
        if !focused { close() } else { run(key) }
    }
    private var hintsFrom: CGFloat = 0
    private func run(_ key: String) {
        switch key {
        case "esc": close(); return
        case "⇥": onLeave?(); return
        case "+": onLimit?(center.limit + 1); return
        case "−": onLimit?(center.limit - 1); return
        case "C": center.clearFinished(); return
        default: break
        }
        guard let op = selected else { return }
        switch key {
        case "Space": if op.isActive { center.togglePause(op) }
        case "⌫": op.isActive ? center.cancel(op) : center.remove(op)
        case "⌘↩": if op.state == .queued { center.startNow(op) }
        case "↩": onReveal?(op)
        case "R": if let retry = op.retry { center.remove(op); retry() }
        default: break
        }
    }
    private func menu() -> NSMenu? {
        guard let op = selected else { return nil }
        let m = NSMenu()
        m.autoenablesItems = false
        m.allowsContextMenuPlugIns = false
        func add(_ title: String, _ key: String) { m.addItem(ClosureItem(title) { [weak self] in self?.selected = op; self?.run(key) }) }
        if op.isActive {
            add(op.isPaused ? "Resume" : "Pause", "Space")
            if op.state == .queued { add("Start Now", "⌘↩") }
            add("Cancel", "⌫")
        } else {
            if op.retry != nil { add("Try Again", "R") }
            if op.destination != nil { add("Show Result", "↩") }
            add("Remove from List", "⌫")
            add("Clear Finished", "C")
        }
        return m
    }

    private func select(_ i: Int) {
        guard !rows.isEmpty else { return }
        let i = max(0, min(rows.count - 1, i))
        selected = rows[i]
        list.scrollToVisible(NSRect(x: 0, y: CGFloat(i) * rowHeight, width: 10, height: rowHeight + 6))
        list.needsDisplay = true
        needsDisplay = true
    }

    // MARK: Keys

    override func keyDown(with e: NSEvent) {
        let mods = e.modifierFlags.intersection([.command, .option, .control])
        guard mods.isEmpty || mods == .command && e.keyCode == 36 else { super.keyDown(with: e); return }
        let i = rows.firstIndex { $0 === selected } ?? 0
        switch e.keyCode {
        case 125: select(i + 1); return
        case 126: select(i - 1); return
        case 115: select(0); return
        case 119: select(rows.count - 1); return
        case 53: close(); return
        case 48: onLeave?(); return
        default: break
        }
        switch e.charactersIgnoringModifiers?.lowercased() {
        case "+", "=": onLimit?(center.limit + 1); return
        case "-": onLimit?(center.limit - 1); return
        case "c": center.clearFinished(); return
        default: break
        }
        guard let op = selected else { NSSound.beep(); return }
        switch e.keyCode {
        case 49: op.isActive ? center.togglePause(op) : NSSound.beep()
        case 51, 117: op.isActive ? center.cancel(op) : center.remove(op)
        case 36, 76: mods == .command ? (op.state == .queued ? center.startNow(op) : NSSound.beep()) : onReveal?(op)
        default:
            if e.charactersIgnoringModifiers?.lowercased() == "r", let retry = op.retry { center.remove(op); retry() } else { NSSound.beep() }
        }
    }

    // MARK: Drawing

    private func status(_ op: FileOperation) -> String {
        let s = op.progress.snapshot
        switch op.state {
        case .queued:
            if op.isPaused { return "Paused" }
            if let b = center.blocker(of: op) { return "Waits for: \(b.label)" }
            return "Queued"
        case .running:
            if op.progress.isCancelled { return "Cancelling…" }
            var parts: [String] = []
            if s.copiesData, s.measured { parts.append("\(Format.size(s.bytes)) of \(Format.size(s.totalBytes))") }
            else if s.copiesData { parts.append("\(Format.size(s.bytes)) so far") }
            if s.measured, s.totalFiles > 1 { parts.append("\(s.files.formatted()) of \(Format.count(s.totalFiles, op.kind == .measure ? "folder" : "file"))") }
            if op.isPaused { parts.append("Paused") } else {
                if s.copiesData, op.rate > 1000 { parts.append("\(Format.size(Int64(op.rate)))/s") }
                if let left = op.secondsLeft { parts.append(Format.remaining(left)) }
            }
            return parts.isEmpty ? "Working…" : parts.joined(separator: "  ·  ")
        case .done, .cancelled, .failed:
            var parts = [op.state == .done ? "Done" : op.state == .cancelled ? "Cancelled" : op.result.errors.first ?? "Failed"]
            if op.result.errors.count > 1 { parts[0] += " (and \(op.result.errors.count - 1) more)" }
            if op.result.skipped > 0 { parts.append("\(op.result.skipped) skipped") }
            if op.state == .done, s.copiesData { parts.append(Format.size(s.bytes)) }
            if let a = op.startedAt, let b = op.finishedAt, b.timeIntervalSince(a) >= 1 { parts.append("took " + Format.duration(b.timeIntervalSince(a))) }
            return parts.joined(separator: "  ·  ")
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.background.setFill(); bounds.fill()
        Theme.chrome.setFill(); NSRect(x: 0, y: 0, width: bounds.width, height: header).fill()
        (isFocused ? Theme.cursor : Theme.border).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: isFocused ? 2 : 1).fill()
        let paused = rows.filter(\.isPaused).count, running = rows.filter { $0.state == .running && !$0.isPaused }.count, waiting = rows.filter { $0.state == .queued && !$0.isPaused }.count
        let title = "File Operations", tw = textWidth(title, Theme.smallBold) + 4
        drawText(title, in: NSRect(x: 14, y: 0, width: tw, height: header), font: Theme.smallBold, color: Theme.text)
        let summary = [running > 0 ? "\(running) running" : "", waiting > 0 ? "\(waiting) waiting" : "", paused > 0 ? "\(paused) paused" : "", "up to \(center.limit) at once"].filter { !$0.isEmpty }.joined(separator: "  ·  ")
        let sw = textWidth(summary, Theme.small) + 4
        drawText(summary, in: NSRect(x: 14 + tw + 10, y: 0, width: sw, height: header), font: Theme.small, color: Theme.dim)
        let x = 14 + tw + 10 + sw + 20
        hintsFrom = x
        drawText(hints, in: NSRect(x: x, y: 0, width: bounds.width - x - 14, height: header), font: Theme.small, color: Theme.dim, align: .right)
    }
    private var hints: String {
        guard isFocused else { return "⌘J close" }
        guard let op = selected else { return "esc close" }
        var h: [String] = []
        if op.isActive {
            h = ["Space \(op.isPaused ? "resume" : "pause")", "⌫ cancel"]
            if op.state == .queued { h.append("⌘↩ start now") }
        } else {
            if op.retry != nil { h.append("R retry") }
            if op.destination != nil { h.append("↩ show") }
            h += ["⌫ remove", "C clear"]
        }
        return (h + ["+ more", "− fewer", "⇥ panes", "esc close"]).joined(separator: "     ")
    }

    private func drawRows() {
        if rows.isEmpty {
            drawText("No file operations yet. Copies, moves and trash show up here.", in: NSRect(x: 14, y: 0, width: bounds.width - 28, height: rowHeight), font: Theme.name, color: Theme.dim)
            return
        }
        let visible = scroll.documentVisibleRect
        for (i, op) in rows.enumerated() {
            let r = NSRect(x: 0, y: CGFloat(i) * rowHeight, width: bounds.width, height: rowHeight)
            guard r.intersects(visible) else { continue }
            let on = op === selected && isFocused
            if op === selected {
                (on ? Theme.cursor : Theme.cursorInactive).setFill()
                NSBezierPath(roundedRect: r.insetBy(dx: 6, dy: 2), xRadius: 7, yRadius: 7).fill()
            }
            let main = on ? NSColor.white : Theme.text, sub = on ? NSColor.white.withAlphaComponent(0.85) : Theme.dim
            let (symbol, tint): (String, NSColor) = switch op.state {
            case .queued: (op.isPaused ? "pause.circle" : "clock", Theme.dim)
            case .running: (op.isPaused ? "pause.circle" : op.kind == .trash ? "trash" : op.kind == .move ? "arrow.right.circle" : op.kind == .measure ? "chart.pie" : "arrow.down.circle", op.isPaused ? Theme.mark : Theme.match)
            case .done: ("checkmark.circle", Theme.done)
            case .failed: ("exclamationmark.triangle", Theme.error)
            case .cancelled: ("xmark.circle", Theme.dim)
            }
            let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium).applying(.init(paletteColors: [on ? .white : tint]))
            NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config)?.drawFitted(in: NSRect(x: 16, y: r.midY - 9, width: 18, height: 18))

            let text = status(op), right = r.maxX - 18, x: CGFloat = 44
            let active = op.state == .running
            let sw = min(textWidth(text, Theme.detail) + 4, (right - x) * (active ? 0.6 : 0.55))
            drawText(text, in: NSRect(x: right - sw, y: r.minY + 5, width: sw, height: active ? 18 : rowHeight - 10), font: Theme.detail, color: op.state == .failed && !on ? Theme.error : sub, align: .right)
            drawText(op.label, in: NSRect(x: x, y: r.minY + 5, width: right - sw - 16 - x, height: active ? 18 : rowHeight - 10), font: Theme.name, color: op.isActive || on ? main : Theme.dim, mode: .byTruncatingMiddle)
            guard active else { continue }
            let s = op.progress.snapshot
            let f = s.fraction, percent = f.map { "\(Int($0 * 100))%" } ?? ""
            let nameWidth = min(220, (right - x) * 0.3)
            drawText(s.current, in: NSRect(x: x, y: r.minY + 24, width: nameWidth, height: 16), font: Theme.small, color: sub, mode: .byTruncatingMiddle)
            drawText(percent, in: NSRect(x: right - 40, y: r.minY + 24, width: 40, height: 16), font: Theme.detail, color: main, align: .right)
            let bar = NSRect(x: x + nameWidth + 12, y: r.minY + 30, width: max(0, right - 48 - x - nameWidth - 12), height: 4)
            (on ? NSColor.white.withAlphaComponent(0.3) : Theme.border).setFill()
            NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
            if let f, f > 0 {
                (op.isPaused ? Theme.mark : on ? .white : Theme.match).setFill()
                NSBezierPath(roundedRect: NSRect(x: bar.minX, y: bar.minY, width: max(4, bar.width * f), height: 4), xRadius: 2, yRadius: 2).fill()
            }
        }
    }
}

/// Small progress readout in the title bar. Click to open the panel.
final class OperationsBadge: DrawnView {
    private var text = "", fraction: Double?, color = Theme.dim
    override init(frame: NSRect) {
        super.init(frame: frame)
        onDraw = { [weak self] b in
            guard let self, !self.text.isEmpty else { return }
            Theme.key.setFill()
            NSBezierPath(roundedRect: b, xRadius: 6, yRadius: 6).fill()
            drawText(self.text, in: b.insetBy(dx: 8, dy: 0).offsetBy(dx: 0, dy: self.fraction == nil ? 0 : -1), font: Theme.smallBold, color: self.color, align: .center)
            if let f = self.fraction { Theme.match.setFill(); NSRect(x: 6, y: b.height - 3, width: (b.width - 12) * f, height: 2).fill() }
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        toolTip = "File operations  \(Action.operations.shortcut)"
    }
    required init?(coder: NSCoder) { fatalError() }
    override func accessibilityPerformPress() -> Bool { onClick?(.zero); return true }
    func show(_ t: String, fraction f: Double? = nil, color c: NSColor = Theme.text) {
        text = t; fraction = f; color = c
        setAccessibilityLabel(t.isEmpty ? "File operations" : "File operations, \(t)")
        needsDisplay = true
    }
}
