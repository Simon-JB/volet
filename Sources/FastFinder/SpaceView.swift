import AppKit
import FastFinderCore

/// What takes up the room in a folder, as rectangles.
final class SpaceView: ToolView {
    private var folder: String, map = SpaceMap(), generation = 0, selected = -1, hovered = -1
    private var again: DispatchWorkItem?, tried: Set<String> = [], problem: String?, builtFor = NSSize.zero, wanted: String?
    private var canvas = SpaceCanvas()
    /// Keeps the zoom inside the map's own room.
    private let stage = DrawnView()
    /// The folder just left, to grow out of or shrink back into.
    private var leaving: String?
    private static let queue = DispatchQueue(label: "space map", qos: .userInitiated)

    init(_ host: Browser, folder: String) {
        self.folder = folder
        super.init(.spaceMap, host)
        stage.wantsLayer = true
        stage.clipsToBounds = true
        addSubview(stage)
        prepareCanvas()
    }
    private func prepareCanvas() {
        canvas.wantsLayer = true
        stage.addSubview(canvas)
        canvas.onDraw = { [weak self] _ in self?.paint() }
        canvas.onClick = { [weak self] p in if let self { self.window?.makeFirstResponder(self); self.select(self.tile(at: p)) } }
        canvas.onDoubleClick = { [weak self] p in self?.select(self?.tile(at: p) ?? -1); self?.press("↩") }
        canvas.onHover = { [weak self] p in
            guard let self else { return }
            let i = p.map(self.tile(at:)) ?? -1
            if i != self.hovered { self.hovered = i; self.say() }
        }
        canvas.onMenu = { [weak self] p in
            guard let self else { return nil }
            self.select(self.tile(at: p))
            guard self.selectedPath != nil else { return nil }
            let m = NSMenu()
            m.autoenablesItems = false
            m.allowsContextMenuPlugIns = false
            for (t, k) in [("Look Inside", "↩"), ("Show in Pane", "⌘↩"), ("Quick Look", "Space"), ("Move to Trash", "⌘⌫")] { m.addItem(ClosureItem(t) { [weak self] in self?.press(k) }) }
            return m
        }
        canvas.setAccessibilityElement(true)
        canvas.setAccessibilityLabel("Map of disk space")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var place: String? { folder }
    override var title: String { host?.displayName(folder) ?? folder }
    override var hints: String { "← ↑ → ↓ move     ↩ look inside     ⌫ up     ⌘↩ show in pane     Space preview     ⌘⌫ Trash" }
    /// The way up to here.
    override var chips: [Chip] {
        var up: [String] = [], p = folder
        while up.count < 6 { up.append(p); if p == "/" || p == Store.home { break }; p = Paths.parent(p) }
        return up.reversed().map { p in Chip(title: host?.displayName(p) ?? p, key: "", isOn: p == folder) { [weak self] in self?.go(p) } }
    }
    override func layout() {
        super.layout()
        stage.frame = body.insetBy(dx: 10, dy: 10)
        canvas.frame = stage.bounds
        if canvas.bounds.size != builtFor { rebuild(after: builtFor == .zero ? 0 : 0.08) }
    }
    override func begin() { rebuild() }
    override func stop() { generation += 1; again?.cancel() }
    override func filesChanged() { rebuild(after: 0.1) }
    override func sizesChanged() { rebuild(after: 0.25) }

    private func go(_ p: String, select name: String? = nil) {
        guard p != folder else { return }
        leaving = folder; folder = p; wanted = name; selected = -1; hovered = -1
        rebuild()
        redraw()
    }

    // MARK: Drawing it

    private func rebuild(after wait: TimeInterval = 0) {
        again?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.build() }
        again = work
        if wait == 0 { work.perform() } else { DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work) }
    }
    private func build() {
        let area = canvas.bounds
        guard area.width > 20, area.height > 20 else { return }
        builtFor = area.size
        generation += 1
        let g = generation, dir = folder
        Self.queue.async { [weak self] in
            let result = Result { try SpaceMap.make(dir, in: area, sizes: { FolderSizes.shared.index.sizes(in: $0) }, stop: { self?.generation != g }) }
            DispatchQueue.main.async {
                guard let self, self.generation == g else { return }
                let keep = self.wanted.map { Paths.join(dir, $0) } ?? self.selectedPath
                self.wanted = nil
                let old = self.map, from = self.leaving
                self.leaving = nil
                switch result {
                case .success(let m): self.map = m; self.problem = m.total == 0 && m.unknown.isEmpty ? "Nothing here takes up any room" : nil
                case .failure(let e): self.map = SpaceMap(); self.problem = e.localizedDescription
                }
                self.hovered = -1
                self.selected = self.map.tiles.firstIndex { $0.path == keep && !$0.name.isEmpty } ?? (self.map.tiles.isEmpty ? -1 : 0)
                let missing = self.map.unknown.filter { !FolderSizes.shared.measuring.contains(Paths.join(dir, $0)) }
                if !missing.isEmpty, self.tried.insert(dir).inserted, !FolderSizes.shared.filling.contains(dir), Servers.shared.mount(of: dir) == nil { FolderSizes.shared.fill(dir, missing) }
                self.bar.isOn = FolderSizes.shared.filling.contains(dir)
                if let from { self.zoom(from, old) }
                self.say()
                self.redraw()
            }
        }
    }
    /// The new map is complete at once, on a canvas of its own. It grows out of the folder that was
    /// opened, or the old one shrinks back into its place.
    private func zoom(_ from: String, _ old: SpaceMap) {
        let into = old.tiles.first { $0.path == folder && !$0.name.isEmpty }?.rect, out = map.tiles.first { $0.path == from && !$0.name.isEmpty }?.rect
        guard Motion.isOn, window?.isVisible == true, let tile = into ?? out, tile.width > 2, tile.height > 2 else { return }
        // A zoom still under way is cut short.
        for v in stage.subviews where v !== canvas { v.removeFromSuperview() }
        canvas.layer?.removeAllAnimations()
        let before = canvas, full = canvas.bounds
        before.onDraw = nil; before.onHover = nil; before.onClick = nil
        canvas = SpaceCanvas(frame: before.frame)
        prepareCanvas()
        canvas.layoutSubtreeIfNeeded()
        // Where a view of the whole goes when it is squeezed into the tile, and the other way round.
        let small = CATransform3DScale(CATransform3DMakeTranslation(tile.minX, tile.minY, 0), tile.width / full.width, tile.height / full.height, 1), large = CATransform3DInvert(small)
        guard let a = before.layer, let b = canvas.layer else { before.removeFromSuperview(); return }
        let seconds = 0.15 * Motion.slower
        Motion.add("transform", from: CATransform3DIdentity, to: into != nil ? large : small, on: a, seconds: seconds, stays: true)
        Motion.add("opacity", from: 1, to: 0, on: a, seconds: seconds, stays: true)
        Motion.add("transform", from: into != nil ? small : large, to: CATransform3DIdentity, on: b, seconds: seconds)
        Motion.add("opacity", from: 0, to: 1, on: b, seconds: seconds)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { before.removeFromSuperview() }
    }
    private func say() {
        let filling = FolderSizes.shared.filling.contains(folder), n = map.unknown.count
        var text = "\(Format.size(map.total))  ·  \(Format.count(map.count + n, "item"))"
        if n > 0 {
            let names = map.unknown.prefix(3).joined(separator: ", ") + (n > 3 ? " and \(n - 3) more" : "")
            text += filling ? "  ·  still adding up \(names)" : "  ·  without \(names)" + (Servers.shared.mount(of: folder) != nil ? ": \(Action.allSizes.shortcut) in the pane works out sizes on servers" : ", which macOS keeps private")
        }
        status = problem ?? text
        let i = hovered >= 0 ? hovered : selected
        if map.tiles.indices.contains(i) {
            let t = map.tiles[i], share = map.total > 0 ? Double(t.size) / Double(map.total) * 100 : 0
            let place = t.path.hasPrefix(folder) ? String(t.path.dropFirst(folder == "/" ? 1 : folder.count + 1)) : t.path
            let what = t.name.isEmpty ? "\(t.count.formatted()) smaller items" : place
            let percent = share < 0.1 ? "under 0.1%" : String(format: share < 10 ? "%.1f%%" : "%.0f%%", share)
            note = "\(what)  ·  \(Format.size(t.size))  ·  \(percent)"
        } else { note = "" }
        canvas.setAccessibilityValue(note)
        canvas.needsDisplay = true
    }

    override func drawHeader(_ b: NSRect) {
        super.drawHeader(b)
        var x = b.width - 14
        for k in FileKind.allCases.reversed() {
            let w = textWidth(k.rawValue, Theme.small)
            x -= w
            if x < max(b.width * 0.42, chipsEnd + 30) { break }
            drawText(k.rawValue, in: NSRect(x: x, y: 41, width: w + 2, height: 24), font: Theme.small, color: Theme.dim)
            x -= 13
            k.color.withAlphaComponent(0.75).setFill(); NSBezierPath(roundedRect: NSRect(x: x, y: 48.5, width: 9, height: 9), xRadius: 2.5, yRadius: 2.5).fill()
            x -= 12
        }
    }
    private func paint() {
        Theme.background.setFill(); canvas.bounds.fill()
        if let problem, map.tiles.isEmpty { drawText(problem, in: canvas.bounds, font: Theme.name, color: Theme.dim, align: .center); return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        for t in map.tiles {
            let r = t.rect.insetBy(dx: min(1, t.rect.width * 0.1), dy: min(1, t.rect.height * 0.1)), corner = min(5, min(r.width, r.height) / 4)
            let shape = NSBezierPath(roundedRect: r, xRadius: corner, yRadius: corner)
            if t.isFolder, FileKind.of(t.name) == .other {
                (dark ? NSColor.white : .black).withAlphaComponent(t.isOpen ? 0.055 : 0.11).setFill(); shape.fill()
                Theme.border.setStroke(); shape.lineWidth = 1; if r.width > 12, r.height > 12 { shape.stroke() }
            } else { (t.name.isEmpty ? Theme.faint.withAlphaComponent(0.18) : FileKind.of(t.name).color.withAlphaComponent(dark ? 0.55 : 0.42)).setFill(); shape.fill() }
            guard r.width > 44, r.height > 16 else { continue }
            let name = t.name.isEmpty ? "\(t.count.formatted()) smaller" : t.name, size = Format.size(t.size), sw = textWidth(size, Theme.small)
            if t.isOpen {
                let roomy = r.width > sw + 70
                drawText(name, in: NSRect(x: r.minX + 6, y: r.minY, width: r.width - 12 - (roomy ? sw + 8 : 0), height: SpaceMap.titleHeight - 1), font: Theme.smallBold, color: Theme.text, mode: .byTruncatingMiddle)
                if roomy { drawText(size, in: NSRect(x: r.maxX - sw - 8, y: r.minY, width: sw + 4, height: SpaceMap.titleHeight - 1), font: Theme.small, color: Theme.dim) }
            } else {
                let two = r.height > 38
                drawText(name, in: NSRect(x: r.minX + 6, y: two ? r.midY - 16 : r.minY, width: r.width - 12, height: two ? 16 : r.height), font: Theme.small, color: Theme.text, align: .center, mode: .byTruncatingMiddle)
                if two { drawText(size, in: NSRect(x: r.minX + 4, y: r.midY, width: r.width - 8, height: 16), font: Theme.small, color: Theme.dim, align: .center) }
            }
        }
        for (i, width) in [(hovered, 1.5), (selected, 3.0)] where map.tiles.indices.contains(i) {
            let shape = NSBezierPath(roundedRect: map.tiles[i].rect.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5)
            (isActive ? Theme.cursor : Theme.dim).setStroke(); shape.lineWidth = width; shape.stroke()
        }
    }

    // MARK: Moving about

    private func tile(at p: NSPoint) -> Int { map.tiles.lastIndex { $0.rect.contains(p) } ?? -1 }
    private func select(_ i: Int) { selected = i; say(); host?.toolCursorMoved() }
    override var selectedPath: String? { map.tiles.indices.contains(selected) && !map.tiles[selected].name.isEmpty ? map.tiles[selected].path : nil }

    private func move(_ dx: CGFloat, _ dy: CGFloat) {
        guard map.tiles.indices.contains(selected) else { select(map.tiles.isEmpty ? -1 : 0); return }
        let from = map.tiles[selected].rect
        var best = -1, least = CGFloat.infinity
        // Into the nearest tile that starts beyond this one's edge, preferring those level with it.
        for (i, t) in map.tiles.enumerated() where i != selected && !t.isOpen {
            let r = t.rect
            let ahead: CGFloat, aside: CGFloat
            if dx != 0 {
                ahead = dx > 0 ? r.minX - from.maxX : from.minX - r.maxX
                aside = max(0, r.minY - from.midY, from.midY - r.maxY)
            } else {
                ahead = dy > 0 ? r.minY - from.maxY : from.minY - r.maxY
                aside = max(0, r.minX - from.midX, from.midX - r.maxX)
            }
            guard ahead > -2 else { continue }
            let score = ahead + aside * 3
            if score < least { least = score; best = i }
        }
        if best >= 0 { select(best) } else if map.tiles[selected].isOpen, let i = map.tiles.indices.first(where: { $0 > selected && !map.tiles[$0].isOpen }) { select(i) } else { NSSound.beep() }
    }
    override func press(_ key: String) -> Bool {
        if super.press(key) { return true }
        switch key {
        case "←": move(-1, 0)
        case "→": move(1, 0)
        case "↑": move(0, -1)
        case "↓": move(0, 1)
        case "⌫", "⌘↑": if folder == "/" { NSSound.beep() } else { let p = folder; go(Paths.parent(p), select: Paths.name(p)) }
        case "↩":
            // One level at a time, towards what is selected.
            guard let p = selectedPath, let first = p.dropFirst(folder == "/" ? 1 : folder.count + 1).split(separator: "/").first.map(String.init) else { return false }
            let next = Paths.join(folder, first)
            if Paths.isDirectory(next), !PackageTypes.isPackage(name: first) { go(next, select: p.count > next.count ? p.dropFirst(next.count + 1).split(separator: "/").first.map(String.init) : nil) } else { host?.showInPane(p) }
        case "⌘↩": if let p = selectedPath { host?.showInPane(p) }
        case "Space": host?.perform(.preview)
        case "⌘⌫":
            guard let p = selectedPath else { return false }
            if Trash.root(of: p) != nil { host?.toast.show("Already in the Trash") } else { host?.trash([p]) }
        default: return false
        }
        return true
    }
}

/// Also says where the mouse is.
final class SpaceCanvas: DrawnView {
    var onHover: ((NSPoint?) -> Void)?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) { onHover?(convert(e.locationInWindow, from: nil)) }
    override func mouseExited(with e: NSEvent) { onHover?(nil) }
}
