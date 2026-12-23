import AppKit
import FastFinderCore

/// Files that arrive, each with a name and a folder worked out in the background. Does nothing at all until it is
/// turned on, and never changes a file by itself.
final class Inbox {
    static let shared = Inbox()
    struct Item: Equatable { let id: String, path: String, added: Date, made: Date; var name: String { Paths.name(path) } }
    /// What was made of a file. Kept, so that each is read once.
    struct Record: Codable { var old: String, name: String, trust: String, why: String, who: String, type: String; var hadModel = true }
    /// Goes up when names get better, so that files still waiting are read again.
    private static let version = 3
    private struct Saved: Codable {
        /// Folders files were put in lately, the last one first.
        var recent: [String]?
        var memory = InboxMemory(), records: [String: Record] = [:]; var version: Int? }

    private var saved: Saved
    private(set) var fresh: [Item] = [], older: [Item] = []
    /// The file that is being read.
    private(set) var reading: String?
    /// The column is open, on the older files or not.
    var isOpen = false { didSet {
        guard isOpen != oldValue else { return }
        // It may be waiting for a better moment, and someone is looking now.
        if isOpen, reading == nil { work?.cancel(); work = nil }
        if isOpen { checkModel() }
        wake(); onCount?()
    } }
    var isOnOlder = false { didSet { if isOnOlder != oldValue { wake() } } }
    var onChange: (() -> Void)?, onCount: (() -> Void)?
    var isOn: Bool { saved.memory.since != nil }
    /// Names of folders that macOS keeps closed.
    private(set) var closed: [String] = []

    private var watchers: [DirectoryWatcher] = [], work: Task<Void, Never>?, scanning = false, scanAgain = false, saveQueued = false, last = ""
    private let queue = DispatchQueue(label: "inbox", qos: .utility)
    private var file: String { Store.shared.folder + "/inbox.json" }
    static var usual: [String] { ["Downloads", "Desktop"].map { Paths.join(Store.home, $0) } }

    private init() { saved = (try? JSONDecoder().decode(Saved.self, from: Data(contentsOf: URL(fileURLWithPath: Store.shared.folder + "/inbox.json")))) ?? Saved()
        if (saved.version ?? 0) < 3 { saved.memory.generalize(InboxReader.day(Date())) }
        if (saved.version ?? 0) < 2 { saved.records = saved.records.filter { saved.memory.handled.contains($0.key) || $0.value.trust == "clear" } }
        saved.version = Self.version
    }

    // MARK: On and off

    func start() { if isOn, watchers.isEmpty { watch(); checkModel() } }
    /// Nil until macOS has said. The first time it takes a while to answer, so never waited for.
    private(set) var model: InboxReader.Model?
    private func checkModel() {
        Task.detached(priority: .utility) {
            let m = InboxReader.model
            await MainActor.run {
                guard self.model != m else { return }
                self.model = m
                self.onChange?(); self.wake()
            }
        }
    }
    func turnOn() {
        guard !isOn else { return }
        // Last week's are still fresh in mind.
        saved.memory.since = Date().addingTimeInterval(-7 * 86_400)
        // macOS may ask whether Downloads can be read, which is only now of use.
        folders.forEach(Access.noteAsked)
        save(); watch(); changed()
    }
    func turnOff() {
        saved.memory.since = nil
        watchers = []; work?.cancel(); helper.close(); work = nil; reading = nil; fresh = []; older = []
        save(); changed()
    }
    func quit() { work?.cancel(); helper.close(); if saveQueued { saveNow() } }

    /// Downloads, where AirDrop puts things too, and the Desktop, unless others were chosen.
    var folders: [String] { saved.memory.folders ?? Self.usual }
    func setWatched(_ dir: String, _ on: Bool) {
        let dir = Paths.normalize(dir)
        saved.memory.folders = folders.filter { $0 != dir } + (on ? [dir] : [])
        // Chosen by hand, so macOS may ask.
        if on { Access.noteAsked(dir) }
        save()
        if isOn { watch() }
    }
    private var sources: [(path: String, onlyShots: Bool)] {
        let real = Store.home == NSHomeDirectory()
        // The Desktop wasn't watched at first. It must not bring up a question out of nowhere.
        var out = folders.filter { !real || $0 != Self.usual[1] || Access.atLaunch || Access.wasAsked($0) }.map { ($0, false) }
        // Screenshots may go to a folder of their own.
        if real, let s = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location") {
            let shots = Paths.normalize((s as NSString).expandingTildeInPath)
            if !folders.contains(shots), !Self.usual.contains(shots), Paths.isDirectory(shots), Access.atLaunch || Access.wasAsked(shots) { out.append((shots, true)) }
        }
        return out
    }
    private func isWatched(_ dir: String) -> Bool { sources.contains { $0.path == dir || Paths.real($0.path) == Paths.real(dir) } }
    private func watch() {
        watchers = sources.map { DirectoryWatcher(path: $0.path) { [weak self] in self?.scan() } }
        scan()
    }

    // MARK: What is there

    private static let disk: dev_t = { var st = stat(); return lstat(Store.home, &st) == 0 ? st.st_dev : 0 }()
    /// Numbers are only unique on one disk.
    private static func number(_ path: String) -> String? { var st = stat(); return lstat(path, &st) != 0 ? nil : st.st_dev == disk ? String(st.st_ino) : "\(st.st_dev):\(st.st_ino)" }
    func scan() {
        guard isOn else { return }
        if scanning { scanAgain = true; return }
        scanning = true
        let folders = sources
        queue.async {
            var all: [Item] = [], unsettled = false, isWhole = true, closed: [String] = []
            for f in folders {
                let keys: [URLResourceKey] = [.isRegularFileKey, .addedToDirectoryDateKey, .creationDateKey, .contentModificationDateKey, .fileSizeKey]
                // On a disk that isn’t connected, maybe.
                guard Paths.isDirectory(f.path) else { isWhole = false; continue }
                guard let urls = try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: f.path), includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { isWhole = false; if !f.onlyShots { closed.append(Paths.name(f.path)) }; continue }
                for u in urls where !InboxMemory.isPassing(u.lastPathComponent) {
                    let p = Paths.join(f.path, u.lastPathComponent)
                    guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true, let id = Self.number(p), !f.onlyShots || InboxReader.isScreenshot(p) else { continue }
                    // Still being written.
                    if let m = v.contentModificationDate, abs(m.timeIntervalSinceNow) < 2 || v.fileSize == 0 && abs(m.timeIntervalSinceNow) < 60 { unsettled = true; continue }
                    all.append(Item(id: id, path: p, added: v.addedToDirectoryDate ?? v.creationDate ?? .distantPast, made: v.creationDate ?? .distantPast))
                }
            }
            all.sort { ($0.added, $1.path) > ($1.added, $0.path) }
            DispatchQueue.main.async { [all, unsettled, isWhole, closed] in
                self.scanning = false
                guard let since = self.saved.memory.since else { return }
                self.closed = closed
                // Those that are gone need not be remembered.
                let isAll = isWhole && !unsettled
                if self.saved.memory.settle(all.map { ($0.id, $0.path, $0.made) }, keeping: Set(self.gone.keys), isWhole: isAll) { self.save() }
                if isAll {
                    let there = Set(all.map(\.id)), old = self.saved.records.count
                    self.saved.records = self.saved.records.filter { there.contains($0.key) || self.gone[$0.key] != nil }
                    if old != self.saved.records.count { self.save() }
                }
                // One renamed meanwhile has the name it should have.
                for i in all { if let r = self.saved.records[i.id], r.old != i.name, self.saved.memory.handled.insert(i.id).inserted { self.save() } }
                let left = all.filter { !self.saved.memory.handled.contains($0.id) }
                self.fresh = left.filter { $0.added >= since }; self.older = left.filter { $0.added < since }
                self.changed(); self.wake()
                if self.scanAgain { self.scanAgain = false; self.scan() } else if unsettled { DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { self.scan() } }
            }
        }
    }
    private func changed() { onChange?(); onCount?() }

    // MARK: Names

    func record(_ i: Item) -> Record? { saved.records[i.id] }
    /// Where it could go. `named` is what the user called it.
    func place(_ i: Item, named: String? = nil) -> InboxMemory.Place? {
        guard let r = record(i) else { return nil }
        let new = named ?? r.name, d = dates(new, r.old, i.added)
        let p = saved.memory.place(who: r.who, type: r.type, name: i.name, titles: [new, r.old], written: d.written, arrived: d.arrived, exists: Paths.isDirectory)
        return p?.folder == Paths.parent(i.path) ? nil : p
    }
    /// The day in its name, and the day it came. An old name has to say the month too: it is full of other numbers.
    private func dates(_ new: String, _ old: String, _ added: Date) -> (written: String, arrived: String) {
        let arrived = InboxReader.day(added), w = DatedFolders.written(in: new, arrived: arrived)
        return (w.isEmpty ? DatedFolders.written(in: old, arrived: arrived, yearAlone: false) : w, arrived)
    }
    private var next: Item? {
        func isDue(_ i: Item) -> Bool { record(i).map { !$0.hadModel && model == .ready } ?? true }
        return fresh.first(where: isDue) ?? (isOpen && isOnOlder ? older.first(where: isDue) : nil)
    }
    private func wake() {
        guard isOn, work == nil, next != nil else { return }
        work = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, self.isOn, let i = self.next {
                // Unless someone is waiting for it, not while the battery is spared or Ask has its own model in memory.
                if !self.isOpen, ProcessInfo.processInfo.isLowPowerModeEnabled || LocalModel.shared.isLoaded { self.reading = nil; self.helper.close(); try? await Task.sleep(for: .seconds(30)); continue }
                self.reading = i.id
                self.onChange?()
                let r = await self.read(i)
                guard !Task.isCancelled else { return }
                self.saved.records[i.id] = r
                self.save()
                self.changed()
            }
            guard let self, !Task.isCancelled else { return }
            self.work = nil; self.reading = nil
            self.changed()
            self.helper.close()
            // One that came in just as this ended.
            self.wake()
        }
    }
    @MainActor private func read(_ i: Item) async -> Record {
        let q = InboxHelper.Question(path: i.path, added: i.added, own: saved.memory.own, known: saved.memory.known, isAwaited: isOpen)
        var answer = await helper.ask(q)
        // It may have stopped for a reason that has nothing to do with this file.
        if answer == nil, !Task.isCancelled { answer = await helper.ask(q) }
        guard let a = answer else {
            // Goes by its name alone.
            let x = Arrival(name: i.name, arrived: InboxReader.day(i.added), sources: InboxReader.sources(i.path)), n = InboxNames.suggest(x, own: saved.memory.own, known: saved.memory.known), f = InboxNames.facts(x)
            return Record(old: i.name, name: n.name, trust: n.trust.rawValue, why: n.why, who: f.who, type: f.type, hadModel: true)
        }
        saved.memory.own = a.own
        if let k = a.sender { saved.memory.known.insert(k) }
        return Record(old: i.name, name: a.name, trust: a.trust, why: a.why, who: a.who, type: a.type, hadModel: a.hadModel)
    }
    private let helper = InboxHelper()

    // MARK: What was done

    /// Left the folder, but may come back with ⌘Z.
    /// With what was learned from each, to take that back too.
    private var gone: [String: (keys: [String], folder: String)] = [:]
    func handled(_ items: [Item]) {
        for i in items { saved.memory.handled.insert(i.id) }
        let ids = Set(items.map(\.id))
        fresh.removeAll { ids.contains($0.id) }; older.removeAll { ids.contains($0.id) }
        save(); changed()
    }
    var recent: [String] { saved.recent ?? [] }
    /// A folder was chosen for a file, or a file was put in it.
    func used(_ folder: String) {
        saved.recent = Array(([folder] + recent.filter { $0 != folder }).prefix(12))
        save()
    }
    /// Every move and new name made in Volet comes by here: this is how it learns where things go.
    func moved(_ from: String, _ to: String) {
        saved.memory.folderMoved(from, to)
        saved.recent = saved.recent?.map { $0 == from || $0.hasPrefix(from + "/") ? to + $0.dropFirst(from.count) : $0 }
        guard isOn, !from.hasPrefix(Store.shared.folder), !to.hasPrefix(Store.shared.folder), !Paths.isDirectory(to) else { return }
        let a = Paths.parent(from), b = Paths.parent(to), was = isWatched(a), now = isWatched(b)
        guard was || now, let id = Self.number(to) ?? (fresh + older).first(where: { $0.path == from })?.id else { return }
        let r = saved.records[id] ?? (fresh + older).first { $0.path == from }.flatMap(record)
        // Back where it came from: that was undone.
        if let g = gone[id], now, a != b { saved.memory.unlearn(g.keys, g.folder); saved.memory.handled.remove(id); gone[id] = nil }
        else if was, a != b {
            let old = Paths.name(from), new = Paths.name(to)
            // The suggested name counts if it wasn't corrected, even when only the folder was taken from here.
            let titles = [new, old] + (r.map { [$0.old] + (new == old ? [$0.name] : []) } ?? [])
            let who = r?.who ?? InboxNames.facts(Arrival(name: old, arrived: "", sources: InboxReader.sources(to))).who
            let d = dates(new == old ? r?.name ?? new : new, r?.old ?? old, (fresh + older).first { $0.path == from }?.added ?? Date())
            let lesson = (keys: InboxMemory.keys(who: who, type: r?.type ?? "", name: old, titles: titles), folder: DatedFolders.learned(b, written: d.written, arrived: d.arrived))
            used(b)
            saved.memory.learn(lesson.keys, lesson.folder); saved.memory.handled.insert(id); gone[id] = lesson
        }
        // Put there by hand, so it isn't new.
        else if !was { saved.memory.handled.insert(id) }
        // Its first name again: that was undone.
        else if a == b { if r?.old == Paths.name(to) { saved.memory.handled.remove(id) } else { saved.memory.handled.insert(id) } }
        save(); scan()
    }

    private func save() {
        guard !saveQueued else { return }
        saveQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if self.saveQueued { self.saveNow() } }
    }
    private func saveNow() {
        saveQueued = false
        guard let d = try? JSONEncoder().encode(saved) else { return }
        try? d.write(to: URL(fileURLWithPath: file), options: .atomic)
        chmod(file, 0o600)
    }
}
