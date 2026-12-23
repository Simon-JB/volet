import AppKit
import FastFinderCore

/// Sits among the panes with a tool of its own: a title, a row of choices, a body, and the keys at the bottom.
/// Everything written there also works with the mouse.
class ToolView: NSView {
    struct Chip {
        let title: String, key: String
        var isOn = false
        /// On or off by itself, unlike those that are one choice out of several. Shown at the right with a tick box.
        var isSwitch = false
        let run: () -> Void
    }
    weak var host: Browser?
    var onClose: (() -> Void)?
    let kind: Action
    var title: String { "" }
    /// The folder it is about, when there is one.
    var place: String? { nil }
    /// It has the keyboard, or gets it back once a panel closes.
    var isActive = true { didSet { if isActive != oldValue { for v in subviews { v.needsDisplay = true; (v as? NSScrollView)?.documentView?.needsDisplay = true } } } }
    /// Behind the selected row.
    var cursorColor: NSColor { isActive ? Theme.cursor : Theme.cursorInactive }
    private var allHints: String { hints + (host?.hasPaneBesideTool == true ? "     ⇥ switch pane" : "") }
    var status = "" { didSet { if status != oldValue { header.needsDisplay = true } } }
    var note = "" { didSet { if note != oldValue { footer.needsDisplay = true } } }
    /// Keys and what they do, separated by five spaces.
    var hints: String { "" }
    var chips: [Chip] { [] }
    let header = DrawnView(), footer = DrawnView(), bar = LoadingBar(frame: .zero)
    private var chipFrames: [NSRect] = []
    /// Where the choices end.
    var chipsEnd: CGFloat { chipFrames.map(\.maxX).max() ?? 14 }
    static let headerHeight: CGFloat = 76
    /// Taller when there is a main button in it.
    var footerHeight: CGFloat { 26 }
    /// Room at the right of the footer for that button.
    var footerInset: CGFloat { 0 }
    var body: NSRect { NSRect(x: 0, y: Self.headerHeight, width: bounds.width, height: max(0, bounds.height - Self.headerHeight - footerHeight)) }

    init(_ kind: Action, _ host: Browser) {
        self.kind = kind; self.host = host
        super.init(frame: .zero)
        [header, footer, bar].forEach(addSubview)
        header.onDraw = { [weak self] in self?.drawHeader($0) }
        header.onClick = { [weak self] p in
            guard let self else { return }
            self.window?.makeFirstResponder(self)
            if p.y < 40, p.x > self.bounds.width - 66 { self.onClose?(); return }
            if let i = self.chipFrames.firstIndex(where: { $0.contains(p) }), self.chips.indices.contains(i) { self.chips[i].run(); self.header.needsDisplay = true }
        }
        footer.onDraw = { [weak self] b in
            Theme.background.setFill(); b.fill()
            Theme.border.setFill(); NSRect(x: 0, y: 0, width: b.width, height: 1).fill()
            guard let self else { return }
            let end = b.width - self.footerInset, hints = self.allHints, hw = textWidth(hints, Theme.small) + 20
            // The keys matter more than the note.
            var nw = self.note.isEmpty ? 0 : min(b.width * 0.5, textWidth(self.note, Theme.small) + 6)
            if self.footerInset > 0, nw + hw + 14 > end { nw = 0 }
            drawText(hints, in: NSRect(x: 14, y: 0, width: end - nw - 34, height: b.height), font: Theme.small, color: Theme.dim)
            if nw > 0 { drawText(self.note, in: NSRect(x: end - nw - 12, y: 0, width: nw, height: b.height), font: Theme.small, color: Theme.dim, align: .right) }
        }
        footer.onClick = { [weak self] p in if let self { self.window?.makeFirstResponder(self) }; if let self, let k = hintKey(at: p.x, in: self.allHints, from: 14, font: Theme.small) { self.press(k) } }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { host?.toolBecameActive(); return super.becomeFirstResponder() }
    override func draw(_ dirtyRect: NSRect) { Theme.background.setFill(); bounds.fill() }
    override func layout() {
        super.layout()
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight)
        footer.frame = NSRect(x: 0, y: bounds.height - footerHeight, width: bounds.width, height: footerHeight)
        bar.frame = NSRect(x: 0, y: Self.headerHeight - 2, width: bounds.width, height: 2)
        header.needsDisplay = true; footer.needsDisplay = true
    }

    func drawHeader(_ b: NSRect) {
        Theme.background.setFill(); b.fill()
        Theme.border.setFill(); NSRect(x: 0, y: b.height - 1, width: b.width, height: 1).fill()
        if isActive { Theme.cursor.setFill(); NSRect(x: 0, y: 0, width: b.width, height: 2).fill() }
        let font = NSFont.systemFont(ofSize: 15, weight: .semibold), room = b.width - 90, w = min(room, textWidth(title, font) + 4)
        drawText(title, in: NSRect(x: 14, y: 8, width: w, height: 26), font: font, color: isActive ? Theme.text : Theme.dim, mode: .byTruncatingMiddle)
        drawText(status, in: NSRect(x: 28 + w, y: 9, width: room - w - 14, height: 26), font: Theme.small, color: Theme.dim)
        drawText("esc", in: NSRect(x: b.width - 66, y: 8, width: 34, height: 26), font: Theme.small, color: Theme.faint, align: .right)
        drawClose(in: NSRect(x: b.width - 28, y: 8, width: 20, height: 26), beside: Theme.name, size: 7, color: Theme.dim)
        // Beside other panes there may be no room for the keys, which still work.
        var all = chips
        if all.reduce(CGFloat(22), { $0 + textWidth($1.title, Theme.small) + textWidth($1.key, Theme.small) + ($1.isSwitch ? 59 : 33) }) > b.width { all = all.map { Chip(title: $0.title, key: "", isOn: $0.isOn, isSwitch: $0.isSwitch, run: $0.run) } }
        func width(_ c: Chip) -> CGFloat { textWidth(c.title, Theme.small) + (c.key.isEmpty ? 0 : textWidth(c.key, Theme.small) + 7) + (c.isSwitch ? 19 : 0) + 20 }
        let switches = all.filter(\.isSwitch).reduce(0) { $0 + width($1) + 6 }
        chipFrames = []
        var x: CGFloat = 14, sx = b.width - 8 - switches
        for c in all {
            let tw = textWidth(c.title, Theme.small), kw = c.key.isEmpty ? 0 : textWidth(c.key, Theme.small) + 7
            var r = NSRect(x: c.isSwitch ? sx : x, y: 41, width: width(c), height: 24)
            if !c.isSwitch, r.maxX > b.width - 10 - (switches > 0 ? switches + 10 : 0) { chipFrames.append(.zero); continue }
            chipFrames.append(r)
            if c.isSwitch {
                sx = r.maxX + 6
                let box = NSRect(x: r.minX + 10, y: r.midY - 6.5, width: 13, height: 13), shape = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 3.5, yRadius: 3.5)
                if c.isOn {
                    Theme.cursor.setFill(); shape.fill()
                    let tick = NSBezierPath()
                    tick.move(to: NSPoint(x: box.minX + 3.3, y: box.minY + 6.8)); tick.line(to: NSPoint(x: box.minX + 5.6, y: box.minY + 9.2)); tick.line(to: NSPoint(x: box.minX + 9.8, y: box.minY + 4))
                    tick.lineWidth = 1.6; tick.lineCapStyle = .round; tick.lineJoinStyle = .round
                    NSColor.white.setStroke(); tick.stroke()
                } else { Theme.faint.setStroke(); shape.stroke() }
                r = r.offsetBy(dx: 19, dy: 0)
                drawText(c.title, in: NSRect(x: r.minX + 10, y: r.minY, width: tw + 2, height: r.height), font: Theme.small, color: Theme.text)
                if kw > 0 { drawText(c.key, in: NSRect(x: r.minX + 10 + tw + 6, y: r.minY, width: kw, height: r.height), font: Theme.small, color: Theme.faint) }
                continue
            }
            (c.isOn ? Theme.cursor : Theme.chrome).setFill()
            NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
            drawText(c.title, in: NSRect(x: r.minX + 10, y: r.minY, width: tw + 2, height: r.height), font: Theme.small, color: c.isOn ? .white : Theme.text)
            if kw > 0 { drawText(c.key, in: NSRect(x: r.minX + 10 + tw + 6, y: r.minY, width: kw, height: r.height), font: Theme.small, color: c.isOn ? NSColor.white.withAlphaComponent(0.7) : Theme.faint) }
            x = r.maxX + 6
        }
    }
    func redraw() { header.needsDisplay = true; footer.needsDisplay = true }

    // MARK: Keys

    /// The key's name, as written in hints and choices.
    static func name(_ e: NSEvent) -> String {
        let named: [UInt16: String] = [36: "↩", 76: "↩", 49: "Space", 48: "⇥", 51: "⌫", 53: "esc", 123: "←", 124: "→", 125: "↓", 126: "↑", 115: "home", 119: "end", 116: "page up", 121: "page down"]
        let m = e.modifierFlags
        var out = ""
        if m.contains(.control) { out += "⌃" }; if m.contains(.option) { out += "⌥" }; if m.contains(.shift) { out += "⇧" }; if m.contains(.command) { out += "⌘" }
        return out + (named[e.keyCode] ?? e.charactersIgnoringModifiers?.uppercased() ?? "")
    }
    override func keyDown(with e: NSEvent) { if !press(Self.name(e)) { NSSound.beep() } }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        let k = Self.name(e)
        if window?.firstResponder === self, k.contains("⌘"), ["⌘↩", "⌘⌫"].contains(k) { return press(k) }
        return super.performKeyEquivalent(with: e)
    }
    @discardableResult func press(_ key: String) -> Bool {
        if key == "esc" { onClose?(); return true }
        if key == "⇥" || key == "⇧⇥" { host?.cyclePane(key == "⇥" ? 1 : -1); return true }
        if let c = chips.first(where: { $0.key == key }) { c.run(); redraw(); return true }
        return false
    }

    @objc func undo(_ sender: Any?) { host?.performClipboard(.undo) }
    @objc func redo(_ sender: Any?) { host?.performClipboard(.redo) }

    // MARK: For tools to say

    /// What Quick Look shows.
    var selectedPath: String? { nil }
    func begin() {}
    /// Called when the tool goes away. Nothing it started may go on.
    func stop() {}
    /// Something was moved, copied, trashed or put back.
    func filesChanged() {}
    func sizesChanged() {}
    /// Another pane, folder or selection, for a tool that works beside them.
    func panesMoved() {}
    func iconsChanged() {}
}

/// The one thing a tool is for, at the bottom right.
final class MainButton: DrawnView {
    var title = "" { didSet { if title != oldValue { setAccessibilityLabel(title); needsDisplay = true } } }
    var key = ""
    var isEnabled = true { didSet { if isEnabled != oldValue { setAccessibilityEnabled(isEnabled); needsDisplay = true } } }
    var run: (() -> Void)?
    private var isDown = false { didSet { needsDisplay = true } }
    private static let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
    var fittingWidth: CGFloat { textWidth(title, Self.font) + (isEnabled ? textWidth(key, Theme.small) + 10 : 0) + 34 }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        onDraw = { [weak self] b in
            guard let self else { return }
            let on = self.isEnabled
            (on ? Theme.cursor : Theme.border).setFill()
            NSBezierPath(roundedRect: b, xRadius: 7, yRadius: 7).fill()
            if self.isDown { NSColor.black.withAlphaComponent(0.18).setFill(); NSBezierPath(roundedRect: b, xRadius: 7, yRadius: 7).fill() }
            let tw = textWidth(self.title, Self.font)
            drawText(self.title, in: NSRect(x: 17, y: 0, width: tw + 3, height: b.height), font: Self.font, color: on ? .white : Theme.dim)
            if on { drawText(self.key, in: NSRect(x: 17 + tw + 10, y: 0, width: b.width - tw - 27, height: b.height), font: Theme.small, color: NSColor.white.withAlphaComponent(0.75)) }
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseDown(with e: NSEvent) { if isEnabled { isDown = true } }
    override func mouseDragged(with e: NSEvent) { isDown = isEnabled && bounds.contains(convert(e.locationInWindow, from: nil)) }
    /// Runs on letting go, so sliding off it changes one's mind.
    override func mouseUp(with e: NSEvent) { if isDown { isDown = false; run?() } }
    override func accessibilityPerformPress() -> Bool { if isEnabled { run?() }; return isEnabled }
}

/// Rows drawn on demand, so a hundred thousand cost no more than those in sight.
final class ToolList: NSView {
    var rowHeight: CGFloat = 28
    var count = 0 { didSet {
        selected = max(0, min(count - 1, selected))
        if count != oldValue { resize() }
        needsDisplay = true
    } }
    private(set) var selected = 0
    var onRow: ((Int, NSRect, _ isSelected: Bool) -> Void)?, onSelect: ((Int) -> Void)?
    var onClick: ((Int, NSPoint) -> Void)?, onDouble: ((Int) -> Void)?, onMenu: ((Int) -> NSMenu?)?
    let scroll = NSScrollView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.documentView = self
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    func resize() {
        setFrameSize(NSSize(width: scroll.contentSize.width, height: max(scroll.contentSize.height, CGFloat(count) * rowHeight)))
        // A shorter list may end above what was in view.
        let lowest = max(0, frame.height - scroll.contentSize.height)
        if scroll.contentView.bounds.minY > lowest { scroll.contentView.scroll(to: NSPoint(x: 0, y: lowest)); scroll.reflectScrolledClipView(scroll.contentView) }
    }
    override func draw(_ dirty: NSRect) {
        // macOS may ask for a part below the last row, just after the list got shorter.
        let first = max(0, Int(dirty.minY / rowHeight)), end = min(count, Int(dirty.maxY / rowHeight) + 1)
        guard first < end else { return }
        for i in first..<end {
            onRow?(i, NSRect(x: 0, y: CGFloat(i) * rowHeight, width: bounds.width, height: rowHeight), i == selected)
        }
    }
    func select(_ i: Int, scroll: Bool = true) {
        selected = max(0, min(count - 1, i))
        if scroll { scrollToVisible(NSRect(x: 0, y: CGFloat(selected) * rowHeight, width: 1, height: rowHeight)) }
        needsDisplay = true
        onSelect?(selected)
    }
    private func row(_ e: NSEvent) -> (Int, NSPoint)? {
        let p = convert(e.locationInWindow, from: nil), i = Int(p.y / rowHeight)
        return i >= 0 && i < count ? (i, p) : nil
    }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(superviewTool)
        guard let (i, p) = row(e) else { return }
        select(i, scroll: false)
        if e.clickCount == 2 { onDouble?(i) } else { onClick?(i, p) }
    }
    override func menu(for e: NSEvent) -> NSMenu? {
        guard let (i, _) = row(e) else { return nil }
        select(i, scroll: false)
        return onMenu?(i)
    }
    private var superviewTool: NSView? { var v: NSView? = self; while let x = v, !(x is ToolView) { v = x.superview }; return v }
    /// True when the key moved the cursor.
    func move(_ key: String) -> Bool {
        let page = max(1, Int(scroll.contentSize.height / rowHeight) - 1)
        switch key {
        case "↓": select(selected + 1)
        case "↑": select(selected - 1)
        case "page down": select(selected + page)
        case "page up": select(selected - page)
        case "home", "⌘↑": select(0)
        case "end", "⌘↓": select(count - 1)
        default: return false
        }
        return true
    }
}
