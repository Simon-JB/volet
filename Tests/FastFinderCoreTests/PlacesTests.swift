import Foundation
import Testing
@testable import FastFinderCore

@Suite struct TrashTests {
    let dir: String = {
        let d = Paths.real(NSTemporaryDirectory()) + "/ff-\(UUID().uuidString)"
        try! FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        return d
    }()

    @Test func readsFinderNotes() {
        func u32(_ n: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8(n >> $0 & 255) } }
        func utf16(_ s: String) -> [UInt8] { u32(s.utf16.count) + s.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 255)] } }
        func record(_ name: String, _ id: String, _ value: String) -> [UInt8] { utf16(name) + Array((id + "ustr").utf8) + utf16(value) }
        let store = [0, 0, 0, 1] + Array("Bud1".utf8) + record("été 2.txt", "ptbL", "Users/x/Desktop/") + record("été 2.txt", "ptbN", "été.txt")
            + record("b", "ptbL", "Users/x/") + record("c", "cmmt", "ptb")
        #expect(Trash.parse(store) == ["été 2.txt": "Users/x/Desktop/été.txt", "b": "Users/x/b"])
        #expect(Trash.parse([]) == [:])
        #expect(Trash.parse(Array("ptbLustr".utf8)) == [:])
    }

    @Test func knowsTrashByPath() {
        let home = Trash.home, uid = getuid()
        #expect(Trash.root(of: home + "/.Trash/a/b") == home + "/.Trash")
        #expect(Trash.root(of: home + "/.Trash2/a") == nil)
        #expect(Trash.root(of: "/Volumes/USB/.Trashes/\(uid)/a") == "/Volumes/USB/.Trashes/\(uid)")
        #expect(Trash.root(of: "/Volumes/USB/.Trashes") == nil)
        #expect(Trash.root(of: "/tmp/.Trash/a") == nil)
    }

    @Test func putsBack() throws {
        let bin = dir + "/bin", gone = dir + "/a/b"
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        try "1".write(toFile: bin + "/x.txt", atomically: true, encoding: .utf8)
        try "2".write(toFile: bin + "/y.txt", atomically: true, encoding: .utf8)
        try "taken".write(toFile: dir + "/y.txt", atomically: true, encoding: .utf8)
        let r = FileOperations.putBack([(bin + "/x.txt", gone + "/x.txt"), (bin + "/y.txt", dir + "/y.txt")])
        #expect(r.errors.isEmpty)
        #expect(r.produced == [gone + "/x.txt", dir + "/y copy.txt"])
        #expect(try String(contentsOfFile: dir + "/y.txt", encoding: .utf8) == "taken")
        _ = FileOperations.undo(r.undo)
        #expect(Paths.exists(bin + "/x.txt") && Paths.exists(bin + "/y.txt"))
    }

    @Test func deletesOnlyFromTheTrash() throws {
        let f = dir + "/keep.txt"
        try "1".write(toFile: f, atomically: true, encoding: .utf8)
        for p in [f, Trash.folder, Trash.folder + "/../keep"] {
            #expect(FileOperations.deleteForGood([p]).produced.isEmpty)
            #expect(FileOperations.deleteForGood([p], onServer: true).produced.isEmpty)
        }
        #expect(Paths.exists(f))
    }

    @Test func notesFollowTheItem() throws {
        let f = dir + "/n.txt"
        try "1".write(toFile: f, atomically: true, encoding: .utf8)
        var notes = TrashNotes()
        notes.add([.trashed(original: "/from/n.txt", inTrash: f)])
        #expect(notes.origin(f) == "/from/n.txt")
        try "2".write(toFile: dir + "/other", atomically: true, encoding: .utf8)
        rename(dir + "/other", f)
        #expect(notes.origin(f) == nil)
    }

    @Test func makesFiles() throws {
        let r = try FileOperations.makeFile("a.txt", contents: Data("hi".utf8), in: dir)
        #expect(try String(contentsOfFile: dir + "/a.txt", encoding: .utf8) == "hi")
        #expect(r.undo == [.created(dir + "/a.txt")])
        #expect(throws: FileError.self) { try FileOperations.makeFile("a.txt", in: dir) }
        #expect(try String(contentsOfFile: dir + "/a.txt", encoding: .utf8) == "hi")
        let n = try FileOperations.makeFile("x/y/b.md", in: dir)
        #expect(n.produced == [dir + "/x"] && n.undo == [.created(dir + "/x")] && Paths.exists(dir + "/x/y/b.md"))
        #expect(try FileOperations.makeFile("x/y/c.md", in: dir).undo == [.created(dir + "/x/y/c.md")])
        #expect(throws: (any Error).self) { try FileOperations.makeFile("x/", in: dir) }
    }
}

@MainActor @Suite struct RemoteFoldersTests {
    /// A server that answers only when told to.
    final class Slow: @unchecked Sendable {
        let lock = NSLock()
        var gates: [String: Gate] = [:], order: [String] = [], reads = 0
        func gate(_ p: String) -> Gate { lock.withLock { let g = gates[p] ?? Gate(); gates[p] = g; return g } }
        func read(_ p: String) throws -> [FileItem] {
            lock.withLock { order.append(p); reads += 1 }
            gate(p).s.wait()
            if p.hasSuffix("bad") { throw FileError(ETIMEDOUT, p) }
            return [Self.item(Paths.name(p))]
        }
        static func item(_ n: String) -> FileItem {
            FileItem(name: n, key: TextKey.fold(n), isDirectory: false, isPackage: false, isSymlink: false, isHidden: false, isDataless: false, size: 1, modified: 0)
        }
    }
    func until(_ what: () -> Bool) async -> Bool {
        for _ in 0..<500 { if what() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
        return false
    }

    @Test func goesOnAfterLeavingAndSharesLoads() async {
        let s = Slow(), r = RemoteFolders { p, _ in try s.read(p) }
        r.load("/v/a", server: "/v"); r.load("/v/a", server: "/v")
        #expect(await until { s.reads == 1 } && r.listing("/v/a") == nil && r.progress("/v/a") != nil)
        // Nobody shows the folder any more; the result is kept all the same.
        s.gate("/v/a").open()
        #expect(await until { r.listing("/v/a")?.items.count == 1 })
        #expect(s.reads == 1 && r.progress("/v/a") == nil)
    }

    @Test func whatIsShownGoesFirst() async {
        let s = Slow(), r = RemoteFolders(background: 2, foreground: 3) { p, _ in try s.read(p) }
        var shown = ""
        r.isShown = { $0 == shown }
        for n in ["1", "2", "3", "4"] { r.load("/v/" + n, server: "/v") }
        #expect(await until { s.reads == 2 })
        // Left-behind loads fill their places, yet the one on screen starts at once.
        shown = "/v/now"
        r.load(shown, server: "/v")
        #expect(await until { s.order.contains("/v/now") } && s.reads == 3)
        // Another server isn't held up either.
        r.load("/w/x", server: "/w")
        #expect(await until { s.order.contains("/w/x") })
        for n in ["1", "2", "3", "4", "now"] { s.gate("/v/" + n).open() }
        s.gate("/w/x").open()
        #expect(await until { r.active == 0 } && r.listing("/v/3") != nil)
    }

    @Test func readsAgainWhenChangedMeanwhile() async {
        let s = Slow(), r = RemoteFolders { p, _ in try s.read(p) }
        r.load("/v/a", server: "/v")
        #expect(await until { s.reads == 1 })
        r.load("/v/a", server: "/v", again: true)
        s.gate("/v/a").open(); s.gate("/v/a").open()
        #expect(await until { s.reads == 2 && r.active == 0 })
    }

    @Test func dropsLostServersAndReportsFailures() async {
        let s = Slow(), r = RemoteFolders { p, _ in try s.read(p) }
        var events: [String] = []
        r.onEvent = { p, e in if case .failed = e { events.append("failed " + p) } else { events.append(p) } }
        r.load("/v/a", server: "/v"); r.load("/w/bad", server: "/w")
        #expect(await until { s.reads == 2 })
        r.forget(server: "/v")
        s.gate("/v/a").open(); s.gate("/w/bad").open()
        #expect(await until { !events.isEmpty })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(events == ["failed /w/bad"] && r.listing("/v/a") == nil && r.active == 0)
    }

    @Test func passesOnPartsOfBigFolders() async {
        let r = RemoteFolders { p, found in
            for i in 0..<4 { found([Slow.item("\(i)")]); usleep(120_000) }
            return (0..<4).map { Slow.item("\($0)") }
        }
        var parts: [Int] = []
        r.onEvent = { if case .partial(let i) = $1 { parts.append(i.count) } }
        r.load("/v/a", server: "/v")
        #expect(await until { r.listing("/v/a") != nil })
        #expect(!parts.isEmpty && parts == parts.sorted() && parts.last! <= 4)
    }

    @Test func realFoldersArriveInBatches() throws {
        let d = NSTemporaryDirectory() + "/ff-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        for i in 0..<700 { FileManager.default.createFile(atPath: d + "/file-\(i)", contents: nil) }
        var seen: [String] = [], batches = 0
        let all = try DirectoryLoader.load(d) { seen += $0.map(\.name); batches += 1 }
        #expect(batches > 1 && all.count == 700 && seen == all.map(\.name))
    }
}

@Suite struct AppFolderTests {
    @Test func bringsFilesOverOnce() throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { try? fm.removeItem(atPath: root) }
        let old = root + "/Old", new = root + "/New"
        #expect(AppFolder.adopt(old, as: new, inUse: false) == new)
        try fm.createDirectory(atPath: old, withIntermediateDirectories: true)
        try "settings".write(toFile: old + "/state.json", atomically: true, encoding: .utf8)
        // The earlier copy is still open: its files stay put.
        #expect(AppFolder.adopt(old, as: new, inUse: true) == old && fm.fileExists(atPath: old + "/state.json"))
        #expect(AppFolder.adopt(old, as: new, inUse: false) == new)
        #expect(try String(contentsOfFile: new + "/state.json", encoding: .utf8) == "settings" && !fm.fileExists(atPath: old))
        // Already moved: a newer folder is never replaced.
        try fm.createDirectory(atPath: old, withIntermediateDirectories: true)
        #expect(AppFolder.adopt(old, as: new, inUse: false) == new && fm.fileExists(atPath: new + "/state.json") && fm.fileExists(atPath: old))
    }
}
