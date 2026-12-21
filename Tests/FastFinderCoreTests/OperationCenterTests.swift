import Foundation
import Testing
@testable import FastFinderCore

/// Lets a test decide exactly when a piece of work ends.
final class Gate: @unchecked Sendable {
    let s = DispatchSemaphore(value: 0)
    func open() { s.signal() }
}

@MainActor @Suite struct OperationCenterTests {
    func until(_ what: () -> Bool) async -> Bool {
        for _ in 0..<500 { if what() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
        return false
    }
    func op(_ name: String, reads: [String] = [], writes: [String], heavy: Bool = true, gate: Gate? = nil) -> FileOperation {
        FileOperation(kind: .copy, label: name, reads: reads, writes: writes, isHeavy: heavy, work: { _ in gate?.s.wait(); return OperationResult() })
    }

    @Test func runsSideBySideUpToTheLimit() async {
        let c = OperationCenter(limit: 2), gates = (0..<3).map { _ in Gate() }
        let ops = (0..<3).map { op("\($0)", writes: ["/x/\($0)"], gate: gates[$0]) }
        ops.forEach(c.add)
        #expect(ops.map(\.state) == [.running, .running, .queued])
        let light = op("rename", writes: ["/x/z"], heavy: false)
        c.add(light)
        #expect(await until { light.state == .done })
        #expect(ops[2].state == .queued)
        gates[0].open()
        #expect(await until { ops[0].state == .done && ops[2].state == .running })
        gates[1].open(); gates[2].open()
        #expect(await until { c.active.isEmpty })
    }
    @Test func sameFilesWaitTheirTurn() async {
        let c = OperationCenter(limit: 8), g = Gate()
        let first = op("copy in", reads: ["/a/src"], writes: ["/b/dir"], gate: g)
        let inside = op("uses the copy", reads: ["/b/dir/file"], writes: ["/c/file"], heavy: false)
        let after = op("depends on that", writes: ["/c/file"])
        let sameSource = op("second reader", reads: ["/a/src"], writes: ["/d/src"])
        [first, inside, after, sameSource].forEach(c.add)
        #expect(inside.state == .queued && after.state == .queued)
        #expect(c.blocker(of: inside) === first)
        #expect(await until { sameSource.state == .done })
        g.open()
        #expect(await until { after.state == .done && inside.state == .done })
        #expect(inside.finishedAt! <= after.startedAt!)
    }
    @Test func cancelQueuedAndStartNow() async {
        let c = OperationCenter(limit: 1), g = Gate(), g2 = Gate()
        let a = op("a", writes: ["/1"], gate: g), b = op("b", writes: ["/2"]), d = op("d", writes: ["/3"], gate: g2)
        [a, b, d].forEach(c.add)
        c.cancel(b)
        #expect(b.state == .cancelled)
        c.startNow(d)
        #expect(d.state == .running && a.state == .running)
        g.open(); g2.open()
        #expect(await until { c.active.isEmpty })
        c.clearFinished()
        #expect(c.operations.isEmpty)
    }
    @Test func pauseResumeRealCopy() async {
        let s = Sandbox(); s.dir("b")
        for i in 0..<300 { s.file("a/\(i % 10)/f\(i)", String(repeating: "x", count: 100)) }
        let c = OperationCenter()
        let o = FileOperation(kind: .copy, label: "copy", reads: [s.path("a")], writes: [s.path("b/a")], isHeavy: true,
                              work: { [root = s.root] p in FileOperations.transfer(.copy, [root + "/a"], into: root + "/b", policy: .skip, progress: p) })
        o.progress.setPaused(true)
        c.add(o)
        #expect(o.state == .queued)
        c.togglePause(o)
        c.togglePause(o)
        #expect(o.state == .running)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(o.state == .running && s.names("b").allSatisfy { $0.hasPrefix(".fastfinder") })
        c.togglePause(o)
        #expect(await until { o.state == .done })
        #expect(s.names("b/a").count == 10 && o.progress.snapshot.files == 300)
        #expect(await until { o.progress.snapshot.measured } && o.progress.fraction == 1)
    }
    @Test func cancelWhilePausedCleansUp() async {
        let s = Sandbox(); s.dir("b"); for i in 0..<50 { s.file("a/f\(i)") }
        let p = OperationProgress(); p.setPaused(true)
        let c = OperationCenter()
        let o = FileOperation(kind: .copy, label: "copy", writes: [s.path("b/a")], isHeavy: true,
                              work: { [root = s.root] q in q.setPaused(true); return FileOperations.transfer(.copy, [root + "/a"], into: root + "/b", policy: .skip, progress: q) })
        c.add(o)
        try? await Task.sleep(for: .milliseconds(60))
        c.cancel(o)
        #expect(await until { o.state == .cancelled })
        #expect(s.names("b") == [])
    }
    @Test func simultaneousCopiesOfOneNameKeepBoth() async {
        let s = Sandbox(); s.dir("out")
        for i in 0..<12 { s.file("in\(i)/same.txt", "\(i)") }
        let root = s.root
        let results = await withTaskGroup(of: OperationResult.self) { g in
            for i in 0..<12 { g.addTask { FileOperations.transfer(.copy, ["\(root)/in\(i)/same.txt"], into: root + "/out", policy: .keepBoth) } }
            return await g.reduce(into: [OperationResult]()) { $0.append($1) }
        }
        #expect(results.allSatisfy { $0.errors.isEmpty })
        #expect(s.names("out").count == 12)
        #expect(Set(s.names("out").map { s.read("out/" + $0)! }).count == 12)
    }
    @Test func errorNamesTheFileInsideAFolder() {
        let s = Sandbox(); s.file("a/fine"); s.file("a/sub/locked"); s.dir("b")
        chmod(s.path("a/sub/locked"), 0)
        let r = FileOperations.transfer(.copy, [s.path("a")], into: s.path("b"), policy: .skip)
        #expect(r.errors.first?.contains("locked") == true && s.names("b") == [])
    }
    @Test func failuresCanBeRetriedAndUndoResumed() {
        let s = Sandbox(); s.file("a/ok"); s.dir("b")
        let r = FileOperations.transfer(.copy, [s.path("a/ok"), s.path("a/ghost")], into: s.path("b"), policy: .skip)
        #expect(r.failed == [s.path("a/ghost")] && r.produced.count == 1)
        let p = OperationProgress(); p.cancel()
        let u = FileOperations.undo(r.undo, progress: p)
        #expect(u.cancelled && u.remaining == r.undo && s.names("b") == ["ok"])
    }
}

@Suite struct FileSearchTests {
    @Test func namesAndText() {
        let s = Sandbox()
        s.file("a/Budget 2026.xlsx", "zz"); s.file("a/b/Évaluation.md", "The Quick brown fox"); s.file("a/b/other.md", "nothing"); s.file("a/.hidden-budget", "x"); s.dir("a/budget-folder")
        let folders = [s.path("a"), s.path("a/b"), s.path("a/budget-folder")]
        let names = FileNames(folders: folders)
        #expect(names.count == 3)
        #expect(names.search("budget").map(\.path) == [s.path("a/Budget 2026.xlsx")])
        #expect(names.search("eval md").map(\.path) == [s.path("a/b/Évaluation.md")])
        let t = TextSearch.files(in: folders, containing: "FOX quick", isText: { $0.hasSuffix(".md") }, isCancelled: { false })
        #expect(t == [s.path("a/b/Évaluation.md")])
    }
    @Test func scanSpeed() {
        let s = Sandbox()
        for d in 0..<200 { s.dir("d\(d)"); for f in 0..<50 { close(open(s.path("d\(d)/file-\(f)-\(d).txt"), O_CREAT | O_WRONLY, 0o644)) } }
        var n: FileNames!
        let scan = ContinuousClock().measure { n = FileNames(folders: (0..<200).map { s.path("d\($0)") }) }
        let q = ContinuousClock().measure { _ = n.search("file-7") }
        print("PERF 10k files in 200 folders: scan \(scan), search \(q)")
        #expect(n.count == 10_000)
    }
}
