import AppKit
import FastFinderCore

/// What has arrived, each file with the name and the folder it could have. ↩ accepts, and nothing changes before.
final class InboxView: ToolView, NSTextFieldDelegate {
    private let message = NSTextField(wrappingLabelWithString: ""), list = ToolList(frame: .zero), button = MainButton(frame: .zero), editor = KeyField.plain(font: Theme.name)
    private var rows: [Inbox.Item] = [], isOnOlder = false, editing: String?, busy = Set<String>()
    /// What the user changed by hand, by file.
    private var names: [String: String] = [:], places: [String: String] = [:]
    /// Folders named by hand that aren't there yet. They are made with the first file put in them.
    private var toMake = Set<String>()
    private var inbox: Inbox { .shared }

    init(_ host: Browser) {
        super.init(.inbox, host)
        message.font = .systemFont(ofSize: 13); message.textColor = Theme.dim; message.isSelectable = false; message.maximumNumberOfLines = 20
        editor.delegate = self; editor.isHidden = true; editor.drawsBackground = true; editor.backgroundColor = Theme.background
        editor.setAccessibilityLabel("New name")
        button.run = { [weak self] in self?.main() }
        [message, list.scroll, button].forEach { addSubview($0) }
        addSubview(bar)
        list.addSubview(editor)
        list.rowHeight = Self.short
        list.setAccessibilityLabel("Files that arrived")
        list.onRow = { [weak self] in self?.draw($0, $1, $2) }
        list.onDouble = { [weak self] _ in _ = self?.press("→") }
        list.onSelect = { [weak self] _ in self?.endEditing(save: true); self?.host?.toolCursorMoved(); self?.footer.needsDisplay = true }
        list.onMenu = { [weak self] _ in
            let m = NSMenu()
            m.autoenablesItems = false
            m.allowsContextMenuPlugIns = false
            for (t, k) in [("Accept", "↩"), ("Change the Name", "→"), ("Choose a Folder…", "M"), ("Same Folder as Last", "R"), ("Skip, Leave as It Is", "S"), ("-", ""), ("Quick Look", "Space"), ("Show in Pane", "P"), ("-", ""), ("Move to Trash", "⌘⌫")] {
                m.addItem(t == "-" ? .separator() : ClosureItem(t) { [weak self] in _ = self?.press(k) })
            }
            return m
        }
        inbox.onChange = { [weak self] in self?.refresh() }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var title: String { "Inbox" }
    override var footerHeight: CGFloat { button.isHidden ? 26 : 48 }
    override var footerInset: CGFloat { button.isHidden ? 0 : button.fittingWidth + 16 }
    override var hints: String {
        if editing != nil { return "↩ save     esc cancel" }
        return rows.isEmpty ? "esc close" : button.isHidden ? "↩ accept     → name     M folder     R same folder     S skip" : "↩ accept   → name   M move   R same"
    }
    override var chips: [Chip] {
        guard inbox.isOn else { return [] }
        return [Chip(title: "New \(inbox.fresh.count)", key: "N", isOn: !isOnOlder) { [weak self] in self?.show(older: false) },
                Chip(title: "Older \(inbox.older.count)", key: "O", isOn: isOnOlder) { [weak self] in self?.show(older: true) },
                Chip(title: "Folders", key: "F") { [weak self] in self?.endEditing(save: true); self?.host?.chooseInboxFolders() },
                Chip(title: "On", key: "", isOn: true, isSwitch: true) { [weak self] in self?.inbox.turnOff() }]
    }
    override func begin() { inbox.isOpen = true; refresh(); window?.makeFirstResponder(self) }
    override func stop() { inbox.onChange = nil; inbox.isOpen = false; inbox.isOnOlder = false }
    override func iconsChanged() { list.needsDisplay = true }
    override func filesChanged() { inbox.scan() }
    private func show(older: Bool) { endEditing(save: true); isOnOlder = older; inbox.isOnOlder = older; refresh(); list.select(0) }

    override func layout() {
        super.layout()
        let b = body, mw = b.width - 40
        message.preferredMaxLayoutWidth = mw
        let mh = message.stringValue.isEmpty ? 0 : ceil(message.sizeThatFits(NSSize(width: mw, height: 600)).height)
        message.frame = NSRect(x: 18, y: b.minY + 14, width: b.width - 36, height: mh)
        let y = b.minY + (mh > 0 ? mh + 26 : 0)
        list.scroll.frame = NSRect(x: 0, y: y, width: b.width, height: max(0, b.maxY - y))
        // Names are what is judged here, so long ones get a second line rather than lose their middle.
        list.rowHeight = rows.contains { textWidth(name($0), Theme.nameBold) > b.width - 58 } ? Self.short + 18 : Self.short
        list.resize()
        let w = button.fittingWidth
        button.frame = NSRect(x: bounds.width - w - 12, y: bounds.height - 40, width: w, height: 32)
        placeEditor()
    }

    // MARK: What is suggested

    private func name(_ i: Inbox.Item) -> String { names[i.id] ?? inbox.record(i)?.name ?? i.name }
    /// Asked for many times by each drawing, so worked out once for each refresh.
    private var found: [String: InboxMemory.Place?] = [:]
    private func place(_ i: Inbox.Item) -> InboxMemory.Place? {
        guard places[i.id] == nil else { return nil }
        if let hit = found[i.id] { return hit }
        let p = inbox.place(i, named: names[i.id])
        found.updateValue(p, forKey: i.id)
        return p
    }
    private func folder(_ i: Inbox.Item) -> String { places[i.id] ?? place(i)?.folder ?? Paths.parent(i.path) }
    private func isRead(_ i: Inbox.Item) -> Bool { inbox.record(i) != nil || names[i.id] != nil || places[i.id] != nil }
    /// Something is offered for it, or it is fine as it is. Those nothing was found for wait for the user.
    private func isReady(_ i: Inbox.Item) -> Bool {
        guard !busy.contains(i.id), isRead(i) else { return false }
        return inbox.record(i)?.trust != "unknown" || name(i) != i.name || folder(i) != Paths.parent(i.path)
    }
    private var current: Inbox.Item? { rows.indices.contains(list.selected) ? rows[list.selected] : nil }
    override var selectedPath: String? { current?.path }

    private func refresh() {
        found = [:]
        host?.tidyMemory()
        let at = current?.id, was = list.selected
        rows = isOnOlder ? inbox.older : inbox.fresh
        if let e = editing, !rows.contains(where: { $0.id == e }) { endEditing(save: false) }
        list.count = rows.count
        // The next one takes the place of one that is done.
        if let i = rows.firstIndex(where: { $0.id == at }) { if i != list.selected { list.select(i, scroll: false) } } else if !rows.isEmpty { list.select(min(was, rows.count - 1)) }
        let left = rows.filter { !isRead($0) }.count, ready = rows.filter(isReady).count
        bar.isOn = inbox.reading != nil
        status = !inbox.isOn ? "" : left > 0 && inbox.reading != nil ? "Reading, \(left) left" : ""
        if !inbox.isOn {
            message.stringValue = "What arrives in Downloads and on your Desktop gathers here, AirDrops and screenshots too, each with a clear name and the folder where you usually put its kind.\n\nVolet reads them on this Mac, in the background, and nothing leaves it. Nothing is renamed or moved until you accept it, and ⌘Z takes it back. It learns folders from what you move in Volet.\n\n\(modelNote)"
            button.title = "Turn On Inbox"; button.key = "↩"; button.isHidden = false; button.isEnabled = true
        } else {
            message.stringValue = !inbox.closed.isEmpty ? "Volet can’t read \(inbox.closed.joined(separator: " and ")). Allow it in Settings (⌘,), or press F to stop watching it." : !rows.isEmpty ? "" : isOnOlder ? "Nothing older is left." : "All done. What arrives next shows up here."
            button.title = "Accept \(ready)"; button.key = "⌘↩"; button.isHidden = ready < 2; button.isEnabled = busy.isEmpty
            note = inbox.model == .off ? "Apple Intelligence is off" : ""
        }
        list.setAccessibilityValue(rows.prefix(50).map { "\($0.name): \(self.name($0)) in \(Paths.name(folder($0)))" }.joined(separator: "; "))
        needsLayout = true
        list.needsDisplay = true
        redraw()
    }
    private var modelNote: String {
        switch inbox.model {
        case nil: ""
        case .ready: "Names come from rules, and from Apple’s own model when they aren’t enough. There is nothing to download."
        case .off: "Names come from rules. With Apple Intelligence turned on in System Settings, many more files get one."
        case .preparing: "Names come from rules for now. macOS is still getting its own model ready, which finds many more."
        case .unsupported: "Names come from rules. On Macs with Apple Intelligence and macOS 27, Apple’s own model finds many more."
        }
    }

    // MARK: Doing it

    private func main() { if inbox.isOn { accept(rows.filter(isReady)) } else { inbox.turnOn() } }
    private func accept(_ some: [Inbox.Item]) {
        endEditing(save: true)
        let some = some.filter { !busy.contains($0.id) }
        guard !some.isEmpty, let host else { NSSound.beep(); return }
        // A folder may have gone since.
        found = [:]
        let changes = some.filter { name($0) != $0.name || folder($0) != Paths.parent($0.path) }.map { (source: $0.path, folder: folder($0), name: name($0)) }
        // Fine as they are.
        let same = some.filter { i in !changes.contains { $0.source == i.path } }
        if !same.isEmpty { inbox.handled(same) }
        guard !changes.isEmpty else { return }
        let ids = some.map(\.id)
        busy.formUnion(ids)
        refresh()
        host.putAway(changes, making: toMake.union(some.compactMap { place($0) }.filter(\.isMissing).map(\.folder))) { [weak self] in
            self?.busy.subtract(ids)
            self?.inbox.scan(); self?.refresh()
        }
    }
    private func choose(_ i: Inbox.Item) {
        host?.chooseFolder("Put “\(name(i))” in", recent: Array(recent(for: i).prefix(5)), base: Paths.parent(i.path)) { [weak self] path, isNew in
            if isNew { self?.toMake.insert(path) }
            self?.put(i, in: path)
        }
    }

    private func put(_ i: Inbox.Item, in dir: String) {
        places[i.id] = dir
        inbox.used(dir)
        refresh()
    }
    /// Folders chosen lately, the last one first, that this file could go to.
    private func recent(for i: Inbox.Item) -> [String] { inbox.recent.filter { $0 != Paths.parent(i.path) && (Paths.isDirectory($0) || toMake.contains($0)) } }
    /// The folder of the file before, for this one too.
    private func repeatLast(_ i: Inbox.Item) {
        guard !busy.contains(i.id), let dir = recent(for: i).first else { NSSound.beep(); return }
        put(i, in: dir)
    }

    private func edit(_ i: Inbox.Item) {
        guard !busy.contains(i.id) else { NSSound.beep(); return }
        editing = i.id
        editor.stringValue = name(i)
        editor.isHidden = false
        placeEditor()
        window?.makeFirstResponder(editor)
        editor.currentEditor()?.selectedRange = NSRange(location: 0, length: ((name(i) as NSString).deletingPathExtension as NSString).length)
        list.needsDisplay = true
        redraw()
    }
    private func placeEditor() { if let e = editing, let i = rows.firstIndex(where: { $0.id == e }) { editor.frame = NSRect(x: 42, y: CGFloat(i) * list.rowHeight + (list.rowHeight - Self.short) / 2 + 6, width: list.bounds.width - 58, height: 19) } }
    private func endEditing(save: Bool, refocus: Bool = true) {
        guard let e = editing else { return }
        editing = nil
        let typed = editor.stringValue
        // Before it hides, or macOS hands the keyboard to something else.
        if refocus, window?.firstResponder is NSText { window?.makeFirstResponder(self) }
        editor.isHidden = true
        if save, let i = (inbox.fresh + inbox.older).first(where: { $0.id == e }), typed != name(i) {
            if let t = InboxMemory.typed(typed, for: i.name) { names[e] = t } else { host?.toast.show("That name can’t be used", error: true, seconds: 3) }
        }
        refresh()
    }

    override func press(_ key: String) -> Bool {
        if editing != nil { if key == "↩" || key == "esc" { endEditing(save: key == "↩"); return true }; return false }
        if !inbox.isOn { if key == "↩" { main(); return true }; return super.press(key) }
        if key == "⌘↩" { if !button.isHidden { main() } else if let i = current { accept([i]) }; return true }
        if super.press(key) || list.move(key) { return true }
        guard let i = current else { return false }
        switch key {
        case "↩": if isRead(i) { accept([i]) } else { NSSound.beep() }
        case "→", "E": edit(i)
        case "M": choose(i)
        case "R": repeatLast(i)
        case "S": inbox.handled([i])
        case "P": host?.showInPane(i.path)
        case "Space": host?.perform(.preview)
        case "⌘⌫": host?.trash([i.path])
        default: return false
        }
        return true
    }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        switch s {
        case #selector(insertNewline(_:)): endEditing(save: true)
        case #selector(cancelOperation(_:)): endEditing(save: false)
        case #selector(insertTab(_:)), #selector(insertBacktab(_:)): break
        default: return false
        }
        return true
    }
    func controlTextDidEndEditing(_ n: Notification) { endEditing(save: true, refocus: false) }

    // MARK: Drawing

    /// A name on one line, or on two when it is long.
    private static func lines(_ s: String, _ font: NSFont, _ w: CGFloat) -> [String] {
        guard textWidth(s, font) > w else { return [s] }
        var first = "", words = s.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        while let next = words.first, textWidth(first + next, font) <= w { first += next + " "; words.removeFirst() }
        return first.isEmpty ? [s] : [first, words.joined(separator: " ")]
    }
    private func draw(_ n: Int, _ r: NSRect, _ selected: Bool) {
        guard rows.indices.contains(n) else { return }
        let i = rows[n], full = r, on = selected && isActive, soft = on ? NSColor.white.withAlphaComponent(0.8) : Theme.dim, record = inbox.record(i), w = r.width - 58
        if selected { fillRow(r.insetBy(dx: 0, dy: 1), cursorColor) } else { Theme.border.setFill(); NSRect(x: 14, y: r.maxY - 1, width: r.width - 28, height: 1).fill() }
        let new = name(i), isNew = new != i.name, from = Paths.parent(i.path), goal = place(i), to = places[i.id] ?? goal?.folder ?? from, moves = to != from, font = isNew ? Theme.nameBold : Theme.name
        let lines = Self.lines(new, font, w)
        // One line of name sits in the middle of a tall row.
        let r = lines.count > 1 ? NSRect(x: full.minX, y: full.minY + 18, width: full.width, height: Self.short) : full.offsetBy(dx: 0, dy: (full.height - Self.short) / 2)
        let image = Icons.shared.icon(file: i.path)
        (on ? Glyphs.onSelection(image) : image).drawFitted(in: NSRect(x: 16, y: (lines.count > 1 ? full.minY : r.minY) + 7, width: 18, height: 18), alpha: busy.contains(i.id) ? 0.5 : 1)
        if editing != i.id { for (k, l) in lines.reversed().enumerated() { drawText(l, in: NSRect(x: 42, y: r.minY + 6 - CGFloat(k) * 18, width: w, height: 19), font: font, color: on ? .white : Theme.text, mode: .byTruncatingMiddle) } }
        // With no new name, why not. Where a name comes from is of no use here.
        let under = isNew ? "was \(i.name)" : names[i.id] != nil ? "keeps its name" : record?.why ?? (inbox.reading == i.id ? "reading…" : "waiting to be read")
        drawText(under, in: NSRect(x: 42, y: r.minY + 24, width: w, height: 16), font: Theme.small, color: soft, mode: .byTruncatingMiddle)
        // Where it is, then where it goes.
        let y = r.minY + 45, most = (w - 26) / 2
        var x = place(from, at: NSPoint(x: 36, y: y), most: most, on: on)
        guard moves else {
            drawText("stays here", in: NSRect(x: x + 8, y: y, width: 90, height: 20), font: Theme.small, color: on ? soft : Theme.faint)
            return
        }
        Glyphs.image("arrow.right", on ? .white : Theme.match, tone: on ? "white" : "match", side: 14, points: 11).drawFitted(in: NSRect(x: x + 6, y: y + 3, width: 14, height: 14), alpha: 1)
        x = place(to, at: NSPoint(x: x + 26, y: y), most: most, on: on, isGoal: true, isMissing: goal?.isMissing == true || toMake.contains(to) && !Paths.exists(to))
        // Why there, for the one that is looked at.
        let why = places[i.id] != nil ? "your choice" : goal.map { ($0.isMissing ? "new folder, " : "") + ($0.word.map { [n = $0.count] w in "\(n) with “\(w)”" } ?? ($0.count == 1 ? "like the last one" : "like \($0.count) others")) } ?? ""
        if selected, !why.isEmpty { drawText(why, in: NSRect(x: x + 8, y: y, width: 42 + w - x - 8, height: 20), font: Theme.small, color: soft) }
    }
    private static let short: CGFloat = 74
    /// A folder with its pictogram, in a frame when it is where the file goes. Returns where it ends.
    private func place(_ dir: String, at p: NSPoint, most: CGFloat, on: Bool, isGoal: Bool = false, isMissing: Bool = false) -> CGFloat {
        let title = DatedFolders.shown(dir) ?? host?.displayName(dir) ?? Paths.name(dir), font = isGoal ? Theme.smallBold : Theme.small, tw = min(textWidth(title, font) + 2, most - 32)
        let box = NSRect(x: p.x, y: p.y, width: tw + 32, height: 20), color = on ? NSColor.white : isGoal ? Theme.match : Theme.dim
        if isGoal {
            (on ? NSColor.white.withAlphaComponent(0.25) : Theme.match.withAlphaComponent(0.14)).setFill()
            NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
        }
        Glyphs.image(isMissing ? "folder.badge.plus" : Glyphs.place(dir), color, tone: on ? "white" : isGoal ? "match" : "dim", side: 14, points: 11).drawFitted(in: NSRect(x: box.minX + 6, y: box.minY + 3, width: 14, height: 14), alpha: 1)
        drawText(title, in: NSRect(x: box.minX + 24, y: box.minY, width: tw, height: 20), font: font, color: color, mode: .byTruncatingMiddle)
        return box.maxX
    }
}

/// In the title bar, with how many files are new.
final class InboxButton: DrawnView {
    private var count = 0
    override init(frame: NSRect) {
        super.init(frame: frame)
        onDraw = { [weak self] b in
            guard let self else { return }
            let t = self.count > 99 ? "99+" : self.count > 0 ? "\(self.count)" : "", tw = t.isEmpty ? 0 : textWidth(t, Theme.smallBold) + 3
            let i = NSImage(systemSymbolName: "tray", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
            let color = self.count > 0 ? Theme.match : Theme.dim
            let tinted = i.map { g in NSImage(size: g.size, flipped: false) { r in g.draw(in: r); color.set(); r.fill(using: .sourceAtop); return true } }
            if let s = tinted?.size { tinted?.draw(in: NSRect(x: b.width - tw - s.width - 4, y: (b.height - s.height) / 2, width: s.width, height: s.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
            if tw > 0 { drawText(t, in: NSRect(x: b.width - tw - 1, y: 0, width: tw + 2, height: b.height), font: Theme.smallBold, color: color) }
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        toolTip = "Inbox: name and put away what arrives  \(Action.inbox.shortcut)"
        show(0)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func accessibilityPerformPress() -> Bool { onClick?(.zero); return true }
    func show(_ n: Int) { count = n; setAccessibilityLabel(n == 0 ? "Inbox" : "Inbox, \(n) new"); needsDisplay = true }
}

extension Browser {
    func showInbox() { open(tool: InboxView(self), .inbox, beside: true) }
    /// Which folders Inbox watches. ↩ turns one on or off, and any other can be typed.
    func chooseInboxFolders() {
        let inbox = Inbox.shared
        func set(_ p: String, _ on: Bool) {
            inbox.setWatched(p, on)
            toast.show(on ? "Inbox watches “\(displayName(p))”" : "Inbox no longer watches “\(displayName(p))”")
        }
        chooseFolder("Folders Inbox watches", hint: "↩ watch or stop     type to find another folder     esc close", items: {
            let all = inbox.folders + (Inbox.usual + [self.activePath]).filter { !inbox.folders.contains($0) }
            return all.map { p in
                let on = inbox.folders.contains(p)
                return PaletteItem(title: (on ? "✓  " : "     ") + self.displayName(p), detail: "\(Paths.abbreviate(p, home: Store.home))  ·  \(on ? "watched, ↩ stops" : "↩ watches it")", icon: Icons.shared.icon(path: p), run: { set(p, !on) })
            }
        }) { p, _ in set(p, true) }
    }
    func putAway(_ moves: [(source: String, folder: String, name: String)], making: Set<String> = [], then: @escaping () -> Void) {
        let one = moves.count == 1 ? moves[0] : nil
        let label = one.map { Paths.parent($0.source) == $0.folder ? "Renamed to “\($0.name)”" : "Put “\($0.name)” in \(DatedFolders.shown($0.folder) ?? displayName($0.folder))" } ?? "Put away \(Format.count(moves.count, "file"))"
        operate(one.map { "Putting away “\($0.name)”" } ?? "Putting away \(Format.count(moves.count, "file"))", kind: .move, writes: moves.map(\.source) + moves.map { Paths.join($0.folder, $0.name) }, destination: one?.folder,
                heavy: moves.contains { Self.crossesDisks([$0.source], Paths.nearestExisting($0.folder)) }) { FileOperations.putAway(moves, making: making, progress: $0) } done: { [weak self] r in
            self?.record(label, r)
            for d in Set(moves.map(\.folder)).intersection(making) where Paths.isDirectory(d) { self?.store.index.add(d) }
            then()
        }
    }
}
