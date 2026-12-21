import AppKit
import FastFinderCore
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Returns an icon at once (generic if needed) and swaps in the real one when ready.
final class Icons {
    static let shared = Icons()
    var onUpdate: (() -> Void)?
    private var byType: [String: NSImage] = [:]
    private let exact = NSCache<NSString, NSImage>()
    private var pending: Set<String> = []
    /// Files that turned out to have no picture.
    private var plain: Set<String> = []
    private let queue = DispatchQueue(label: "icons", qos: .userInitiated, attributes: .concurrent)
    private var updateQueued = false
    private let folder = NSWorkspace.shared.icon(for: .folder).flattened(to: 20)
    private lazy var bigFolder = NSWorkspace.shared.icon(for: .folder).flattened(to: 144)

    private init() { exact.totalCostLimit = 48 << 20 }

    static let trash = (NSImage(named: NSImage.trashFullName) ?? NSImage()).flattened(to: 20)
    static let server = (NSImage(named: NSImage.networkName) ?? NSImage()).flattened(to: 20)

    /// Marks images that show a file's contents, which are framed differently from icons.
    static let thumbnailMark = "thumbnail"

    func icon(_ item: FileItem, path: String, size: CGFloat = 18, onDisk: Bool = true) -> NSImage {
        let id = path + "|\(item.modified)|\(Int(size))"
        if let hit = exact.object(forKey: id as NSString) { return hit }
        let ext = item.ext
        let type = item.isBrowsable ? UTType.folder : (UTType(filenameExtension: ext) ?? .data)
        // Grids are big enough to show the contents of any document; list rows only pictures.
        // On a server, looking inside each file would hold up the list itself.
        let onDisk = onDisk && Servers.shared.mount(of: path) == nil
        let visual = !item.isDirectory && (size > 18 || type.conforms(to: .image) || type.conforms(to: .movie))
        // Never thumbnail cloud placeholders: that would download them.
        if onDisk, !item.isDataless, item.isDirectory || visual { load(id, path, thumbnail: visual, size: size) }
        if item.isBrowsable { return size > 18 ? bigFolder : folder }
        // In a list, what kind of file it is says more than a white page.
        if size <= 18, !item.isDirectory { return Glyphs.file(ext) }
        let key = ext + (size > 18 ? "|\(Int(size))" : "")
        if let known = byType[key] { return known }
        let image = NSWorkspace.shared.icon(for: type).flattened(to: size)
        byType[key] = image
        return image
    }

    /// For lists of files from all over: the picture for its kind at once, its own when it's ready.
    func icon(file path: String) -> NSImage {
        if let hit = exact.object(forKey: path as NSString) { return hit }
        let ext = (path as NSString).pathExtension.lowercased(), type = UTType(filenameExtension: ext) ?? .data
        let visual = type.conforms(to: .image) || type.conforms(to: .movie), package = PackageTypes.isPackage(name: Paths.name(path))
        if visual || package, Servers.shared.mount(of: path) == nil { load(path, path, thumbnail: visual, size: 18) }
        return Glyphs.file(ext)
    }

    func icon(path: String) -> NSImage {
        if let hit = exact.object(forKey: path as NSString) { return hit }
        if Trash.root(of: path) == path { return Self.trash }
        if let m = Servers.shared.mount(of: path) { return m.path == path ? Self.server : folder }
        if Servers.shared.away(path) != nil { return Self.server }
        load(path, path, thumbnail: false, size: 20)
        return folder
    }

    private func load(_ id: String, _ path: String, thumbnail: Bool, size: CGFloat) {
        guard pending.count < 400, !plain.contains(id), pending.insert(id).inserted else { return }
        if thumbnail {
            let request = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: size, height: size), scale: 2, representationTypes: .thumbnail)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
                let image = rep?.nsImage.flattened(to: size)
                image?.accessibilityDescription = Self.thumbnailMark
                DispatchQueue.main.async {
                    // Without a picture of its own, a file in a list keeps the symbol for its kind.
                    if image == nil, size <= 18 { self.pending.remove(id); if self.plain.count > 4000 { self.plain = [] }; self.plain.insert(id); return }
                    self.finish(id, image ?? NSWorkspace.shared.icon(forFile: path).flattened(to: size))
                }
            }
        } else {
            queue.async {
                let image = NSWorkspace.shared.icon(forFile: path).flattened(to: size)
                DispatchQueue.main.async { self.finish(id, image) }
            }
        }
    }

    private func finish(_ id: String, _ image: NSImage) {
        pending.remove(id)
        let thumb = image.accessibilityDescription == Self.thumbnailMark
        exact.setObject(image, forKey: id as NSString, cost: Int(image.size.width * image.size.height * 16))
        guard !updateQueued else { return }
        updateQueued = true
        DispatchQueue.main.async { self.updateQueued = false; self.onUpdate?() }
    }
}

extension NSImage {
    /// One bitmap at the size it is drawn. System icons otherwise carry every size up to 1024
    /// pixels, and are redrawn from vectors each time.
    func flattened(to side: CGFloat) -> NSImage {
        guard size.width > 0, size.height > 0 else { return self }
        let k = side / max(size.width, size.height), w = max(1, Int(size.width * k * 2)), h = max(1, Int(size.height * k * 2))
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return self }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        NSGraphicsContext.current?.imageInterpolation = .high
        draw(in: NSRect(x: 0, y: 0, width: w, height: h), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return c.makeImage().map { NSImage(cgImage: $0, size: NSSize(width: CGFloat(w) / 2, height: CGFloat(h) / 2)) } ?? self
    }

    func drawFitted(in rect: NSRect, alpha: CGFloat = 1) {
        guard size.width > 0, size.height > 0 else { return }
        let k = min(rect.width / size.width, rect.height / size.height)
        let w = size.width * k, h = size.height * k
        draw(in: NSRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h), from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }
}
