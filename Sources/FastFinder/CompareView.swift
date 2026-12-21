import AppKit
import FastFinderCore

/// The folders of two panes side by side, with what would be done about each difference between them.
final class CompareView: ToolView {
    private let left: String, right: String
    private var found = FolderComparison(), mode = SyncMode.both, exact = false
    /// Choices that differ from what the mode says. A nil inside leaves the item alone.
    private var chosen: [String: SyncStep.Kind?] = [:]
    private var progress = OperationProgress(), running = false, problem: String?, syncing = false
    private let list = ToolList(frame: .zero), columns = DrawnView(), empty = PassiveLabel(labelWithString: ""), button = MainButton(frame: .zero)
    private var timer: Timer?
    private let middle: CGFloat = 60

    init(_ host: Browser, left: String, right: String) {
        self.left = left; self.right = right
        super.init(.compare, host)
        empty.alignment = .center; empty.textColor = Theme.dim; empty.font = Theme.name
        [columns, list.scroll, empty, button].forEach { addSubview($0) }
        button.key = "⌘↩"
        button.run = { [weak self] in self?.sync() }
        list.setAccessibilityLabel("Differences")
        list.onRow = { [weak self] in self?.draw($0, $1, $2) }
        list.onSelect = { [weak self] _ in self?.host?.toolCursorMoved() }
        list.onClick = { [weak self] _, p in
            guard let self else { return }
            if self.isArrow(p) { self.turnArrow() }
        }
        list.onDouble = { [weak self] _ in
            guard let self, let e = self.current else { return }
            let p = self.window.map { self.convert($0.mouseLocationOutsideOfEventStream, from: nil) } ?? .zero
            if self.isArrow(p) { self.turnArrow() } else { self.toggle(e) }
        }
        list.onMenu = { [weak self] _ in
            guard let self else { return nil }
            let m = NSMenu()
            m.autoenablesItems = false
            m.allowsContextMenuPlugIns = false
            for (t, k) in [("Make Right Like Left", "→"), ("Make Left Like Right", "←"), (self.current.map { self.step($0) == nil } == true ? "Select" : "Leave Alone", "↩"), ("Quick Look", "Space")] { m.addItem(ClosureItem(t) { [weak self] in self?.press(k) }) }
            return m
        }
        columns.onDraw = { [weak self] b in
            guard let self else { return }
            Theme.stripe.setFill(); b.fill()
            Theme.border.setFill(); NSRect(x: 0, y: b.height - 1, width: b.width, height: 1).fill()
            let half = (b.width - self.middle) / 2
            for (p, x) in [(self.left, CGFloat(0)), (self.right, half + self.middle)] {
                drawText(Paths.abbreviate(p, home: Store.home), in: NSRect(x: x + 14, y: 0, width: half - 28, height: b.height), font: Theme.smallBold, color: Theme.text, mode: .byTruncatingMiddle)
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var title: String { "Compare" }
    override var hints: String { "→ ← choose side     ↩ select or leave alone     Space preview" }
    override var chips: [Chip] {
        func m(_ t: String, _ k: String, _ s: SyncMode) -> Chip { Chip(title: t, key: k, isOn: mode == s) { [weak self] in self?.mode = s; self?.chosen = [:]; self?.changed() } }
        return [m("Both ways", "B", .both), m("Update right", "R", .right), m("Update left", "L", .left), m("Mirror to right", "M", .mirrorRight), m("Mirror to left", "⇧M", .mirrorLeft),
                Chip(title: "Compare contents", key: "C", isOn: exact, isSwitch: true) { [weak self] in self?.exact.toggle(); self?.begin() }]
    }
    override var footerHeight: CGFloat { 48 }
    override var footerInset: CGFloat { button.fittingWidth + 16 }
    private func placeButton() {
        let w = button.fittingWidth
        button.frame = NSRect(x: bounds.width - w - 12, y: bounds.height - footerHeight + 8, width: w, height: 32)
    }
    override func layout() {
        super.layout()
        placeButton()
        columns.frame = NSRect(x: 0, y: body.minY, width: bounds.width, height: 26)
        list.scroll.frame = NSRect(x: 0, y: body.minY + 26, width: bounds.width, height: max(0, body.height - 26))
        list.resize()
        empty.frame = NSRect(x: 20, y: body.minY + body.height * 0.4, width: bounds.width - 40, height: 40)
        columns.needsDisplay = true
    }

    // MARK: Comparing

    override func begin() {
        stop()
        let p = OperationProgress(), l = left, r = right, exact = exact, slow = [l, r].contains { Servers.shared.mount(of: $0) != nil }
        progress = p; running = true; problem = nil
        bar.isOn = true
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.changed() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try FolderCompare.run(l, r, exact: exact, slow: slow, progress: p) }
            DispatchQueue.main.async {
                guard let self, self.progress === p, !p.isCancelled else { return }
                self.stop()
                self.running = false
                let keep = self.current?.path
                switch result {
                case .success(let f): self.found = f
                case .failure(let e): self.found = FolderComparison(); self.problem = e.localizedDescription
                }
                let paths = Set(self.found.entries.map(\.path))
                self.chosen = self.chosen.filter { paths.contains($0.key) }
                self.list.count = self.found.entries.count
                self.list.select(keep.flatMap { k in self.found.entries.firstIndex { $0.path == k } } ?? min(self.list.selected, max(0, self.list.count - 1)), scroll: false)
                self.changed()
            }
        }
        changed()
    }
    override func stop() { progress.cancel(); timer?.invalidate(); timer = nil; bar.isOn = false }
    /// Undo and other work may have changed either side.
    override func filesChanged() { if !syncing { begin() } }

    private func changed() {
        let n = found.entries.count
        if running {
            let k = Int(progress.snapshot.current) ?? 0
            status = k > 0 ? "Comparing… \(Format.count(k, "item"))" : "Comparing…"
        } else {
            var right = 0, left = 0, gone = 0, bytes: Int64 = 0
            for e in found.entries { switch step(e) {
            case .toRight: right += 1; bytes += e.left?.size ?? 0
            case .toLeft: left += 1; bytes += e.right?.size ?? 0
            case .trashLeft, .trashRight: gone += 1
            case nil: break } }
            let parts = [right > 0 ? "copy \(right.formatted()) to the right" : "", left > 0 ? "copy \(left.formatted()) to the left" : "", gone > 0 ? "trash \(gone.formatted())" : ""].filter { !$0.isEmpty }
            status = problem != nil ? "" : "\(Format.count(n, "difference"))  ·  \(found.same.formatted()) the same" + (parts.isEmpty ? n > 0 ? "  ·  nothing to do" : "" : "  ·  will " + parts.joined(separator: ", ")) + (bytes > 0 ? " (\(Format.size(bytes)))" : "")
        }
        empty.stringValue = n > 0 ? "" : problem ?? (running ? "" : "Both folders hold the same")
        if !running { empty.textColor = problem == nil ? Theme.dim : Theme.error }
        note = running ? "" : exact ? "Every file was read" : "Files of the same size and date count as the same"
        let steps = found.entries.lazy.filter { self.step($0) != nil }.count
        button.isEnabled = !running && !syncing && steps > 0
        button.title = syncing ? "Syncing…" : running ? "Comparing…" : steps > 0 ? "Sync \(Format.count(steps, "item"))" : "Nothing to sync"
        placeButton()
        list.needsDisplay = true
        redraw()
    }

    // MARK: Choosing

    private var current: CompareEntry? { found.entries.indices.contains(list.selected) ? found.entries[list.selected] : nil }
    private func step(_ e: CompareEntry) -> SyncStep.Kind? { if let c = chosen[e.path] { return c }; return mode.step(e) }
    private func rightwards(_ e: CompareEntry) -> SyncStep.Kind? { e.state == .unreadable ? nil : e.left == nil ? .trashRight : .toRight }
    private func leftwards(_ e: CompareEntry) -> SyncStep.Kind? { e.state == .unreadable ? nil : e.right == nil ? .trashLeft : .toLeft }
    private func choose(_ e: CompareEntry, _ k: SyncStep.Kind?) {
        if k == mode.step(e) { chosen[e.path] = nil } else { chosen[e.path] = .some(k) }
        changed()
    }
    /// ↩ and double-click: leaves the item alone, or picks what suits it best.
    private func toggle(_ e: CompareEntry) { choose(e, step(e) != nil ? nil : mode.step(e) ?? SyncMode.both.step(e) ?? rightwards(e)) }
    private func isArrow(_ p: NSPoint) -> Bool { abs(p.x - bounds.width / 2) < middle / 2 }
    /// The arrow in the middle goes round: right, left, nothing.
    private func turnArrow() {
        guard let e = current else { return }
        switch step(e) { case .toRight, .trashRight: choose(e, leftwards(e)); case .toLeft, .trashLeft: choose(e, nil); case nil: choose(e, rightwards(e)) }
    }
    private func shownSide(_ e: CompareEntry) -> String { Paths.join(e.left == nil || (e.right?.modified ?? 0) > (e.left?.modified ?? 0) ? right : left, e.path) }
    override var selectedPath: String? { current.map(shownSide) }

    override func press(_ key: String) -> Bool {
        if super.press(key) { return true }
        if list.move(key) { return true }
        if key == "⌘↩" { sync(); return true }
        guard let e = current else { return false }
        switch key {
        case "→": choose(e, rightwards(e)); list.select(list.selected + 1)
        case "←": choose(e, leftwards(e)); list.select(list.selected + 1)
        case "↩": toggle(e); list.select(list.selected + 1)
        case "Space": host?.perform(.preview)
        default: return false
        }
        return true
    }

    private func sync() {
        guard !running, !syncing else { NSSound.beep(); return }
        let steps = found.entries.compactMap { e in step(e).map { SyncStep(e.path, $0) } }
        guard !steps.isEmpty, let host else { host?.toast.show(found.entries.isEmpty ? "Both folders already hold the same" : "Nothing chosen"); return }
        // Told apart from the Trash on this Mac, as deleting can't be undone.
        let gone = steps.filter { $0.kind == .trashLeft || $0.kind == .trashRight }.count
        let far = (left: Servers.shared.mount(of: left) != nil, right: Servers.shared.mount(of: right) != nil)
        let onServer = found.entries.contains { e in
            guard let k = step(e) else { return false }
            let removes = k == .trashLeft || k == .trashRight || (e.left != nil && e.right != nil)
            return removes && (k == .toRight || k == .trashRight ? far.right : far.left)
        }
        let go = { [weak self] in
            guard let self else { return }
            self.syncing = true
            self.changed()
            host.sync(steps, self.left, self.right, deletesOnServers: onServer) { [weak self] in 
                guard let self else { return }
                self.syncing = false
                // What was left alone stays so, or syncing again would include it.
                self.chosen = self.chosen.filter { $0.value == nil }
                self.begin()
            }
        }
        let older = found.entries.filter { e in let k = step(e); return e.state == .leftNewer && k == .toLeft || e.state == .rightNewer && k == .toRight }.count
        guard gone > 0 || older > 0 || onServer else { go(); return }
        let what = [gone > 0 ? "\(gone.formatted()) to the Trash" : "", older > 0 ? "\(older.formatted()) newer replaced by older" : "", gone + older == 0 ? "Files on the server are replaced" : ""].filter { !$0.isEmpty }.joined(separator: ", ") + "."
        host.palette.show(PaletteConfig(label: "Sync these folders?", placeholder: "Choose, or type s to sync", hint: "↩ choose     esc cancel", empty: "Type s or n") { text in
            let q = text.trimmingCharacters(in: .whitespaces).lowercased()
            return [PaletteItem(title: "Not now", detail: "Nothing changes") {}, PaletteItem(title: "Sync", detail: onServer ? what + " A server without a Trash deletes for good" : what + " ⌘Z brings everything back", run: go)].filter { q.isEmpty || $0.title.lowercased().hasPrefix(q) }
        })
    }

    private func draw(_ i: Int, _ r: NSRect, _ on: Bool) {
        guard found.entries.indices.contains(i) else { return }
        let e = found.entries[i], k = step(e), half = (r.width - middle) / 2
        if on { fillRow(r, cursorColor) } else if i % 2 == 1 { fillRow(r, Theme.stripe) }
        let on = on && isActive
        for isLeft in [true, false] {
            let side = isLeft ? e.left : e.right, x: CGFloat = isLeft ? 0 : half + middle
            let isNewer = e.state == (isLeft ? .leftNewer : .rightNewer), isNew = e.state == (isLeft ? .onlyLeft : .onlyRight)
            let changes = isLeft ? k == .toLeft || k == .trashLeft : k == .toRight || k == .trashRight
            guard let side else { drawText("–", in: NSRect(x: x + 14, y: r.minY, width: 40, height: r.height), font: Theme.name, color: on ? NSColor.white.withAlphaComponent(0.6) : Theme.faint); continue }
            let info = e.state == .unreadable ? "Can’t be read" : side.isFolder ? "Folder" : Format.size(side.size) + "   " + Format.date(side.modified)
            let iw = min(half * 0.5, textWidth(info, Theme.small) + 6), room = half - iw - 34, dir = Paths.parentOfTarget(e.path), name = Paths.name(e.path)
            let prefix = dir.isEmpty ? "" : dir + "/", pw = min(max(0, room - min(textWidth(name, Theme.name) + 6, room)), textWidth(prefix, Theme.name))
            if pw > 12 { drawText(prefix, in: NSRect(x: x + 14, y: r.minY, width: pw + 2, height: r.height), font: Theme.name, color: on ? NSColor.white.withAlphaComponent(0.7) : Theme.faint, mode: .byTruncatingHead) }
            let color: NSColor = on ? .white : isNew ? Theme.done : Theme.text
            drawText(name, in: NSRect(x: x + 14 + (pw > 12 ? pw : 0), y: r.minY, width: room - (pw > 12 ? pw : 0), height: r.height), font: isNewer || isNew ? Theme.nameBold : Theme.name, color: changes && !on ? Theme.dim : color, mode: .byTruncatingMiddle)
            drawText(info, in: NSRect(x: x + half - iw - 12, y: r.minY, width: iw, height: r.height), font: isNewer ? Theme.smallBold : Theme.small, color: on ? .white : isNewer ? Theme.done : Theme.dim, align: .right)
        }
        let (sign, tint): (String, NSColor) = switch k { case .toRight: ("→", Theme.match); case .toLeft: ("←", Theme.match); case .trashLeft: ("✕ ·", Theme.error); case .trashRight: ("· ✕", Theme.error); case nil: (e.state == .unreadable ? "!" : "=", Theme.faint) }
        drawText(e.state == .different && k == nil ? "≠" : k == nil && e.state != .unreadable ? "·" : sign, in: NSRect(x: half, y: r.minY, width: middle, height: r.height), font: .systemFont(ofSize: 15, weight: .semibold), color: on ? .white : tint, align: .center)
    }
}

extension Paths {
    /// "A/B/c.pdf" → "A/B"; "" when it stays at the top.
    static func parentOfTarget(_ t: String) -> String { t.lastIndex(of: "/").map { String(t[..<$0]) } ?? "" }
}
