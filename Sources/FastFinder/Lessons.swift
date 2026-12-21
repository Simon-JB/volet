import AppKit

/// A page shown before the hands-on part: a small Volet that plays by itself, with the keys being pressed below it.
struct Lesson {
    struct Way {
        let title: String, keys: [String], or: [String]
        var mouse: GuideView.Mouse?, how = ""
    }
    /// A pane of the small Volet. `tabs` holds the path of each, from the outside in.
    struct Pane { let id: Int; var tabs: [[String]], tab = 0, cursor = 0
        var path: [String] { get { tabs[tab] } set { tabs[tab] = newValue } }
    }
    struct State { var panes: [Pane], active = 0, items: [String: [String]] = Lesson.disk }
    struct Flight { let name: String, from: Int, to: Int }
    /// One key press, lighting up the way it belongs to.
    struct Beat { let way: Int; var flight: Flight?; let after: State }

    let title: String, text: String, ways: [Way], start: State, beats: [Beat]

    static let disk = [
        "Home": ["Documents", "Pictures", "Projects", "Notes.txt"], "Documents": ["Invoices", "Letters", "Budget.csv", "Lease.pdf"],
        "Pictures": ["Holidays", "Beach.jpg", "Forest.jpg", "Sunset.jpg"], "Projects": ["Garden", "Website", "Ideas.txt"],
        "Website": ["Images", "Pages", "Plan.pdf"], "Images": ["Banner.png", "Logo.svg", "Team.jpg"], "Album": ["Family.jpg"], "Backup": ["Archive.zip"],
    ]
    private static func isFolder(_ n: String) -> Bool { !n.contains(".") }

    /// Writes a page as a list of things done to its first state.
    private final class Script {
        var state: State, beats: [Beat] = []
        init(_ s: State) { state = s }
        func then(_ way: Int, _ flight: Flight? = nil, _ change: (inout State) -> Void) { change(&state); beats.append(Beat(way: way, flight: flight, after: state)) }
        private func current(_ s: State) -> String { s.items[s.panes[s.active].path.last!]![s.panes[s.active].cursor] }
        func down(_ way: Int, _ by: Int = 1) { then(way) { $0.panes[$0.active].cursor += by } }
        func enter(_ way: Int, cursor: Int = 0) { let n = current(state); then(way) { $0.panes[$0.active].path.append(n); $0.panes[$0.active].cursor = cursor } }
        func up(_ way: Int) {
            then(way) { s in
                let left = s.panes[s.active].path.removeLast()
                s.panes[s.active].cursor = s.items[s.panes[s.active].path.last!]!.firstIndex(of: left)!
            }
        }
        func focus(_ way: Int, _ i: Int) { then(way) { $0.active = i } }
        /// In the pane on the right, which is made when there is none.
        func next(_ way: Int, cursor: Int = 0) {
            let path = state.panes[state.active].path + [current(state)]
            then(way) { s in
                s.active += 1
                if s.active == s.panes.count { s.panes.append(Pane(id: s.active, tabs: [path], cursor: cursor)) } else { s.panes[s.active].path = path; s.panes[s.active].cursor = cursor }
            }
        }
        func send(_ way: Int, moves: Bool) {
            let n = current(state), from = state.active, to = 1 - from
            then(way, Flight(name: n, from: from, to: to)) { s in
                s.items[s.panes[to].path.last!]!.append(n)
                guard moves else { return }
                let dir = s.panes[from].path.last!
                s.items[dir]!.removeAll { $0 == n }
                s.panes[from].cursor = min(s.panes[from].cursor, s.items[dir]!.count - 1)
            }
        }
    }
    private static func make(_ title: String, _ text: String, _ ways: [Way], _ start: State, _ play: (Script) -> Void) -> Lesson {
        let s = Script(start)
        play(s)
        return Lesson(title: title, text: text, ways: ways, start: start, beats: s.beats)
    }
    private static func keys(_ a: Action) -> [String] { a.shortcut.map(String.init) }

    static let all: [Lesson] = [
        make("Two panes, side by side", "Each pane shows a folder of its own. The blue line on top marks the one that listens to your keys. Keep the other in view to compare, to copy to, or to go further in.",
             [Way(title: "Switch pane", keys: ["⇥"], or: [], mouse: .click, how: "Click in the other one"),
              Way(title: "Choose an item", keys: ["↓"], or: ["↑"], mouse: .click, how: "Click it")],
             State(panes: [Pane(id: 0, tabs: [["Home"]]), Pane(id: 1, tabs: [["Pictures"]])])) { s in
                 s.down(1); s.down(1); s.focus(0, 1); s.down(1); s.down(1); s.focus(0, 0)
             },
        make("Open a folder right here", "The pane goes into the folder, and the other one stays where it is. One folder at a time, with a key to go in and a key to come back up.",
             [Way(title: "Open in this pane", keys: ["↩"], or: ["→"], mouse: .double, how: "Double-click it"),
              Way(title: "Go back up one level", keys: ["⌫"], or: ["←"], mouse: .click, how: "Click a folder in the path")],
             State(panes: [Pane(id: 0, tabs: [["Home"]], cursor: 2), Pane(id: 1, tabs: [["Pictures"]])])) { s in
                 s.enter(0, cursor: 1); s.enter(0); s.up(1); s.up(1)
             },
        make("Or open it in the next pane", "You still see where you came from. Press \(Action.openNextPane.shortcut) again to dive deeper: Volet adds a pane each time one is needed.",
             [Way(title: "Open in the next pane", keys: keys(.openNextPane), or: [], mouse: .double, how: "Hold ⌘ and double-click it"),
              Way(title: "Go back up one level", keys: ["⌫"], or: ["←"], mouse: .click, how: "Click a folder in the path"),
              Way(title: "Return to the previous pane", keys: keys(.previousPane), or: [], mouse: .click, how: "Click in it"),
              Way(title: "Close a pane", keys: keys(.closePane), or: [], mouse: .click, how: "Click its ×")],
             State(panes: [Pane(id: 0, tabs: [["Home"]], cursor: 2), Pane(id: 1, tabs: [["Pictures"]])])) { s in
                 s.next(0, cursor: 1); s.next(0); s.next(0); s.up(1)
                 s.then(3) { $0.panes.removeLast(); $0.active = 2 }
                 s.focus(2, 1)
             },
        make("Copy and move across", "Put where it is on one side and where it goes on the other. Files then cross in two key presses. A plain drag moves on the same disk, and copies to another disk or a server.",
             [Way(title: "Copy to the other pane", keys: keys(.copyTo) + ["↩"], or: [], mouse: .drag, how: "Hold ⌥ and drag it across"),
              Way(title: "Move to the other pane", keys: keys(.moveTo) + ["↩"], or: [], mouse: .drag, how: "Drag it across"),
              Way(title: "Undo either", keys: ["⌘", "Z"], or: [], mouse: .click, how: "Click “undo” in the message")],
             State(panes: [Pane(id: 0, tabs: [["Home", "Pictures"]], cursor: 2), Pane(id: 1, tabs: [["Home", "Album"]])])) { s in
                 s.send(0, moves: false)
                 s.then(-1) { $0.panes[0].cursor = 3 }
                 s.send(1, moves: true)
                 let before = s.beats[1].after
                 s.then(2, Flight(name: "Sunset.jpg", from: 1, to: 0)) { $0 = before }
             },
        make("Tabs, for folders you come back to", "Every pane has tabs of its own, so each side can keep several folders at hand.",
             [Way(title: "Open the folder in a new tab", keys: keys(.openInTab), or: [], mouse: .right, how: "Right-click, Open in New Tab"),
              Way(title: "New tab on this folder", keys: keys(.newTab), or: [], mouse: .click, how: "Click +"),
              Way(title: "Next tab", keys: keys(.nextTab), or: [], mouse: .click, how: "Click it"),
              Way(title: "Close the tab", keys: keys(.closeTab), or: [], mouse: .click, how: "Click its ×")],
             State(panes: [Pane(id: 0, tabs: [["Home"]], cursor: 2), Pane(id: 1, tabs: [["Pictures"]])])) { s in
                 s.then(0) { $0.panes[0].tabs.append(["Home", "Projects"]); $0.panes[0].tab = 1; $0.panes[0].cursor = 0 }
                 s.then(2) { $0.panes[0].tab = 0; $0.panes[0].cursor = 2 }
                 s.then(2) { $0.panes[0].tab = 1; $0.panes[0].cursor = 0 }
                 s.then(1) { $0.panes[0].tabs.append(["Home", "Projects"]); $0.panes[0].tab = 2 }
                 s.then(3) { $0.panes[0].tabs.removeLast(); $0.panes[0].tab = 1 }
                 s.then(3) { $0.panes[0].tabs.removeLast(); $0.panes[0].tab = 0; $0.panes[0].cursor = 2 }
             },
    ]
    var spoken: String { "\(title). \(text) " + ways.map { "\($0.title): \($0.keys.joined(separator: " "))\($0.or.isEmpty ? "" : " or " + $0.or.joined(separator: " ")), or \($0.how)" }.joined(separator: ". ") }
}

/// Plays a lesson, over and over.
final class LessonView: DrawnView {
    static let bar: CGFloat = 48, row: CGFloat = 34
    private(set) var index = 0
    private var lesson: Lesson { Lesson.all[index] }
    private var link: CADisplayLink?, began: CFTimeInterval = 0
    private let folder = NSWorkspace.shared.icon(for: .folder)
    private static let lead = 0.9, beat = 1.9, rest = 1.0, fade = 0.35

    static func height(_ i: Int) -> CGFloat { 96 + 200 + 14 + CGFloat(Lesson.all[i].ways.count) * row + 8 + bar }

    func play(_ i: Int) {
        index = i
        began = CACurrentMediaTime()
        needsDisplay = true
        guard link == nil else { return }
        link = displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }
    func stop() { link?.invalidate(); link = nil }
    @objc private func tick() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let b = bounds, l = lesson
        drawText(l.title, in: NSRect(x: 24, y: 16, width: b.width - 150, height: 28), font: .systemFont(ofSize: 19, weight: .bold), color: Theme.text)
        for i in Lesson.all.indices {
            (i == index ? Theme.cursor : i < index ? Theme.done : Theme.border).setFill()
            NSBezierPath(ovalIn: NSRect(x: b.width - 31 - CGFloat(Lesson.all.count - 1 - i) * 14, y: 27, width: 7, height: 7)).fill()
        }
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 2
        NSAttributedString(string: l.text, attributes: [.font: Theme.name, .foregroundColor: Theme.dim, .paragraphStyle: p])
            .draw(with: NSRect(x: 24, y: 48, width: b.width - 48, height: 40), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

        // Where in the loop: a moment to look, the key presses, a pause, and back to the start.
        let n = l.beats.count, whole = Self.lead + Double(n) * Self.beat + Self.rest
        let t = ((CACurrentMediaTime() - began) / Motion.slower).truncatingRemainder(dividingBy: whole)
        let i = Int(((t - Self.lead) / Self.beat).rounded(.down)), local = t - Self.lead - Double(i) * Self.beat
        let playing = t >= Self.lead && i < n
        let waysTop = b.height - Self.bar - 8 - CGFloat(l.ways.count) * Self.row
        let stage = NSRect(x: 24, y: 96, width: b.width - 48, height: max(60, waysTop - 14 - 96))
        let from = playing ? (i == 0 ? l.start : l.beats[i - 1].after) : t < Self.lead ? l.start : l.beats[n - 1].after
        let to = playing ? l.beats[i].after : from
        let flight = playing ? l.beats[i].flight : nil
        // The key goes down first, then the panes follow.
        var k = playing ? min(1, max(0, (local - 0.3) / (flight == nil ? 0.4 : 0.75))) : 1
        if Motion.isOn { k = k < 0.5 ? 4 * k * k * k : 1 - pow(-2 * k + 2, 3) / 2 } else { k = k > 0 ? 1 : 0 }

        NSGraphicsContext.saveGraphicsState()
        let frame = NSBezierPath(roundedRect: stage, xRadius: 9, yRadius: 9)
        frame.addClip()
        Theme.background.setFill(); stage.fill()
        paint(from, to, CGFloat(k), flight, stage)
        if Motion.isOn {
            // Hides the jump back to the start.
            let veil = max(0, 1 - t / Self.fade, 1 - (whole - t) / Self.fade)
            if veil > 0 { Theme.background.withAlphaComponent(veil).setFill(); stage.fill(using: .sourceOver) }
        }
        NSGraphicsContext.restoreGraphicsState()
        Theme.border.setStroke(); frame.stroke()

        let c = min(1, b.width / 680), keysAt = 24 + 212 * c, mouseAt = keysAt + 164 * c
        for (j, w) in l.ways.enumerated() {
            let r = NSRect(x: 19, y: waysTop + CGFloat(j) * Self.row, width: b.width - 38, height: Self.row - 2)
            let lit = playing && l.beats[i].way == j, press: CGFloat = lit && local < 0.55 ? 1 : 0
            if lit { fillRow(r, Theme.cursor.withAlphaComponent(0.13)) }
            drawText(w.title, in: NSRect(x: 34, y: r.minY, width: keysAt - 40, height: r.height), font: Theme.nameBold, color: Theme.text)
            var x = keysAt
            for key in w.keys { x = GuideView.drawKey(key, x, r.midY, press: press) + 4 }
            if !w.or.isEmpty {
                drawText("or", in: NSRect(x: x + 2, y: r.minY, width: 18, height: r.height), font: Theme.small, color: Theme.faint)
                x += 22
                for key in w.or { x = GuideView.drawKey(key, x, r.midY) + 4 }
            }
            var textAt = mouseAt
            if let m = w.mouse { GuideView.drawMouse(m, in: NSRect(x: mouseAt, y: r.midY - 14, width: 32, height: 28)); textAt += 44 }
            drawText(w.how, in: NSRect(x: textAt, y: r.minY, width: b.width - textAt - 26, height: r.height), font: Theme.name, color: Theme.dim)
        }
        Theme.border.setFill(); NSRect(x: 0, y: b.height - Self.bar, width: b.width, height: 1).fill()
    }

    // MARK: The small Volet

    private static let head: CGFloat = 26, tabs: CGFloat = 24, line: CGFloat = 24
    private func mix(_ a: CGFloat, _ b: CGFloat, _ k: CGFloat) -> CGFloat { a + (b - a) * k }
    private func place(_ i: Int, of n: Int, in r: NSRect) -> NSRect { NSRect(x: r.minX + r.width * CGFloat(i) / CGFloat(n), y: r.minY, width: r.width / CGFloat(n), height: r.height) }

    /// Anywhere between two states: `k` goes from 0 to 1.
    private func paint(_ a: Lesson.State, _ b: Lesson.State, _ k: CGFloat, _ flight: Lesson.Flight?, _ r: NSRect) {
        let hasTabs = { (s: Lesson.State) -> CGFloat in s.panes.contains { $0.tabs.count > 1 } ? 1 : 0 }
        let tabsHeight = Self.tabs * mix(hasTabs(a), hasTabs(b), k)
        var frames: [Int: NSRect] = [:]
        for id in Set(a.panes.map(\.id) + b.panes.map(\.id)).sorted() {
            let i = a.panes.firstIndex { $0.id == id }, j = b.panes.firstIndex { $0.id == id }
            // A pane comes in from the right, and leaves the same way.
            func side(_ s: Lesson.State, _ at: Int?) -> NSRect { at.map { place($0, of: s.panes.count, in: r) } ?? NSRect(x: r.maxX, y: r.minY, width: r.width / CGFloat(max(a.panes.count, b.panes.count)), height: r.height) }
            let f = side(a, i), g = side(b, j)
            let now = NSRect(x: mix(f.minX, g.minX, k), y: r.minY, width: mix(f.width, g.width, k), height: r.height)
            frames[id] = now
            NSGraphicsContext.saveGraphicsState()
            now.clip()
            pane(i.map { a.panes[$0] } ?? b.panes[j!], j.map { b.panes[$0] } ?? a.panes[i!], a, b, k, now, tabsHeight,
                 lit: mix(i == a.active ? 1 : 0, j == b.active ? 1 : 0, k), landing: flight?.to == id ? flight?.name : nil)
            NSGraphicsContext.restoreGraphicsState()
            if now.minX > r.minX { Theme.border.setFill(); NSRect(x: now.minX, y: r.minY, width: 1, height: r.height).fill() }
        }
        // The blue line slides over to the pane that gets the keyboard.
        if let f = frames[a.panes[a.active].id], let g = frames[b.panes[b.active].id] {
            Theme.cursor.setFill(); NSRect(x: mix(f.minX, g.minX, k), y: r.minY, width: mix(f.width, g.width, k), height: 3).fill()
        }
        if let flight, k > 0, k < 1, let f = frames[flight.from], let g = frames[flight.to],
           let source = a.panes.first(where: { $0.id == flight.from }), let target = b.panes.first(where: { $0.id == flight.to }) {
            let top = r.minY + Self.head + tabsHeight + 4
            let y0 = top + CGFloat(a.items[source.path.last!]!.firstIndex(of: flight.name) ?? 0) * Self.line, y1 = top + CGFloat(b.items[target.path.last!]!.firstIndex(of: flight.name) ?? 0) * Self.line
            let w = min(170, f.width - 24), chip = NSRect(x: mix(f.minX + 10, g.minX + 10, k), y: mix(y0, y1, k) - sin(k * .pi) * 22, width: w, height: Self.line)
            Theme.panel.setFill(); let s = NSBezierPath(roundedRect: chip, xRadius: 6, yRadius: 6); s.fill()
            Theme.cursor.setStroke(); s.lineWidth = 1.5; s.stroke()
            item(flight.name, chip.insetBy(dx: -2, dy: 0), color: Theme.text, alpha: 1)
        }
    }

    private func pane(_ a: Lesson.Pane, _ b: Lesson.Pane, _ before: Lesson.State, _ after: Lesson.State, _ k: CGFloat, _ r: NSRect, _ tabsHeight: CGFloat, lit: CGFloat, landing: String?) {
        let now = k < 0.5 ? a : b
        // The folder first, then where it is, as in the real one.
        let name = now.path.last!, w = textWidth(name, Theme.nameBold)
        drawText(name, in: NSRect(x: r.minX + 12, y: r.minY + 3, width: r.width - 20, height: Self.head - 2), font: Theme.nameBold, color: Theme.dim.blended(withFraction: lit, of: Theme.text) ?? Theme.text)
        let above = Array(now.path.dropLast()), room = r.width - w - 28, whole = above.joined(separator: " › ")
        // All of it, or else the nearest folder, or nothing.
        if let s = [whole, above.last.map { "… › " + $0 } ?? ""].first(where: { textWidth($0, Theme.small) < room }) { drawText(s, in: NSRect(x: r.minX + w + 22, y: r.minY + 3, width: room, height: Self.head - 2), font: Theme.small, color: Theme.faint) }

        if tabsHeight > 1 {
            let bar = NSRect(x: r.minX, y: r.minY + Self.head, width: r.width, height: tabsHeight)
            NSGraphicsContext.saveGraphicsState()
            bar.clip()
            Theme.chrome.setFill(); bar.fill()
            func at(_ i: Int, _ p: Lesson.Pane) -> NSRect { let w = min(110, (r.width - 8) / CGFloat(p.tabs.count)); return NSRect(x: r.minX + 4 + CGFloat(i) * w, y: bar.minY + 3, width: w - 3, height: Self.tabs - 5) }
            let f = at(a.tab, a), g = at(b.tab, b)
            Theme.background.setFill(); NSBezierPath(roundedRect: NSRect(x: mix(f.minX, g.minX, k), y: g.minY, width: mix(f.width, g.width, k), height: g.height), xRadius: 5, yRadius: 5).fill()
            for i in 0..<max(a.tabs.count, b.tabs.count) {
                let inA = i < a.tabs.count, inB = i < b.tabs.count
                let f = at(i, a), g = at(i, b), alpha = mix(inA ? 1 : 0, inB ? 1 : 0, k)
                let box = NSRect(x: mix(f.minX, g.minX, k), y: g.minY, width: mix(f.width, g.width, k), height: g.height)
                drawText((inB ? b : a).tabs[i].last!, in: box.insetBy(dx: 8, dy: 0), font: Theme.small, color: (i == now.tab ? Theme.text : Theme.dim).withAlphaComponent(alpha), align: .center)
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        let list = NSRect(x: r.minX, y: r.minY + Self.head + tabsHeight, width: r.width, height: r.height - Self.head - tabsHeight)
        NSGraphicsContext.saveGraphicsState()
        list.clip()
        if a.path == b.path, a.tab == b.tab {
            rows(before.items[a.path.last!]!, after.items[b.path.last!]!, mix(CGFloat(a.cursor), CGFloat(b.cursor), k), near: now.cursor, list, k, 1, lit, landing)
        } else {
            // Going in comes from the right, going up from the left, changing tab stays in place.
            let way: CGFloat = a.tab != b.tab || a.tabs.count != b.tabs.count ? 0 : b.path.count >= a.path.count ? 1 : -1, d = min(70, r.width / 3) * way
            let x = before.items[a.path.last!]!, y = after.items[b.path.last!]!
            if k < 1 { rows(x, x, CGFloat(a.cursor), near: a.cursor, list.offsetBy(dx: -d * k, dy: 0), k, 1 - k, lit, nil) }
            if k > 0 { rows(y, y, CGFloat(b.cursor), near: b.cursor, list.offsetBy(dx: d * (1 - k), dy: 0), k, k, lit, nil) }
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func rows(_ a: [String], _ b: [String], _ cursor: CGFloat, near: Int, _ r: NSRect, _ k: CGFloat, _ alpha: CGFloat, _ lit: CGFloat, _ landing: String?) {
        let top = r.minY + 4
        let c = NSRect(x: r.minX, y: top + cursor * Self.line, width: r.width, height: Self.line)
        fillRow(c, Theme.cursorInactive.withAlphaComponent(alpha * (1 - lit)))
        fillRow(c, Theme.cursor.withAlphaComponent(alpha * lit))
        let all = a.count >= b.count ? a : b
        for (i, n) in all.enumerated() {
            // What is on its way shows once it is there.
            let here = a.contains(n) && b.contains(n) ? 1 : b.contains(n) ? (n == landing ? (k >= 1 ? 1 : 0) : k) : 1 - k
            item(n, NSRect(x: r.minX + 4, y: top + CGFloat(i) * Self.line, width: r.width - 12, height: Self.line), color: i == near && lit > 0.5 ? .white : Theme.text, alpha: alpha * here, onCursor: i == near && lit > 0.5)
        }
    }
    private func item(_ n: String, _ r: NSRect, color: NSColor, alpha: CGFloat, onCursor: Bool = false) {
        guard alpha > 0.01 else { return }
        let box = NSRect(x: r.minX + 8, y: r.midY - 8.5, width: 17, height: 17), isFolder = !n.contains(".")
        let glyph = isFolder ? folder : Glyphs.file((n as NSString).pathExtension.lowercased())
        (onCursor && !isFolder ? Glyphs.onSelection(glyph) : glyph).drawFitted(in: box, alpha: alpha)
        drawText(n, in: NSRect(x: box.maxX + 7, y: r.minY, width: r.maxX - box.maxX - 9, height: r.height), font: Theme.name, color: color.withAlphaComponent(alpha))
    }
}
