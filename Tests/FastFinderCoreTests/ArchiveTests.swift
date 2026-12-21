import Foundation
import Testing
@testable import FastFinderCore

@Suite struct ArchiveTests {
    func run(_ tool: String, _ args: [String], in dir: String) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args; p.currentDirectoryURL = URL(fileURLWithPath: dir)
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try! p.run(); p.waitUntilExit()
    }
    func sample(_ s: Sandbox) {
        s.file("Été/a b.txt", "hello"); s.file("Été/deep/x.txt", "deep"); s.file("top.txt", "top"); s.file("Été/run.sh", "#!/bin/sh")
        chmod(s.path("Été/run.sh"), 0o755); symlink("a b.txt", s.path("Été/link"))
    }

    @Test func roundTrip() throws {
        let s = Sandbox(); sample(s); s.file("Été/.DS_Store"); s.dir("out")
        let r = FileOperations.compress([s.path("Été"), s.path("top.txt")], into: s.root)
        #expect(r.errors == [] && r.produced == [s.path("Archive.zip")])
        #expect(FileOperations.compress([s.path("top.txt")], into: s.root).produced == [s.path("top.txt.zip")])
        #expect(FileOperations.compress([s.path("top.txt")], into: s.root).produced == [s.path("top.txt 2.zip")])
        let a = try Archive.open(s.path("Archive.zip"))
        #expect(try a.items("").map(\.name).sorted() == ["top.txt", "Été"].sorted() && a.total([]).files == 5)
        #expect(try Set(a.items("Été").map(\.name)) == ["a b.txt", "deep", "run.sh", "link"])
        #expect(try a.items("").first { $0.isDirectory }!.isMeasured)
        #expect(Archive.locate(s.path("Archive.zip/Été/deep"))! == (s.path("Archive.zip"), "Été/deep") && Archive.locate(s.path("top.txt")) == nil)

        let x = FileOperations.extract(s.path("Archive.zip"), items: [], into: s.path("out"), policy: .keepBoth)
        #expect(x.errors == [] && s.names("out") == ["Archive"])
        #expect(s.read("out/Archive/Été/a b.txt") == "hello" && s.read("out/Archive/Été/link") == "hello" && s.read("out/Archive/Été/deep/x.txt") == "deep")
        #expect(access(s.path("out/Archive/Été/run.sh"), X_OK) == 0)
        #expect(s.track(FileOperations.undo(x.undo)).errors == [] && s.names("out") == [])
        // macOS's own tool can read it.
        run("/usr/bin/ditto", ["-x", "-k", "Archive.zip", "out"], in: s.root)
        #expect(s.read("out/Été/a b.txt") == "hello")
    }
    @Test func picksItemsAndKeepsBoth() {
        let s = Sandbox(); sample(s); s.file("out/x.txt", "mine")
        run("/usr/bin/tar", ["-czf", "b.tar.gz", "Été", "top.txt"], in: s.root)
        let r = FileOperations.extract(s.path("b.tar.gz"), items: ["Été/deep/x.txt", "Été/deep"], into: s.path("out"), policy: .keepBoth)
        #expect(r.errors == [] && s.read("out/x.txt") == "mine" && s.read("out/x copy.txt") == "deep" && s.read("out/deep/x.txt") == nil || s.read("out/deep/x.txt") == "deep")
        #expect(!s.names("out").contains { $0.hasPrefix(".fastfinder") })
        let t = s.track(FileOperations.extract(s.path("b.tar.gz"), items: ["Été/deep/x.txt"], into: s.path("out"), policy: .replace))
        #expect(s.read("out/x.txt") == "deep" && t.undo.count == 2)
    }
    @Test func oneItemNeedsNoFolder() {
        let s = Sandbox(); sample(s); s.dir("out")
        run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", "Été", "one.zip"], in: s.root)
        #expect(FileOperations.extract(s.path("one.zip"), items: [], into: s.path("out"), policy: .keepBoth).errors == [] && s.names("out").count == 1)
        #expect(s.read("out/Été/a b.txt") == "hello")
    }
    /// A hostile archive can't write outside the chosen folder, directly or through a link.
    @Test func staysInside() {
        let s = Sandbox(); s.dir("in/out"); s.dir("make")
        let script = """
        import zipfile,tarfile,io
        z=zipfile.ZipFile('evil.zip','w'); z.writestr('../escaped.txt','x'); z.writestr('/abs/ok.txt','y'); z.writestr('fine.txt','z'); z.close()
        t=tarfile.open('evil.tar','w')
        l=tarfile.TarInfo('door'); l.type=tarfile.SYMTYPE; l.linkname='../../..'; t.addfile(l)
        f=tarfile.TarInfo('door/escaped.txt'); f.size=1; t.addfile(f,io.BytesIO(b'x')); t.close()
        """
        run("/usr/bin/python3", ["-c", script], in: s.root)
        guard Paths.exists(s.path("evil.tar")) else { Issue.record("no test archives"); return }
        _ = FileOperations.extract(s.path("evil.zip"), items: [], into: s.path("in/out"), policy: .keepBoth)
        let r = FileOperations.extract(s.path("evil.tar"), items: [], into: s.path("in/out"), policy: .keepBoth)
        #expect(!s.names().contains("escaped.txt") && !s.names("in").contains("escaped.txt") && !r.errors.isEmpty)
        #expect(s.read("in/out/evil/fine.txt") == "z" && s.read("in/out/evil/abs/ok.txt") == "y")
    }
    @Test func problemsAreExplained() {
        let s = Sandbox(); s.file("broken.zip", "not a zip at all"); s.file("a.txt", "secret"); s.dir("out")
        #expect(throws: (any Error).self) { try Archive.open(s.path("broken.zip")) }
        run("/usr/bin/zip", ["-P", "pw", "locked.zip", "a.txt"], in: s.root)
        let r = FileOperations.extract(s.path("locked.zip"), items: [], into: s.path("out"), policy: .keepBoth)
        #expect(r.errors.first?.contains("password") == true && s.names("out") == [])
        let p = OperationProgress(); p.cancel()
        #expect(FileOperations.compress([s.path("a.txt")], into: s.path("out"), progress: p).cancelled && s.names("out") == [])
        #expect(FileOperations.extract(s.path("locked.zip"), items: [], into: s.path("out"), policy: .keepBoth, progress: p).produced == [] && s.names("out") == [])
    }
    @Test func downloadedStaysMarked() {
        let s = Sandbox(); sample(s); s.dir("out")
        _ = FileOperations.compress([s.path("top.txt")], into: s.root)
        let mark = Array("0083;0;Safari;".utf8)
        setxattr(s.path("top.txt.zip"), "com.apple.quarantine", mark, mark.count, 0, 0)
        _ = FileOperations.extract(s.path("top.txt.zip"), items: [], into: s.path("out"), policy: .keepBoth)
        #expect(getxattr(s.path("out/top.txt"), "com.apple.quarantine", nil, 0, 0, 0) > 0)
    }
    @Test func folderSizesAndSorting() throws {
        let s = Sandbox(); s.file("big/a/b/c", String(repeating: "x", count: 5000)); s.file("big/d", "12"); s.file("small/e", "1"); s.file("mid", String(repeating: "x", count: 100)); s.dir("unknown")
        #expect(FolderSize.measure(s.path("big"))! == (5002, 0))
        #expect(FolderSize.measure(s.path("big"), isCancelled: { true }) == nil)
        var items = try DirectoryLoader.load(s.root)
        for i in items.indices where ["big", "small"].contains(items[i].name) { items[i].setMeasured(items[i].name == "big" ? 5002 : 1) }
        // Folders not measured yet go after the measured ones.
        FastFinderCore.SortOrder(field: .size, ascending: false).sort(&items, foldersFirst: true)
        #expect(items.map(\.name) == ["big", "small", "unknown", "mid"])
        FastFinderCore.SortOrder(field: .size, ascending: false).sort(&items, foldersFirst: false)
        #expect(items.map(\.name) == ["big", "mid", "small", "unknown"])
        var many = (0..<9000).map { i in FileItem(name: "f\((i * 7919) % 9000)", key: TextKey.fold("f\((i * 7919) % 9000)"), isDirectory: false, isPackage: false, isSymlink: false, isHidden: false, isDataless: false, size: 0, modified: 0) }
        FastFinderCore.SortOrder().sort(&many)
        #expect(many.map(\.name) == (0..<9000).map { "f\($0)" })
    }
}
