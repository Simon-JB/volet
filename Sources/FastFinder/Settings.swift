import AppKit
import Network
import FastFinderCore

/// What macOS lets the app see. macOS has no way to ask "would I be allowed?", only to try, and a first
/// try brings up its question. So a place is only tried once it's known to have been asked about.
enum Access {
    /// On during the welcome, so that macOS doesn't start asking before the app has said why.
    static var isHeld = false
    static let network = "network"
    /// Whether everything could be read when the app opened. Folder sizes go by this until the next launch.
    static let atLaunch = fullDisk()

    /// Tries places that only open with Full Disk Access. That never brings up a question, and lists the app
    /// in System Settings. Several, as macOS moves its own files around: one that is gone says nothing.
    static func fullDisk() -> Bool {
        [NSHomeDirectory() + "/.Trash", "/Library/Application Support/com.apple.TCC"].contains {
            guard let d = opendir($0) else { return false }
            closedir(d)
            return true
        }
    }
    /// Waits for the answer if macOS asks, so never on the main thread.
    static func canRead(_ dir: String) -> Bool {
        guard let d = opendir(dir) else { return errno == ENOENT }
        closedir(d)
        return true
    }
    static func wasAsked(_ place: String) -> Bool {
        let s = Store.shared.state
        return s.askedAccess?.contains(place) == true || (place == network ? s.servers?.isEmpty == false : s.frecency.entries[place] != nil)
    }
    static func noteAsked(_ place: String) {
        guard Store.shared.state.askedAccess?.contains(place) != true else { return }
        Store.shared.state.askedAccess = (Store.shared.state.askedAccess ?? []) + [place]
        Store.shared.save()
    }
    static func openSettings(_ page: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?" + page)!)
    }
}

/// Which permissions the app has, with buttons for the missing ones. Kept up to date between `start` and `stop`.
final class PermissionList: NSStackView {
    private enum Status { case checking, allowed, denied, notAsked, reopen }

    private final class Row: NSStackView {
        let icon = NSImageView(), note = NSTextField(wrappingLabelWithString: ""), button = NSButton(title: "", target: nil, action: nil)
        let name: String, detail: String, page: String
        /// Before anything was asked, a refusal is only the starting point.
        var isCalm = false { didSet { show() } }
        var onGrant: (() -> Void)?, onStatus: (() -> Void)?
        var status = Status.checking { didSet { if status != oldValue { show(); onStatus?() } } }

        init(_ name: String, _ detail: String, page: String) {
            self.name = name; self.detail = detail; self.page = page
            super.init(frame: .zero)
            let title = NSTextField(labelWithString: name)
            title.font = .systemFont(ofSize: 13, weight: .medium)
            note.font = .systemFont(ofSize: 11)
            note.textColor = .secondaryLabelColor
            note.isSelectable = false
            note.preferredMaxLayoutWidth = 290
            let text = NSStackView(views: [title, note])
            text.orientation = .vertical
            text.alignment = .leading
            text.spacing = 2
            button.bezelStyle = .rounded
            button.target = self
            button.action = #selector(grant)
            for v in [icon, text, NSView(), button] { addArrangedSubview(v) }
            spacing = 12
            alignment = .centerY
            NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 22), note.widthAnchor.constraint(equalToConstant: 290), widthAnchor.constraint(equalToConstant: 472)])
            button.setContentHuggingPriority(.required, for: .horizontal)
            show()
        }
        required init?(coder: NSCoder) { fatalError() }
        @objc private func grant() { onGrant?() }

        private func show() {
            let (symbol, color, word): (String, NSColor, String) = switch status {
            case .checking: ("ellipsis.circle", .tertiaryLabelColor, "Checking")
            case .allowed: ("checkmark.circle.fill", .systemGreen, "Allowed")
            case .denied where isCalm: ("circle.dashed", .secondaryLabelColor, "Not allowed yet")
            case .denied: ("exclamationmark.circle.fill", .systemOrange, "Not allowed")
            case .notAsked: ("questionmark.circle", .secondaryLabelColor, "Not asked yet")
            case .reopen: ("arrow.clockwise.circle.fill", .systemBlue, "Allowed, reopen the app")
            }
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: word)?.withSymbolConfiguration(.init(pointSize: 17, weight: .regular))
            icon.contentTintColor = color
            note.stringValue = status == .reopen ? "Allowed. Quit and reopen Volet to use it everywhere." : detail
            button.isHidden = status != .denied && status != .notAsked
            button.title = status == .denied ? "Open Settings…" : "Allow…"
            button.setAccessibilityLabel("\(button.title) \(name)")
        }
    }

    private let disk = Row("Full Disk Access", "Opens the Trash and every folder without asking each time, and includes your Library in folder sizes.", page: "Privacy_AllFiles")
    private let network = Row("Local Network", "Finds and opens servers and network drives near you.", page: "Privacy_LocalNetwork")
    private let folders: [(path: String, row: Row)] = ["Desktop", "Documents", "Downloads"].map { ($0, "Privacy_FilesAndFolders") }.map { name, page in
        (Paths.join(Store.home, name), Row(name, "Shows and organizes the files in this folder.", page: page))
    }
    private let withNetwork: Bool
    private var browser: NWBrowser?, timer: Timer?, waiting: Set<String> = []
    var onChange: (() -> Void)?
    /// Enough to show the user's own folders.
    var allowed: Bool { disk.status == .allowed || disk.status == .reopen || folders.allSatisfy { $0.row.status == .allowed } }
    var needsReopen: Bool { disk.status == .reopen }

    init(network withNetwork: Bool) {
        self.withNetwork = withNetwork
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 11
        for r in [disk] + folders.map(\.row) + (withNetwork ? [network] : []) {
            let line = NSBox()
            line.boxType = .separator
            line.widthAnchor.constraint(equalToConstant: 472).isActive = true
            addArrangedSubview(line)
            addArrangedSubview(r)
            r.onStatus = { [weak self] in self?.onChange?() }
        }
        disk.isCalm = !withNetwork
        disk.onGrant = { [disk] in Access.openSettings(disk.page) }
        network.onGrant = { [weak self] in
            guard let self else { return }
            if self.network.status == .denied { Access.openSettings(self.network.page) } else { Access.noteAsked(Access.network); self.checkNetwork() }
        }
        for (path, row) in folders {
            row.onGrant = { [weak self] in
                if row.status == .denied { Access.openSettings(row.page) } else { Access.noteAsked(path); self?.check() }
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func start() {
        check()
        if withNetwork { checkNetwork() }
        timer?.invalidate()
        // Answers are given in System Settings, which doesn't tell the app.
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.check() }
    }
    func stop() {
        timer?.invalidate(); timer = nil
        browser?.cancel(); browser = nil
    }

    private func check() {
        let all = Access.fullDisk()
        disk.status = !all ? .denied : Access.atLaunch ? .allowed : .reopen
        for (path, row) in folders {
            guard all || Access.wasAsked(path) else { row.status = .notAsked; continue }
            // One try at a time: it may be waiting for an answer.
            guard waiting.insert(path).inserted else { continue }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let ok = Access.canRead(path)
                DispatchQueue.main.async { self?.waiting.remove(path); row.status = ok ? .allowed : .denied }
            }
        }
    }

    /// Looking for servers is the only way to know. It says it can start even when refused, then changes its mind.
    private func checkNetwork() {
        browser?.cancel()
        browser = nil
        guard Access.wasAsked(Access.network) else { network.status = .notAsked; return }
        network.status = .checking
        let b = NWBrowser(for: .bonjour(type: "_smb._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] found, _ in if !found.isEmpty { self?.network.status = .allowed } }
        b.stateUpdateHandler = { [weak self, weak b] state in
            switch state {
            case .waiting(let e), .failed(let e): if case .dns(let code) = e, code == -65570 { self?.network.status = .denied }
            case .ready:
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    guard let self, let b, b === self.browser, case .ready = b.state else { return }
                    self.network.status = .allowed
                }
            default: break
            }
        }
        b.start(queue: .main)
        browser = b
    }
}

final class SettingsWindow: NSWindowController, NSWindowDelegate {
    private let permissions = PermissionList(network: true)

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 420), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        let title = NSTextField(labelWithString: "Permissions")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let note = NSTextField(wrappingLabelWithString: "macOS decides what each app may see. Full Disk Access covers all folders at once.")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.isSelectable = false
        note.preferredMaxLayoutWidth = 472
        let stack = NSStackView(views: [title, note, permissions])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 11
        stack.setCustomSpacing(4, after: title)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        window.contentView = stack
        window.setContentSize(stack.fittingSize)
        window.center()
    }
    required init?(coder: NSCoder) { fatalError() }

    func show() {
        permissions.start()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) { permissions.stop() }
}
