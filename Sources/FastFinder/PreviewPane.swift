import AppKit
import FastFinderCore
import Quartz

/// Quick Look or information, embedded beside a pane. It never takes the keyboard: it follows the
/// cursor and marks of the pane it belongs to, so the arrow keys keep working in the list.
final class PreviewPane: NSView {
    enum Mode { case preview, info }
    var mode: Mode { didSet { if mode != oldValue { shown = ""; modeChanged(); follow() } } }
    weak var host: Browser? { didSet { info.host = host } }
    private let info = InfoView()
    override var isFlipped: Bool { true }
    private(set) weak var source: PaneView?
    private let header = DrawnView(), status = DrawnView()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let quickLook = QLPreviewView(frame: .zero, style: .normal)!
    private var item: FileItem?
    private var shown = ""
    var onClose: (() -> Void)?
    private var pending: DispatchWorkItem?

    init(source: PaneView, mode: Mode) {
        self.source = source
        self.mode = mode
        super.init(frame: .zero)
        quickLook.autostarts = false
        message.alignment = .center
        message.textColor = Theme.dim
        message.font = Theme.name
        message.isSelectable = false
        [quickLook, info, message, header, status].forEach(addSubview)
        header.onDraw = { [weak self] b in
            Theme.background.setFill(); b.fill()
            Theme.border.setFill(); NSRect(x: 0, y: b.height - 1, width: b.width, height: 1).fill()
            let hint = "⌘← close", w = textWidth(hint, Theme.small) + 4
            drawText(self?.mode == .info ? "Info" : self?.item?.name ?? "Preview", in: NSRect(x: 14, y: 0, width: b.width - w - 36, height: b.height), font: Theme.nameBold, color: Theme.text, mode: .byTruncatingMiddle)
            drawText(hint, in: NSRect(x: b.width - w - 12, y: 0, width: w, height: b.height), font: Theme.small, color: Theme.dim, align: .right)
        }
        header.onClick = { [weak self] p in if let self, p.x > self.header.bounds.width - 80 { self.onClose?() } }
        status.onDraw = { [weak self] b in
            Theme.chrome.setFill(); b.fill()
            Theme.border.setFill(); NSRect(x: 0, y: 0, width: b.width, height: 1).fill()
            guard let self else { return }
            let other = self.mode == .info ? "⌘→ preview" : "\(Action.info.shortcut) info", ow = textWidth(other, Theme.small) + 4
            let offers = self.mode == .preview || self.source?.current.map { self.source?.canEnter($0) == false } ?? false
            if offers { drawText(other, in: NSRect(x: b.width - ow - 12, y: 0, width: ow, height: b.height), font: Theme.small, color: Theme.dim, align: .right) }
            guard self.mode == .preview, let i = self.item else { return }
            let text = (i.isDirectory ? "" : Format.size(i.size) + "  ·  ") + "Modified " + Format.date(i.modified)
            drawText(text, in: NSRect(x: 14, y: 0, width: b.width - 34 - ow, height: b.height), font: Theme.small, color: Theme.dim)
        }
        status.onClick = { [weak self] p in
            guard let self, p.x > self.status.bounds.width - 90 else { return }
            self.mode = self.mode == .info ? .preview : .info
        }
        modeChanged()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func modeChanged() {
        setAccessibilityLabel(mode == .info ? "Info" : "Preview")
        info.isHidden = mode != .info
        if mode == .info { quickLook.isHidden = true; quickLook.previewItem = nil; message.isHidden = true; pending?.cancel() }
        header.needsDisplay = true
        status.needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.background.setFill(); bounds.fill()
    }
    override func layout() {
        super.layout()
        let w = bounds.width
        header.frame = NSRect(x: 0, y: 0, width: w, height: 32)
        status.frame = NSRect(x: 0, y: bounds.height - 26, width: w, height: 26)
        quickLook.frame = NSRect(x: 0, y: 32, width: w, height: max(0, bounds.height - 58))
        info.frame = quickLook.frame
        let lw = min(300, w - 40)
        message.frame = NSRect(x: (w - lw) / 2, y: bounds.height * 0.4, width: lw, height: 60)
        header.needsDisplay = true
        status.needsDisplay = true
    }

    /// Shows whatever the source pane's cursor is on. Holding an arrow key only loads the
    /// file you stop at.
    func follow(force: Bool = false) {
        guard let source else { return }
        if force { shown = "" }
        if mode == .info { followInfo(source); return }
        let path = source.currentPath ?? "", now = source.current
        let id = now.map { path + "|\($0.modified)|\($0.size)" } ?? ""
        guard id != shown else { return }
        let first = shown.isEmpty
        shown = id
        item = now
        header.needsDisplay = true
        status.needsDisplay = true
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.load(path, now) }
        pending = work
        if first { work.perform() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: work) }
    }

    private func followInfo(_ source: PaneView) {
        let items = source.targetItems
        let id = "\(source.path)|" + (items.count == 1 ? items[0].name : "\(items.count)") + "|\(items.reduce(0) { $0 &+ $1.name.hashValue &+ Int($1.modified) &+ $1.size.hashValue &+ ($1.isMeasured ? 1 : 0) })"
        guard id != shown else { return }
        shown = id
        item = source.current
        info.show(items, in: source.path, inArchive: source.archive != nil)
        status.needsDisplay = true
    }

    private func load(_ path: String, _ now: FileItem?) {
        // Previewing a cloud-only file downloads it, which shouldn't happen just by moving past.
        let cloud = now?.isDataless == true && now?.isDirectory == false
        message.stringValue = now == nil ? "Nothing selected" : cloud ? "This file is only in the cloud.\nPress Space to download and preview it." : ""
        if let now, message.stringValue.isEmpty, source?.archive != nil {
            if now.isBrowsable { message.stringValue = "Press ↩ to open this folder." }
            else if now.size > Unpacked.automatic, Unpacked.shared.known(path, now) == nil { message.stringValue = "\(Format.size(now.size)) inside an archive.\nPress ↩ to unpack and open it." }
            else {
                let id = shown
                Unpacked.shared.preview(path, now) { [weak self] copy, problem in
                    guard let self, self.shown == id else { return }
                    self.message.stringValue = problem ?? ""
                    self.show(copy)
                }
                return
            }
        }
        show(path)
    }
    private func show(_ path: String?) {
        message.isHidden = message.stringValue.isEmpty
        quickLook.isHidden = !message.isHidden
        quickLook.previewItem = message.isHidden ? path.map { URL(fileURLWithPath: $0) as NSURL } : nil
    }

    func shutDown() {
        pending?.cancel()
        quickLook.close()
        removeFromSuperview()
    }
}
