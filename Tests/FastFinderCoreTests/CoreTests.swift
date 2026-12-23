import Foundation
import Testing
@testable import FastFinderCore

/// A throwaway folder. Anything a test sends to the Trash is cleaned up by exact path.
final class Sandbox {
    let root: String
    var inTrash: [String] = []
    init(_ base: String = NSTemporaryDirectory()) {
        root = Paths.join(Paths.real(base), "ff-test-\(UUID().uuidString)")
        mkdir(root, 0o777)
    }
    deinit {
        for p in inTrash { try? FileManager.default.removeItem(atPath: p) }
        try? FileManager.default.removeItem(atPath: root)
    }
    func path(_ p: String) -> String { Paths.join(root, p) }
    @discardableResult func dir(_ p: String) -> String {
        try! FileManager.default.createDirectory(atPath: path(p), withIntermediateDirectories: true); return path(p)
    }
    @discardableResult func file(_ p: String, _ text: String = "x") -> String {
        dir(Paths.parent(p)); try! text.write(toFile: path(p), atomically: false, encoding: .utf8); return path(p)
    }
    func read(_ p: String) -> String? { try? String(contentsOfFile: path(p), encoding: .utf8) }
    func track(_ r: OperationResult) -> OperationResult {
        for case .trashed(_, let t) in r.undo { inTrash.append(t) }
        return r
    }
    func names(_ p: String = "") -> [String] { (try! FileManager.default.contentsOfDirectory(atPath: path(p))).sorted() }
}

func key(_ s: String) -> [UInt8] { TextKey.fold(s) }

@Suite struct TextTests {
    @Test func naturalOrder() {
        let sorted = ["file10", "File2", "file1", "Été", "eta", "file02b"].sorted { TextKey.naturalCompare(key($0), key($1)) < 0 }
        #expect(sorted == ["eta", "Été", "file1", "File2", "file02b", "file10"])
    }
    @Test func matching() {
        #expect(Matcher.score(key("find"), key("fast-finder")) != nil)
        #expect(Matcher.score(key("ff"), key("fast-finder")) != nil)
        #expect(Matcher.score(key("fasfin"), key("fast-finder")) != nil)
        #expect(Matcher.score(key("evalu"), key("Évaluation.pdf")) != nil)
        #expect(Matcher.score(key("str"), key("faster")) == nil)
        #expect(Matcher.score(key("doc"), key("documents"))! > Matcher.score(key("doc"), key("my doc"))!)
        #expect(Matcher.score(key("doc"), key("my doc"))! > Matcher.score(key("doc"), key("mydoc"))!)
    }
    @Test func highlightRanges() {
        #expect(Matcher.highlights([key("ete")], in: "L’été") == [2, 3, 4].map { NSRange(location: $0, length: 1) })
        #expect(Matcher.highlights([key("b")], in: "👍 b") == [NSRange(location: 3, length: 1)])
    }
    @Test func paths() {
        #expect(Paths.normalize("/a/./b/../c/") == "/a/c")
        #expect(Paths.normalize("/..") == "/")
        #expect(Paths.join("/", "a") == "/a")
        #expect(Paths.abbreviate("/Users/meow", home: "/Users/me") == "/Users/meow")
    }
}

@Suite struct LoaderTests {
    @Test func agreesWithStat() throws {
        let s = Sandbox()
        s.file("a.txt", "hello"); s.file(".secret", ""); s.dir("folder"); s.dir("Thing.app"); s.file("été 👍.txt", "12")
        symlink(s.path("folder"), s.path("link")); symlink("/nope", s.path("dangling"))
        let items = try DirectoryLoader.load(s.root)
        #expect(items.count == 7)
        let by = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0) })
        for i in items {
            var st = stat()
            #expect(lstat(s.path(i.name), &st) == 0)
            #expect(abs(i.modified - (Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)) < 0.001)
        }
        #expect(by["a.txt"]?.size == 5)
        #expect(by[".secret"]?.isHidden == true)
        #expect(by["folder"]?.isBrowsable == true)
        #expect(by["Thing.app"]?.isPackage == true)
        #expect(by["link"]?.isBrowsable == true)
        #expect(by["dangling"]?.isDirectory == false)
    }
    @Test func errors() {
        #expect(throws: FileError.self) { try DirectoryLoader.load("/definitely/not/here") }
    }
    @Test func hugeFolderIsFast() throws {
        let s = Sandbox()
        for i in 0..<20_000 { close(open(s.path("Report file \(i * 7919 % 20_000).txt"), O_CREAT | O_WRONLY, 0o644)) }
        let clock = ContinuousClock()
        var items: [FileItem] = []
        let load = try clock.measure { items = try DirectoryLoader.load(s.root) }
        let sort = clock.measure { SortOrder().sort(&items) }
        let q = key("19999")
        var hits = 0
        let filter = clock.measure { hits = items.reduce(0) { Matcher.score(q, $1.key) != nil ? $0 + 1 : $0 } }
        print("PERF 20k files: load \(load) sort \(sort) filter \(filter)")
        #expect(items.count == 20_000)
        #expect(items[2].name == "Report file 2.txt")
        #expect(hits == 1)
    }
}

@Suite struct IndexTests {
    @Test func findsFolders() {
        let s = Sandbox()
        for d in ["Documents/dev/fast-finder", "Documents/dev/web/node_modules/lib", "Documents/Finance", "Library/Caches", ".git/x", "Music/dev"] { s.dir(d) }
        let cache = URL(fileURLWithPath: s.path("cache"))
        let idx = FolderIndex(roots: [s.root], excluded: [s.path("Library")], cacheFile: cache, home: s.root)
        idx.rebuild()
        #expect(idx.search("ff", frecency: Frecency()) == [s.path("Documents/dev/fast-finder")])
        #expect(idx.search("lib", frecency: Frecency()).isEmpty)
        #expect(idx.search("dev", frecency: Frecency()).prefix(2).contains(s.path("Music/dev")))
        #expect(idx.search("music dev", frecency: Frecency()).first == s.path("Music/dev"))
        var f = Frecency(); for _ in 0..<5 { f.visit(s.path("Documents/dev")) }
        #expect(idx.search("dev", frecency: f).first == s.path("Documents/dev"))
        let again = FolderIndex(roots: [], cacheFile: cache, home: s.root); again.loadCache()
        #expect(again.count == idx.count)
    }
    @Test func readsOnlyWhatChanged() throws {
        let s = Sandbox(), fm = FileManager.default, root = s.path("home")
        for a in 0..<6 { for b in 0..<5 { s.dir("home/a\(a)/b\(b)/c") } }
        s.dir("home/a1/node_modules/x"); s.dir("home/Library/y"); s.dir("home/Été/dedans")
        let cache = URL(fileURLWithPath: s.path("cache"))
        func index() -> FolderIndex { FolderIndex(roots: [root, root + "/Library"], excluded: [root + "/Library"], cacheFile: cache, home: root) }
        func truth() -> [String] { let i = FolderIndex(roots: [root, root + "/Library"], excluded: [root + "/Library"], home: root); i.rebuild(); return i.paths }
        var idx = index()
        idx.rebuild()
        let all = idx.count
        #expect(idx.readLast == all && idx.paths == truth())
        idx.rebuild()
        #expect(idx.readLast == 0 && idx.count == all)
        // Another launch goes on from what was saved.
        idx = index(); idx.loadCache(); idx.rebuild()
        #expect(idx.readLast == 0 && idx.paths == truth())
        // Added, renamed with what it holds, removed, moved, and one that was announced.
        s.dir("home/a0/new/deep/er")
        try fm.moveItem(atPath: root + "/a2", toPath: root + "/z2")
        try fm.removeItem(atPath: root + "/a3/b1")
        try fm.moveItem(atPath: root + "/a4/b0", toPath: root + "/a5/b9")
        s.dir("home/a5/said"); idx.add(root + "/a5/said")
        idx.rebuild()
        #expect(idx.paths == truth() && idx.readLast < all)
        idx.rebuild()
        #expect(idx.readLast == 0)
        // Hidden leaves no date behind: all are read when asked.
        #expect(chflags(root + "/a0/b0", UInt32(UF_HIDDEN)) == 0)
        idx.rebuild(full: true)
        #expect(idx.paths == truth() && !idx.paths.contains(root + "/a0/b0"))
        // One that can't be read is tried again.
        #expect(chmod(root + "/a1", 0) == 0)
        idx.rebuild(full: true); idx.rebuild()
        #expect(idx.readLast == 1)
        #expect(chmod(root + "/a1", 0o755) == 0)
        idx.rebuild()
        #expect(idx.paths == truth() && idx.paths.contains(root + "/a1/b0/c"))
        // Dates that don't belong to the list are not used.
        try Data(count: 24).write(to: cache.appendingPathExtension("dates"))
        idx = index(); idx.loadCache(); idx.rebuild()
        #expect(idx.readLast == idx.count && idx.paths == truth())
    }
    @Test func whatIsUsedOftenRises() {
        var f = Frecency(); let day = 86_400.0, now = 1000 * day
        func use(_ p: String, _ n: Int, daysAgo: Double) { for _ in 0..<n { f.visit(p, now: now - daysAgo * day) } }
        use("/a/new-york", 3, daysAgo: 0.5); use("/a/newpage", 6, daysAgo: 0.5)
        use("/a/new-once", 1, daysAgo: 0); use("/a/new-old", 3, daysAgo: 90); use("/a/renewal", 9, daysAgo: 0); use("/new/other", 9, daysAgo: 0)
        #expect(f.usual(matching: "new", now: now).map(\.key) == ["/a/newpage", "/a/new-york"])
        #expect(f.usual(matching: "york new", now: now).map(\.key) == ["/a/new-york"])
        #expect(f.usual(matching: "", now: now).isEmpty)
        #expect(f.usual("/a/new-once", now: now) == 0)
        f.move("/a", "/b/c")
        #expect(f.usual(matching: "new", limit: 1, now: now).map(\.key) == ["/b/c/newpage"])
    }
    @Test func searchIsFast() {
        let idx = FolderIndex(roots: [])
        for i in 0..<100_000 { idx.add("/Users/x/projects/client-\(i % 300)/module-\(i)/source") }
        let t = ContinuousClock().measure { _ = idx.search("client mod 99", frecency: Frecency()) }
        let u = ContinuousClock().measure { _ = idx.search("source", frecency: Frecency()) }
        print("PERF 100k folders: search \(t), all-match search \(u)")
    }
}

@Suite struct OperationTests {
    @Test func copyAndUndoRedo() {
        let s = Sandbox(); s.file("a/one.txt", "1"); s.file("a/sub/two.txt", "2"); s.dir("b")
        let r = FileOperations.transfer(.copy, [s.path("a/one.txt"), s.path("a/sub")], into: s.path("b"), policy: .skip)
        #expect(r.errors == [] && r.produced.count == 2)
        #expect(s.read("b/sub/two.txt") == "2" && s.read("a/sub/two.txt") == "2")
        let u = s.track(FileOperations.undo(r.undo))
        #expect(u.errors == [] && s.names("b") == [])
        #expect(s.read("a/one.txt") == "1")
        #expect(FileOperations.undo(u.undo).errors == [] && s.names("b") == ["one.txt", "sub"])
    }
    @Test func moveAndUndo() {
        let s = Sandbox(); s.file("a/d/f", "1"); s.dir("b")
        let r = FileOperations.transfer(.move, [s.path("a/d")], into: s.path("b"), policy: .skip)
        #expect(s.names("a") == [] && s.read("b/d/f") == "1")
        #expect(FileOperations.undo(r.undo).errors == [] && s.read("a/d/f") == "1" && s.names("b") == [])
    }
    @Test(arguments: [TransferKind.copy, .move]) func conflictPolicies(kind: TransferKind) {
        let s = Sandbox()
        func reset() { s.file("a/f.txt", "new"); s.file("b/f.txt", "old") }
        reset()
        #expect(FileOperations.conflicts([s.path("a/f.txt")], into: s.path("b")).count == 1)
        let skip = FileOperations.transfer(kind, [s.path("a/f.txt")], into: s.path("b"), policy: .skip)
        #expect(skip.skipped == 1 && s.read("b/f.txt") == "old" && s.read("a/f.txt") == "new")
        let both = FileOperations.transfer(kind, [s.path("a/f.txt")], into: s.path("b"), policy: .keepBoth)
        #expect(both.errors == [] && s.read("b/f.txt") == "old" && s.read("b/f copy.txt") == "new")
        reset()
        let rep = s.track(FileOperations.transfer(kind, [s.path("a/f.txt")], into: s.path("b"), policy: .replace))
        #expect(rep.errors == [] && s.read("b/f.txt") == "new")
        _ = s.track(FileOperations.undo(rep.undo))
        #expect(s.read("b/f.txt") == "old" && s.read("a/f.txt") == "new")
    }
    @Test func guards() {
        let s = Sandbox(); s.file("a/a/inner", "keep"); s.file("x", "1"); symlink(s.path("a"), s.path("alias"))
        #expect(FileOperations.transfer(.copy, [s.path("a")], into: s.path("a/a"), policy: .replace).errors.count == 1)
        #expect(FileOperations.transfer(.move, [s.path("a")], into: s.path("alias/a"), policy: .replace).errors.count == 1)
        // Moving a/a up would replace its own parent.
        #expect(FileOperations.transfer(.move, [s.path("a/a")], into: s.root, policy: .replace).errors.count == 1)
        #expect(FileOperations.transfer(.copy, [s.path("a/a")], into: s.root, policy: .replace).errors.count == 1)
        #expect(s.read("a/a/inner") == "keep")
        #expect(FileOperations.transfer(.move, [s.path("x")], into: s.root, policy: .replace).skipped == 1 && s.read("x") == "1")
        #expect(FileOperations.transfer(.copy, [s.path("x")], into: s.root, policy: .replace).produced == [s.path("x copy")])
        #expect(FileOperations.transfer(.move, [s.path("ghost")], into: s.path("a"), policy: .skip).errors.count == 1)
        #expect(!s.names().contains { $0.hasPrefix(".fastfinder") })
    }
    @Test func cancelLeavesNothing() {
        let s = Sandbox(); s.file("a/f", "1"); s.dir("b")
        let p = OperationProgress(); p.cancel()
        let r = FileOperations.transfer(.copy, [s.path("a/f")], into: s.path("b"), policy: .skip, progress: p)
        #expect(r.cancelled && s.names("b") == [])
    }
    @Test func symlinkIsCopiedAsLink() {
        let s = Sandbox(); s.file("d/f"); s.dir("b"); symlink(s.path("d"), s.path("l"))
        let r = FileOperations.transfer(.copy, [s.path("l")], into: s.path("b"), policy: .skip)
        #expect(r.errors == [] && (try? FileManager.default.destinationOfSymbolicLink(atPath: s.path("b/l"))) == s.path("d"))
    }
    @Test func renaming() throws {
        let s = Sandbox(); s.file("a", "1"); s.file("b", "2")
        #expect(throws: FileError.self) { try FileOperations.rename(s.path("a"), to: "b") }
        #expect(s.read("b") == "2")
        let r = try FileOperations.rename(s.path("a"), to: "A")
        #expect(s.names() == ["A", "b"])
        _ = FileOperations.undo(r.undo)
        #expect(s.names() == ["a", "b"])
        #expect(throws: (any Error).self) { try FileOperations.rename(s.path("a"), to: "x/y") }
        #expect(throws: (any Error).self) { try FileOperations.rename(s.path("a"), to: " ") }
    }
    @Test func newFolders() throws {
        let s = Sandbox()
        let r = try FileOperations.makeFolder("x/y/z", in: s.root)
        #expect(Paths.isDirectory(s.path("x/y/z")) && r.produced == [s.path("x")])
        #expect(throws: FileError.self) { try FileOperations.makeFolder("x", in: s.root) }
        #expect(throws: (any Error).self) { try FileOperations.makeFolder("../evil", in: s.root) }
    }
    @Test func trashAndRestore() {
        let s = Sandbox(); s.file("ff-trash-test.txt", "1")
        let r = s.track(FileOperations.trash([s.path("ff-trash-test.txt")]))
        #expect(r.errors == [] && s.names() == [])
        #expect(FileOperations.undo(r.undo).errors == [] && s.read("ff-trash-test.txt") == "1")
    }
    /// Run with FF_OTHER_VOLUME pointing at a second disk (scripts/test.sh mounts one).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FF_OTHER_VOLUME"] != nil)) func acrossDisks() {
        let s = Sandbox(), o = Sandbox(ProcessInfo.processInfo.environment["FF_OTHER_VOLUME"]!)
        s.file("d/one", "1"); s.file("d/sub/two", String(repeating: "z", count: 500_000))
        let p = OperationProgress()
        let r = FileOperations.transfer(.move, [s.path("d")], into: o.root, policy: .skip, progress: p)
        #expect(r.errors == [] && s.names() == [] && o.read("d/sub/two")?.count == 500_000)
        #expect(p.snapshot.copiesData && p.snapshot.files > 0 && p.snapshot.bytes > 0)
        #expect(FileOperations.undo(r.undo).errors == [] && s.read("d/one") == "1" && o.names() == [])
    }
}

@Test func pathPartsMatchFoundation() {
    for p in ["/", "", "a", "/a", "/a/", "/a/b", "a/b", "/a//b", "/a/b//", "//", "/Été/ñ é.txt", "/a b/c.tar.gz", "/👩‍👩‍👧/x", "/e\u{301}/\u{301}x"] {
        #expect(Paths.name(p) == (p as NSString).lastPathComponent, "name of \(p)")
        #expect(Paths.parent(p) == (p as NSString).deletingLastPathComponent, "parent of \(p)")
    }
}

@Suite struct SortTests {
    private func item(_ name: String, folder: Bool, size: Int64, measured: Bool = true, modified: TimeInterval = 0) -> FileItem {
        var i = FileItem(name: name, key: Array(TextKey.fold(name)), isDirectory: folder, isPackage: false, isSymlink: false, isHidden: false, isDataless: false, size: folder ? 0 : size, modified: modified)
        if folder, measured { i.setMeasured(size) }
        return i
    }
    private var items: [FileItem] {
        [item("b.txt", folder: false, size: 50, modified: 3), item("A", folder: true, size: 10, modified: 1),
         item("c.txt", folder: false, size: 5, modified: 2), item("D", folder: true, size: 100, modified: 4), item("E", folder: true, size: 0, measured: false)]
    }
    private func names(_ field: SortField, ascending: Bool = true, foldersFirst: Bool) -> [String] {
        var a = items
        SortOrder(field: field, ascending: ascending).sort(&a, foldersFirst: foldersFirst)
        return a.map(\.name)
    }

    @Test func everySortFollowsTheSameRule() {
        #expect(names(.name, foldersFirst: true) == ["A", "D", "E", "b.txt", "c.txt"])
        #expect(names(.size, ascending: false, foldersFirst: true) == ["D", "A", "E", "b.txt", "c.txt"])
        #expect(names(.modified, foldersFirst: true) == ["E", "A", "D", "c.txt", "b.txt"])
        #expect(names(.name, foldersFirst: false) == ["A", "b.txt", "c.txt", "D", "E"])
        #expect(names(.size, ascending: false, foldersFirst: false) == ["D", "b.txt", "A", "c.txt", "E"])
        #expect(names(.modified, foldersFirst: false) == ["E", "A", "c.txt", "b.txt", "D"])
    }
}
