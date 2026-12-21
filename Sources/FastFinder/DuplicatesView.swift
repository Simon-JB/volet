import AppKit
import FastFinderCore

/// Files with the same contents in a folder and below. One of each always stays.
final class DuplicatesView: ToolView {
    private let folder: String
    private var search = DuplicateSearch(), timer: Timer?, running = false, startedAt = Date(), took = 0.0
    /// `found` keeps what went to the Trash too, so undoing brings it back.
    private var found: [DuplicateGroup] = [], groups: [DuplicateGroup] = [], ticked: Set<String> = []
    private enum Row { case group(Int), file(Int, Int) }
    private var rows: [Row] = []
    private let list = ToolList(frame: .zero), empty = PassiveLabel(labelWithString: "")
    /// Until the cursor is moved it stays at the top while more turns up.
    private var hasMoved = false
    /// Files came or went while the search was still running.
    private var changedMeanwhile = false

    init(_ host: Browser, folder: String) {
        self.folder = folder
        super.init(.duplicates, host)
        empty.alignment = .center; empty.textColor = Theme.dim; empty.font = Theme.name
        [list.scroll, empty].forEach { addSubview($0) }
        list.setAccessibilityLabel("Duplicates")
        list.onRow = { [weak self] in self?.draw($0, $1, $2) }
        list.onClick = { [weak self] i, p in if p.x < 44 { self?.toggle(i) } else { self?.hasMoved = true } }
        list.onDouble = { [weak self] i in self?.toggle(i) }
        list.onSelect = { [weak self] _ in self?.host?.toolCursorMoved(); self?.footer.needsDisplay = true }
        list.onMenu = { [weak self] i in
            guard let self, self.rows.indices.contains(i), case .file = self.rows[i] else { return nil }
            let m = NSMenu()
            m.autoenablesItems = false
            m.allowsContextMenuPlugIns = false
            for (t, k) in [("Tick or Untick", "↩"), ("Keep Only This One", "K"), ("Quick Look", "Space"), ("Show in Pane", "⌘↩")] { m.addItem(ClosureItem(t) { [weak self] in self?.press(k) }) }
            return m
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var place: String? { folder }
    override var title: String { "Duplicates in \(host?.displayName(folder) ?? "")" }
    override var hints: String { "↩ tick     K keep only this     Space preview     ⌘↩ show in pane     ⌘⌫ move ticked to Trash" }
    override var chips: [Chip] {
        [Chip(title: "Tick all but one of each", key: "A", isOn: false) { [weak self] in self?.tickAll() },
         Chip(title: "Untick all", key: "U") { [weak self] in self?.ticked = []; self?.changed() },
         Chip(title: "Look again", key: "R") { [weak self] in self?.begin() }]
    }
    override func layout() {
        super.layout()
        list.scroll.frame = body
        list.resize()
        empty.frame = NSRect(x: 20, y: body.minY + body.height * 0.4, width: bounds.width - 40, height: 40)
    }

    // MARK: Looking

    override func begin() {
        stop()
        found = []; groups = []; ticked = []; rows = []; list.count = 0; hasMoved = false; changedMeanwhile = false; startedAt = Date(); running = true
        let s = DuplicateSearch(), root = folder
        search = s
        bar.isOn = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let complete = s.run(root, home: Store.home)
            DispatchQueue.main.async {
                guard let self, self.search === s, complete else { return }
                self.running = false
                self.took = -self.startedAt.timeIntervalSinceNow
                self.bar.isOn = false
                self.timer?.invalidate()
                self.gather()
                if self.changedMeanwhile { self.changedMeanwhile = false; self.filesChanged() }
            }
        }
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.gather() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        gather()
    }
    override func stop() { search.cancel(); timer?.invalidate(); timer = nil; bar.isOn = false }

    private func gather() {
        let new = search.take()
        if !new.isEmpty {
            found += new
            order(groups + new)
        }
        changed()
    }
    /// The rows point into the groups, so both change together.
    private func order(_ new: [DuplicateGroup]) {
        let keep = hasMoved ? selectedPath : nil
        groups = new.sorted { $0.freed != $1.freed ? $0.freed > $1.freed : $0.size != $1.size ? $0.size > $1.size : $0.files[0].path < $1.files[0].path }
        rows = groups.enumerated().flatMap { g, group in [Row.group(g)] + group.files.indices.map { Row.file(g, $0) } }
        list.count = rows.count
        if let keep, let i = rows.firstIndex(where: { if case .file(let g, let f) = $0 { return groups[g].files[f].path == keep }; return false }) { list.select(i, scroll: false) }
        else { list.select(hasMoved ? list.selected : min(1, rows.count - 1), scroll: false) }
    }
    private func changed() {
        let s = search.now
        let could = groups.reduce(Int64(0)) { $0 + $1.freed }
        var text = groups.isEmpty ? "" : "\(Format.count(groups.count, "set")) of duplicates  ·  \(Format.size(could)) could be freed"
        if running {
            let percent = s.toRead > 0 ? "  ·  comparing \(Int(Double(s.read) / Double(s.toRead) * 100))%" : ""
            text += (text.isEmpty ? "" : "  ·  ") + "\(Format.count(s.looked, "file")) looked at" + (s.isListing ? "" : percent)
        }
        status = text
        let on = groups.reduce(Int64(0)) { $0 + $1.files.reduce(0) { $0 + (ticked.contains($1.path) ? $1.freed : 0) } }
        note = !ticked.isEmpty ? "\(ticked.count.formatted()) ticked, \(Format.size(on))"
            : (s.unreadable > 0 ? "\(Format.count(s.unreadable, "folder")) couldn’t be read  ·  " : "") + "Leaves out hidden files, app bundles and node_modules"
        empty.stringValue = !groups.isEmpty ? "" : running ? "Looking for files with the same contents…" : found.isEmpty ? "No duplicates among \(Format.count(s.looked, "file"))" : "No duplicates left"
        list.needsDisplay = true
        redraw()
    }
    /// What went to the Trash leaves the list.
    override func filesChanged() {
        guard !running else { changedMeanwhile = true; return }
        guard !found.isEmpty else { return }
        let all = found, s = search
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let left = all.compactMap { g in var g = g; g.files.removeAll { !Paths.exists($0.path) }; return g.files.count > 1 ? g : nil }
            DispatchQueue.main.async {
                guard let self, self.search === s else { return }
                self.ticked.formIntersection(left.flatMap { $0.files.map(\.path) })
                self.order(left); self.changed()
            }
        }
    }

    override func iconsChanged() { list.needsDisplay = true }

    // MARK: Choosing

    override var selectedPath: String? {
        guard rows.indices.contains(list.selected) else { return nil }
        switch rows[list.selected] { case .group(let g): return groups[g].files[0].path; case .file(let g, let f): return groups[g].files[f].path }
    }
    private func tickAll() {
        ticked = Set(groups.flatMap { $0.files.dropFirst().map(\.path) })
        changed()
    }
    private func toggle(_ i: Int) {
        guard rows.indices.contains(i) else { return }
        hasMoved = true
        switch rows[i] {
        case .group(let g):
            let rest = groups[g].files.dropFirst().map(\.path), all = groups[g].files.map(\.path)
            if all.contains(where: ticked.contains) { ticked.subtract(all) } else { ticked.formUnion(rest) }
        case .file(let g, let f):
            let p = groups[g].files[f].path
            if ticked.remove(p) == nil {
                guard groups[g].files.contains(where: { $0.path != p && !ticked.contains($0.path) }) else { host?.toast.show("One of them has to stay", seconds: 2); return }
                ticked.insert(p)
            }
        }
        changed()
    }
    override func press(_ key: String) -> Bool {
        if super.press(key) { return true }
        if list.move(key) { hasMoved = true; return true }
        guard rows.indices.contains(list.selected) else { return false }
        switch key {
        case "↩": toggle(list.selected); list.select(list.selected + 1)
        case "K":
            guard case .file(let g, let f) = rows[list.selected] else { return false }
            ticked.formUnion(groups[g].files.map(\.path)); ticked.remove(groups[g].files[f].path)
            changed()
        case "⌘↩": if let p = selectedPath { host?.showInPane(p) }
        case "Space": host?.perform(.preview)
        case "⌘⌫": trash()
        default: return false
        }
        return true
    }

    /// Checked again at the last moment: nothing goes unless an untouched copy stays.
    private func trash() {
        guard !ticked.isEmpty else { host?.toast.show("Tick the copies to remove first", hint: "↩ tick"); return }
        func intact(_ f: DuplicateFile, _ size: Int64) -> Bool {
            var st = stat()
            return lstat(f.path, &st) == 0 && Int64(st.st_size) == size && abs(Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9 - f.modified) < 0.001
        }
        var go: [String] = [], held = 0
        for g in groups {
            let on = g.files.filter { ticked.contains($0.path) }
            if on.isEmpty { continue }
            guard g.files.contains(where: { !ticked.contains($0.path) && intact($0, g.size) }) else { held += on.count; continue }
            let fine = on.filter { intact($0, g.size) }
            go += fine.map(\.path); held += on.count - fine.count
        }
        if held > 0 { host?.toast.show("\(Format.count(held, "file")) changed since, so \(held == 1 ? "it stays" : "they stay"). Look again to be sure", error: true, seconds: 5) }
        if !go.isEmpty { host?.trash(go) }
    }

    private func draw(_ i: Int, _ r: NSRect, _ on: Bool) {
        guard rows.indices.contains(i) else { return }
        if on { fillRow(r, cursorColor) }
        let plain = !on, on = on && isActive
        switch rows[i] {
        case .group(let g):
            let group = groups[g]
            if plain { fillRow(r, Theme.stripe) }
            let right = group.freed > 0 ? "\(Format.size(group.freed)) to free" : "already share their room"
            drawText("\(group.files.count) × \(Format.size(group.size))", in: NSRect(x: 14, y: r.minY, width: r.width - 220, height: r.height), font: Theme.nameBold, color: on ? .white : Theme.text)
            drawText(right, in: NSRect(x: r.width - 200, y: r.minY, width: 186, height: r.height), font: Theme.small, color: on ? .white : Theme.dim, align: .right)
        case .file(let g, let f):
            let file = groups[g].files[f], tick = ticked.contains(file.path)
            let box = NSRect(x: 18, y: r.midY - 7, width: 14, height: 14), path = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 3.5, yRadius: 3.5)
            if tick { Theme.error.setFill(); path.fill(); drawText("✓", in: box.insetBy(dx: -4, dy: -2), font: .systemFont(ofSize: 10, weight: .bold), color: .white, align: .center) }
            else { (on ? NSColor.white.withAlphaComponent(0.8) : Theme.faint).setStroke(); path.stroke() }
            let icon = Icons.shared.icon(file: file.path)
            (on ? Glyphs.onSelection(icon) : icon).drawFitted(in: NSRect(x: 42, y: r.midY - 9, width: 18, height: 18), alpha: tick ? 0.5 : 1)
            let name = Paths.name(file.path), nw = min(textWidth(name, Theme.name) + 6, (r.width - 230) * 0.6)
            drawText(name, in: NSRect(x: 68, y: r.minY, width: nw, height: r.height), font: Theme.name, color: on ? .white : tick ? Theme.dim : Theme.text, mode: .byTruncatingMiddle)
            let dir = Paths.parent(file.path), top = folder == "/" ? "" : folder
            let place = dir == top ? "" : dir.hasPrefix(top + "/") ? String(dir.dropFirst(top.count + 1)) : dir
            drawText(place, in: NSRect(x: 76 + nw, y: r.minY, width: r.width - nw - 76 - 150, height: r.height), font: Theme.small, color: on ? NSColor.white.withAlphaComponent(0.8) : Theme.faint, mode: .byTruncatingMiddle)
            drawText(Format.date(file.modified), in: NSRect(x: r.width - 140, y: r.minY, width: 126, height: r.height), font: Theme.small, color: on ? NSColor.white.withAlphaComponent(0.8) : Theme.dim, align: .right)
        }
    }
}
