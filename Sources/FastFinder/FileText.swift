import AppKit
import FastFinderCore
import PDFKit
import Vision

/// The words in a file, as far as they can be read on this Mac: text, PDFs, Office documents, scans and pictures.
/// Off the main thread.
enum FileText {
    private static let lock = NSLock()
    private static var known: [String: String] = [:]
    /// Those whose text was recognised in the quick way, which misreads more.
    private static var quickly = Set<String>()
    private static var isCareful = false, cannotBe = false
    /// The largest words of a picture, and the address of the browser it shows.
    private static var pictures: [String: PictureText] = [:]

    /// `quick` is for choosing between files. Otherwise pictures of text are read with more care, once macOS is ready to.
    /// `deep` reads much further into a long document, for one that was chosen.
    /// `large` reads pictures at full size, in the quick way: the small text of a whole screen needs it.
    static func read(_ path: String, quick: Bool = false, deep: Bool = false, large: Bool = false) -> String {
        var st = stat()
        // Reading a file that is only in iCloud would download it.
        guard stat(path, &st) == 0, st.st_flags & 0x4000_0000 == 0 else { return "" }
        let key = "\(path)|\(st.st_mtimespec.tv_sec)|\(st.st_size)" + (deep ? "|deep" : "")
        lock.lock(); let hit = known[key], careful = isCareful && !quick, wasQuick = quickly.contains(key); lock.unlock()
        if let hit, !(careful && wasQuick) { return hit }
        var isPicture = false
        let text = autoreleasepool { AskChecks.withoutOrders(String(extract(path, careful, deep, large || careful, &isPicture).prefix(deep ? 120_000 : 12_000))) }
        lock.lock(); defer { lock.unlock() }
        if known.count > 3000 { known = [:]; quickly = []; pictures = [:] }
        known[key] = text
        if isPicture, !careful { quickly.insert(key) } else { quickly.remove(key) }
        return text
    }
    /// Lets go of a file that was read, once nothing more is wanted from it.
    static func forget(_ path: String) {
        lock.lock(); defer { lock.unlock() }
        for k in known.keys where k.hasPrefix(path + "|") { known[k] = nil; quickly.remove(k) }
        pictures[path] = nil
    }
    static func picture(_ path: String) -> PictureText? { lock.lock(); defer { lock.unlock() }; return pictures[path] }
    private static func keep(_ path: String, _ p: PictureText) -> String { lock.lock(); defer { lock.unlock() }; pictures[path] = p; return p.text }
    /// On one line and short, for looking at several files at once.
    static func start(_ path: String, _ length: Int) -> String {
        String(read(path).prefix(length * 2).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(length))
    }

    private static func extract(_ path: String, _ careful: Bool, _ deep: Bool, _ large: Bool, _ isPicture: inout Bool) -> String {
        let ext = (path as NSString).pathExtension.lowercased(), url = URL(fileURLWithPath: path)
        switch AskKind.of(path) {
        case .pdf:
            guard let doc = PDFDocument(url: url), !doc.isLocked else { return "" }
            let text = (0..<min(deep ? 80 : 3, doc.pageCount)).compactMap { doc.page(at: $0)?.string }.joined(separator: "\n")
            if text.filter(\.isLetter).count > 40 { return text }
            isPicture = true
            let pages = (0..<min(deep ? 8 : 3, doc.pageCount)).compactMap { i -> PictureText? in
                guard let page = doc.page(at: i) else { return nil }
                let box = page.bounds(for: .mediaBox), k = (large ? 2600 : 1600) / max(box.width, box.height, 1)
                return page.thumbnail(of: NSSize(width: box.width * k, height: box.height * k), for: .mediaBox).cgImage(forProposedRect: nil, context: nil, hints: nil).map { PictureText(recognise($0, careful), isScreen: false) }
            }
            if let first = pages.first { _ = keep(path, first) }
            return pages.map(\.text).joined(separator: "\n")
        case .image:
            // Reduced first: full-size photos are slow to read and gain nothing. The small text of a whole screen does need its size.
            guard ext != "svg", let s = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: large ? 3200 : 1600, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return "" }
            isPicture = true
            return keep(path, PictureText(recognise(image, careful), isScreen: image.width > image.height))
        case .video, .audio, .archive, .installer: return ""
        default:
            if ["doc", "docx", "odt", "rtf"].contains(ext) {
                let type: NSAttributedString.DocumentType = ext == "docx" ? .officeOpenXML : ext == "doc" ? .docFormat : ext == "odt" ? .openDocument : .rtf
                return (try? NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil).string) ?? ""
            }
            if OfficeText.types.contains(ext) { return OfficeText.read(path, limit: deep ? 120_000 : 12_000) }
            guard TextTypes.shared.isText(path) || ext == "csv", let h = FileHandle(forReadingAtPath: path) else { return "" }
            defer { try? h.close() }
            let d = (try? h.read(upToCount: deep ? 120_000 : 12_000)) ?? Data()
            return String(data: d, encoding: .utf8) ?? (d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF]) ? String(data: d, encoding: .utf16) : nil) ?? String(decoding: d, as: UTF8.self)
        }
    }
    /// Careful recognition has to be prepared by macOS, for a minute or more, once for each version of the app.
    /// Nothing waits for that: until it is done, pictures are read the quick way.
    static func prepareIfUseful() { lock.lock(); let some = !quickly.isEmpty; lock.unlock(); if some { _ = prepare } }
    static func isQuick(_ path: String) -> Bool { lock.lock(); defer { lock.unlock() }; return quickly.contains { $0.hasPrefix(path + "|") } }
    private static let prepare: Void = DispatchQueue.global(qos: .utility).async {
        guard let c = CGContext(data: nil, width: 200, height: 60, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return }
        c.setFillColor(gray: 1, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 200, height: 60))
        c.setFillColor(gray: 0, alpha: 1)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Bonjour 2026", attributes: [.font: NSFont.systemFont(ofSize: 24)])), c)
        if let i = c.makeImage(), !recognise(i, true, only: true).isEmpty { lock.lock(); isCareful = !cannotBe; lock.unlock() }
    }
    private static func recognise(_ image: CGImage, _ careful: Bool, only: Bool = false) -> [PictureText.Line] {
        lock.lock(); let careful = careful && !cannotBe; lock.unlock()
        let r = VNRecognizeTextRequest()
        r.recognitionLevel = careful ? .accurate : .fast
        r.recognitionLanguages = ["fr-FR", "en-US"]
        do { try VNImageRequestHandler(cgImage: image).perform([r]) } catch {
            // macOS can't always prepare the careful way. The quick one reads nearly as well at full size.
            // Each failure can take a minute, so once is enough.
            if careful { lock.lock(); cannotBe = true; lock.unlock() }
            return careful && !only ? recognise(image, false) : []
        }
        return (r.results ?? []).compactMap { o in o.topCandidates(1).first.map { PictureText.Line($0.string, o.boundingBox) } }
    }

    /// When a photo was taken, as its camera recorded it, else the file's own date.
    static func taken(_ path: String) -> String {
        if AskKind.of(path) == .image, let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
           let exif = (CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any])?[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let t = exif[kCGImagePropertyExifDateTimeOriginal] as? String, t.count >= 10, !t.hasPrefix("0000") {
            return t.prefix(10).replacingOccurrences(of: ":", with: "-")
        }
        var st = stat()
        guard stat(path, &st) == 0 else { return "" }
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)))
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
}
