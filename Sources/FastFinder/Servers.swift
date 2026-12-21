import AppKit
import FastFinderCore
import NetFS
import Network

/// A server used before, so it can be offered again and reconnected when one of its folders is opened.
struct SavedServer: Codable, Equatable {
    var url: String, name: String
    /// Where it was last mounted.
    var mount: String?
}

/// Network drives. Everything here works from macOS's own list of mounted disks, which answers at once
/// even when a server doesn't.
final class Servers {
    static let shared = Servers()
    struct Mount: Equatable { let path: String, from: String, type: String; var name: String { Paths.name(path) } }

    let folders = RemoteFolders()
    /// Servers now mounted, and other disks shown in Finder.
    private(set) var mounts: [Mount] = [], drives: [String] = []
    /// Mounted disks changed; gives the servers that went away.
    var onChange: ((_ gone: [Mount]) -> Void)?
    private var found: [String] = [], browser: NWBrowser?
    private(set) var connecting: String?
    private var request: AsyncRequestID?, attempt = 0

    private init() {
        refresh()
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        }
    }

    func refresh() {
        let n = getfsstat(nil, 0, MNT_NOWAIT)
        guard n > 0 else { return }
        var list = Array(repeating: statfs(), count: Int(n) + 8)
        let got = getfsstat(&list, Int32(list.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        func text<T>(_ t: T) -> String { withUnsafeBytes(of: t) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
        var remote: [Mount] = [], local: [String] = []
        for fs in list.prefix(Int(max(0, got))) {
            let path = text(fs.f_mntonname), type = text(fs.f_fstypename)
            guard path != "/", type != "autofs", type != "devfs" else { continue }
            if fs.f_flags & UInt32(MNT_LOCAL) == 0 { remote.append(Mount(path: path, from: text(fs.f_mntfromname), type: type)) }
            else if fs.f_flags & UInt32(MNT_DONTBROWSE) == 0, path.hasPrefix("/Volumes/") { local.append(path) }
        }
        let gone = mounts.filter { !remote.contains($0) }
        mounts = remote
        drives = local
        for m in gone { folders.forget(server: m.path) }
        onChange?(gone)
    }

    /// The server a path is on. Compares text only, so it never waits.
    func mount(of path: String) -> Mount? {
        guard !mounts.isEmpty else { return nil }
        return mounts.filter { path == $0.path || path.hasPrefix($0.path + "/") }.max { $0.path.count < $1.path.count }
    }

    // MARK: Servers used before

    var saved: [SavedServer] { Store.shared.state.servers ?? [] }
    /// A server not connected now, that a path was on.
    func away(_ path: String) -> SavedServer? {
        guard mount(of: path) == nil, path.hasPrefix("/Volumes/") else { return nil }
        let hit = saved.first { s in s.mount.map { path == $0 || path.hasPrefix($0 + "/") } ?? false }
        // Something else may be mounted there by now.
        return hit.flatMap { h in drives.contains(h.mount ?? "") ? nil : h }
    }
    /// Remembers a server opened here, including one connected from Finder.
    func used(_ m: Mount) {
        let known = saved.first { $0.mount == m.path }
        var url = known?.url
        if url == nil {
            if m.type == "smbfs", m.from.hasPrefix("//") { url = "smb:" + m.from }
            else if m.type == "nfs", let i = m.from.firstIndex(of: ":") { url = "nfs://" + m.from[..<i] + m.from[m.from.index(after: i)...] }
            else if m.type == "webdav" { url = m.from }
        }
        if let url { remember(url, name: m.name, mount: m.path) }
    }
    private func remember(_ url: String, name: String, mount: String) {
        var all = saved
        let new = SavedServer(url: Self.withoutPassword(url), name: name, mount: mount)
        if all.first == new { return }
        all.removeAll { $0.url == new.url || $0.mount == mount }
        all.insert(new, at: 0)
        Store.shared.state.servers = Array(all.prefix(20))
        Store.shared.save()
    }
    func forget(_ url: String) {
        Store.shared.state.servers = saved.filter { $0.url != url }
        Store.shared.save()
        onChange?([])
    }

    // MARK: Addresses

    /// A full address from what was typed: “nas.local/media” means smb://nas.local/media.
    static func address(_ text: String) -> String? {
        var t = text.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("\\\\") { t = "smb:" + t.replacingOccurrences(of: "\\", with: "/") }
        if t.hasPrefix("//") { t = "smb:" + t }
        if let r = t.range(of: "://") {
            var scheme = t[..<r.lowerBound].lowercased()
            if scheme == "cifs" { scheme = "smb" }
            guard ["smb", "afp", "nfs", "http", "https"].contains(scheme) else { return nil }
            t = scheme + "://" + t[r.upperBound...]
        } else { t = "smb://" + t }
        guard let u = url(t), u.host?.isEmpty == false else { return nil }
        return t
    }
    static func url(_ s: String) -> URL? { URL(string: s) ?? s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)) }
    private static func withoutPassword(_ s: String) -> String {
        guard let u = url(s), var c = URLComponents(url: u, resolvingAgainstBaseURL: false), c.password != nil else { return s }
        c.password = nil
        return c.string ?? s
    }
    /// “nas › media”, for showing.
    static func title(_ s: String) -> String {
        guard let u = url(s), let host = u.host else { return s }
        let path = u.path.split(separator: "/").joined(separator: "/")
        return host.replacingOccurrences(of: "._smb._tcp.local", with: "") + (path.isEmpty ? "" : " › " + path)
    }

    // MARK: Connecting

    /// macOS asks for the name and password, and for which shared folder, in its own window. It also
    /// keeps the password if asked to; this app never sees it.
    func connect(_ address: String, done: @escaping (Result<String, Error>) -> Void) {
        guard let url = Self.url(address) else { done(.failure(FileError(EINVAL, address))); return }
        cancel()
        attempt += 1
        let mine = attempt, before = Set(mounts.map(\.path))
        connecting = address
        let ui = NSMutableDictionary(dictionary: [kNAUIOptionKey: kNAUIOptionAllowUI])
        if ["localhost", "127.0.0.1"].contains(url.host ?? "") { ui[kNetFSAllowLoopbackKey] = true }
        let status = NetFSMountURLAsync(url as CFURL, nil, nil, nil, ui, nil, &request, .main) { [weak self] status, _, points in
            guard let self, self.attempt == mine else { return }
            self.connecting = nil
            self.request = nil
            self.refresh()
            let given = (points as? [String])?.first
            // Already connected is fine too.
            let path = given ?? (status == EEXIST ? self.mounts.first { Self.sameServer($0.from, url) }?.path : nil) ?? self.mounts.first { !before.contains($0.path) }?.path
            if let path, status == 0 || status == EEXIST {
                self.remember(address, name: Paths.name(path), mount: path)
                done(.success(path))
            } else { done(.failure(Problem(status, Self.title(address)))) }
        }
        if status != 0 { connecting = nil; request = nil; done(.failure(Problem(status, Self.title(address)))) }
    }
    func cancel() {
        attempt += 1
        if let r = request { NetFSMountURLCancel(r) }
        request = nil
        connecting = nil
    }
    private static func sameServer(_ from: String, _ url: URL) -> Bool {
        guard let host = url.host else { return false }
        let share = url.path.split(separator: "/").first.map(String.init)
        return from.contains(host) && (share.map { from.hasSuffix("/" + $0) } ?? true)
    }
    struct Problem: LocalizedError {
        let code: Int32, name: String
        init(_ c: Int32, _ n: String) { code = c; name = n }
        var isCancelled: Bool { code == ECANCELED || code == -128 }
        var errorDescription: String? {
            switch code {
            case ENOENT, EHOSTUNREACH, ENETUNREACH, EHOSTDOWN, -6600, -6003: return "“\(name)” can’t be found. Check the address and the network."
            case ETIMEDOUT: return "“\(name)” didn’t answer in time"
            case ECONNREFUSED: return "“\(name)” refused the connection"
            case EAUTH, EPERM, EACCES, -5045, -5023: return "“\(name)” didn’t accept that name or password"
            default: return "Couldn’t connect to “\(name)” (error \(code))"
            }
        }
    }

    // MARK: Servers nearby

    /// Looks for Macs and network drives announcing themselves, only while the panel is open.
    func look(_ changed: @escaping () -> Void) {
        found = []
        let b = NWBrowser(for: .bonjour(type: "_smb._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            self?.found = results.compactMap { if case .service(let name, _, _, _) = $0.endpoint { return name } else { return nil } }.sorted()
            changed()
        }
        b.start(queue: .main)
        browser = b
    }
    func stopLooking() { browser?.cancel(); browser = nil }
    var nearby: [(name: String, address: String)] {
        let mine = Host.current().localizedName
        return found.filter { $0 != mine }.map { ($0, "smb://" + ($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-"))) ?? $0) + "._smb._tcp.local") }
    }
}

/// A line that slides along under the column headers while a folder is still loading.
final class LoadingBar: NSView {
    private let line = CALayer()
    private var delay: DispatchWorkItem?
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(line)
        isHidden = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Waits a moment before showing, so that quick loads don't flash.
    var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            delay?.cancel()
            guard isOn else { isHidden = true; line.removeAllAnimations(); return }
            let work = DispatchWorkItem { [weak self] in self?.isHidden = false; self?.run() }
            delay = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
        }
    }
    override func layout() { super.layout(); if !isHidden { run() } }
    private func run() {
        let w = bounds.width * 0.3
        effectiveAppearance.performAsCurrentDrawingAppearance { line.backgroundColor = Theme.cursor.cgColor }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        line.frame = CGRect(x: -w, y: 0, width: w, height: bounds.height)
        CATransaction.commit()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { line.frame = bounds; line.opacity = 0.5; return }
        let a = CABasicAnimation(keyPath: "position.x")
        a.fromValue = -w / 2; a.toValue = bounds.width + w / 2
        a.duration = 1.1; a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        line.add(a, forKey: "slide")
    }
}
