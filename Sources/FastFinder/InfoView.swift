import AppKit
import FastFinderCore
import ImageIO
import UniformTypeIdentifiers

/// What is known about the selected item, or about all marked ones together. What the list already
/// knows shows at once; the rest is read in the background.
final class InfoView: NSScrollView {
    struct Row { var key: String, value: String, run: (() -> Void)? = nil }
    struct Section { var title: String, rows: [Row] }
    private let page = DrawnView()
    private var heading = "", subheading = "", icon: NSImage?, sections: [Section] = []
    private var spots: [(NSRect, Row)] = []
    private var asked = 0
    weak var host: Browser?

    init() {
        super.init(frame: .zero)
        documentView = page
        drawsBackground = true
        backgroundColor = Theme.background
        hasVerticalScroller = true
        scrollerStyle = .overlay
        automaticallyAdjustsContentInsets = false
        page.onDraw = { [weak self] b in Theme.background.setFill(); b.fill(); _ = self?.paint(b.width, draw: true) }
        page.onClick = { [weak self] p in
            guard let self, let row = self.spots.first(where: { $0.0.contains(p) })?.1 else { return }
            if let run = row.run { run(); return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(row.value, forType: .string)
            self.host?.toast.show("Copied \(row.key.lowercased())", seconds: 1.5)
        }
        page.setAccessibilityElement(true)
        page.setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); fit() }
    private func fit() {
        let w = contentSize.width
        page.frame = NSRect(x: 0, y: 0, width: w, height: max(contentSize.height, paint(w, draw: false)))
        page.needsDisplay = true
    }

    static func isLocked(_ p: String) -> Bool { var st = stat(); return lstat(p, &st) == 0 && st.st_flags & UInt32(UF_IMMUTABLE) != 0 }

    // MARK: Contents

    func show(_ items: [FileItem], in dir: String, inArchive: Bool) {
        asked += 1
        guard let first = items.first else { heading = "Nothing selected"; subheading = ""; icon = nil; sections = []; update(); return }
        if items.count == 1 { showOne(first, Paths.join(dir, first.name), inArchive) } else { showMany(items, dir) }
        update()
        contentView.scroll(to: .zero)
    }
    private func update() {
        page.setAccessibilityLabel(([heading, subheading] + sections.flatMap { $0.rows.map { "\($0.key): \($0.value)" } }).joined(separator: ". "))
        fit()
    }

    private func showMany(_ items: [FileItem], _ dir: String) {
        let folders = items.filter(\.isBrowsable), files = items.count - folders.count, unsized = folders.filter { !$0.isMeasured }.count
        heading = Format.count(items.count, "item")
        subheading = [folders.isEmpty ? nil : Format.count(folders.count, "folder"), files == 0 ? nil : Format.count(files, "file")].compactMap { $0 }.joined(separator: ", ")
        icon = NSImage(named: NSImage.multipleDocumentsName)
        let total = items.reduce(Int64(0)) { $0 + $1.size }
        var size = [Row(key: "Total size", value: Self.exact(total) + (unsized > 0 ? ", plus \(Format.count(unsized, "folder")) not sized yet" : ""))]
        if let big = items.max(by: { $0.size < $1.size }), big.size > 0 { size.append(Row(key: "Largest", value: "\(big.name), \(Format.size(big.size))")) }
        var kinds: [String: (Int, Int64)] = [:]
        for i in items { let k = Self.kind(i); kinds[k, default: (0, 0)].0 += 1; kinds[k]!.1 += i.size }
        let sorted = kinds.sorted { $0.value.1 != $1.value.1 ? $0.value.1 > $1.value.1 : $0.key < $1.key }
        var by = sorted.prefix(8).map { Row(key: $0.key, value: "\($0.value.0.formatted())  ·  \(Format.size($0.value.1))") }
        if sorted.count > 8 { by.append(Row(key: "Other kinds", value: sorted.dropFirst(8).reduce(0) { $0 + $1.value.0 }.formatted())) }
        let dates = items.map(\.modified)
        sections = [Section(title: "Size", rows: size), Section(title: "Kinds", rows: by),
                    Section(title: "Modified", rows: [Row(key: "Earliest", value: Self.date(dates.min()!)), Row(key: "Latest", value: Self.date(dates.max()!))]),
                    Section(title: "Place", rows: [Row(key: "Where", value: Paths.abbreviate(dir, home: Store.home))])]
    }

    private func showOne(_ item: FileItem, _ path: String, _ inArchive: Bool) {
        heading = item.name
        let sized = !item.isDirectory || item.isMeasured
        subheading = Self.kind(item) + (sized ? "  ·  " + Format.size(item.size) : "")
        icon = Icons.shared.icon(item, path: path, size: 64, onDisk: !inArchive)
        let inTrash = Trash.root(of: path) != nil
        var place = [Row(key: "Where", value: inTrash ? "Trash" : Paths.abbreviate(Paths.parent(path), home: Store.home))]
        if let from = host?.origin(inTrash: path) { place.append(Row(key: "Was in", value: Paths.abbreviate(Paths.parent(from), home: Store.home))) }
        let size = Row(key: "Size", value: sized ? Self.exact(item.size) + (item.isDataless ? ", only in the cloud" : "") : Servers.shared.mount(of: path) == nil ? "Not worked out yet" : "Not worked out, ⇧⌘S to do it")
        let base = { (general: [Row], dates: [Row], rest: [Section]) in
            [Section(title: "", rows: [size] + general + place), Section(title: "Dates", rows: [Row(key: "Modified", value: Self.date(item.modified))] + dates)] + rest.filter { !$0.rows.isEmpty }
        }
        sections = base([], [], [])
        guard !inArchive else { return }
        let id = asked, host = host, remote = Servers.shared.mount(of: path) != nil
        // Passing by with an arrow key held down reads nothing.
        // Servers get one question at a time, so that one that stopped answering holds up nothing else.
        (remote ? Self.remoteQueue : .global(qos: .userInitiated)).asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard self?.asked == id else { return }
            let d = Details(path, item, remote: remote)
            DispatchQueue.main.async {
                guard let self, self.asked == id else { return }
                if let big = d.icon { self.icon = big }
                var access = d.access
                access.append(inTrash ? Row(key: "Locked", value: d.locked ? "Yes" : "No") : Row(key: "Locked", value: d.locked ? "Yes. Click to unlock" : "No. Click to lock", run: { host?.perform(.lock) }))
                if let app = d.app { access.insert(Row(key: "Opens with", value: app, run: { host?.perform(.openWith) }), at: 0) }
                self.sections = base(d.general, d.dates, [Section(title: "Contents", rows: d.media), Section(title: "Access", rows: access)])
                self.update()
            }
        }
    }

    private static let remoteQueue = DispatchQueue(label: "fastfinder.info.remote", qos: .userInitiated)

    static func exact(_ n: Int64) -> String { n < 1000 ? "\(n) bytes" : "\(Format.size(n)) (\(n.formatted()) bytes)" }
    static func kind(_ i: FileItem) -> String {
        if i.isSymlink { return "Link" }
        if i.isBrowsable { return "Folder" }
        let ext = i.ext
        guard !ext.isEmpty else { return "File" }
        let t = UTType(filenameExtension: ext)
        guard let name = t?.localizedDescription, t?.isDynamic == false else { return "\(ext.uppercased()) file" }
        return name.prefix(1).uppercased() + name.dropFirst()
    }
    private static let dates: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.dateStyle = .full; f.timeStyle = .short; return f
    }()
    static func date(_ t: TimeInterval) -> String { dates.string(from: Date(timeIntervalSince1970: t)) }

    /// Everything that has to be asked of the disk or of Spotlight.
    private struct Details: @unchecked Sendable {
        var general: [Row] = [], dates: [Row] = [], media: [Row] = [], access: [Row] = [], locked = false, app: String?, icon: NSImage?

        init(_ path: String, _ item: FileItem, remote: Bool) {
            var st = stat()
            guard lstat(path, &st) == 0 else { return }
            locked = st.st_flags & UInt32(UF_IMMUTABLE) != 0
            if item.isSymlink, let to = try? FileManager.default.destinationOfSymbolicLink(atPath: path) { general.append(Row(key: "Points to", value: to)) }
            if !item.isDirectory {
                let used = Int64(st.st_blocks) * 512
                // Worth a line only when quite different, as for compressed or cloud files.
                if abs(used - item.size) > max(1_000_000, item.size / 10) { general.append(Row(key: "On disk", value: Format.size(used))) }
            } else if item.isBrowsable, !remote, !item.isDataless, let inside = try? DirectoryLoader.load(path) {
                let folders = inside.filter { $0.isBrowsable && !$0.isHidden }.count, files = inside.filter { !$0.isBrowsable && !$0.isHidden }.count, hidden = inside.filter(\.isHidden).count
                general.append(Row(key: "Holds", value: "\(Format.count(folders, "folder")), \(Format.count(files, "file"))" + (hidden > 0 ? ", \(hidden) hidden" : "")))
            }
            func seconds(_ t: timespec) -> TimeInterval { TimeInterval(t.tv_sec) + TimeInterval(t.tv_nsec) / 1e9 }
            if st.st_birthtimespec.tv_sec > 0 { dates.append(Row(key: "Created", value: InfoView.date(seconds(st.st_birthtimespec)))) }
            let url = URL(fileURLWithPath: path)
            let v = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .tagNamesKey])
            if let added = v?.addedToDirectoryDate { dates.append(Row(key: "Added here", value: InfoView.date(added.timeIntervalSince1970))) }
            if let tags = v?.tagNames, !tags.isEmpty { general.append(Row(key: "Tags", value: tags.joined(separator: ", "))) }

            let md = remote ? nil : MDItemCreate(nil, path as CFString)
            func ask<T>(_ key: String) -> T? { md.flatMap { MDItemCopyAttribute($0, key as CFString) } as? T }
            if let used: Date = ask("kMDItemLastUsedDate") { dates.append(Row(key: "Last opened", value: InfoView.date(used.timeIntervalSince1970))) }
            var w: Int? = ask("kMDItemPixelWidth"), h: Int? = ask("kMDItemPixelHeight")
            if w == nil, !remote, !item.isDataless, UTType(filenameExtension: item.ext)?.conforms(to: .image) == true,
               let s = CGImageSourceCreateWithURL(url as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] {
                w = p[kCGImagePropertyPixelWidth] as? Int; h = p[kCGImagePropertyPixelHeight] as? Int
            }
            if let w, let h { media.append(Row(key: "Dimensions", value: "\(w) × \(h)")) }
            if let s: Double = ask("kMDItemDurationSeconds") { media.append(Row(key: "Length", value: Format.duration(s))) }
            if let n: Int = ask("kMDItemNumberOfPages") { media.append(Row(key: "Pages", value: n.formatted())) }
            if let t: String = ask("kMDItemTitle"), t != item.name { media.append(Row(key: "Title", value: t)) }
            if let a: [String] = ask("kMDItemAuthors"), !a.isEmpty { media.append(Row(key: "By", value: a.joined(separator: ", "))) }
            if let c: String = ask("kMDItemAcquisitionModel") { media.append(Row(key: "Camera", value: c)) }
            if let from: [String] = ask("kMDItemWhereFroms"), let site = from.last(where: { !$0.isEmpty }) { media.append(Row(key: "Downloaded from", value: site)) }

            func rights(_ shift: Int) -> String {
                let b = Int(st.st_mode) >> shift & 7
                return [b & 4 != 0 ? "read" : nil, b & 2 != 0 ? "write" : nil, b & 1 != 0 && !item.isDirectory ? "run" : nil].compactMap { $0 }.joined(separator: ", ")
            }
            func line(_ s: String) -> String { s.isEmpty ? "no access" : s }
            let owner = getpwuid(st.st_uid).map { String(cString: $0.pointee.pw_name) } ?? "\(st.st_uid)", group = getgrgid(st.st_gid).map { String(cString: $0.pointee.gr_name) } ?? "\(st.st_gid)"
            access = [Row(key: "Owner", value: "\(owner): \(line(rights(6)))"), Row(key: "Group", value: "\(group): \(line(rights(3)))"), Row(key: "Everyone", value: line(rights(0)))]
            if !item.isBrowsable, !item.isPackage { app = NSWorkspace.shared.urlForApplication(toOpen: url).map { $0.deletingPathExtension().lastPathComponent } ?? "No app" }
            if !remote { icon = NSWorkspace.shared.icon(forFile: path) }
        }
    }

    // MARK: Drawing

    /// Lays everything out, and draws it when asked. Returns the height.
    private func paint(_ width: CGFloat, draw: Bool) -> CGFloat {
        spots = []
        let left: CGFloat = 18, w = max(60, width - 36), keyW: CGFloat = min(104, w * 0.38)
        func wrapped(_ s: String, _ font: NSFont, _ color: NSColor, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat) -> CGFloat {
            let p = NSMutableParagraphStyle(); p.lineBreakMode = .byWordWrapping
            let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
            let h = ceil(a.boundingRect(with: NSSize(width: w, height: 400), options: [.usesLineFragmentOrigin]).height)
            if draw { a.draw(with: NSRect(x: x, y: y, width: w, height: h), options: [.usesLineFragmentOrigin]) }
            return h
        }
        var y: CGFloat = 22
        if let icon {
            if draw { icon.draw(in: NSRect(x: (width - 64) / 2, y: y, width: 64, height: 64), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
            y += 74
        }
        let headFont = NSFont.systemFont(ofSize: 14, weight: .semibold), hw = textWidth(heading, headFont)
        y += wrapped(heading, headFont, Theme.text, hw < w ? left + (w - hw) / 2 : left, y, hw < w ? hw + 2 : w) + 3
        if draw { drawText(subheading, in: NSRect(x: left, y: y, width: w, height: 18), font: Theme.small, color: Theme.dim, align: .center) }
        y += 28
        for s in sections {
            if draw { Theme.border.setFill(); NSRect(x: left, y: y, width: w, height: 1).fill() }
            y += 10
            if !s.title.isEmpty {
                if draw { drawText(s.title, in: NSRect(x: left, y: y, width: w, height: 18), font: Theme.smallBold, color: Theme.faint) }
                y += 22
            }
            for r in s.rows {
                let h1 = wrapped(r.key, Theme.small, Theme.dim, left, y, keyW)
                let h2 = wrapped(r.value, Theme.small, r.run == nil ? Theme.text : Theme.match, left + keyW + 8, y, w - keyW - 8), h = max(h1, h2)
                spots.append((NSRect(x: left, y: y - 2, width: w, height: h + 4), r))
                y += h + 7
            }
            y += 6
        }
        return y + 12
    }
}
