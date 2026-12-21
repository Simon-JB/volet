import AppKit
import FastFinderCore

/// The Trash, servers and new files.
extension Browser {
    // MARK: Trash

    var trashRoot: String? { Trash.root(of: active.path) }

    func openTrash(_ folder: String = Trash.folder) {
        if Trash.replacement != nil { mkdir(folder, 0o700) }
        active.navigate(folder)
        active.focus()
    }

    func origin(inTrash path: String) -> String? {
        guard let root = Trash.root(of: path), path != root else { return nil }
        // Something inside a trashed folder goes back inside it.
        let rest = path.dropFirst(root.count + 1), name = String(rest.prefix { $0 != "/" }), top = Paths.join(root, name)
        let from = store.state.trashNotes?.origin(top) ?? finderOrigins[root]?[name]
        return from.map { $0 + rest.dropFirst(name.count) }
    }
    /// Reads Finder's notes again whenever a Trash is shown.
    func loadOrigins(_ root: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            let o = Trash.origins(in: root)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.finderOrigins[root] != o else { return }
                self.finderOrigins[root] = o
                self.panes.forEach { $0.redraw() }
                self.preview?.follow(force: true)
            }
        }
    }
    func findOtherTrashes() {
        guard !Access.isHeld else { return }
        let drives = Servers.shared.drives
        DispatchQueue.global(qos: .utility).async {
            let found = Trash.others(volumes: drives)
            DispatchQueue.main.async { [weak self] in self?.otherTrashes = found }
        }
    }

    func putBack() {
        let t = active.targets
        guard !t.isEmpty else { NSSound.beep(); return }
        let known = t.compactMap { p in origin(inTrash: p).map { (inTrash: p, original: $0) } }
        guard !known.isEmpty else {
            toast.show("macOS didn’t note where \(t.count == 1 ? "this" : "these") came from", hint: "choose a folder", seconds: 5)
            showDestination(.move)
            return
        }
        active.clearMarks()
        operate("Putting back \(Format.items(known.map(\.original)))", kind: .move, writes: known.map(\.inTrash) + known.map(\.original)) { p in FileOperations.putBack(known, progress: p) } done: { r in
            let to = r.produced.first.map { self.active.title(Paths.parent($0)) } ?? ""
            self.record("Put back \(Format.items(r.produced))" + (r.produced.count == 1 ? " in \(to)" : ""), r)
            if known.count < t.count { self.toast.show("\(Format.count(t.count - known.count, "item")) stayed: macOS didn’t note where they came from", hint: "\(Action.moveTo.shortcut) move", seconds: 6) }
        }
    }

    func deleteTargets() {
        let t = active.targets
        guard trashRoot != nil, !t.isEmpty else { NSSound.beep(); return }
        confirmDelete(t, "Delete \(Format.items(t)) for good?")
    }
    func emptyTrash() {
        let root = trashRoot ?? Trash.folder, name = active.title(root)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try DirectoryLoader.load(root).filter { $0.name != ".DS_Store" } }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isTyping else { return }
                switch result {
                case .success(let items) where items.isEmpty: self.toast.show("The Trash is already empty", seconds: 2)
                case .success(let items): self.confirmDelete(items.map { Paths.join(root, $0.name) }, "Empty the \(name)? \(Format.count(items.count, "item")) will be deleted for good.")
                case .failure(let e):
                    if (e as? FileError)?.isPermission == true { self.openTrash(root) } else { self.toast.show("The Trash is already empty", seconds: 2) }
                }
            }
        }
    }
    /// The safe answer comes first, so a stray ↩ does nothing.
    private func confirmDelete(_ paths: [String], _ question: String, onServer: Bool = false) {
        let choices = [("Keep", "Nothing is deleted", {}),
                       ("Delete for good", "This can’t be undone", { [unowned self] in
                           active.clearMarks()
                           operate("Deleting \(Format.items(paths))", writes: paths, heavy: true) { p in FileOperations.deleteForGood(paths, onServer: onServer, progress: p) } done: { r in
                               if !r.produced.isEmpty { self.toast.show(r.cancelled ? "Stopped after deleting \(Format.items(r.produced))" : "Deleted \(Format.items(r.produced)) for good", seconds: 3) }
                           }
                       } as () -> Void)]
        palette.show(PaletteConfig(label: question, placeholder: "Choose, or type d to delete", hint: "↩ choose     esc keep", empty: "Type k or d") { text in
            let q = TextKey.fold(text.trimmingCharacters(in: .whitespaces))
            return choices.filter { q.isEmpty || TextKey.fold($0.0).starts(with: q) }.map { PaletteItem(title: $0.0, detail: $0.1, run: $0.2) }
        })
    }
    /// Most servers have no Trash. Rather than fail, asks.
    func offerDelete(onServer paths: [String]) {
        guard !paths.isEmpty else { return }
        confirmDelete(paths, "This server has no Trash. Delete \(Format.items(paths)) for good?", onServer: true)
    }

    // MARK: Servers

    func watchServers() {
        let s = Servers.shared
        s.folders.isShown = { [weak self] p in self?.panes.contains { $0.path == p } ?? false }
        s.folders.onEvent = { [weak self] path, event in
            for p in self?.panes ?? [] where p.path == path && p.archive == nil { p.remoteEvent(event) }
        }
        s.onChange = { [weak self] gone in
            guard let self else { return }
            for p in self.panes where gone.contains(where: { p.path == $0.path || p.path.hasPrefix($0.path + "/") }) { p.reload() }
            self.sidebar.reload()
            self.findOtherTrashes()
        }
        // Servers don't announce changes, so what's on screen is read again now and then: less often
        // where it takes long, and not while another app is in front.
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.refreshServers(olderThan: 15) }
        t.tolerance = 2
        RunLoop.main.add(t, forMode: .common)
    }
    func refreshServers(olderThan age: TimeInterval) {
        guard NSApp.isActive, !Servers.shared.mounts.isEmpty else { return }
        let f = Servers.shared.folders
        for p in panes where !p.isHidden && p.archive == nil {
            guard let m = Servers.shared.mount(of: p.path), let l = f.listing(p.path), f.progress(p.path) == nil, -l.loaded.timeIntervalSinceNow > max(age, l.took * 20) else { continue }
            // Quietly: no loading bar for something nobody asked for.
            f.load(p.path, server: m.path)
        }
    }

    /// Disks compared without asking a server anything.
    static func crossesDisks(_ sources: [String], _ dir: String) -> Bool {
        let to = Servers.shared.mount(of: dir), from = sources.map(Servers.shared.mount)
        if to == nil, from.allSatisfy({ $0 == nil }) { return FileOperations.crossesDisks(sources, dir) }
        return from.contains { $0 != to }
    }

    /// Runs once the folder can be opened, connecting first when it's on a server used before.
    func whenReachable(_ path: String, _ then: @escaping (String) -> Void) {
        if let s = Servers.shared.away(path) { connect(s.url, inside: s.mount.map { String(path.dropFirst($0.count)) } ?? "", then); return }
        guard Servers.shared.mount(of: path) != nil || Paths.isDirectory(path) || Archive.locate(path) != nil else {
            store.state.frecency.forget(path)
            toast.show("“\(Paths.name(path))” no longer exists", error: true)
            sidebar.reload()
            return
        }
        then(path)
    }
    func paneReconnect(_ pane: PaneView, _ server: SavedServer) { whenReachable(pane.path) { [weak pane] p in pane?.navigate(p); pane?.reload() } }

    func connect(_ address: String, inside: String = "", _ then: @escaping (String) -> Void) {
        toast.show("Connecting to \(Servers.title(address))…", hint: "⌘. cancel", seconds: nil)
        Servers.shared.connect(address) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let path):
                self.toast.show("Connected to “\(Paths.name(path))”", seconds: 2)
                then(path + inside)
            case .failure(let e):
                if (e as? Servers.Problem)?.isCancelled == true { self.toast.show("Not connected", seconds: 1.5) } else { self.toast.show(e.localizedDescription, error: true, seconds: 7) }
            }
            self.sidebar.reload()
        }
    }
    func serverItem(_ title: String, _ address: String, _ detail: String, mounted: String? = nil) -> PaletteItem {
        let pane = active, other = self.other
        func open(_ p: PaneView) { if let mounted { p.navigate(mounted); p.focus() } else { connect(address) { p.navigate($0) } } }
        return PaletteItem(title: title, detail: detail, icon: Icons.server, shortcut: mounted == nil ? "" : "connected", run: { open(pane) }, alternate: { open(other) }, id: "server:" + address)
    }
    /// Servers used before or connected now.
    func serverItems(_ query: String) -> [PaletteItem] {
        let s = Servers.shared, tokens = Matcher.tokens(query), away = s.saved.filter { v in !s.mounts.contains { $0.path == v.mount } }
        let all = s.mounts.map { m in serverItem(m.name, m.path, m.from, mounted: m.path) } + away.map { serverItem($0.name, $0.url, $0.url) }
        return all.filter { i in tokens.allSatisfy { Matcher.score($0, TextKey.fold(i.title)) != nil || Matcher.score($0, TextKey.fold(i.detail)) != nil } }
    }
    static func looksLikeServer(_ text: String) -> Bool { text.contains("://") || text.hasPrefix("\\\\") || text.hasPrefix("//") }
    func addressItem(_ text: String) -> PaletteItem? { Servers.address(text).map { serverItem("Connect to \(Servers.title($0))", $0, $0) } }

    func showConnect() {
        let s = Servers.shared
        Access.noteAsked(Access.network)
        s.look { [weak self] in self?.palette.refresh(live: true) }
        var config = PaletteConfig(label: "Connect to a server", placeholder: "Name or address, such as nas.local or smb://nas/photos", hint: "↩ connect     ⌘↩ in other pane     esc cancel") { [unowned self] text in
            let typed = text.trimmingCharacters(in: .whitespaces), known = serverItems(typed)
            let near = s.nearby.filter { typed.isEmpty || Matcher.score(TextKey.fold(typed), TextKey.fold($0.name)) != nil }.map { serverItem($0.name, $0.address, "Nearby") }
            // A full address is meant as typed; a plain word is more likely the name of one in the list.
            let direct = typed.isEmpty ? [] : addressItem(typed).map { [$0] } ?? []
            return Self.looksLikeServer(typed) || typed.contains(".") ? direct + known + near : known + near + direct
        }
        config.status = { s.nearby.isEmpty ? "Looking for servers nearby…" : "" }
        config.emptyText = { $0.isEmpty ? "Servers you use or that are nearby show up here" : $0.contains("://") ? "That kind of address isn’t supported: use smb, afp, nfs, http or https" : "Type a name or address" }
        config.onClose = { s.stopLooking() }
        palette.show(config)
    }

    /// The drive or server the pane is on, or a choice when it's on this Mac's own disk.
    func ejectCurrent() {
        let s = Servers.shared, all = s.mounts.map(\.path) + s.drives, here = active.path
        if let one = all.first(where: { here == $0 || here.hasPrefix($0 + "/") }) { eject(one); return }
        guard !all.isEmpty else { toast.show("No drive or server to eject"); return }
        palette.show(PaletteConfig(label: "Eject or disconnect", placeholder: "Drive or server", hint: "↩ eject     esc cancel") { [unowned self] text in
            all.filter { p in Matcher.tokens(text).allSatisfy { Matcher.score($0, TextKey.fold(Paths.name(p))) != nil } }
                .map { p in PaletteItem(title: Paths.name(p), detail: s.mount(of: p)?.from ?? "", icon: Icons.shared.icon(path: p)) { self.eject(p) } }
        })
    }

    // MARK: New file

    func showNewFile() {
        let pane = active, dir = active.path, clip = Self.clipboard()
        func create(_ name: String, _ data: Data?, open: Bool) {
            operate("Creating file", writes: [Paths.normalize(Paths.join(dir, name))]) { _ in
                do { return try FileOperations.makeFile(name, contents: data ?? Self.blank(name), in: dir) } catch { var r = OperationResult(); r.errors = [error.localizedDescription]; return r }
            } done: { r in
                guard let made = r.produced.first else { return }
                if pane.path == dir { pane.reload(select: Paths.name(made)) }
                self.record("Created “\(Paths.name(name))”", r)
                if open { NSWorkspace.shared.open(URL(fileURLWithPath: Paths.join(dir, name))) }
            }
        }
        func item(_ title: String, _ name: String, _ detail: String, _ data: Data? = nil) -> PaletteItem {
            PaletteItem(title: title, detail: detail, icon: NSWorkspace.shared.icon(for: .init(filenameExtension: (name as NSString).pathExtension) ?? .data),
                        run: { create(name, data, open: false) }, alternate: { create(name, data, open: true) })
        }
        palette.show(PaletteConfig(label: "New file in \(pane.title(dir))", placeholder: "Name, such as notes.md (a/b/c.txt makes the folders too)", hint: "↩ create     ⌘↩ create and open     esc cancel", empty: "Type a name") { text in
            let name = text.trimmingCharacters(in: .whitespaces)
            if name.isEmpty {
                // The date keeps names apart.
                return clip.map { [item("New \($0.what) file from the clipboard", "Clipboard \(Self.stamp()).\($0.ext)", $0.about, $0.data)] } ?? []
            }
            guard !name.hasSuffix("/") else { return [] }
            let ext = (Paths.name(name) as NSString).pathExtension
            var out = [ext.isEmpty && !Paths.name(name).hasPrefix(".") ? item("Create “\(name).txt”", name + ".txt", "Empty text file") : item("Create “\(name)”", name, Self.sealed.contains(ext.lowercased()) ? "Empty: apps may refuse to open it" : "Empty file")]
            if let clip {
                let full = ext.isEmpty ? name + "." + clip.ext : name
                // An image under a text name, or the reverse, would be a broken file.
                if clip.ext == "txt" ? !Self.sealed.contains(ext.lowercased()) : ext.isEmpty || ext.lowercased() == clip.ext { out.append(item("Create “\(full)” from the clipboard", full, clip.about, clip.data)) }
            }
            if ext.isEmpty { out.append(item("Create “\(name)”", name, "Empty, without an extension")) }
            return out
        })
    }
    /// Kinds that can't be a plain empty or text file.
    private static let sealed: Set<String> = ["pdf", "png", "jpg", "jpeg", "gif", "heic", "tiff", "zip", "xlsx", "pptx", "doc", "xls", "ppt", "pages", "numbers", "key", "mp3", "mp4", "mov", "wav"]
    /// Word and rich text need something inside to open, even when blank.
    private static func blank(_ name: String) -> Data {
        let kinds: [String: NSAttributedString.DocumentType] = ["docx": .officeOpenXML, "rtf": .rtf, "odt": .openDocument]
        guard let kind = kinds[(name as NSString).pathExtension.lowercased()] else { return Data() }
        return (try? NSAttributedString(string: "").data(from: NSRange(location: 0, length: 0), documentAttributes: [.documentType: kind])) ?? Data()
    }
    private static func stamp() -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return f.string(from: Date())
    }
    private static func clipboard() -> (what: String, ext: String, about: String, data: Data)? {
        let board = NSPasteboard.general
        // Copied files are pasted, not turned into a file listing them.
        if board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) { return nil }
        if let t = board.string(forType: .string), !t.isEmpty {
            let first = t.split(whereSeparator: \.isNewline).first.map { String($0.prefix(60)) } ?? ""
            return ("text", "txt", "“\(first.trimmingCharacters(in: .whitespaces))”", Data(t.utf8))
        }
        let png = board.data(forType: .png) ?? board.data(forType: .tiff).flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
        return png.map { ("image", "png", "Image, \(Format.size(Int64($0.count)))", $0) }
    }
}
