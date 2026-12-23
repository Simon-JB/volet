import AppKit
import CryptoKit
import FastFinderCore

struct AskError: LocalizedError { let text: String; init(_ t: String) { text = t }; var errorDescription: String? { text } }

/// The language model behind Ask. It runs on this Mac with Core AI, which is part of macOS, so there is nothing
/// to install. Nothing is downloaded until the user agrees to it in Ask, and it is only in memory while Ask is
/// open, as it takes a few GB. Nothing about the user's files goes over the network: the only connection ever
/// made is the download, which sends nothing. Main thread only.
final class LocalModel: NSObject, URLSessionDownloadDelegate {
    static let shared = LocalModel()
    static let name = "Qwen3 4B"
    private struct Part { let path: String, bytes: Int64, sum: String }
    private static let package = "qwen3_4b_4bit_dynamic.aimodel"
    private static let host = URL(string: test("URL") ?? "https://huggingface.co/mlboydaisuke/qwen3-4b-CoreAI-official/resolve/d45dd6c8bd62e79715a8ee3c37075b667221d90c/macos")!
    /// What to fetch and where from. The checksums make sure it is exactly the model Volet was tested with.
    private static let parts: [(from: String, part: Part)] = [
        (package + "/metadata.json", Part(path: package + "/metadata.json", bytes: 105, sum: "5bc12dd0fda788a9afb6bb124609f8cda89b2c11237a9cc4fda7173a0e18b62b")),
        (package + "/main.hash", Part(path: package + "/main.hash", bytes: 32, sum: "86b44f47892e5daddbf5b75cd319a8e2db42e4df23bc1781c37a1d14c3f41fe1")),
        ("tokenizer/tokenizer.json", Part(path: "tokenizer.json", bytes: 11_422_654, sum: "aeb13307a71acd8fe81861d94ad54ab689df773318809eed3cbe794b4492dae4")),
        (package + "/main.mlirb", Part(path: package + "/main.mlirb", bytes: 2_263_457_254, sum: "9942c85b98d16a122a948bd1dfe787f1f1e280781d9513310f0804ad4705d5f3")),
    ]
    static let bytes = parts.reduce(0) { $0 + $1.part.bytes }
    /// Points a test build at another server: FF_MODEL_URL.
    private static func test(_ what: String) -> String? {
        #if DEBUG
        return ProcessInfo.processInfo.environment["FF_MODEL_" + what]
        #else
        return nil
        #endif
    }
    /// Kept free on the disk: macOS uses it when memory runs short, and a full disk stops everything.
    private static let spare: Int64 = 3_000_000_000
    /// What macOS keeps once it has prepared the model for this Mac.
    static let prepared: Int64 = 2_500_000_000

    enum State: Equatable { case unsupported, missing, downloading(Int64), checking, ready }
    private(set) var state = State.missing { didSet { if state != oldValue { onChange?() } } }
    /// Why the last download stopped, if it wasn't asked to.
    private(set) var problem = ""
    var onChange: (() -> Void)?
    /// Goes up each time the model is let go.
    private var session = 0

    /// FF_MODEL points at a folder with a model that is already there, for testing.
    private let folder = ProcessInfo.processInfo.environment["FF_MODEL"] ?? Store.shared.folder + "/Models/" + LocalModel.name
    static let isSupported: Bool = {
        #if canImport(CoreAI)
        if #available(macOS 27.2, *) { return true }
        #endif
        return false
    }()

    override private init() { super.init(); look() }
    func look() {
        switch state { case .downloading, .checking: return; default: break }
        state = !Self.isSupported ? .unsupported : Self.parts.allSatisfy { has($0.part) } ? .ready : .missing
    }
    private func has(_ p: Part) -> Bool { var st = stat(); return stat(folder + "/" + p.path, &st) == 0 && Int64(st.st_size) == p.bytes }
    private var free: Int64 { ((try? FileManager.default.attributesOfFileSystem(forPath: Store.shared.folder))?[.systemFreeSize] as? NSNumber)?.int64Value ?? .max }

    // MARK: Download

    private var download: URLSessionDownloadTask?, current: Part?, resume: Data?, web: URLSession?
    func startDownload() {
        guard state == .missing else { return }
        let needed = Self.bytes + Self.prepared + Self.spare
        guard free > needed else { problem = "This needs \(Format.size(needed)) free, and there is \(Format.size(free))."; onChange?(); return }
        problem = ""
        try? FileManager.default.createDirectory(atPath: folder + "/" + Self.package, withIntermediateDirectories: true)
        let c = URLSessionConfiguration.ephemeral
        c.waitsForConnectivity = true
        web = URLSession(configuration: c, delegate: self, delegateQueue: .main)
        next()
    }
    private func next() {
        guard let web, let (from, part) = Self.parts.first(where: { !has($0.part) }) else { self.web?.finishTasksAndInvalidate(); web = nil; state = .missing; look(); return }
        let t = resume.map { web.downloadTask(withResumeData: $0) } ?? web.downloadTask(with: Self.host.appendingPathComponent(from))
        resume = nil; download = t; current = part
        state = .downloading(arrived)
        t.resume()
    }
    private var arrived: Int64 { Self.parts.filter { has($0.part) }.reduce(0) { $0 + $1.part.bytes } }
    func cancelDownload() {
        guard let t = download else { return }
        download = nil
        let isLarge = current?.bytes ?? 0 > 1_000_000_000
        t.cancel { d in DispatchQueue.main.async { if isLarge { self.resume = d } } }
        web?.finishTasksAndInvalidate(); web = nil
        state = .missing
    }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten n: Int64, totalBytesExpectedToWrite: Int64) {
        // Half a percent at a time is enough to show.
        if t === download, case .downloading(let old) = state { let all = arrived + n; if all - old > Self.bytes / 200 || all < old { state = .downloading(all) } }
    }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo url: URL) {
        guard t === download, let p = current else { return }
        download = nil
        // The file is gone once this returns.
        let done = folder + "/" + p.path, part = done + ".part"
        unlink(part)
        do { try FileManager.default.moveItem(atPath: url.path, toPath: part) } catch { fail(error.localizedDescription); return }
        state = .checking
        DispatchQueue.global(qos: .userInitiated).async {
            let right = Self.sum(part) == p.sum
            DispatchQueue.main.async {
                if right, rename(part, done) == 0 { self.next() } else { unlink(part); self.fail("What arrived wasn’t the expected file. Try again.") }
            }
        }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
        guard let e, task === download else { return }
        if current?.bytes ?? 0 > 1_000_000_000 { resume = (e as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data }
        download = nil
        fail(e.localizedDescription)
    }
    private func fail(_ why: String) { web?.finishTasksAndInvalidate(); web = nil; problem = why; state = .missing; onChange?() }
    private static func sum(_ path: String) -> String {
        guard let h = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? h.close() }
        var sha = SHA256()
        while autoreleasepool(invoking: { guard let d = try? h.read(upToCount: 4 << 20), !d.isEmpty else { return false }; sha.update(data: d); return true }) {}
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Running

    #if canImport(CoreAI)
    private var loaded: Any?, last: Task<Void, Never>?
    var isLoaded: Bool { loaded != nil }
    /// macOS prepares the model for this Mac once, and again after an update.
    private var mark: String { folder + "/prepared" }
    private static let system = ProcessInfo.processInfo.operatingSystemVersionString
    var isPrepared: Bool { (try? String(contentsOfFile: mark, encoding: .utf8)) == Self.system }

    @available(macOS 27.2, *) private struct Loaded { let tokens: Tokens, model: CoreAIModel }
    @available(macOS 27.2, *) @MainActor private func start() async throws -> Loaded {
        if let l = loaded as? Loaded { return l }
        look()
        guard state == .ready else { throw AskError("The model isn’t there any more") }
        let needed = Self.spare + (isPrepared ? 0 : Self.prepared)
        guard free > needed else { throw AskError("Only \(Format.size(free)) free on this disk. The model needs \(Format.size(needed)) \(isPrepared ? "to run safely" : "the first time")") }
        let folder = folder, mine = session
        let l = try await Task.detached(priority: .userInitiated) { () throws -> Loaded in
            guard let t = Tokens(try Data(contentsOf: URL(fileURLWithPath: folder + "/tokenizer.json"))) else { throw AskError("The model’s files are damaged") }
            return Loaded(tokens: t, model: try await CoreAIModel(URL(fileURLWithPath: folder + "/" + Self.package)))
        }.value
        try? Self.system.write(toFile: mark, atomically: true, encoding: .utf8)
        // Ask may have been closed meanwhile.
        guard mine == session else { throw CancellationError() }
        loaded = l
        return l
    }
    /// macOS keeps some 25 MB more after each request, for as long as the model is there.
    private static var isHeavy: Bool {
        var i = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let ok = withUnsafeMutablePointer(to: &i) { p in p.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } } == KERN_SUCCESS
        return ok && i.phys_footprint > most
    }
    #if FF_TRACE
    private static let most = UInt64(ProcessInfo.processInfo.environment["FF_MOST"] ?? "") ?? 2_000_000_000
    #else
    private static let most: UInt64 = 2_000_000_000
    #endif
    /// Frees the memory at once.
    func quit() { session += 1; loaded = nil }

    private var isInUse = false, leaving: Task<Void, Never>?, pressure: DispatchSourceMemoryPressure?
    /// Ask was closed. Loading takes macOS some twenty seconds, so the model stays a while in case Ask is opened
    /// again, unless the Mac needs the memory.
    @MainActor func rest() {
        if Self.isHeavy { isInUse = false; leaving?.cancel(); quit(); return }
        idle()
    }
    /// Nothing is asked for now, though Ask may still be open: it can stay there for hours.
    @MainActor func idle() {
        isInUse = false
        leaving?.cancel()
        leaving = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.stay) * 60_000_000_000)
            if let self, !Task.isCancelled, !self.isInUse { self.quit() }
        }
        guard pressure == nil else { return }
        let p = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        p.setEventHandler { [weak self] in if let self, !self.isInUse { self.leaving?.cancel(); self.quit() } }
        p.activate()
        pressure = p
    }
    @MainActor private func wake() { isInUse = true; leaving?.cancel() }

    /// Reading ahead of a plan, which something else that is asked meanwhile doesn't wait for.
    private var warming: Task<Void, Error>?, isHurried = false
    /// Gets the model going while the request is being typed, and has it read what every plan starts with.
    @MainActor func warmUp() {
        guard #available(macOS 27.2, *), state == .ready else { return }
        wake()
        // Started afresh while the answer is being read, as macOS gives back what it kept only then.
        if isLoaded, Self.isHeavy { quit() }
        isHurried = false
        let before = last, mine = session
        last = Task { @MainActor in
            await before?.value
            guard mine == self.session, let l = try? await self.start(), !self.isHurried else { return }
            let t = Task.detached(priority: .userInitiated) {
                try l.model.begin(3072)
                _ = try await l.model.scores(after: Self.opening(AskPrompt.system, l.tokens), last: 1)
            }
            self.warming = t
            _ = try? await t.value
            self.warming = nil
        }
    }

    /// One answer, in the shape given. One at a time: a request that was stopped finishes its last step first.
    @MainActor func ask(_ system: String, _ user: String, schema: Shape, longest: Int = 600, progress: ((String) -> Void)? = nil) async throws -> String {
        guard #available(macOS 27.2, *) else { throw AskError("Ask needs macOS 27.2") }
        wake()
        if system != AskPrompt.system { isHurried = true; warming?.cancel() }
        let before = last
        let work = Task { @MainActor () throws -> String in
            await before?.value
            try Task.checkCancellation()
            let l = try await self.start()
            return try await Task.detached(priority: .userInitiated) {
                let prompt = Self.conversation(system, user, l.tokens)
                try l.model.begin(prompt.count + longest)
                return try await Writer.write(schema, l.tokens, l.model, prompt: prompt, progress: progress)
            }.cancellable()
        }
        last = Task { _ = try? await work.value }
        do { return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() } }
        catch let e as CoreAIModel.Unusable { throw AskError("The model can’t be used: \(e.why)") }
    }
    #else
    var isLoaded: Bool { false }
    var isPrepared: Bool { false }
    func quit() {}
    @MainActor func rest() {}
    @MainActor func idle() {}
    func warmUp() {}
    @MainActor func ask(_ system: String, _ user: String, schema: Shape, longest: Int = 600, progress: ((String) -> Void)? = nil) async throws -> String { throw AskError("This copy of Volet was built without Ask") }
    #endif
    static func opening(_ system: String, _ t: Tokens) -> [Int32] {
        func m(_ s: String) -> [Int32] { t.mark(s).map { [$0] } ?? [] }
        return m("<|im_start|>") + t.encode("system\n" + system) + m("<|im_end|>") + t.encode("\n") + m("<|im_start|>")
    }
    static func conversation(_ system: String, _ user: String, _ t: Tokens) -> [Int32] {
        func m(_ s: String) -> [Int32] { t.mark(s).map { [$0] } ?? [] }
        return opening(system, t) + t.encode("user\n" + user) + m("<|im_end|>") + t.encode("\n")
            + m("<|im_start|>") + t.encode("assistant\n") + m("<think>") + t.encode("\n\n") + m("</think>") + t.encode("\n\n")
    }
    /// Minutes the model stays in memory after it was last used.
    static let stay = 10
    @MainActor func ask(_ r: AskPrompt.Reading, longest: Int = 600, progress: ((String) -> Void)? = nil) async throws -> String { try await ask(r.system, r.user, schema: r.schema, longest: longest, progress: progress) }
}

private extension Task where Failure == Error {
    /// Waits for it, and stops it if the one waiting is stopped.
    func cancellable() async throws -> Success { try await withTaskCancellationHandler { try await value } onCancel: { cancel() } }
}
