import AppKit
import FastFinderCore

/// Type a request in plain words. A question gets an answer with the files it came from; anything that changes
/// files gets a plan, where each change can be edited or left out, and nothing happens until it is applied.
final class AskView: ToolView, NSTextFieldDelegate {
    /// What the request on screen is about. The next one goes by the pane in use.
    private var folder: String, marked: [String]
    private let input = DrawnView(), field = KeyField.plain(font: .systemFont(ofSize: 14)), editor = KeyField.plain(font: Theme.name)
    private let message = NSTextField(wrappingLabelWithString: ""), list = ToolList(frame: .zero), button = MainButton(frame: .zero)
    private var runner: AskRunner?, task: Task<Void, Never>?
    private enum Row { case folder(String, Int), change(Int), found(Int) }
    private var rows: [Row] = [], lines: [AskChange] = [], newFolders: [String] = []
    /// What the user changed by hand, by file.
    private var edits: [String: String] = [:], ticks: [String: Bool] = [:]
    private var editing: Int?, historyAt = 0, applying = false, told = ""
    /// Right after a plan, ⌘Z is for the files and not for what was typed.
    private var hasApplied = false
    private var isRunning: Bool { task != nil }

    init(_ host: Browser, folder: String, marked: [String]) {
        self.folder = folder; self.marked = marked
        super.init(.ask, host)
        input.onDraw = { [weak self] b in
            Theme.background.setFill(); b.fill()
            let r = NSBezierPath(roundedRect: b.insetBy(dx: 12.5, dy: 8.5), xRadius: 8, yRadius: 8)
            Theme.stripe.setFill(); r.fill()
            (self?.isInField == true ? Theme.cursor : Theme.border).setStroke(); r.stroke()
        }
        // A long request goes on over several lines, as there is little width.
        field.usesSingleLineMode = false
        field.cell?.isScrollable = false
        field.cell?.wraps = true
        field.lineBreakMode = .byWordWrapping
        field.delegate = self
        field.onCommandReturn = { [weak self] in self?.apply() }
        field.onFocus = { [weak self] in self?.host?.toolBecameActive(); self?.focusMoved() }
        field.setAccessibilityLabel("Request")
        input.addSubview(field)
        message.font = .systemFont(ofSize: 13); message.textColor = Theme.text; message.isSelectable = true; message.maximumNumberOfLines = 18
        editor.delegate = self; editor.isHidden = true; editor.drawsBackground = true; editor.backgroundColor = Theme.background
        editor.setAccessibilityLabel("New folder and name")
        button.key = "⌘↩"
        button.run = { [weak self] in self?.main() }
        [input, message, list.scroll, button].forEach { addSubview($0) }
        addSubview(bar)
        list.addSubview(editor)
        list.setAccessibilityLabel("Plan")
        list.onRow = { [weak self] in self?.draw($0, $1, $2) }
        list.onClick = { [weak self] i, p in if p.x < 40 { self?.toggle(i) } }
        list.onDouble = { [weak self] i in self?.open(i) }
        list.onSelect = { [weak self] _ in self?.endEditing(save: false); self?.host?.toolCursorMoved(); self?.footer.needsDisplay = true }
        list.onMenu = { [weak self] i in
            guard let self, self.rows.indices.contains(i) else { return nil }
            let m = NSMenu()
            m.autoenablesItems = false
            m.allowsContextMenuPlugIns = false
            let keys: [(String, String)]
            switch self.rows[i] {
            case .folder: keys = [("Tick or Untick All of These", "↩")]
            case .change: keys = [("Tick or Untick", "↩"), ("Edit Folder and Name", "E"), ("Quick Look", "Space"), ("Show in Pane", "→")]
            case .found: keys = [("Open", "↩"), ("Quick Look", "Space"), ("Show in Pane", "→")]
            }
            for (t, k) in keys { m.addItem(ClosureItem(t) { [weak self] in _ = self?.press(k) }) }
            return m
        }
        LocalModel.shared.onChange = { [weak self] in self?.refresh() }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The folder or the marked files a new request would be about.
    private var next: (folder: String, marked: [String]) {
        guard let host else { return (folder, marked) }
        let p = host.active
        return (p.path, p.marks.isEmpty ? [] : p.targets)
    }
    private func called(_ folder: String, _ marked: [String]) -> String { marked.isEmpty ? "“\(host?.displayName(folder) ?? "")”" : Format.items(marked) }
    override var place: String? { next.folder }
    override var title: String { let n = next; return "Ask about " + (runner == nil ? called(n.folder, n.marked) : called(folder, marked)) }
    override func panesMoved() {
        let n = next
        field.placeholderAttributedString = NSAttributedString(string: "Ask about \(called(n.folder, n.marked))", attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: Theme.faint])
        header.needsDisplay = true
    }
    override var footerHeight: CGFloat { 48 }
    override var footerInset: CGFloat { button.isHidden ? 0 : button.fittingWidth + 16 }
    private var isInField: Bool { field.currentEditor() != nil && window?.firstResponder === field.currentEditor() }
    override var hints: String {
        if editing != nil { return "↩ save     esc cancel     / separates folders" }
        if isRunning { return "esc stop" }
        if LocalModel.shared.state != .ready { return "esc close" }
        if isInField { return "↩ ask     ↑ earlier requests" + (rows.isEmpty ? "" : "     ↓ go to the list") + "     esc close" }
        if rows.isEmpty { return "/ ask again     ⌘Z undo     esc close" }
        return lines.isEmpty ? "↩ open     → show in pane     Space preview     / ask again" : "↩ tick     E edit     A all     → show in pane     Space preview     / ask again"
    }
    private var isWaking = false
    /// Has the model ready by the time the request is typed.
    private func wake() {
        guard LocalModel.shared.state == .ready, !isWaking else { return }
        isWaking = true
        LocalModel.shared.warmUp()
        LocalModel.shared.idle()
    }
    func controlTextDidChange(_ n: Notification) {
        guard n.object as? NSTextField === field else { return }
        needsLayout = true
        if !LocalModel.shared.isLoaded { wake() }
    }
    override func begin() { LocalModel.shared.look(); wake(); panesMoved(); refresh(); window?.makeFirstResponder(field) }
    override func stop() {
        task?.cancel(); task = nil
        runner?.onUpdate = nil
        LocalModel.shared.onChange = nil
        LocalModel.shared.rest()
    }
    override func becomeFirstResponder() -> Bool {
        let yes = super.becomeFirstResponder()
        // With nothing in the list, the keyboard belongs in the field.
        if rows.isEmpty, !hasApplied, LocalModel.shared.state == .ready { DispatchQueue.main.async { [weak self] in if let self, self.window?.firstResponder === self, self.rows.isEmpty { self.window?.makeFirstResponder(self.field) } } }
        focusMoved()
        return yes
    }
    func take() { window?.makeFirstResponder(LocalModel.shared.state == .ready ? field : self) }
    private func focusMoved() { DispatchQueue.main.async { [weak self] in self?.input.needsDisplay = true; self?.list.needsDisplay = true; self?.redraw() } }

    override func layout() {
        super.layout()
        let b = body
        // Without choices there, the field takes their place in the header.
        // Measured from what is typed: the field itself only knows once typing ends. Its text has 2 points at each side.
        let typed = field.currentEditor()?.string ?? field.stringValue
        let th = NSAttributedString(string: typed.isEmpty ? "A" : typed, attributes: [.font: NSFont.systemFont(ofSize: 14)]).boundingRect(with: NSSize(width: b.width - 50, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        let fh = min(90, max(18, ceil(th) + 1))
        input.frame = NSRect(x: 0, y: 36, width: b.width, height: fh + 32)
        bar.frame = NSRect(x: 0, y: input.frame.maxY - 1, width: b.width, height: 2)
        field.frame = NSRect(x: 22, y: 16, width: b.width - 44, height: fh)
        message.preferredMaxLayoutWidth = b.width - 40
        let mh = message.stringValue.isEmpty ? 0 : ceil(message.sizeThatFits(NSSize(width: b.width - 40, height: 500)).height)
        message.frame = NSRect(x: 18, y: input.frame.maxY + 2, width: b.width - 36, height: mh)
        let y = input.frame.maxY + (mh > 0 ? mh + 12 : 0)
        list.scroll.frame = NSRect(x: 0, y: y, width: b.width, height: max(0, b.maxY - y))
        list.rowHeight = isNarrow && hasSecondLines ? 42 : 28
        list.resize()
        let w = button.fittingWidth
        button.frame = NSRect(x: bounds.width - w - 12, y: bounds.height - footerHeight + 8, width: w, height: 32)
        if let editing { place(editorAt: editing) }
    }
    override func iconsChanged() { list.needsDisplay = true }
    override func sizesChanged() { runner?.sizes() }
    override func filesChanged() {
        // Files that have gone since can't be part of the plan any more.
        if !lines.isEmpty { rebuild(); refresh() }
        else if let r = runner, !r.found.isEmpty { runner?.sizes(); list.needsDisplay = true }
    }

    // MARK: Asking

    private func submit() {
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { NSSound.beep(); return }
        guard LocalModel.shared.state == .ready else { refresh(); return }
        guard let host, !applying else { NSSound.beep(); return }
        guard host.active.archive == nil, host.trashRoot == nil else { host.toast.show("Not in \(host.active.archive == nil ? "the Trash" : "an archive")"); return }
        (folder, marked) = next
        isWaking = false
        task?.cancel()
        runner?.onUpdate = nil
        var recent = Store.shared.state.requests ?? []
        recent.removeAll { $0 == text }
        recent.append(text)
        Store.shared.state.requests = recent.suffix(30)
        Store.shared.save()
        hasApplied = false; historyAt = 0; told = ""; edits = [:]; ticks = [:]; lines = []; newFolders = []; rows = []
        list.count = 0
        let r = AskRunner(root: folder, marked: marked)
        runner = r
        r.onUpdate = { [weak self, weak r] in if let self, let r, self.runner === r { self.rebuild(); self.refresh() } }
        task = Task { @MainActor [weak self] in
            await r.run(text)
            FileText.prepareIfUseful()
            // Ready for a plan next.
            if !Task.isCancelled { LocalModel.shared.warmUp() }
            guard let self, self.runner === r else { return }
            LocalModel.shared.idle()
            self.task = nil
            self.rebuild(); self.refresh()
            // Typing again starts a new request.
            if self.isInField, self.field.stringValue == text { if self.rows.isEmpty { self.field.currentEditor()?.selectAll(nil) } else { self.window?.makeFirstResponder(self) } }
        }
        refresh()
    }
    private func halt() {
        task?.cancel(); task = nil
        // A plan made from half the files would look like the whole of it.
        runner?.onUpdate = nil; runner = nil
        lines = []; newFolders = []; rows = []; list.count = 0
        told = "Stopped."
        refresh()
        window?.makeFirstResponder(field)
    }

    private func rebuild() {
        guard let r = runner else { return }
        let at = selectedPath
        // The plan shows once it is whole; answers fill in as files are read.
        if !isRunning, let p = r.plan {
            newFolders = p.newFolders
            lines = p.changes.filter { Paths.exists($0.source) }.map { c in
                var c = c
                if let t = edits[c.source] { c.target = t; c.note = "" }
                if let on = ticks[c.source] { c.isOn = on }
                return c
            }
            let groups = Dictionary(grouping: lines.indices) { lines[$0].folder }
            let empty = newFolders.filter { f in !groups.keys.contains { $0 == f || $0.hasPrefix(f + "/") } }
            rows = (Array(groups.keys) + empty).sorted { $0.localizedStandardCompare($1) == .orderedAscending }.flatMap { k in [Row.folder(k, groups[k]?.count ?? 0)] + (groups[k] ?? []).map(Row.change) }
        } else { rows = [] }
        if lines.isEmpty, newFolders.isEmpty { rows = r.found.indices.map(Row.found) }
        list.count = rows.count
        if let at, let i = rows.firstIndex(where: { path(of: $0) == at }) { list.select(i, scroll: false) } else if let i = rows.firstIndex(where: { path(of: $0) != nil }) { list.select(i, scroll: false) }
        list.setAccessibilityValue(lines.map { "\(Paths.name($0.source)) to \($0.target)\($0.isOn ? "" : ", off")" }.joined(separator: "; "))
    }

    /// Everything that is written, from where things stand.
    private func refresh() {
        let m = LocalModel.shared, size = Format.size(LocalModel.bytes)
        var text = "", action = "", on = true
        field.isEnabled = m.state == .ready
        bar.isOn = isRunning || m.state == .checking
        status = ""
        switch m.state {
        case .unsupported: text = "Ask needs macOS 27.2 or later, which can run language models by itself."
        case .missing:
            text = "Ask runs a free language model, \(LocalModel.name), on this Mac. Your files and requests never leave it.\nIt has to be downloaded once, \(size) from huggingface.co, and macOS then keeps \(Format.size(LocalModel.prepared)) more to run it. It leaves the memory \(LocalModel.stay) minutes after you last asked something." + (m.problem.isEmpty ? "" : "\n\n" + m.problem)
            action = "Download \(size)"
        case .downloading(let n): text = "Downloading the model: \(Format.size(n)) of \(size)"; action = "Cancel Download"
        case .checking: text = "Checking what arrived…"; action = "Checking…"; on = false
        case .ready:
            if let r = runner {
                text = r.answer
                if isRunning { status = r.doing + (r.total > 0 ? "  \(r.done) of \(r.total)" : "") } else {
                    status = r.notes.joined(separator: "  ·  ")
                    if !rows.isEmpty, r.plan != nil, !lines.isEmpty || !newFolders.isEmpty { text = r.steps.filter(\.action.changesFiles).map(\.summary).enumerated().map { $0 == 0 ? $1 : $1.prefix(1).lowercased() + $1.dropFirst() }.joined(separator: ", then ") + (r.answer.isEmpty ? "." : ".\n" + r.answer) }
                }
            } else {
                text = told.isEmpty ? "Questions: “how many invoices do I have?”, “quel est le montant de ma facture EDF ?”\nPlans: “range les factures par fournisseur et par année”, “number the photos trip 01, trip 02”\n\nYou see every change before it happens, and nothing is ever deleted." : told
            }
            if !lines.isEmpty || !newFolders.isEmpty {
                let n = lines.filter(\.isOn).count
                on = (n > 0 || !newFolders.isEmpty) && !applying
                action = applying ? "Applying…" : n > 0 ? "Apply \(Format.count(n, "Change"))" : newFolders.isEmpty ? "Nothing Ticked" : "Make \(Format.count(newFolders.count, "Folder"))"
            }
        }
        message.stringValue = text
        message.textColor = runner?.failed == true && m.state == .ready ? Theme.error : runner == nil ? Theme.dim : Theme.text
        button.isHidden = action.isEmpty; button.title = action; button.isEnabled = on
        needsLayout = true
        list.needsDisplay = true
        redraw()
    }
    private func main() {
        switch LocalModel.shared.state {
        case .unsupported: break
        case .missing: LocalModel.shared.startDownload()
        case .downloading: LocalModel.shared.cancelDownload()
        case .checking: break
        case .ready: apply()
        }
        if LocalModel.shared.state == .ready, !isInField, rows.isEmpty { window?.makeFirstResponder(field) }
    }

    // MARK: The plan

    private func apply() {
        endEditing(save: true)
        let on = lines.filter(\.isOn)
        guard !isRunning, !applying, !on.isEmpty || !newFolders.isEmpty, let host else { NSSound.beep(); return }
        applying = true
        refresh()
        host.apply(on, folders: newFolders, in: folder) { [weak self] r in
            guard let self else { return }
            self.applying = false
            self.hasApplied = true
            self.runner = nil; self.lines = []; self.newFolders = []; self.rows = []; self.list.count = 0
            let moved = Set(r.undo.compactMap { if case .moved(_, let to) = $0 { to } else { nil } }).count
            self.told = r.cancelled ? "Stopped after \(Format.count(moved, "change"))." : on.isEmpty ? "Folder made." : "Done: \(Format.count(moved, "change"))." + (r.failed.isEmpty ? "" : " \(Format.count(r.failed.count, "file")) couldn’t be changed.")
            self.field.stringValue = ""
            self.refresh()
            if self.isActive { self.window?.makeFirstResponder(self) }
        }
    }
    private func set(_ some: [AskChange], _ on: Bool) { for l in some { ticks[l.source] = on }; rebuild(); refresh() }
    private func toggle(_ i: Int) {
        guard rows.indices.contains(i), !applying else { return }
        switch rows[i] {
        case .change(let l): set([lines[l]], !lines[l].isOn)
        case .folder(let f, _): let some = lines.filter { $0.folder == f }; set(some, !some.allSatisfy(\.isOn))
        case .found: break
        }
    }
    private func path(of row: Row) -> String? {
        switch row { case .folder: nil; case .change(let l): lines.indices.contains(l) ? lines[l].source : nil; case .found(let f): runner.flatMap { $0.found.indices.contains(f) ? $0.found[f].path : nil } }
    }
    override var selectedPath: String? { rows.indices.contains(list.selected) ? path(of: rows[list.selected]) : nil }
    private func open(_ i: Int) {
        guard rows.indices.contains(i) else { return }
        switch rows[i] {
        case .change: edit(i)
        case .folder: toggle(i)
        case .found: if let p = path(of: rows[i]) { if Paths.isDirectory(p), !PackageTypes.isPackage(name: Paths.name(p)) { host?.showInPane(p) } else { NSWorkspace.shared.open(URL(fileURLWithPath: p)) } }
        }
    }

    private func edit(_ i: Int) {
        guard rows.indices.contains(i), case .change(let l) = rows[i], !applying else { NSSound.beep(); return }
        list.select(i)
        editing = i
        editor.stringValue = lines[l].target
        editor.isHidden = false
        place(editorAt: i)
        window?.makeFirstResponder(editor)
        let stem = (lines[l].target as NSString).deletingPathExtension as NSString
        editor.currentEditor()?.selectedRange = NSRange(location: stem.length, length: 0)
        redraw()
    }
    private func place(editorAt i: Int) { editor.frame = NSRect(x: 66, y: CGFloat(i) * list.rowHeight + (list.rowHeight - 20) / 2, width: list.bounds.width - 86, height: 20) }
    private func endEditing(save: Bool) {
        guard let i = editing else { return }
        editing = nil
        let typed = editor.stringValue
        window?.makeFirstResponder(self)
        editor.isHidden = true
        if save, rows.indices.contains(i), case .change(let l) = rows[i], typed != lines[l].target {
            let s = lines[l].source
            if let t = AskChanges.typed(typed, source: s), !lines.contains(where: { $0.source != s && $0.isOn && TextKey.fold($0.target) == TextKey.fold(t) }) { edits[s] = t; ticks[s] = true; rebuild() }
            else { host?.toast.show("Another file already gets that name, or it can’t be used", error: true, seconds: 3) }
        }
        refresh()
    }

    // MARK: Keys

    override func press(_ key: String) -> Bool {
        if editing != nil { if key == "↩" || key == "esc" { endEditing(save: key == "↩"); return true }; return false }
        if key == "esc" { if isRunning { halt() } else { onClose?() }; return true }
        if key == "⌘↩" { main(); return true }
        if key == "/" || (key == "↑" && !isInField && list.selected <= firstRow) { if LocalModel.shared.state == .ready { window?.makeFirstResponder(field) }; return true }
        if isInField {
            switch key {
            case "↩": submit()
            case "↑": recall(1)
            case "↓": if !rows.isEmpty { window?.makeFirstResponder(self) }
            default: return super.press(key)
            }
            return true
        }
        if super.press(key) || list.move(key) { return true }
        if rows.isEmpty, key == "↩" { window?.makeFirstResponder(field); return true }
        guard rows.indices.contains(list.selected) else { return false }
        switch key {
        case "↩": if case .found = rows[list.selected] { open(list.selected) } else { toggle(list.selected); list.select(list.selected + 1) }
        case "E": edit(list.selected)
        case "A": set(lines, !lines.allSatisfy(\.isOn))
        case "→": if let p = selectedPath { host?.showInPane(p) }
        case "Space": if selectedPath != nil { host?.perform(.preview) }
        default: return false
        }
        return true
    }
    private var firstRow: Int { rows.firstIndex { path(of: $0) != nil } ?? 0 }
    private func recall(_ by: Int) {
        let all = Store.shared.state.requests ?? [], next = historyAt + by
        guard next >= 0, next <= all.count else { return }
        historyAt = next
        field.stringValue = next == 0 ? "" : all[all.count - next]
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        needsLayout = true
    }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        if c === editor {
            switch s {
            case #selector(insertNewline(_:)): endEditing(save: true)
            case #selector(cancelOperation(_:)): endEditing(save: false)
            case #selector(insertTab(_:)), #selector(insertBacktab(_:)): break
            default: return false
            }
            return true
        }
        switch s {
        case #selector(insertNewline(_:)): submit()
        case #selector(cancelOperation(_:)): _ = press("esc")
        case #selector(moveUp(_:)): recall(1)
        case #selector(moveDown(_:)): if historyAt > 0 { recall(-1) } else if !rows.isEmpty { window?.makeFirstResponder(self) }
        case #selector(insertTab(_:)): if !rows.isEmpty { window?.makeFirstResponder(self) } else { host?.cyclePane(1) }
        case #selector(insertBacktab(_:)): host?.cyclePane(-1)
        default: return false
        }
        return true
    }
    func controlTextDidEndEditing(_ n: Notification) {
        if n.object as? NSTextField === editor { endEditing(save: false) }
        focusMoved()
    }

    // MARK: Drawing

    private var isNarrow: Bool { bounds.width < 560 }
    /// Something to say of a file besides its name, which goes under it when there is little width.
    private var hasSecondLines: Bool { lines.isEmpty ? runner?.found.isEmpty == false : lines.contains { !$0.note.isEmpty || $0.name != Paths.name($0.source) } }
    private func twoLines(_ name: String, _ under: String, _ r: NSRect, _ color: NSColor, _ underColor: NSColor, _ mode: NSLineBreakMode = .byTruncatingTail) {
        let w = r.width - 82
        if under.isEmpty { drawText(name, in: NSRect(x: 68, y: r.minY, width: w, height: r.height), font: Theme.name, color: color, mode: .byTruncatingMiddle); return }
        drawText(name, in: NSRect(x: 68, y: r.minY + 4, width: w, height: 18), font: Theme.name, color: color, mode: .byTruncatingMiddle)
        drawText(under, in: NSRect(x: 68, y: r.minY + 21, width: w, height: 16), font: Theme.small, color: underColor, mode: mode)
    }
    private func draw(_ i: Int, _ r: NSRect, _ selected: Bool) {
        guard rows.indices.contains(i) else { return }
        let lit = selected && !isInField, on = lit && isActive, soft = on ? NSColor.white.withAlphaComponent(0.8) : Theme.dim
        if selected { fillRow(r, lit ? cursorColor : Theme.cursorInactive) }
        switch rows[i] {
        case .folder(let f, let n):
            if !selected { fillRow(r, Theme.stripe) }
            let top = f.split(separator: "/").first.map(String.init) ?? "", isNew = !f.isEmpty && (runner?.folders.contains(top) != true || !Paths.exists(Paths.join(folder, f)))
            let t = f.isEmpty ? "Stay here, with a new name" : f.replacingOccurrences(of: "/", with: " / "), w = min(textWidth(t, Theme.nameBold) + 4, r.width - 180)
            drawText(t, in: NSRect(x: 14, y: r.minY, width: w, height: r.height), font: Theme.nameBold, color: on ? .white : Theme.text, mode: .byTruncatingMiddle)
            drawText((isNew ? "new folder" : "") + (isNew && n > 0 ? "  ·  " : "") + (n > 0 ? Format.count(n, "file") : ""), in: NSRect(x: 26 + w, y: r.minY, width: 150, height: r.height), font: Theme.small, color: on ? .white : isNew ? Theme.match : Theme.dim)
        case .change(let l):
            guard lines.indices.contains(l), editing != i else { return }
            let c = lines[l], old = Paths.name(c.source)
            let box = NSRect(x: 18, y: r.midY - 7, width: 14, height: 14), shape = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 3.5, yRadius: 3.5)
            if c.isOn { (on ? NSColor.white.withAlphaComponent(0.25) : Theme.cursor).setFill(); shape.fill(); drawText("✓", in: box.insetBy(dx: -4, dy: -2), font: .systemFont(ofSize: 10, weight: .bold), color: .white, align: .center) }
            else { (on ? NSColor.white.withAlphaComponent(0.8) : Theme.faint).setStroke(); shape.stroke() }
            icon(c.source, r, on, faded: !c.isOn)
            if isNarrow {
                twoLines(c.name, c.note.isEmpty ? c.name == old ? "" : "was " + old : c.note, r, on ? .white : c.isOn ? Theme.text : Theme.dim, on ? soft : c.note.isEmpty ? Theme.dim : Theme.mark)
                return
            }
            var right = r.width - 14
            if !c.note.isEmpty {
                let w = min(textWidth(c.note, Theme.small) + 4, r.width * 0.3)
                drawText(c.note, in: NSRect(x: right - w, y: r.minY, width: w, height: r.height), font: Theme.small, color: on ? .white : Theme.mark, align: .right)
                right -= w + 14
            }
            let color = on ? NSColor.white : c.isOn ? Theme.text : Theme.dim, room = right - 68
            if c.name == old { drawText(old, in: NSRect(x: 68, y: r.minY, width: room, height: r.height), font: Theme.name, color: color, mode: .byTruncatingMiddle) } else {
                let w = min(textWidth(c.name, Theme.name) + 6, room * 0.58)
                drawText(c.name, in: NSRect(x: 68, y: r.minY, width: w, height: r.height), font: Theme.name, color: color, mode: .byTruncatingMiddle)
                drawText("was " + old, in: NSRect(x: 80 + w, y: r.minY, width: room - w - 12, height: r.height), font: Theme.small, color: soft, mode: .byTruncatingMiddle)
            }
        case .found(let n):
            guard let all = runner?.found, all.indices.contains(n) else { return }
            let f = all[n], name = Paths.name(f.path)
            icon(f.path, r, on, faded: false, isFolder: f.isFolder)
            if isNarrow {
                let dir = Paths.parent(f.path), inside = dir.hasPrefix(folder + "/") ? String(dir.dropFirst(folder.count + 1)) + "  ·  " : ""
                twoLines(name, f.note.isEmpty ? inside + Format.size(f.size) + (f.modified > 0 ? "  ·  " + Format.date(f.modified) : "") : f.note, r, on ? .white : Theme.text, on ? soft : f.note.isEmpty ? Theme.dim : Theme.match)
                return
            }
            let space = r.width - 68, w = min(textWidth(name, Theme.name) + 6, space * (f.note.isEmpty ? 0.55 : 0.4))
            drawText(name, in: NSRect(x: 68, y: r.minY, width: w, height: r.height), font: Theme.name, color: on ? .white : Theme.text, mode: .byTruncatingMiddle)
            let info = f.modified > 0 ? Format.size(f.size) + "   " + Format.date(f.modified) : Format.size(f.size), iw = f.note.isEmpty ? min(190, space * 0.4) : 0
            let dir = Paths.parent(f.path), inside = dir.hasPrefix(folder + "/") ? String(dir.dropFirst(folder.count + 1)) : ""
            drawText(f.note.isEmpty ? inside : f.note, in: NSRect(x: 80 + w, y: r.minY, width: space - w - 26 - iw, height: r.height), font: Theme.small, color: f.note.isEmpty ? soft : on ? .white : Theme.match, mode: f.note.isEmpty ? .byTruncatingMiddle : .byTruncatingTail)
            if iw > 0 { drawText(info, in: NSRect(x: r.width - iw - 14, y: r.minY, width: iw, height: r.height), font: Theme.small, color: soft, align: .right) }
        }
    }
    private func icon(_ path: String, _ r: NSRect, _ on: Bool, faded: Bool, isFolder: Bool = false) {
        let i = isFolder ? Icons.shared.icon(path: path) : Icons.shared.icon(file: path)
        (on ? Glyphs.onSelection(i) : i).drawFitted(in: NSRect(x: 42, y: r.midY - 9, width: 18, height: 18), alpha: faded ? 0.5 : 1)
    }
}

extension Browser {
    func showAsk() {
        guard active.archive == nil, trashRoot == nil else { toast.show("Not in \(active.archive == nil ? "the Trash" : "an archive")"); return }
        // Open already, though the keyboard is in a pane.
        if let ask = tool as? AskView, focusedTool == nil { ask.take(); return }
        open(tool: AskView(self, folder: active.path, marked: []), .ask, beside: true)
    }
    func apply(_ changes: [AskChange], folders: [String], in root: String, then: @escaping (OperationResult) -> Void) {
        let moves = changes.map { (source: $0.source, target: $0.target) }
        active.clearMarks()
        operate(changes.isEmpty ? "Making folders in \(displayName(root))" : "Changing \(Format.count(changes.count, "file")) in \(displayName(root))", kind: .move, writes: changes.map(\.source) + changes.map { Paths.join(root, $0.target) } + folders.map { Paths.join(root, $0) }, destination: root) { p in
            FileOperations.reorganize(moves, folders: folders, in: root, progress: p)
        } done: { [weak self] r in
            guard let self else { return }
            self.record(changes.isEmpty ? "Made \(Format.count(folders.count, "folder"))" : "Changed \(Format.count(Set(r.produced).subtracting(folders.map { Paths.join(root, $0) }).count, "file")) in \(self.displayName(root))", r)
            then(r)
        }
    }
}
