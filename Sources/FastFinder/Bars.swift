import AppKit
import FastFinderCore

/// Brief result or live progress, floating near the bottom.
final class ToastView: DrawnView {
    private var text = "", hint = "", isError = false
    private(set) var fraction: Double?
    private var hideAt: DispatchWorkItem?
    /// The hint works as a button.
    var onHint: ((String) -> Void)?
    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        shadow = NSShadow()
        layer?.shadowOpacity = 0.35
        layer?.shadowRadius = 16
        layer?.shadowOffset = CGSize(width: 0, height: -6)
        onDraw = { [weak self] in self?.paint($0) }
        onClick = { [weak self] p in
            guard let self else { return }
            self.isHidden = true
            let w = textWidth(self.hint, Theme.small)
            if !self.hint.isEmpty, let key = hintKey(at: p.x, in: self.hint, from: self.bounds.width - w - 18, font: Theme.small, separator: "   ") { self.onHint?(key) }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// `seconds` nil keeps it up until replaced.
    func show(_ text: String, hint: String = "", error: Bool = false, fraction: Double? = nil, seconds: Double? = 3.5) {
        self.text = text; self.hint = hint; isError = error; self.fraction = fraction
        hideAt?.cancel()
        if let seconds {
            let work = DispatchWorkItem { [weak self] in self?.isHidden = true }
            hideAt = work
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
        isHidden = false
        superview?.needsLayout = true
        needsDisplay = true
        setAccessibilityLabel(text)
        if seconds != nil { NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: text]) }
    }
    var preferredWidth: CGFloat { textWidth(text, Theme.name) + (hint.isEmpty ? 0 : textWidth(hint, Theme.small) + 18) + 36 }
    private func paint(_ b: NSRect) {
        layer?.backgroundColor = Theme.panel.cgColor
        layer?.borderColor = (isError ? Theme.error : Theme.border).cgColor
        let hw = hint.isEmpty ? 0 : textWidth(hint, Theme.small) + 4
        drawText(text, in: NSRect(x: 16, y: 0, width: b.width - 32 - (hw > 0 ? hw + 14 : 0), height: b.height), font: Theme.name, color: isError ? Theme.error : Theme.text, mode: .byTruncatingMiddle)
        if hw > 0 { drawText(hint, in: NSRect(x: b.width - hw - 14, y: 0, width: hw, height: b.height), font: Theme.small, color: Theme.dim) }
        if let fraction { Theme.cursor.setFill(); NSRect(x: 0, y: b.height - 3, width: b.width * fraction, height: 3).fill() }
    }
}

/// Runs one shell command at a time in the active pane's folder.
final class CommandLineView: NSView, NSTextFieldDelegate {
    override var isFlipped: Bool { true }
    let field = KeyField.plain(font: Theme.mono)
    private let output = NSTextView(), scroll = NSScrollView(), prompt = DrawnView()
    private var process: Process?
    private var historyAt = 0
    private var endedWithoutNewline = false
    var onClose: (() -> Void)?
    var onChangeFolder: ((String) -> Void)?
    var onFinished: (() -> Void)?
    var onLayoutChange: (() -> Void)?
    var path = "" { didSet { prompt.needsDisplay = true; needsLayout = true } }
    var hasOutput: Bool { !output.string.isEmpty }
    var height: CGFloat { hasOutput ? 190 : 34 }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        output.isEditable = false
        output.font = Theme.mono
        output.textColor = Theme.text
        output.drawsBackground = false
        output.textContainerInset = NSSize(width: 9, height: 6)
        output.autoresizingMask = [.width]
        scroll.documentView = output
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        field.delegate = self
        field.placeholderString = "Type a command, ↑ for history, ⌘L to close"
        prompt.onDraw = { [weak self] b in
            guard let self else { return }
            drawText(Paths.abbreviate(self.path, home: Store.home) + " ❯", in: b, font: Theme.mono, color: Theme.match, mode: .byTruncatingHead)
        }
        [scroll, prompt, field].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        Theme.background.setFill(); bounds.fill()
        Theme.border.setFill(); NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
    override func layout() {
        super.layout()
        let y = bounds.height - 34
        scroll.frame = NSRect(x: 0, y: 1, width: bounds.width, height: max(0, y - 1))
        let w = min(textWidth(Paths.abbreviate(path, home: Store.home) + " ❯", Theme.mono) + 4, bounds.width * 0.5)
        prompt.frame = NSRect(x: 14, y: y, width: w, height: 34)
        field.frame = NSRect(x: 14 + w + 4, y: y + 9, width: bounds.width - w - 32, height: 17)
    }
    func open() {
        isHidden = false
        historyAt = Store.shared.state.commands.count
        window?.makeFirstResponder(field)
    }
    /// Keeps any output, and lets a running command carry on, for the next time it opens.
    func hide() {
        // Let go of the keyboard first, or AppKit hands it to whichever pane it likes.
        window?.makeFirstResponder(nil)
        isHidden = true
        onClose?()
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        let history = Store.shared.state.commands
        switch sel {
        case #selector(insertNewline(_:)): run(field.stringValue)
        case #selector(cancelOperation(_:)):
            if let process { process.interrupt() } else { output.string = ""; hide() }
        case #selector(moveUp(_:)), #selector(moveDown(_:)):
            historyAt = max(0, min(history.count, historyAt + (sel == #selector(moveUp(_:)) ? -1 : 1)))
            field.stringValue = historyAt < history.count ? history[historyAt] : ""
            field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        case #selector(insertTab(_:)): onClose?()
        default: return false
        }
        return true
    }
    private func run(_ raw: String) {
        let command = raw.trimmingCharacters(in: .whitespaces)
        guard !command.isEmpty else { return }
        guard process == nil else { NSSound.beep(); return }
        Store.shared.state.commands.removeAll { $0 == command }
        Store.shared.state.commands.append(command)
        Store.shared.state.commands = Array(Store.shared.state.commands.suffix(200))
        Store.shared.save()
        historyAt = Store.shared.state.commands.count
        field.stringValue = ""
        // A plain cd moves the pane instead of a shell that is about to exit.
        if command == "cd" || (command.hasPrefix("cd ") && command.rangeOfCharacter(from: CharacterSet(charactersIn: ";&|$`*")) == nil) {
            var to = command.dropFirst(2).trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'")).replacingOccurrences(of: "\\ ", with: " ")
            if to.isEmpty { to = Store.home }
            let full = Paths.normalize(to.hasPrefix("/") || to.hasPrefix("~") ? to : Paths.join(path, to))
            Paths.isDirectory(full) ? onChangeFolder?(full) : append("cd: no such folder: \(to)\n")
            return
        }
        append("❯ \(command)\n")
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", command]
        p.currentDirectoryURL = URL(fileURLWithPath: path)
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async { self?.append(text) }
        }
        p.terminationHandler = { [weak self] p in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                guard let self else { return }
                self.process = nil
                if p.terminationReason == .uncaughtSignal { self.append("Stopped\n") }
                else if p.terminationStatus != 0 { self.append("Exit code \(p.terminationStatus)\n") }
                self.onFinished?()
            }
        }
        do { try p.run(); process = p } catch { append(error.localizedDescription + "\n") }
    }
    private func append(_ s: String) {
        let clean = s.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
        let had = hasOutput
        output.textStorage?.append(NSAttributedString(string: clean, attributes: [.font: Theme.mono, .foregroundColor: Theme.text]))
        if let t = output.textStorage, t.length > 300_000 { t.deleteCharacters(in: NSRange(location: 0, length: t.length - 200_000)) }
        output.scrollToEndOfDocument(nil)
        if !had { onLayoutChange?() }
    }
    func stop() { process?.terminate() }
}
