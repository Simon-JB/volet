import CoreServices
import Foundation
import SQLite3

/// Adds up everything inside a folder, remembering each folder on the way. Can stop and carry on later.
public final class FolderWalk: @unchecked Sendable {
    public let root: String
    /// Folders in the order they were found, so a parent always comes before what's inside it.
    private(set) var names: [String] = [], parents: [Int32] = [], own: [Int64] = [], skipped: Set<Int32> = []
    public private(set) var unreadable = 0
    private var waiting: [(Int32, String)], working = 0, stopping = false
    private let condition = NSCondition(), skip: (String) -> Bool, device: dev_t?

    /// `device`: the disk to stay on, when not the one `root` is on.
    public init(_ root: String, device: dev_t? = nil, skip: @escaping (String) -> Bool = { _ in false }) {
        self.root = root; self.skip = skip
        var st = stat()
        self.device = device ?? (stat(root, &st) == 0 ? st.st_dev : nil)
        names = [Paths.name(root)]; parents = [-1]; own = [0]; waiting = [(0, root)]
    }

    /// False when stopped early. Files that are only in the cloud take no room here and don't count, nor do other disks.
    public func run(stop: @escaping () -> Bool = { false }) -> Bool {
        stopping = false
        DispatchQueue.concurrentPerform(iterations: min(6, ProcessInfo.processInfo.activeProcessorCount)) { _ in
            condition.lock()
            defer { condition.broadcast(); condition.unlock() }
            while true {
                while waiting.isEmpty, working > 0, !stopping { condition.wait() }
                if stop() { stopping = true }
                guard !stopping, let (index, dir) = waiting.popLast() else { return }
                working += 1
                condition.unlock()
                var bytes: Int64 = 0, inside: [(name: String, enter: Bool)] = [], failed = false, st = stat()
                if stat(dir, &st) != 0 { failed = true } else if st.st_dev == device {
                    do { try DirectoryLoader.sizes(dir) { name, isFolder, isHere, size in if isFolder { inside.append((name, isHere)) } else { bytes += size } } } catch { failed = true }
                }
                let passed = inside.map { skip(Paths.join(dir, $0.name)) }
                condition.lock()
                own[Int(index)] = bytes
                if failed { unreadable += 1; if index == 0 { skipped.insert(0) } }
                for (i, f) in inside.enumerated() {
                    let n = Int32(names.count)
                    names.append(f.name); parents.append(index); own.append(0)
                    if passed[i] { skipped.insert(n) } else if f.enter { waiting.append((n, Paths.join(dir, f.name))) }
                }
                working -= 1
                condition.broadcast()
            }
        }
        return waiting.isEmpty
    }

    /// Total of each folder, or -1 where something inside was skipped.
    var totals: [Int64] {
        var t = own
        for i in skipped { t[Int(i)] = -1 }
        for i in stride(from: t.count - 1, to: 0, by: -1) {
            let p = Int(parents[i])
            t[p] = t[i] < 0 || t[p] < 0 ? -1 : t[p] + t[i]
        }
        return t
    }
    public var total: Int64 { max(0, totals[0]) }
}

/// The size of every folder measured so far, kept on disk and up to date.
///
/// Each folder is stored with what its own files add up to, so when macOS reports a change only
/// that one folder is read again and the totals above it are added up anew. macOS also reports
/// what changed while the app was closed.
public final class SizeIndex: @unchecked Sendable {
    /// `total` when something inside was left out on purpose, and when not worked out yet.
    private static let partial: Int64 = -1, unknown: Int64 = -2

    /// Folders in which a size changed, and the end of a request, which may have been dropped for later ones. On the main queue.
    public var onChange: ((Set<String>) -> Void)?, onFinished: ((String, _ complete: Bool) -> Void)?
    /// Changes are gathered for longer while nobody is looking.
    public var isWatched: Bool { get { lock.withLock { watched } } set { lock.withLock { watched = newValue } } }

    private let file: String, ownFolder: String, skip: (String) -> Bool, identity: String
    private let queue = DispatchQueue(label: "folder-sizes", qos: .utility), walkQueue = DispatchQueue(label: "folder-walk", qos: .utility)
    private let lock = NSLock(), readLock = NSLock()
    private var writer: Database?, reader: Database?, stream: FSEventStreamRef?
    private var watched = true
    // Used on `queue` only.
    private var nextID: Int64 = 2, lastEvent: UInt64 = 0, safeEvent: UInt64 = 0, restarting = false, savedEvent = Date.distantPast
    private var dirty: Set<String> = [], deep: Set<String> = [], flushPlanned = false
    private var walks: [ObjectIdentifier: (root: String, changed: Set<String>)] = [:]
    private var changed: Set<String> = [], notifyPlanned = false
    // Guarded by `lock`.
    private final class Job {
        /// `again`: full paths whose size is known but may have changed.
        let dir: String, shown: String, again: Bool; var names: [String], walk: FolderWalk?
        init(_ d: String, _ s: String, _ n: [String], again a: Bool = false) { dir = d; shown = s; names = n; again = a }
    }
    private var jobs: [Job] = [], running = false, interrupted = false

    /// `identity`: anything that changes what is skipped; sizes kept under another one are dropped.
    public init(file: String, identity: String = "", skip: @escaping (String) -> Bool = { _ in false }) {
        self.file = file; self.skip = { $0 == "/Volumes" || skip($0) }; self.identity = identity
        ownFolder = Paths.real(Paths.parent(file))
        queue.async { self.start() }
    }

    // MARK: Asking

    /// Sizes of the folders directly inside, as far as known. Fast enough to call while opening a folder.
    public func sizes(in dir: String) -> [String: Int64] {
        let real = Paths.real(dir)
        readLock.lock(); defer { readLock.unlock() }
        if reader == nil { reader = Database(file) }
        guard let db = reader, let row = chain(db, real)?.last else { return [:] }
        var out: [String: Int64] = [:]
        db.run("SELECT name, total FROM dir WHERE parent = ? AND total >= 0", row.id) { out[$0.text(0)] = $0.int(1) }
        return out
    }

    /// Works out sizes that aren't known yet, the latest request first. Only for disks in this Mac or plugged into it.
    public func want(_ dir: String, _ names: [String]) {
        DispatchQueue.global(qos: .utility).async { [self] in
            let real = Paths.real(dir)
            var fs = statfs()
            guard statfs(real, &fs) == 0, fs.f_flags & UInt32(MNT_LOCAL) != 0 else { finished(dir, true); return }
            lock.lock()
            let old = jobs.firstIndex { !$0.again && $0.dir == real }.map { jobs.remove(at: $0) }
            let job = Job(real, dir, names)
            job.walk = old?.walk
            jobs.append(job)
            var dropped: [Job] = []
            while jobs.count > 8, let i = jobs.firstIndex(where: { !$0.again }) { dropped.append(jobs.remove(at: i)) }
            interrupted = true
            let begin = !running
            running = true
            lock.unlock()
            for j in dropped { if let w = j.walk { forget(w) }; finished(j.shown, false) }
            if begin { walkQueue.async { self.work() } }
        }
    }

    private func work() {
        while true {
            lock.lock()
            interrupted = false
            guard let job = jobs.last else { running = false; lock.unlock(); return }
            // `want` may replace the job at any time, so what it holds is only touched under the lock.
            var current = job.walk
            let name = current == nil && !job.names.isEmpty ? job.names.removeFirst() : nil
            if current == nil, name == nil { jobs.removeAll { $0 === job } }
            lock.unlock()
            if current == nil {
                guard let name else {
                    if !job.again { finished(job.shown, true) }
                    continue
                }
                let path = job.again ? name : Paths.join(job.dir, name)
                let known = queue.sync { writer.flatMap { self.chain($0, path)?.last?.total } ?? Self.unknown }
                if job.again ? known == Self.unknown : known != Self.unknown || skip(path) { continue }
                let walk = FolderWalk(path, skip: skip)
                begin(walk)
                let kept = lock.withLock { () -> Bool in
                    guard jobs.contains(where: { $0 === job }) else { return false }
                    job.walk = walk
                    return true
                }
                // Replaced meanwhile by a job that asks for its own names.
                if !kept { forget(walk); continue }
                current = walk
            }
            if let walk = current, walk.run(stop: { [self] in lock.withLock { interrupted } }) {
                record(walk)
                lock.withLock { for j in jobs where j.walk === walk { j.walk = nil } }
            }
        }
    }
    /// After everything asked for, adds up folders that may have changed without macOS saying where.
    private func checkAgain(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        lock.lock()
        jobs.removeAll { $0.again && $0.walk == nil }
        jobs.insert(Job("", "", paths, again: true), at: 0)
        let begin = !running
        running = true
        lock.unlock()
        if begin { walkQueue.async { self.work() } }
    }
    private func finished(_ dir: String, _ complete: Bool) { queue.async { self.notify(); DispatchQueue.main.async { self.onFinished?(dir, complete) } } }

    /// Call before a walk made elsewhere starts, so changes made meanwhile aren't lost. Then `record` or `forget` it.
    public func begin(_ w: FolderWalk) { queue.sync { walks[ObjectIdentifier(w)] = (w.root, []) } }
    public func forget(_ w: FolderWalk) { queue.async { self.walks[ObjectIdentifier(w)] = nil } }
    public func record(_ w: FolderWalk) {
        queue.sync {
            let missed = walks.removeValue(forKey: ObjectIdentifier(w))?.changed ?? []
            guard let db = writer else { return }
            db.transaction {
                guard let above = chain(db, Paths.parent(w.root), create: true), let up = above.last else { return }
                insert(db, w, into: up.id)
                addUp(db, [above])
                changed.insert(up.path)
            }
            dirty.formUnion(missed)
            if !missed.isEmpty { planFlush() }
            planNotify()
        }
    }

    /// Looks at these places again now, rather than when macOS reports them.
    public func touch(_ paths: [String]) {
        queue.async { [self] in
            for p in paths {
                let up = Paths.real(Paths.parent(p))
                note(up)
                note(Paths.join(up, Paths.name(p)))
            }
            flush()
            notify()
        }
    }
    public func forget(_ path: String) {
        queue.async { [self] in
            guard let db = writer, let row = chain(db, path)?.last, row.path == path else { return }
            db.transaction { remove(db, row.id); db.run("DELETE FROM dir WHERE parent = ? AND name = ?", row.parent, row.name) }
        }
    }
    /// Waits until everything reported so far is taken in, and remembers where to carry on.
    public func close() {
        lock.withLock { jobs = []; interrupted = true }
        queue.sync { [self] in
            stopListening()
            // Changes not taken in yet are reported again next time.
            if dirty.isEmpty, deep.isEmpty { saveEvent() }
            writer = nil
        }
        readLock.withLock { reader = nil }
    }
    /// For tests.
    func deafen() { queue.sync { stopListening() } }
    func lostTrack(of p: String) { queue.sync { note(p, deep: true); flush() } }

    // MARK: Changes

    private func start() {
        // One at a time: two connections setting up the same new file would get in each other's way.
        writer = readLock.withLock { Database(file) }
        guard let db = writer else { return }
        var st = stat()
        stat(ownFolder, &st)
        let history = FSEventsCopyUUIDForDevice(st.st_dev).map { CFUUIDCreateString(nil, $0) as String } ?? ""
        let now = FSEventsGetCurrentEventId(), who = "1|" + history + "|" + identity
        lastEvent = UInt64(db.value("event") ?? "") ?? 0
        if db.value("identity") != who || lastEvent == 0 || lastEvent > now {
            db.transaction {
                db.run("DELETE FROM dir")
                db.set("identity", who); db.set("event", String(now)); db.set("next", "2")
            }
            lastEvent = now
        }
        nextID = Int64(db.value("next") ?? "") ?? 2
        // Other disks may have changed anywhere while they were away.
        if let v = chain(db, "/Volumes")?.last, v.path == "/Volumes" { db.transaction { remove(db, v.id) } }

        listen()
    }

    private func listen() {
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, raw, flags, ids in
            guard let info else { return }
            let me = Unmanaged<SizeIndex>.fromOpaque(info).takeUnretainedValue(), paths = raw.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            // Too much at once to pass on. macOS still has it written down, so carry on from before that.
            if (0..<count).contains(where: { flags[$0] & UInt32(kFSEventStreamEventFlagUserDropped) != 0 }) { me.listenAgain(); return }
            me.safeEvent = me.lastEvent
            for i in 0..<count { me.received(paths[i], Int(flags[i]), ids[i]) }
            if !me.dirty.isEmpty || !me.deep.isEmpty { me.planFlush() }
        }
        stream = FSEventStreamCreate(nil, callback, &context, ["/"] as CFArray, lastEvent, 0.7, UInt32(kFSEventStreamCreateFlagNoDefer))
        safeEvent = lastEvent
        if let stream { FSEventStreamSetDispatchQueue(stream, queue); FSEventStreamStart(stream) }
    }
    private func stopListening() {
        if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
        stream = nil
    }
    private func listenAgain() {
        guard !restarting else { return }
        restarting = true
        lastEvent = safeEvent
        queue.async { self.stopListening() }
        // By then, repeated changes to the same folders have been written down as one.
        queue.asyncAfter(deadline: .now() + 1) { self.restarting = false; if self.writer != nil { self.listen() } }
    }

    private func received(_ raw: UnsafePointer<CChar>, _ flags: Int, _ id: UInt64) {
        if flags & kFSEventStreamEventFlagHistoryDone != 0 { return }
        lastEvent = max(lastEvent, id)
        var p = String(cString: raw)
        while p.utf8.count > 1, p.utf8.last == UInt8(ascii: "/") { p.removeLast() }
        let data = "/System/Volumes/Data"
        if p.hasPrefix(data + "/") { p.removeFirst(data.count) }
        if flags & kFSEventStreamEventFlagUnmount != 0 { forget(p); return }
        // Saving sizes is itself a change, which must not lead to saving again.
        if p == ownFolder || p.hasPrefix(ownFolder + "/") { return }
        note(p, deep: flags & kFSEventStreamEventFlagMustScanSubDirs != 0)
    }
    private func note(_ p: String, deep all: Bool = false) {
        for (k, w) in walks where p == w.root || p.hasPrefix(w.root + "/") || (all && w.root.hasPrefix(p)) { walks[k]!.changed.insert(p) }
        if all { deep.insert(p) } else { dirty.insert(p) }
    }
    private func planFlush() {
        guard !flushPlanned else { return }
        flushPlanned = true
        queue.asyncAfter(deadline: .now() + (isWatched ? 0.3 : 10)) { self.flushPlanned = false; self.flush() }
    }

    private func flush() {
        guard let db = writer else { return }
        let paths = dirty.sorted { $0.utf8.count < $1.utf8.count }, all = deep
        dirty = []; deep = []
        guard !paths.isEmpty || !all.isEmpty else { return }
        var again: [String] = []
        db.transaction {
            var touched: [[Row]] = []
            for p in all {
                if let row = chain(db, p)?.last { again += measured(db, row) }
            }
            for p in paths { if let c = chain(db, p), c.last?.path == p { look(db, c, &touched) } }
            addUp(db, touched)
            if -savedEvent.timeIntervalSinceNow > 30 || !touched.isEmpty { saveEvent() }
        }
        checkAgain(again)
        planNotify()
    }
    /// The folder itself if it was added up, or else the outermost ones inside that were.
    private func measured(_ db: Database, _ row: Row) -> [String] {
        if row.own >= 0 { return [row.path] }
        var inside: [Row] = []
        db.run("SELECT id, name, own, total FROM dir WHERE parent = ?", row.id) { let n = $0.text(1); inside.append(Row(id: $0.int(0), parent: row.id, name: n, path: Paths.join(row.path, n), own: $0.int(2), total: $0.int(3))) }
        return inside.flatMap { measured(db, $0) }
    }
    private func saveEvent() { writer?.set("event", String(lastEvent)); savedEvent = Date() }

    /// Reads one folder again and compares it with what is kept.
    private func look(_ db: Database, _ c: [Row], _ touched: inout [[Row]]) {
        let row = c.last!
        var own: Int64 = 0, names: [String] = [], st = stat()
        do {
            try DirectoryLoader.sizes(row.path) { name, isFolder, _, size in if isFolder { names.append(name) } else { own += size } }
        } catch {
            guard let e = error as? FileError, e.code == ENOENT || e.code == ENOTDIR, row.id != 1 else { return }
            remove(db, row.id)
            db.run("DELETE FROM dir WHERE parent = ? AND name = ?", row.parent, row.name)
            changed.insert(Paths.parent(row.path))
            touched.append(Array(c.dropLast()))
            return
        }
        var known: [String: Int64] = [:]
        db.run("SELECT name, id FROM dir WHERE parent = ?", row.id) { known[$0.text(0)] = $0.int(1) }
        var added: [String] = []
        for n in names where known.removeValue(forKey: n) == nil { added.append(n) }
        for (name, id) in known { remove(db, id); db.run("DELETE FROM dir WHERE parent = ? AND name = ?", row.id, name) }
        if row.own >= 0 {
            stat(row.path, &st)
            for n in added {
                let p = Paths.join(row.path, n), w = FolderWalk(p, device: st.st_dev, skip: skip)
                if skip(p) { put(db, row.id, n, newID(db), Self.unknown, Self.partial); continue }
                _ = w.run()
                insert(db, w, into: row.id)
            }
            if own != row.own { db.run("UPDATE dir SET own = ? WHERE parent = ? AND name = ?", own, row.parent, row.name) }
            if !added.isEmpty || !known.isEmpty { changed.insert(row.path) }
            touched.append(c)
        }
    }

    // MARK: Storage

    private struct Row { let id: Int64, parent: Int64, name: String, path: String, own: Int64, total: Int64 }

    /// The rows from "/" down to `path`, or nil if it isn't there.
    private func chain(_ db: Database, _ path: String, create: Bool = false) -> [Row]? {
        var rows = [Row(id: 1, parent: 0, name: "/", path: "/", own: Self.unknown, total: Self.unknown)], at = ""
        for part in path.split(separator: "/") {
            let name = String(part), up = rows.last!.id
            at += "/" + name
            var found: Row?
            db.run("SELECT id, own, total FROM dir WHERE parent = ? AND name = ?", up, name) { found = Row(id: $0.int(0), parent: up, name: name, path: at, own: $0.int(1), total: $0.int(2)) }
            if found == nil {
                guard create else { return nil }
                let id = newID(db)
                put(db, up, name, id, Self.unknown, Self.unknown)
                found = Row(id: id, parent: up, name: name, path: at, own: Self.unknown, total: Self.unknown)
            }
            rows.append(found!)
        }
        return rows
    }
    private func newID(_ db: Database, _ count: Int = 1) -> Int64 {
        let id = nextID
        nextID += Int64(count)
        db.set("next", String(nextID))
        return id
    }
    private func put(_ db: Database, _ parent: Int64, _ name: String, _ id: Int64, _ own: Int64, _ total: Int64) {
        db.run("INSERT OR REPLACE INTO dir (parent, name, id, own, total) VALUES (?, ?, ?, ?, ?)", parent, name, id, own, total)
    }
    /// Everything below a folder, but not the folder itself.
    private func remove(_ db: Database, _ id: Int64) {
        db.run("WITH RECURSIVE s(i) AS (SELECT ? UNION ALL SELECT dir.id FROM dir JOIN s ON dir.parent = s.i) DELETE FROM dir WHERE parent IN (SELECT i FROM s)", id)
    }
    private func insert(_ db: Database, _ w: FolderWalk, into parent: Int64) {
        var old: Int64?
        db.run("SELECT id FROM dir WHERE parent = ? AND name = ?", parent, w.names[0]) { old = $0.int(0) }
        if let old { remove(db, old) }
        let totals = w.totals, first = newID(db, w.names.count)
        for i in w.names.indices {
            put(db, i == 0 ? parent : first + Int64(w.parents[i]), w.names[i], first + Int64(i), w.skipped.contains(Int32(i)) ? Self.unknown : w.own[i], totals[i])
        }
    }
    /// Adds up these folders again, and those above them as long as something changes.
    private func addUp(_ db: Database, _ chains: [[Row]]) {
        var todo: [Int: [Int64: Row]] = [:], above: [Int64: Row] = [:]
        for c in chains { for r in c { above[r.id] = r }; if let r = c.last { todo[c.count, default: [:]][r.id] = r } }
        while let depth = todo.keys.max() {
            for r in todo.removeValue(forKey: depth)!.values {
                var own = Self.unknown, total = Self.unknown, sum: Int64 = 0, least: Int64 = 0
                db.run("SELECT own, total FROM dir WHERE parent = ? AND name = ?", r.parent, r.name) { own = $0.int(0); total = $0.int(1) }
                guard own >= 0 else { continue }
                db.run("SELECT COALESCE(SUM(total), 0), COALESCE(MIN(total), 0) FROM dir WHERE parent = ?", r.id) { sum = $0.int(0); least = $0.int(1) }
                let now = least < 0 ? Self.partial : own + sum
                guard now != total else { continue }
                db.run("UPDATE dir SET total = ? WHERE parent = ? AND name = ?", now, r.parent, r.name)
                changed.insert(Paths.parent(r.path))
                if let up = above[r.parent] { todo[depth - 1, default: [:]][up.id] = up }
            }
        }
    }

    private func planNotify() {
        guard !notifyPlanned, !changed.isEmpty else { return }
        notifyPlanned = true
        queue.asyncAfter(deadline: .now() + 0.15) { self.notify() }
    }
    private func notify() {
        notifyPlanned = false
        guard !changed.isEmpty else { return }
        let c = changed
        changed = []
        DispatchQueue.main.async { self.onChange?(c) }
    }
}

/// Just enough of SQLite, which comes with macOS.
private final class Database {
    private var db: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]

    init?(_ file: String) {
        guard sqlite3_open_v2(file, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else { sqlite3_close(db); return nil }
        sqlite3_busy_timeout(db, 2000)
        // It can always be worked out again, so speed matters more than surviving a power cut.
        let setup = """
        PRAGMA journal_mode = WAL; PRAGMA synchronous = OFF; PRAGMA cache_size = -1500; PRAGMA journal_size_limit = 4000000;
        CREATE TABLE IF NOT EXISTS dir (parent INTEGER, name TEXT, id INTEGER, own INTEGER, total INTEGER, PRIMARY KEY (parent, name)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);
        """
        guard sqlite3_exec(db, setup, nil, nil, nil) == SQLITE_OK else { sqlite3_close(db); return nil }
    }
    deinit { statements.values.forEach { sqlite3_finalize($0) }; sqlite3_close(db) }

    struct Result {
        let s: OpaquePointer
        func int(_ i: Int32) -> Int64 { sqlite3_column_int64(s, i) }
        func text(_ i: Int32) -> String { sqlite3_column_text(s, i).map { String(cString: $0) } ?? "" }
    }
    func run(_ sql: String, _ values: Any..., row: (Result) -> Void = { _ in }) {
        if statements[sql] == nil {
            var s: OpaquePointer?
            guard sqlite3_prepare_v3(db, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &s, nil) == SQLITE_OK, let s else { return }
            statements[sql] = s
        }
        let s = statements[sql]!
        for (i, v) in values.enumerated() {
            if let n = v as? Int64 { sqlite3_bind_int64(s, Int32(i + 1), n) }
            else if var t = v as? String {
                // macOS treats both spellings of an accented letter as the same name.
                if !t.utf8.allSatisfy({ $0 < 0x80 }) { t = t.precomposedStringWithCanonicalMapping }
                sqlite3_bind_text(s, Int32(i + 1), t, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
        }
        while sqlite3_step(s) == SQLITE_ROW { row(Result(s: s)) }
        sqlite3_reset(s)
    }
    func transaction(_ body: () -> Void) {
        sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil)
        body()
        if sqlite3_exec(db, "COMMIT", nil, nil, nil) != SQLITE_OK { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) }
    }
    func value(_ key: String) -> String? { var v: String?; run("SELECT value FROM meta WHERE key = ?", key) { v = $0.text(0) }; return v }
    func set(_ key: String, _ value: String) { run("INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)", key, value) }
}
