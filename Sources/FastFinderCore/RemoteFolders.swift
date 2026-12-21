import Foundation

/// Lists folders on servers. A load belongs to the folder, not to the pane that asked: it goes on when
/// the pane moves elsewhere, and what it finds is kept for coming back. Use from the main thread.
public final class RemoteFolders {
    public struct Listing { public let items: [FileItem], loaded: Date, took: TimeInterval, free: (bytes: Int64, share: Double)? }
    public enum Event { case partial([FileItem]), done(Listing), failed(Error) }
    /// Reads one folder, passing on what it has every so often.
    public typealias Reader = @Sendable (_ path: String, _ found: @escaping ([FileItem]) -> Void) throws -> [FileItem]

    private final class Job {
        let path: String, server: String, asked = Date()
        var count = 0, lastNews = Date(), started = false, again = false, dropped = false
        init(_ p: String, _ s: String) { path = p; server = s }
    }
    private let read: Reader
    /// Loads nobody is looking at leave room for the one that is.
    private let background: Int, foreground: Int
    private var jobs: [String: Job] = [:], waiting: [Job] = [], running: [String: Int] = [:], queues: [String: DispatchQueue] = [:]
    private var kept: [String: Listing] = [:], order: [String] = []
    private let maxItems: Int
    /// Folders on screen. They go first.
    public var isShown: (String) -> Bool = { _ in false }
    public var onEvent: ((String, Event) -> Void)?

    public init(background: Int = 3, foreground: Int = 6, maxItems: Int = 200_000, read: @escaping Reader = { try DirectoryLoader.load($0, found: $1) }) {
        self.background = background; self.foreground = foreground; self.maxItems = maxItems; self.read = read
    }

    public func listing(_ path: String) -> Listing? { kept[path] }
    /// How a load is going; nil when there is none.
    public func progress(_ path: String) -> (count: Int, since: Date, lastNews: Date, waiting: Bool)? {
        jobs[path].map { ($0.count, $0.asked, $0.lastNews, !$0.started) }
    }
    public var active: Int { jobs.count }

    /// Asking twice shares one load. `again`: something changed, so a load already under way isn't enough.
    public func load(_ path: String, server: String, again: Bool = false) {
        if let j = jobs[path] {
            if j.started { j.again = j.again || again } else { waiting.removeAll { $0 === j }; waiting.append(j) }
        } else {
            let j = Job(path, server)
            jobs[path] = j
            waiting.append(j)
            // A long trail of folders passed through isn't worth finishing.
            while waiting.count > 24, let i = waiting.firstIndex(where: { !isShown($0.path) }) { jobs[waiting.remove(at: i).path] = nil }
        }
        pump()
    }

    /// Forgets a server that is gone. Loads still stuck on it end on their own, unheard.
    public func forget(server: String) {
        waiting.removeAll { $0.server == server }
        for (p, j) in jobs where j.server == server { j.dropped = true; jobs[p] = nil }
        running[server] = nil
        queues[server] = nil
        for p in kept.keys where p == server || p.hasPrefix(server + "/") { kept[p] = nil; order.removeAll { $0 == p } }
    }

    private func pump() {
        // The latest request first, and what's on screen before anything else.
        for shown in [true, false] {
            for j in waiting.reversed() where isShown(j.path) == shown {
                guard running[j.server, default: 0] < (shown ? foreground : background) else { continue }
                waiting.removeAll { $0 === j }
                start(j)
            }
        }
    }

    private func start(_ j: Job) {
        j.started = true
        j.lastNews = Date()
        running[j.server, default: 0] += 1
        // Each server has its own threads, so one that hangs holds up nothing else.
        let queue = queues[j.server] ?? DispatchQueue(label: "server", qos: .userInitiated, attributes: .concurrent)
        queues[j.server] = queue
        let path = j.path, read = self.read, begun = Date()
        final class Sent: @unchecked Sendable { var last = Date(), items: [FileItem] = [] }
        queue.async { [weak self] in
            let sent = Sent()
            let result = Result {
                try read(path) { more in
                    sent.items += more
                    guard -sent.last.timeIntervalSinceNow > 0.2 else { return }
                    sent.last = Date()
                    let so = sent.items
                    DispatchQueue.main.async {
                        guard let self, !j.dropped else { return }
                        j.count = so.count
                        j.lastNews = Date()
                        self.onEvent?(path, .partial(so))
                    }
                }
            }
            var free: (Int64, Double)?, fs = statfs()
            if case .success = result, statfs(path, &fs) == 0, fs.f_blocks > 0 {
                free = (Int64(clamping: fs.f_bavail) * Int64(fs.f_bsize), Double(fs.f_bavail) / Double(fs.f_blocks))
            }
            DispatchQueue.main.async {
                guard let self, !j.dropped else { return }
                self.finish(j, result.map { Listing(items: $0, loaded: Date(), took: -begun.timeIntervalSinceNow, free: free) })
            }
        }
    }

    private func finish(_ j: Job, _ result: Result<Listing, Error>) {
        running[j.server, default: 1] -= 1
        jobs[j.path] = nil
        switch result {
        case .success(let l):
            keep(j.path, l)
            // Already out of date: shown, but read once more.
            if j.again { load(j.path, server: j.server) }
            onEvent?(j.path, .done(l))
        case .failure(let e):
            kept[j.path] = nil
            order.removeAll { $0 == j.path }
            onEvent?(j.path, .failed(e))
        }
        pump()
    }

    private func keep(_ path: String, _ l: Listing) {
        order.removeAll { $0 == path }
        order.append(path)
        kept[path] = l
        while order.count > 1, order.count > 300 || order.reduce(0, { $0 + (kept[$1]?.items.count ?? 0) }) > maxItems { kept[order.removeFirst()] = nil }
    }
}
