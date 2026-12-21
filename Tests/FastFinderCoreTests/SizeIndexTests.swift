import Foundation
import Testing
@testable import FastFinderCore

@Suite(.serialized) struct SizeIndexTests {
    func x(_ n: Int) -> String { String(repeating: "x", count: n) }
    func until(_ what: () -> Bool) -> Bool {
        // On a busy Mac, macOS can take well over ten seconds to report a change. One that got lost never comes.
        let end = Date().addingTimeInterval(60)
        while Date() < end { if what() { return true }; usleep(50_000) }
        return false
    }
    /// Every folder kept must agree with adding it up from scratch.
    func agrees(_ i: SizeIndex, _ s: Sandbox) -> Bool {
        let all = (FileManager.default.enumerator(atPath: s.path("home"))?.allObjects as? [String] ?? []).map { s.path("home/" + $0) }.filter(Paths.isDirectory)
        return ([s.path("home")] + all).allSatisfy { dir in
            let truth = DirectoryLoader.subfolders(dir).reduce(into: [String: Int64]()) { $0[$1] = FolderSize.measure(Paths.join(dir, $1))!.bytes }
            return i.sizes(in: dir) == truth
        }
    }

    @Test func staysUpToDate() {
        let s = Sandbox(), fm = FileManager.default
        s.file("home/a/b/c/one", x(5000)); s.file("home/a/two", x(20)); s.file("home/é t/three", x(7)); s.dir("home/empty"); s.dir("db")
        let i = SizeIndex(file: s.path("db/sizes"))
        #expect(i.sizes(in: s.path("home")).isEmpty)
        i.want(s.path("home"), ["a", "é t", "empty"])
        #expect(until { i.sizes(in: s.path("home")) == ["a": 5020, "é t": 7, "empty": 0] })
        #expect(i.sizes(in: s.path("home/a/b")) == ["c": 5000])
        // Changes made by anyone, deep down.
        s.file("home/a/b/c/new", x(100)); #expect(until { i.sizes(in: s.path("home"))["a"] == 5120 })
        s.file("home/a/b/c/one", x(50)); #expect(until { i.sizes(in: s.path("home"))["a"] == 170 })
        s.file("home/empty/x/y/z", x(9)); #expect(until { i.sizes(in: s.path("home"))["empty"] == 9 })
        try! fm.moveItem(atPath: s.path("home/a/b"), toPath: s.path("home/é t/moved")); #expect(until { i.sizes(in: s.path("home")) == ["a": 20, "é t": 157, "empty": 9] })
        try! fm.removeItem(atPath: s.path("home/é t/moved/c")); #expect(until { i.sizes(in: s.path("home"))["é t"] == 7 })
        try! fm.removeItem(atPath: s.path("home/empty")); #expect(until { i.sizes(in: s.path("home")) == ["a": 20, "é t": 7] })
        #expect(agrees(i, s))
        // Changes made while it isn't running.
        i.close()
        s.file("home/a/later/z", x(1000)); try! fm.removeItem(atPath: s.path("home/é t/three"))
        usleep(300_000)
        let j = SizeIndex(file: s.path("db/sizes"))
        #expect(until { j.sizes(in: s.path("home")) == ["a": 1020, "é t": 0] })
        #expect(agrees(j, s))
        j.close()
    }

    @Test func manyChangesAtOnce() {
        let s = Sandbox(), fm = FileManager.default
        s.dir("db"); var rng = SystemRandomNumberGenerator()
        func place() -> String { "home/top/" + (0..<Int.random(in: 1...4, using: &rng)).map { _ in "d\(Int.random(in: 0...3, using: &rng))" }.joined(separator: "/") }
        for n in 0..<120 { s.file(place() + "/f\(n)", x(n)) }
        let i = SizeIndex(file: s.path("db/sizes"))
        // Some of these land while the folder is being added up.
        i.want(s.path("home"), ["top"])
        for n in 0..<400 {
            switch Int.random(in: 0...3, using: &rng) {
            case 0: try? fm.removeItem(atPath: s.path(place()))
            case 1: try? fm.moveItem(atPath: s.path(place()), toPath: s.path(place()))
            default: s.file(place() + "/g\(n)", x(n))
            }
        }
        #expect(until { agrees(i, s) })
        i.close()
    }

    @Test func leavesOutWhatIsSkipped() {
        let s = Sandbox(); s.file("home/a/private/x", x(10)); s.file("home/a/b/y", x(3)); s.dir("db")
        let secret = s.path("home/a/private"), i = SizeIndex(file: s.path("db/sizes")) { $0 == secret }
        i.want(s.path("home"), ["a"])
        #expect(until { i.sizes(in: s.path("home/a")) == ["b": 3] })
        #expect(i.sizes(in: s.path("home")).isEmpty)
        // Asked for by hand, it completes the folders above.
        #expect(FolderSize.measure(secret, into: i)?.bytes == 10)
        #expect(i.sizes(in: s.path("home")) == ["a": 13])
        i.close()
    }

    @Test func looksAgainWhenToldTo() {
        let s = Sandbox(); s.file("home/a/b/x", x(10)); s.dir("db")
        let i = SizeIndex(file: s.path("db/sizes"))
        i.want(s.path("home"), ["a"]); #expect(until { i.sizes(in: s.path("home")) == ["a": 10] })
        i.deafen(); s.file("home/a/b/c/y", x(5))
        i.lostTrack(of: "/"); #expect(until { i.sizes(in: s.path("home")) == ["a": 15] })
        i.close()
    }

    @Test func otherDisk() throws {
        guard let v = ProcessInfo.processInfo.environment["FF_OTHER_VOLUME"] else { return }
        let s = Sandbox(v), db = Sandbox(); s.file("home/a/x", x(10))
        let i = SizeIndex(file: db.path("sizes"))
        i.want(s.path("home"), ["a"]); #expect(until { i.sizes(in: s.path("home")) == ["a": 10] })
        s.file("home/a/b/y", x(5)); #expect(until { i.sizes(in: s.path("home")) == ["a": 15] })
        i.close()
    }
}
