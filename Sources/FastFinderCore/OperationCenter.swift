import Foundation

/// One queued, running or finished piece of file work.
public final class FileOperation {
    public enum Kind: Sendable { case copy, move, trash, measure, other }
    public enum State: Sendable { case queued, running, done, failed, cancelled }

    public let kind: Kind
    public let label: String
    /// Folder to show when the operation is picked in the panel.
    public let destination: String?
    /// Heavy work counts towards the simultaneous limit; instant work never waits for it.
    public let isHeavy: Bool
    public let progress = OperationProgress()
    public fileprivate(set) var state = State.queued
    public fileprivate(set) var result = OperationResult()
    public fileprivate(set) var startedAt: Date?
    public fileprivate(set) var finishedAt: Date?
    /// Bytes per second, smoothed.
    public private(set) var rate = 0.0
    /// Runs the failed part again, when that makes sense.
    public var retry: (() -> Void)?

    let reads: PathSet, writes: PathSet
    let work: (OperationProgress) -> OperationResult
    let completion: (FileOperation) -> Void
    fileprivate var skipsLimit = false
    private var sampled: (at: Date, bytes: Int64)?

    public init(kind: Kind, label: String, reads: [String] = [], writes: [String], destination: String? = nil, isHeavy: Bool,
                work: @escaping (OperationProgress) -> OperationResult, completion: @escaping (FileOperation) -> Void = { _ in }) {
        self.kind = kind; self.label = label; self.destination = destination; self.isHeavy = isHeavy
        self.reads = PathSet(reads); self.writes = PathSet(writes)
        self.work = work; self.completion = completion
    }

    public var isActive: Bool { state == .queued || state == .running }
    public var isPaused: Bool { isActive && progress.isPaused }
    public var secondsLeft: Double? {
        let s = progress.snapshot
        guard state == .running, !isPaused, s.measured, s.copiesData, rate > 1 else { return nil }
        return Double(max(0, s.totalBytes - s.bytes)) / rate
    }

    /// Call a few times a second to keep the speed current.
    public func sample(now: Date = Date()) {
        let bytes = progress.snapshot.bytes
        if let last = sampled {
            let dt = now.timeIntervalSince(last.at)
            guard dt > 0.05 else { return }
            let instant = Double(bytes - last.bytes) / dt
            rate = rate == 0 ? instant : rate * 0.8 + instant * 0.2
        }
        sampled = (now, bytes)
    }

    func conflicts(with other: FileOperation) -> Bool {
        writes.overlaps(other.writes) || writes.overlaps(other.reads) || reads.overlaps(other.writes)
    }
}

/// Paths compared as places on disk: a folder overlaps everything inside it.
struct PathSet {
    private var paths: Set<String> = []
    private var ancestors: Set<String> = []

    init(_ list: [String]) {
        var parents: [String: String] = [:]
        for p in list {
            let dir = Paths.parent(p)
            let real = parents[dir] ?? { let r = Paths.real(dir); parents[dir] = r; return r }()
            let full = Paths.join(real, Paths.name(p)).lowercased()
            paths.insert(full)
            var up = Paths.parent(full)
            while up.count > 1, ancestors.insert(up).inserted { up = Paths.parent(up) }
        }
    }
    func overlaps(_ o: PathSet) -> Bool {
        !paths.isDisjoint(with: o.paths) || !paths.isDisjoint(with: o.ancestors) || !ancestors.isDisjoint(with: o.paths)
    }
}

/// Runs operations side by side, up to a limit. Ones touching the same files always run in
/// the order they were asked for. Use from the main thread only.
public final class OperationCenter {
    /// Oldest first; finished ones stay until cleared.
    public private(set) var operations: [FileOperation] = []
    public var limit: Int { didSet { limit = max(1, min(8, limit)); pump() } }
    public var onChange: (() -> Void)?
    private let queue = DispatchQueue(label: "file operations", qos: .userInitiated, attributes: .concurrent)
    private var activity: NSObjectProtocol?

    public init(limit: Int = 3) { self.limit = max(1, min(8, limit)) }

    public var active: [FileOperation] { operations.filter(\.isActive) }

    public func add(_ op: FileOperation) {
        operations.append(op)
        let finished = operations.filter { !$0.isActive }
        if finished.count > 60 { operations.removeAll { o in finished.prefix(finished.count - 60).contains { $0 === o } } }
        pump()
    }

    /// An earlier, unfinished operation this one has to wait for.
    public func blocker(of op: FileOperation) -> FileOperation? {
        for earlier in operations {
            if earlier === op { return nil }
            if earlier.isActive, op.conflicts(with: earlier) { return earlier }
        }
        return nil
    }

    public func togglePause(_ op: FileOperation) {
        guard op.isActive else { return }
        op.progress.setPaused(!op.progress.isPaused)
        pump()
    }
    public func cancel(_ op: FileOperation) {
        guard op.isActive else { return }
        op.progress.cancel()
        if op.state == .queued {
            op.result.cancelled = true
            finish(op, .cancelled)
        } else { onChange?() }
    }
    public func cancelAll() { active.reversed().forEach(cancel) }
    /// Starts a queued operation even if the limit is reached.
    public func startNow(_ op: FileOperation) { op.skipsLimit = true; op.progress.setPaused(false); pump() }
    public func remove(_ op: FileOperation) { if !op.isActive { operations.removeAll { $0 === op }; onChange?() } }
    public func clearFinished() { operations.removeAll { !$0.isActive }; onChange?() }

    private func pump() {
        // A paused operation gives up its slot.
        var busy = operations.filter { $0.state == .running && $0.isHeavy && !$0.isPaused }.count
        for op in operations where op.state == .queued && !op.isPaused {
            if op.isHeavy && !op.skipsLimit && busy >= limit { continue }
            if blocker(of: op) != nil { continue }
            if op.isHeavy { busy += 1 }
            start(op)
        }
        if operations.contains(where: \.isActive) {
            // Keeps the Mac from sleeping or slowing the app mid-copy.
            if activity == nil { activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "File operations") }
        } else if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        onChange?()
    }

    private func start(_ op: FileOperation) {
        op.state = .running
        op.startedAt = Date()
        queue.async {
            let result = op.work(op.progress)
            DispatchQueue.main.async {
                op.result = result
                self.finish(op, result.cancelled ? .cancelled : result.errors.isEmpty ? .done : .failed)
            }
        }
    }
    private func finish(_ op: FileOperation, _ state: FileOperation.State) {
        op.state = state
        op.finishedAt = Date()
        op.completion(op)
        pump()
    }
}
