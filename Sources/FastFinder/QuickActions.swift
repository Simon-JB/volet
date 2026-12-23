import AppKit
import CoreImage
import FastFinderCore
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Services and Automator quick actions installed on this Mac that take files, as listed by macOS itself.
struct FileService {
    let title: String, name: String
    /// Automator workflows are run directly, so those meant for Finder work here too.
    let workflow: String?
    /// Kinds of files it takes; empty for any.
    let types: [UTType]
}

final class FileServices {
    static let shared = FileServices()
    private(set) var all: [FileService] = [], shortcuts: [String] = []
    private var loaded = Date.distantPast, loading = false

    /// Off the main thread, and again after a while, since apps come and go.
    func refresh(_ then: (() -> Void)? = nil) {
        guard !loading, -loaded.timeIntervalSinceNow > 300 else { return }
        loading = true
        DispatchQueue.global(qos: .utility).async {
            let found = Self.parse(Self.output("/System/Library/CoreServices/pbs", ["-dump_pboard"])), cuts = Self.output("/usr/bin/shortcuts", ["list"])
            let names = String(decoding: cuts, as: UTF8.self).split(separator: "\n").map(String.init)
            DispatchQueue.main.async { self.all = found; self.shortcuts = names; self.loaded = Date(); self.loading = false; then?() }
        }
    }
    private static func output(_ tool: String, _ arguments: [String]) -> Data {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: tool); p.arguments = arguments
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return Data() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { if p.isRunning { p.terminate() } }
        return out.fileHandleForReading.readDataToEndOfFile()
    }

    static func parse(_ data: Data) -> [FileService] {
        // Identifiers are written in a way property lists can't be read back from.
        let text = String(decoding: data, as: UTF8.self).split(separator: "\n").filter { !$0.contains("= {length =") }.joined(separator: "\n")
        guard let list = try? PropertyListSerialization.propertyList(from: Data(text.utf8), format: nil) as? [[String: Any]] else { return [] }
        let language = Locale.preferredLanguages.first ?? "en", keys = [language.replacingOccurrences(of: "-", with: "_"), String(language.prefix(2)), "en"]
        var seen: Set<String> = []
        return list.compactMap { s -> FileService? in
            guard let names = s["NSMenuItem"] as? [String: String], let name = names["default"], s["NSBundleIdentifier"] as? String != "com.apple.finder" else { return nil }
            let files = s["NSSendFileTypes"] as? [String] ?? [], sends = s["NSSendTypes"] as? [String] ?? []
            guard !files.isEmpty || sends.contains(where: { ["public.file-url", "NSFilenamesPboardType"].contains($0) }) else { return nil }
            let types = files.compactMap { UTType($0) }
            if !files.isEmpty, types.isEmpty { return nil }
            let bundle = s["NSBundlePath"] as? String
            let title = (keys.compactMap { names[$0] }.first ?? name).split(separator: "/").last.map(String.init) ?? name
            guard seen.insert(title + (bundle ?? "")).inserted else { return nil }
            return FileService(title: title, name: name, workflow: s["NSMessage"] as? String == "runWorkflowAsService" ? bundle : nil, types: types)
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// Known from the name alone, so asking costs nothing.
    static func type(_ path: String, isFolder: Bool) -> UTType {
        let ext = (path as NSString).pathExtension
        if isFolder { return PackageTypes.isPackage(name: Paths.name(path)) ? UTType(filenameExtension: ext, conformingTo: .package) ?? .package : .folder }
        return UTType(filenameExtension: ext) ?? .data
    }
    func matching(_ kinds: Set<UTType>) -> [FileService] {
        kinds.isEmpty ? [] : all.filter { s in s.types.isEmpty || kinds.allSatisfy { k in s.types.contains { k.conforms(to: $0) } } }
    }
}

/// What the app does to files by itself.
enum QuickAction {
    static func isPicture(_ t: UTType) -> Bool { t.conforms(to: .image) && !t.conforms(to: .svg) }
    static func applies(_ a: Action, _ kinds: Set<UTType>) -> Bool {
        switch a {
        case .rotateLeft, .rotateRight, .convertImage, .removeBackground: !kinds.isEmpty && kinds.allSatisfy(isPicture)
        case .createPDF: !kinds.isEmpty && kinds.allSatisfy { isPicture($0) || $0.conforms(to: .pdf) }
        default: true
        }
    }

    struct Format { let title: String, detail: String, type: UTType, longest: Int? }
    static let formats = [Format(title: "JPEG", detail: "Small files, opens everywhere", type: .jpeg, longest: nil), Format(title: "PNG", detail: "Keeps every pixel and transparency", type: .png, longest: nil),
                          Format(title: "HEIC", detail: "Smallest, for Apple devices", type: .heic, longest: nil), Format(title: "JPEG, large", detail: "At most 2560 pixels wide or high", type: .jpeg, longest: 2560),
                          Format(title: "JPEG, medium", detail: "At most 1280 pixels, for mail and web", type: .jpeg, longest: 1280)]

    private static func each(_ paths: [String], _ p: OperationProgress, _ work: (String) throws -> [UndoStep]) -> OperationResult {
        var r = OperationResult()
        for path in paths {
            if p.isCancelled { r.cancelled = true; break }
            autoreleasepool {
                do {
                    let steps = try work(path)
                    r.undo += steps
                    r.produced += steps.map { if case .created(let c) = $0 { c } else { path } }
                } catch { r.errors.append(error.localizedDescription); r.failed.append(path) }
            }
        }
        return r
    }
    static func rotate(_ paths: [String], quarters: Int, _ p: OperationProgress) -> OperationResult {
        each(paths, p) { try ImageRotation.turn($0, quarters: quarters); return [.turned($0, quarters: quarters)] }
    }

    private static func picture(_ path: String, longest: Int? = nil) throws -> (image: CGImage, props: [CFString: Any]) {
        guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else { throw FileOperations.problem("“\(Paths.name(path))” couldn’t be read as a picture") }
        var props = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] ?? [:]
        guard let upright = ImageRotation.redraw(i, orientation: (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1, longest: longest) else { throw FileOperations.problem("“\(Paths.name(path))” is too large to convert") }
        props = props.filter { [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight].contains($0.key) }
        return (upright, props)
    }
    private static func write(_ image: CGImage, _ type: UTType, _ props: [CFString: Any], to path: String) throws {
        guard let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, type.identifier as CFString, 1, nil) else { throw FileOperations.problem("This Mac can’t write \(type.localizedDescription ?? "that format")") }
        var props = props
        props[kCGImageDestinationLossyCompressionQuality] = 0.85
        CGImageDestinationAddImage(out, image, props as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw FileOperations.problem("The picture couldn’t be written") }
    }
    static func convert(_ paths: [String], _ f: Format, _ p: OperationProgress) -> OperationResult {
        each(paths, p) { path in
            var (image, props) = try picture(path, longest: f.longest)
            if f.type == .jpeg, ![.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo),
               let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                // JPEG has no transparency; white is what most people expect behind it.
                let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
                c.setFillColor(.white); c.fill(all); c.draw(image, in: all)
                image = c.makeImage() ?? image
            }
            let name = (Paths.name(path) as NSString).deletingPathExtension + "." + (f.type == .jpeg ? "jpg" : f.type.preferredFilenameExtension ?? "img")
            return [.created(try FileOperations.produce(name, in: Paths.parent(path)) { try write(image, f.type, props, to: $0) })]
        }
    }
    static func removeBackground(_ paths: [String], _ p: OperationProgress) -> OperationResult {
        each(paths, p) { path in
            let (image, _) = try picture(path), handler = VNImageRequestHandler(cgImage: image), ask = VNGenerateForegroundInstanceMaskRequest()
            try handler.perform([ask])
            guard let found = ask.results?.first, !found.allInstances.isEmpty else { throw FileOperations.problem("Nothing stands out from the background in “\(Paths.name(path))”") }
            let cut = CIImage(cvPixelBuffer: try found.generateMaskedImage(ofInstances: found.allInstances, from: handler, croppedToInstancesExtent: false))
            guard let made = CIContext().createCGImage(cut, from: cut.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) else { throw FileOperations.problem("The picture couldn’t be written") }
            let name = (Paths.name(path) as NSString).deletingPathExtension + " without background.png"
            return [.created(try FileOperations.produce(name, in: Paths.parent(path)) { try write(made, .png, [:], to: $0) })]
        }
    }
    /// One PDF from pictures and PDFs, in the order they are listed.
    static func createPDF(_ paths: [String], _ p: OperationProgress) -> OperationResult {
        guard let first = paths.first else { return OperationResult() }
        return each([first], p) { _ in
            let out = PDFDocument()
            for path in paths {
                if p.isCancelled { throw FileOperations.problem("Cancelled") }
                try autoreleasepool {
                    if path.lowercased().hasSuffix(".pdf") {
                        guard let d = PDFDocument(url: URL(fileURLWithPath: path)), !d.isLocked else { throw FileOperations.problem("“\(Paths.name(path))” is locked or isn’t a PDF") }
                        for i in 0..<d.pageCount { if let page = d.page(at: i)?.copy() as? PDFPage { out.insert(page, at: out.pageCount) } }
                    } else {
                        guard let image = NSImage(contentsOfFile: path), image.size.width > 0, let page = PDFPage(image: image, options: [.compressionQuality: 0.85]) else { throw FileOperations.problem("“\(Paths.name(path))” couldn’t be read as a picture") }
                        out.insert(page, at: out.pageCount)
                    }
                }
            }
            let name = (paths.count == 1 ? (Paths.name(first) as NSString).deletingPathExtension : "Combined") + ".pdf"
            return [.created(try FileOperations.produce(name, in: Paths.parent(first)) { if !out.write(toFile: $0) { throw FileOperations.problem("The PDF couldn’t be written") } })]
        }
    }

    /// Runs a tool until it ends or is cancelled.
    static func run(_ tool: String, _ arguments: [String], input: String? = nil, title: String, _ progress: OperationProgress) -> OperationResult {
        var r = OperationResult()
        let p = Process(), problems = Pipe(), feed = Pipe()
        p.executableURL = URL(fileURLWithPath: tool); p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice; p.standardError = problems
        p.standardInput = input == nil ? FileHandle.nullDevice : feed
        do { try p.run() } catch { r.errors = [error.localizedDescription]; return r }
        if let input { try? feed.fileHandleForWriting.write(contentsOf: Data(input.utf8)); try? feed.fileHandleForWriting.close() }
        final class Said: @unchecked Sendable { var text = "" }
        let said = Said(), read = DispatchGroup()
        DispatchQueue.global(qos: .utility).async(group: read) { said.text = String(decoding: problems.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }
        while p.isRunning { if progress.isCancelled { p.terminate(); r.cancelled = true }; usleep(50_000) }
        _ = read.wait(timeout: .now() + 1)
        if !r.cancelled, p.terminationStatus != 0 { r.errors = ["“\(title)” failed" + (said.text.split(separator: "\n").last.map { ": \($0)" } ?? "")] }
        return r
    }
}

extension Browser {
    /// Kinds of the marked items. Enough of them to tell; checking thousands would tell nothing more.
    var targetKinds: Set<UTType> {
        guard active.archive == nil, trashRoot == nil else { return [] }
        return Set(active.targetItems.prefix(200).map { FileServices.type($0.name, isFolder: $0.isDirectory) })
    }

    func quickAction(_ a: Action) {
        let paths = active.targets, kinds = targetKinds
        guard !paths.isEmpty, QuickAction.applies(a, kinds) else { toast.show(a == .createPDF ? "Select pictures or PDFs first" : "Select pictures first"); return }
        let what = Format.items(paths), dir = active.path
        func go(_ doing: String, _ did: String, heavy: Bool = true, writes: [String] = [], _ work: @escaping (OperationProgress) -> OperationResult) {
            let started = Date()
            operate(doing, reads: writes.isEmpty ? paths : [], writes: writes, destination: dir, heavy: heavy, sources: paths, work) { [weak self] r in
                guard let self else { return }
                if -started.timeIntervalSinceNow < 3, writes.isEmpty, let made = r.produced.first { for p in self.panes where p.path == dir { p.clearMarks(); p.reload(select: Paths.name(made)) } }
                self.preview?.follow(force: true)
                self.record(did, r)
            }
        }
        switch a {
        case .rotateLeft: go("Rotating \(what)", "Rotated \(what)", writes: paths) { QuickAction.rotate(paths, quarters: -1, $0) }
        case .rotateRight: go("Rotating \(what)", "Rotated \(what)", writes: paths) { QuickAction.rotate(paths, quarters: 1, $0) }
        case .createPDF: go("Making a PDF from \(what)", "Made a PDF from \(what)") { QuickAction.createPDF(paths, $0) }
        case .removeBackground: go("Removing the background of \(what)", "Removed the background of \(what)") { QuickAction.removeBackground(paths, $0) }
        case .convertImage:
            palette.show(PaletteConfig(label: "Convert \(what) to", placeholder: "Format", hint: "↩ convert     esc cancel     The original stays") { text in
                let q = TextKey.fold(text.trimmingCharacters(in: .whitespaces))
                return QuickAction.formats.filter { q.isEmpty || Matcher.score(q, TextKey.fold($0.title)) != nil }.map { f in
                    PaletteItem(title: f.title, detail: f.detail) { go("Converting \(what)", "Converted \(what) to \(f.title)") { QuickAction.convert(paths, f, $0) } }
                }
            })
        default: break
        }
    }

    func run(_ s: FileService, on paths: [String]) {
        if let w = s.workflow {
            operate("Running “\(s.title)”", reads: paths, writes: [], sources: paths) { QuickAction.run("/usr/bin/automator", ["-i", "-", w], input: paths.joined(separator: "\n"), title: s.title, $0) } done: { r in
                if r.errors.isEmpty, !r.cancelled { self.toast.show("“\(s.title)” is done", seconds: 2) }
            }
            return
        }
        // Its own pasteboard, so what the user copied stays.
        let board = NSPasteboard.withUniqueName()
        board.clearContents()
        board.writeObjects(paths.map { URL(fileURLWithPath: $0) as NSURL })
        board.addTypes([.string], owner: nil)
        board.setString(paths.joined(separator: "\n"), forType: .string)
        // An app that doesn't answer would hold up this one for half a minute.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let started = Date(), worked = NSPerformService(s.name, board), silent = -started.timeIntervalSinceNow > 20
            // The call returns before the other app has read the files, so they stay there for it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 300) { board.releaseGlobally() }
            guard !worked || silent else { return }
            DispatchQueue.main.async { self?.toast.show(silent ? "The app behind “\(s.title)” isn’t answering" : "“\(s.title)” couldn’t be run", error: true) }
        }
    }
    func run(shortcut: String, on paths: [String]) {
        operate("Running “\(shortcut)”", reads: paths, writes: [], sources: paths) { QuickAction.run("/usr/bin/shortcuts", ["run", shortcut] + paths.flatMap { ["-i", $0] }, title: shortcut, $0) } done: { r in
            if r.errors.isEmpty, !r.cancelled { self.toast.show("“\(shortcut)” is done", seconds: 2) }
        }
    }

    static let quickActions: [Action] = [.rotateLeft, .rotateRight, .createPDF, .convertImage, .removeBackground]
    /// Services and shortcuts work on real files, so not on what is in an archive or the Trash.
    func outsideActions() -> [(title: String, group: String, run: () -> Void)] {
        let paths = active.targets
        guard !paths.isEmpty, active.archive == nil, trashRoot == nil else { return [] }
        return FileServices.shared.matching(targetKinds).map { s in (s.title, s.workflow == nil ? "Services" : "Quick Actions", { [weak self] in self?.run(s, on: paths) }) }
            + FileServices.shared.shortcuts.map { n in (n, "Shortcuts", { [weak self] in self?.run(shortcut: n, on: paths) }) }
    }

    // MARK: Tools among the panes

    func open(tool make: @autoclosure () -> ToolView, _ kind: Action, over pair: [PaneView] = [], beside: Bool = false) {
        if let t = tool { closeTool(); if t.kind == kind { return } }
        closePreviewForTool()
        let t = make()
        t.onClose = { [weak self] in self?.closeTool() }
        show(tool: t, over: beside ? coveredBeside() : pair, beside: beside)
        t.begin()
    }
    func showDuplicates() {
        guard active.archive == nil, trashRoot == nil else { toast.show("Not in \(active.archive == nil ? "the Trash" : "an archive")"); return }
        let folder = focusedTool?.place ?? active.path
        open(tool: DuplicatesView(self, folder: folder), .duplicates)
    }
    func showSpaceMap() {
        guard active.archive == nil else { toast.show("Not in an archive"); return }
        let folder = focusedTool?.place ?? active.path
        open(tool: SpaceView(self, folder: folder), .spaceMap)
    }
    func showCompare() {
        if let kind = tool?.kind { closeTool(); if kind == .compare { return } }
        // As on screen, whichever has the keyboard.
        let pair = [active, other].sorted { (panes.firstIndex(of: $0) ?? 0) < (panes.firstIndex(of: $1) ?? 0) }, a = pair[0].path, b = pair[1].path
        guard pair.allSatisfy({ $0.archive == nil && Trash.root(of: $0.path) == nil }) else { toast.show("Only folders can be compared"); return }
        let x = Paths.real(a), y = Paths.real(b)
        if x == y { toast.show("Both panes show the same folder. Open the other one to compare", seconds: 4); return }
        if (x + "/").hasPrefix(y == "/" ? y : y + "/") || (y + "/").hasPrefix(x == "/" ? x : x + "/") { toast.show("One of these folders is inside the other", seconds: 4); return }
        open(tool: CompareView(self, left: a, right: b), .compare, over: pair)
    }
    /// A folder opens, anything else is selected in its folder. The keyboard stays in the tool.
    func showInPane(_ path: String) {
        let opens = Paths.isDirectory(path) && !PackageTypes.isPackage(name: Paths.name(path))
        showBeside(opens ? path : Paths.parent(path), select: opens ? nil : Paths.name(path))
    }
    func sync(_ steps: [SyncStep], _ left: String, _ right: String, deletesOnServers: Bool, then: @escaping () -> Void) {
        let l = displayName(left), r = displayName(right)
        let writes = steps.map { Paths.join($0.kind == .toRight || $0.kind == .trashRight ? right : left, $0.path) }, reads = steps.compactMap { s in s.kind == .toRight ? Paths.join(left, s.path) : s.kind == .toLeft ? Paths.join(right, s.path) : nil }
        operate("Syncing “\(l)” and “\(r)”", kind: .copy, reads: reads, writes: writes, destination: right, heavy: true) { p in
            FileOperations.sync(steps, left, right, deletesOnServers: deletesOnServers, progress: p)
        } done: { [weak self] result in
            self?.record("Synced \(Format.count(result.produced.count, "item")) between “\(l)” and “\(r)”", result)
            if result.cancelled { self?.toast.show("Cancelled after \(Format.count(result.produced.count, "item"))", hint: "⌘Z undo") }
            then()
        }
    }
}
