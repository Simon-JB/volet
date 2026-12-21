import AppKit

/// What a file is, at a glance: the same colours in lists as on the disk map.
enum FileKind: String, CaseIterable {
    case picture = "Pictures", video = "Video", audio = "Audio", document = "Documents", code = "Code", archive = "Archives", app = "Apps", other = "Other"
    var color: NSColor {
        switch self {
        case .picture: .systemTeal; case .video: .systemPurple; case .audio: .systemPink; case .document: .systemBlue
        case .code: .systemGreen; case .archive: .systemOrange; case .app: .systemIndigo; case .other: .systemGray }
    }
    var symbol: String {
        switch self {
        case .picture: "photo"; case .video: "film"; case .audio: "music.note"; case .document: "doc.text"
        case .code: "chevron.left.forwardslash.chevron.right"; case .archive: "shippingbox"; case .app: "app"; case .other: "doc" }
    }
    private static let known: [String: FileKind] = {
        var out: [String: FileKind] = [:]
        for (k, s) in [(FileKind.picture, "jpg jpeg png heic heif gif tiff tif webp svg raw cr2 nef arw dng psd ai photoslibrary bmp icns avif"), (.video, "mov mp4 m4v mkv avi webm mpg mpeg tvlibrary fcpbundle imovielibrary"),
                       (.audio, "mp3 m4a wav aif aiff flac ogg aac musiclibrary band logicx"), (.document, "pdf doc docx pages xls xlsx numbers ppt pptx key txt rtf md csv epub odt html"),
                       (.code, "swift js ts tsx jsx py rb go rs c cc cpp h hpp m mm java kt php css scss json yaml yml toml sql sh o a dylib so class jar pack wasm map node"),
                       (.archive, "zip dmg gz tgz tar xz bz2 7z rar iso pkg zst sparseimage sparsebundle xip"), (.app, "app framework appex bundle plugin xcarchive")] { for e in s.split(separator: " ") { out[String(e)] = k } }
        return out
    }()
    static func of(ext: String) -> FileKind { known[ext] ?? .other }
    static func of(_ name: String) -> FileKind { of(ext: (name as NSString).pathExtension.lowercased()) }
}

/// Symbols drawn once per colour, then copied like any other picture.
enum Glyphs {
    private static var made: [String: NSImage] = [:]
    /// Asked for on every row drawn, so by the shortest way.
    private static var files: [String: NSImage] = [:]
    /// Starts afresh when the Mac switches between light and dark.
    private static let watch = NSApp.observe(\.effectiveAppearance) { _, _ in made = [:]; files = [:] }
    private static let mark = "glyph:"

    static func image(_ symbol: String, _ color: NSColor, tone: String, side: CGFloat = 18, points: CGFloat = 13) -> NSImage {
        _ = watch
        let key = "\(symbol)|\(tone)|\(side)"
        if let hit = made[key] { return hit }
        var paint = color
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance { paint = color.usingColorSpace(.sRGB) ?? color }
        let config = NSImage.SymbolConfiguration(pointSize: points, weight: .regular)
        let drawing = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) ?? NSImage()
        // On a square of its own, so that all of them line up whatever their shape.
        let square = NSImage(size: NSSize(width: side, height: side), flipped: false) { r in
            let k = min(1, side / max(drawing.size.width, drawing.size.height, 1)), w = drawing.size.width * k, h = drawing.size.height * k
            drawing.draw(in: NSRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h))
            paint.set(); r.fill(using: .sourceIn)
            return true
        }
        let image = square.flattened(to: side)
        image.accessibilityDescription = mark + symbol
        made[key] = image
        return image
    }
    static func file(_ ext: String) -> NSImage {
        if let hit = files[ext] { return hit }
        let k = FileKind.of(ext: ext), i = image(k.symbol, k.color, tone: k.rawValue)
        files[ext] = i
        return i
    }
    /// Coloured symbols turn white on the selected row. Pictures and folders stay as they are.
    static func onSelection(_ i: NSImage) -> NSImage {
        guard let d = i.accessibilityDescription, d.hasPrefix(mark) else { return i }
        return image(String(d.dropFirst(mark.count)), .white, tone: "white", side: i.size.width)
    }

    private static let places: [String: String] = {
        let h = Store.home
        return [h: "house", h + "/Desktop": "menubar.dock.rectangle", h + "/Documents": "doc", h + "/Downloads": "arrow.down.circle", "/Applications": "square.grid.2x2", h + "/Applications": "square.grid.2x2",
                h + "/Pictures": "photo", h + "/Movies": "film", h + "/Music": "music.note", h + "/Library": "building.columns", ICloud.drive: "icloud", "/": "internaldrive"]
    }()
    static func place(_ path: String, _ fallback: String = "folder") -> String { places[path] ?? fallback }
}

/// iCloud Drive, whose folder has a name only a Mac could love.
enum ICloud {
    static let drive = Store.home + "/Library/Mobile Documents/com~apple~CloudDocs"
    static let name = "iCloud Drive"
}

/// Movement that shows what happened. It starts once the result is on screen, so it never holds up a key.
enum Motion {
    static var isOn: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static let short: CFTimeInterval = 0.13 * slower
    #if DEBUG
    /// FF_SLOW=20 leaves time to look at a movement half-way.
    static let slower = ProcessInfo.processInfo.environment["FF_SLOW"].flatMap(Double.init) ?? 1
    #else
    static let slower = 1.0
    #endif
    private static let ease = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)

    static func add(_ key: String, from: Any, to: Any, on layer: CALayer, seconds: CFTimeInterval = short, stays: Bool = false) {
        let a = CABasicAnimation(keyPath: key)
        a.fromValue = from; a.toValue = to; a.duration = seconds; a.timingFunction = ease
        if stays { a.isRemovedOnCompletion = false; a.fillMode = .forwards }
        layer.add(a, forKey: "motion." + key)
    }
    /// What is in a view slides in from the right. The view itself is in place at once.
    static func enter(_ v: NSView) {
        guard isOn, v.window?.isVisible == true else { return }
        v.clipsToBounds = true
        // A view just made has no layer before its first drawing, unless asked.
        for s in v.subviews where !s.isHidden { s.wantsLayer = true }
        for l in v.subviews.compactMap(\.layer) {
            add("transform.translation.x", from: 28, to: 0, on: l)
            add("opacity", from: 0, to: 1, on: l)
        }
    }
    /// Fades out over whatever took its place, then goes.
    static func leave(_ v: NSView, then done: @escaping () -> Void = {}) {
        guard isOn, let l = v.layer, v.window?.isVisible == true else { v.removeFromSuperview(); done(); return }
        l.zPosition = 1
        add("opacity", from: 1, to: 0, on: l, stays: true)
        add("transform.translation.x", from: 0, to: 28, on: l, stays: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + short) { v.removeFromSuperview(); done() }
    }
}
