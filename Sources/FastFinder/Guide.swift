import AppKit
import FastFinderCore

/// The files the tour is taken on, so that nobody learns on their own.
enum Practice {
    static let root = Store.shared.folder + "/Practice"
    static let start = root + "/Start here", side = root + "/Other side"
    static func holds(_ path: String) -> Bool { path == root || path.hasPrefix(root + "/") }

    private static let texts = [
        "Start here/Shopping list.txt": "Eggs\nFlour\nMilk\nBlueberries\n",
        "Start here/Read me.txt": "These files are only here for practice.\nCopy, rename or delete them: yours are not touched.\nThe folder goes away when the tour ends.\n",
        "Start here/Budget.csv": "Month,Spent\nJune,420\nJuly,510\nAugust,380\n",
        "Start here/Recipes/Pancakes.txt": "Mix the flour, eggs and milk. Rest for half an hour. Cook until golden.\n",
        "Start here/Recipes/Soup.txt": "Whatever is in the fridge, and a little patience.\n",
    ]
    /// Fixed colors: the same files in light and dark, so that the clean-up knows them again.
    private static func files() -> [String: Data] {
        var all = texts.mapValues { Data($0.utf8) }
        for (name, sky, sea) in [("Start here/Holiday photos/Morning.png", NSColor(red: 1, green: 0.58, blue: 0.2, alpha: 1), NSColor(red: 0.95, green: 0.3, blue: 0.45, alpha: 1)), ("Start here/Holiday photos/Noon.png", NSColor(red: 0.35, green: 0.78, blue: 0.95, alpha: 1), NSColor(red: 0.1, green: 0.45, blue: 0.9, alpha: 1)),
                                 ("Start here/Holiday photos/Evening.png", NSColor(red: 0.62, green: 0.35, blue: 0.8, alpha: 1), NSColor(red: 0.3, green: 0.3, blue: 0.75, alpha: 1)), ("Other side/Postcard.png", NSColor(red: 1, green: 0.8, blue: 0.2, alpha: 1), NSColor(red: 0.2, green: 0.65, blue: 0.7, alpha: 1))] { all[name] = picture(sky, sea) }
        return all
    }
    /// A sun over the sea.
    private static func picture(_ sky: NSColor, _ sea: NSColor) -> Data {
        guard let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 480, pixelsHigh: 320, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let c = NSGraphicsContext(bitmapImageRep: r) else { return Data() }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = c
        NSGradient(starting: sky.blended(withFraction: 0.7, of: .white) ?? sky, ending: sky)?.draw(in: NSRect(x: 0, y: 0, width: 480, height: 320), angle: 90)
        NSColor.white.withAlphaComponent(0.9).setFill()
        NSBezierPath(ovalIn: NSRect(x: 190, y: 90, width: 100, height: 100)).fill()
        NSGradient(starting: sea.blended(withFraction: 0.35, of: .black) ?? sea, ending: sea)?.draw(in: NSRect(x: 0, y: 0, width: 480, height: 130), angle: 90)
        NSGraphicsContext.restoreGraphicsState()
        return r.representation(using: .png, properties: [:]) ?? Data()
    }

    static func make() {
        remove()
        for (name, data) in files() {
            let p = root + "/" + name
            try? FileManager.default.createDirectory(atPath: Paths.parent(p), withIntermediateDirectories: true)
            try? data.write(to: URL(fileURLWithPath: p))
        }
    }
    /// Deletes only what the app made. Should anything else have been put there, all of it goes to the Trash instead.
    static func remove() {
        guard Paths.exists(root) else { return }
        let known = Set(files().values)
        let strange = FileManager.default.enumerator(atPath: root)?.contains { name in
            guard let name = name as? String, (name as NSString).lastPathComponent != ".DS_Store" else { return false }
            let p = root + "/" + name
            var link = stat()
            guard lstat(p, &link) == 0 else { return true }
            if (link.st_mode & S_IFMT) == S_IFDIR { return false }
            guard (link.st_mode & S_IFMT) == S_IFREG, link.st_size < 1_000_000, let data = FileManager.default.contents(atPath: p) else { return true }
            return !known.contains(data)
        } ?? true
        if strange { _ = FileOperations.trash([root], progress: OperationProgress()) }
        else { try? FileManager.default.removeItem(atPath: root) }
    }
}

/// The first launch: what the app needs to see, then a few things to try, each by key or by mouse.
final class GuideView: NSView {
    enum Mouse { case click, double, right, drag }
    enum Goal { case enter, leave, filter, search, pane, nextDoor, look, copy, undo }
    struct Task {
        let title: String, keys: [String], or: [String]
        var mouse: Mouse?, how = ""
        var goal: Goal?
    }
    struct Step { let title: String, tasks: [Task] }

    static var steps: [Step] {
        [Step(title: "Your turn: move around", tasks: [
            Task(title: "Open a folder", keys: ["↩"], or: ["→"], mouse: .double, how: "Double-click it", goal: .enter),
            Task(title: "Go back up", keys: ["←"], or: ["⌫"], mouse: .click, how: "Click a folder in the path", goal: .leave)]),
         Step(title: "Find things", tasks: [
            Task(title: "Narrow this list", keys: ["b", "u", "d"], or: [], mouse: nil, how: "Just type. esc clears it", goal: .filter),
            Task(title: "Search everything", keys: keys(.actions), or: [], mouse: .click, how: "Click the search field", goal: .search)]),
         Step(title: "Use the panes", tasks: [
            Task(title: "Open in the next pane", keys: keys(.openNextPane), or: [], mouse: .double, how: "Hold ⌘ and double-click a folder", goal: .nextDoor),
            Task(title: "Switch pane", keys: ["⇥"], or: [], mouse: .click, how: "Click in the other one", goal: .pane),
            Task(title: "Look inside a file", keys: ["Space"], or: [], mouse: .right, how: "Right-click, Quick Look", goal: .look)]),
         Step(title: "Copy, and change your mind", tasks: [
            Task(title: "Copy to the other pane", keys: keys(.copyTo) + ["↩"], or: [], mouse: .drag, how: "Hold ⌥ and drag it across", goal: .copy),
            Task(title: "Undo", keys: ["⌘", "Z"], or: [], mouse: .click, how: "Click “undo” in the message", goal: .undo)]),
         Step(title: "You’re ready", tasks: [
            Task(title: "See every shortcut", keys: ["?"], or: [], mouse: .click, how: "Help menu"),
            Task(title: "Do anything by name", keys: keys(.actions), or: [], mouse: .right, how: "Right-click anything")])]
    }
    /// One cap for each key: ⇧⌘C is three.
    private static func keys(_ a: Action) -> [String] { a.shortcut.map(String.init) }

    /// 0 is the welcome, then the lessons, then the steps to try.
    private(set) var at = 0
    var isWelcome: Bool { at == 0 }
    private static let lessons = Lesson.all.count, last = lessons + steps.count
    private var lesson: Int? { at > 0 && at <= Self.lessons ? at - 1 : nil }
    private var step: Step? { at > Self.lessons ? Self.steps[at - 1 - Self.lessons] : nil }
    /// Whether it covers the window, rather than leaving it to be tried.
    var isCover: Bool { step == nil }
    var onMove: ((Int) -> Void)?, onEnd: (() -> Void)?, onReopen: (() -> Void)?
    /// Whether something the user opened is still in front, so that the next step waits.
    var isBusy: (() -> Bool)?
    /// Someone left the practice files, so what they do is for real.
    var isAway = false { didSet { if isAway != oldValue { card.needsDisplay = true } } }
    private var done: Set<Int> = [], next: DispatchWorkItem?
    private let page = LessonView(), card = DrawnView(), welcome = NSView(), permissions = PermissionList(network: false)
    private let forward = NSButton(title: "Next", target: nil, action: nil), back = NSButton(title: "Back", target: nil, action: nil), end = NSButton(title: "End Tour", target: nil, action: nil)
    private let go = NSButton(title: "Continue", target: nil, action: nil), skip = NSButton(title: "Skip the Tour", target: nil, action: nil)
    private let hint = NSTextField(labelWithString: "")
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isCover }

    var height: CGFloat { 92 + CGFloat(step?.tasks.count ?? 0) * 42 }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for v in [page, card, welcome] {
            v.wantsLayer = true
            v.layer?.cornerRadius = 14
            v.layer?.borderWidth = 1
            v.shadow = NSShadow()
            v.layer?.shadowOpacity = 0.3
            v.layer?.shadowRadius = 22
            v.layer?.shadowOffset = CGSize(width: 0, height: -8)
            addSubview(v)
        }
        card.onDraw = { [weak self] in self?.paint($0) }
        card.onClick = { _ in }
        page.onClick = { _ in }
        for (b, action) in [(forward, #selector(goForward)), (back, #selector(goBack)), (end, #selector(finish)), (go, #selector(goForward)), (skip, #selector(finish))] {
            b.bezelStyle = .rounded
            b.target = self
            b.action = action
            b.refusesFirstResponder = true
        }
        forward.toolTip = "⌥→"; back.toolTip = "⌥←"
        [forward, back, end].forEach { $0.controlSize = .regular; addSubview($0) }
        for v in [page, card] { v.setAccessibilityElement(true); v.setAccessibilityRole(.group) }

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.widthAnchor.constraint(equalToConstant: 64).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 64).isActive = true
        let title = NSTextField(labelWithString: "Welcome to Volet"), text = NSTextField(wrappingLabelWithString: "Your files, at the speed of your keyboard. The mouse works too.\nFirst, macOS needs to know what Volet may see.")
        title.font = .systemFont(ofSize: 22, weight: .bold)
        text.font = .systemFont(ofSize: 13)
        text.textColor = Theme.dim
        text.alignment = .center
        text.isSelectable = false
        text.preferredMaxLayoutWidth = 440
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = Theme.dim
        go.keyEquivalent = "\r"
        go.controlSize = .large; skip.controlSize = .large
        let buttons = NSStackView(views: [skip, go])
        buttons.spacing = 10
        let stack = NSStackView(views: [icon, title, text, permissions, hint, buttons])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.setCustomSpacing(8, after: icon)
        stack.setCustomSpacing(6, after: title)
        stack.setCustomSpacing(18, after: text)
        stack.setCustomSpacing(16, after: permissions)
        stack.setCustomSpacing(16, after: hint)
        stack.translatesAutoresizingMaskIntoConstraints = false
        welcome.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: welcome.leadingAnchor, constant: 28), stack.trailingAnchor.constraint(equalTo: welcome.trailingAnchor, constant: -28),
                                     stack.topAnchor.constraint(equalTo: welcome.topAnchor, constant: 22), stack.bottomAnchor.constraint(equalTo: welcome.bottomAnchor, constant: -22)])
        permissions.onChange = { [weak self] in self?.permissionsChanged() }
        permissionsChanged()
    }
    required init?(coder: NSCoder) { fatalError() }

    var allowed: Bool { permissions.allowed }
    private func permissionsChanged() {
        go.title = permissions.needsReopen ? "Reopen Volet" : "Continue"
        hint.stringValue = permissions.needsReopen ? "Volet comes back right here." : permissions.allowed ? "All set." : "Turn on Volet under Full Disk Access, or allow the three folders. Settings (⌘,) has these too."
    }

    func show(_ step: Int) {
        next?.cancel(); next = nil
        at = max(0, min(Self.last, step))
        done = []
        welcome.isHidden = !isWelcome
        page.isHidden = lesson == nil
        card.isHidden = isCover
        // Looked at once in any case: the tour may start further on.
        permissions.start()
        if !isWelcome { permissions.stop() }
        if let lesson { page.play(lesson) } else { page.stop() }
        go.keyEquivalent = isWelcome ? "\r" : ""
        forward.keyEquivalent = lesson != nil ? "\r" : ""
        forward.isHidden = isWelcome
        back.isHidden = at <= 1
        end.isHidden = isWelcome || at == Self.last
        forward.title = at == Self.last ? "Start Using Volet" : at == Self.lessons ? "Try It Yourself" : lesson != nil ? "Next" : "Skip"
        needsLayout = true
        needsDisplay = true
        card.needsDisplay = true
        describe()
    }
    /// Stops asking macOS about permissions.
    func stop() { permissions.stop(); page.stop(); next?.cancel() }

    private func describe() {
        if let lesson {
            let text = Lesson.all[lesson].spoken
            page.setAccessibilityLabel(text)
            NSAccessibility.post(element: page, notification: .announcementRequested, userInfo: [.announcement: text])
        }
        guard let s = step else { return }
        let text = "Tour, step \(at - Self.lessons) of \(Self.steps.count): \(s.title). " + s.tasks.enumerated().map { i, t in "\(t.title): \(t.keys.joined(separator: " ")), or \(t.how)\(done.contains(i) ? ", done" : "")" }.joined(separator: ". ")
        card.setAccessibilityLabel(text)
        NSAccessibility.post(element: card, notification: .announcementRequested, userInfo: [.announcement: text])
    }

    /// Ticks off what was just done, in whatever way.
    func saw(_ goal: Goal) {
        guard let step, let i = step.tasks.firstIndex(where: { $0.goal == goal }), !done.contains(i) else { return }
        // Going up only counts after going in.
        if goal == .leave, !done.contains(0) { return }
        done.insert(i)
        card.needsDisplay = true
        describe()
        guard done.count == step.tasks.count else { return }
        forward.title = "Next"
        needsLayout = true
        advanceSoon()
    }
    private func advanceSoon() {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.isBusy?() == true { self.advanceSoon() } else { self.move(1) }
        }
        next = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    func move(_ by: Int) {
        guard !isWelcome else { return }
        if at + by > Self.last { onEnd?(); return }
        guard at + by >= 1 else { NSSound.beep(); return }
        show(at + by)
        onMove?(at)
    }
    @objc private func goForward() {
        guard isWelcome else { move(1); return }
        if permissions.needsReopen { onReopen?(); return }
        show(1)
        onMove?(1)
    }
    @objc private func goBack() { move(-1) }
    @objc private func finish() { onEnd?() }

    override func layout() {
        super.layout()
        if isWelcome {
            let s = welcome.fittingSize
            welcome.frame = NSRect(x: ((bounds.width - s.width) / 2).rounded(), y: max(8, ((bounds.height - s.height) / 2).rounded()), width: s.width, height: s.height)
        } else {
            var f = bounds
            if let lesson {
                let w = min(680, bounds.width - 24), h = min(LessonView.height(lesson), bounds.height - 16)
                f = NSRect(x: ((bounds.width - w) / 2).rounded(), y: ((bounds.height - h) / 2).rounded(), width: w, height: h)
            }
            (lesson == nil ? card : page).frame = f
            var x = f.maxX - 18
            for b in [forward, back, end] where !b.isHidden {
                let w = max(74, b.fittingSize.width)
                if b === end { b.frame = NSRect(x: f.minX + 16, y: f.maxY - 37, width: w, height: 26) } else { x -= w; b.frame = NSRect(x: x, y: f.maxY - 37, width: w, height: 26); x -= 8 }
            }
        }
        for v in [page, card, welcome] { v.layer?.backgroundColor = cg(Theme.panel); v.layer?.borderColor = cg(Theme.border) }
    }
    private func cg(_ c: NSColor) -> CGColor {
        var out = c.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { out = c.cgColor }
        return out
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsLayout = true; needsDisplay = true; card.needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        guard isCover else { return }
        NSColor.black.withAlphaComponent(0.25).setFill(); bounds.fill()
    }
    /// The welcome and the lessons cover everything; a step only takes the room of its card.
    override func mouseDown(with event: NSEvent) {}
    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 36, 76: goForward()
        case 49, 124 where lesson != nil: goForward()
        case 51, 123 where at > 1: goBack()
        default: NSSound.beep()
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) ?? (isCover && frame.contains(point) ? self : nil) }

    // MARK: Drawing a step

    private func paint(_ b: NSRect) {
        guard let step else { return }
        let last = at == Self.last, here = at - Self.lessons
        drawText(step.title, in: NSRect(x: 20, y: 12, width: b.width - 160, height: 24), font: .systemFont(ofSize: 15, weight: .bold), color: Theme.text)
        for i in 0..<Self.steps.count {
            (i == here - 1 ? Theme.cursor : i < here - 1 ? Theme.done : Theme.border).setFill()
            NSBezierPath(ovalIn: NSRect(x: b.width - 26 - CGFloat(Self.steps.count - 1 - i) * 14, y: 20, width: 7, height: 7)).fill()
        }
        // The columns shrink together in a narrow window.
        let k = min(1, b.width / 640), keysAt = 48 + 168 * k, mouseAt = keysAt + 172 * k
        for (i, t) in step.tasks.enumerated() {
            let r = NSRect(x: 0, y: 44 + CGFloat(i) * 42, width: b.width, height: 40), ticked = done.contains(i)
            if last {
                Glyphs.image("star.fill", Theme.mark, tone: "mark").drawFitted(in: NSRect(x: 20, y: r.midY - 9, width: 18, height: 18))
            } else {
                Glyphs.image(ticked ? "checkmark.circle.fill" : "circle", ticked ? Theme.done : Theme.faint, tone: ticked ? "done" : "faint", points: 15).drawFitted(in: NSRect(x: 20, y: r.midY - 9, width: 18, height: 18))
            }
            drawText(t.title, in: NSRect(x: 48, y: r.minY, width: keysAt - 54, height: r.height), font: Theme.nameBold, color: ticked ? Theme.dim : Theme.text)
            var x = keysAt
            for key in t.keys { x = Self.drawKey(key, x, r.midY) + 4 }
            if !t.or.isEmpty {
                drawText("or", in: NSRect(x: x + 2, y: r.minY, width: 18, height: r.height), font: Theme.small, color: Theme.faint)
                x += 22
                for key in t.or { x = Self.drawKey(key, x, r.midY) + 4 }
            }
            var textAt = mouseAt
            if let m = t.mouse { Self.drawMouse(m, in: NSRect(x: mouseAt, y: r.midY - 14, width: 32, height: 28)); textAt += 44 }
            drawText(t.how, in: NSRect(x: textAt, y: r.minY, width: b.width - textAt - 14, height: r.height), font: Theme.name, color: Theme.dim)
        }
        Theme.border.setFill(); NSRect(x: 0, y: b.height - 48, width: b.width, height: 1).fill()
        let from = end.isHidden ? 20 : end.frame.maxX + 14, to = (back.isHidden ? forward : back).frame.minX - 10
        drawText(last ? "This tour stays in the Help menu." : isAway ? "Careful: these are your own files." : "These are practice files. Yours are not touched.", in: NSRect(x: from, y: b.height - 47, width: to - from, height: 47), font: Theme.small, color: isAway && !last ? Theme.mark : Theme.dim)
    }

    /// Gives back where the key ends.
    static func drawKey(_ s: String, _ x: CGFloat, _ midY: CGFloat, press: CGFloat = 0) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 13, weight: .medium), w = max(26, textWidth(s, font) + 14), r = NSRect(x: x, y: midY - 13 + press * 2, width: w, height: 25)
        // A darker edge below, as on a real key.
        Theme.border.setFill(); NSBezierPath(roundedRect: r.offsetBy(dx: 0, dy: 2 - press * 2), xRadius: 6, yRadius: 6).fill()
        (press > 0 ? Theme.cursor : Theme.key).setFill(); NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
        Theme.border.setStroke(); NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 5.5, yRadius: 5.5).stroke()
        drawText(s, in: r, font: font, color: press > 0 ? .white : Theme.text, align: .center)
        return r.maxX
    }

    /// A mouse with the button to use filled in.
    static func drawMouse(_ m: Mouse, in r: NSRect) {
        let body = NSRect(x: r.minX + 1, y: r.minY + 1, width: 19, height: 26), shape = NSBezierPath(roundedRect: body, xRadius: 9.5, yRadius: 9.5)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        Theme.key.setFill(); body.fill()
        Theme.cursor.setFill()
        NSRect(x: m == .right ? body.midX : body.minX, y: body.minY, width: body.width / 2, height: 11).fill()
        NSGraphicsContext.restoreGraphicsState()
        let lines = NSBezierPath()
        lines.move(to: NSPoint(x: body.midX, y: body.minY)); lines.line(to: NSPoint(x: body.midX, y: body.minY + 11))
        lines.move(to: NSPoint(x: body.minX, y: body.minY + 11)); lines.line(to: NSPoint(x: body.maxX, y: body.minY + 11))
        for p in [shape, lines] { p.lineWidth = 1.2; Theme.dim.setStroke(); p.stroke() }
        let beside = NSRect(x: body.maxX + 1, y: r.minY, width: 14, height: r.height)
        switch m {
        case .double: drawText("2×", in: NSRect(x: body.maxX + 3, y: r.minY, width: 18, height: r.height), font: .systemFont(ofSize: 10, weight: .bold), color: Theme.match)
        case .drag: drawText("→", in: beside, font: .systemFont(ofSize: 12, weight: .bold), color: Theme.match)
        case .click, .right: break
        }
    }
}
