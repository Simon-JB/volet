import Foundation
import ImageIO
import Testing
@testable import FastFinderCore

private func temp() -> String { let p = Paths.real(NSTemporaryDirectory()) + "/ff-\(UUID().uuidString)"; mkdir(p, 0o755); return p }
private func put(_ dir: String, _ name: String, _ text: String, date: TimeInterval = 1_700_000_000) {
    let p = Paths.join(dir, name)
    try! FileManager.default.createDirectory(atPath: Paths.parent(p), withIntermediateDirectories: true)
    try! text.write(toFile: p, atomically: false, encoding: .utf8)
    try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: date)], ofItemAtPath: p)
}
private func text(_ p: String) -> String? { try? String(contentsOfFile: p, encoding: .utf8) }

@Suite(.serialized) struct ToolsTests {
    @Test func duplicates() {
        let d = temp(); defer { try? FileManager.default.removeItem(atPath: d) }
        let big = String(repeating: "0123456789", count: 20_000)
        put(d, "a/report.pdf", big); put(d, "b/report (1).pdf", big); put(d, "report copy.pdf", big)
        // Same size and same ends, but not the same.
        var other = Array(big); other[100_000] = "x"; put(d, "c.pdf", String(other))
        put(d, "x.txt", "hi"); put(d, "y.txt", "hi"); put(d, "z.txt", "ho"); put(d, "e1", ""); put(d, "e2", "")
        put(d, "node_modules/x.txt", "hi"); put(d, "App.app/x.txt", "hi"); put(d, ".git/x.txt", "hi")
        link(d + "/z.txt", d + "/hard.txt")
        let s = DuplicateSearch()
        #expect(s.run(d))
        let g = s.take().sorted { $0.size > $1.size }
        #expect(g.count == 2)
        #expect(g.map { $0.files.map { String($0.path.dropFirst(d.count + 1)) } } == [["a/report.pdf", "report copy.pdf", "b/report (1).pdf"], ["x.txt", "y.txt"]])
        #expect(g[0].freed >= 400_000)
        #expect(s.now.read == s.now.toRead)
    }
    @Test func copiesThatShareRoomFreeNone() {
        let d = temp(); defer { try? FileManager.default.removeItem(atPath: d) }
        put(d, "a", String(repeating: "x", count: 100_000))
        #expect(copyfile(d + "/a", d + "/b", nil, copyfile_flags_t(COPYFILE_CLONE_FORCE)) == 0)
        let s = DuplicateSearch(); #expect(s.run(d))
        #expect(s.take().first?.freed == 0)
    }
    @Test func duplicatesStop() {
        let d = temp(); defer { try? FileManager.default.removeItem(atPath: d) }
        put(d, "a", "x"); let s = DuplicateSearch(); s.cancel(); #expect(!s.run(d))
    }

    private func pair() -> (String, String, String) {
        let d = temp(), l = d + "/l", r = d + "/r"
        for s in [l, r] { put(s, "same.txt", "same"); put(s, "sub/same2.txt", "same") }
        put(l, "touched.txt", "abc", date: 1_700_000_500); put(r, "touched.txt", "abc")
        put(l, "new.txt", "new!", date: 1_700_000_500); put(r, "new.txt", "old")
        put(l, "sub/older.txt", "old"); put(r, "sub/older.txt", "newer", date: 1_700_000_500)
        put(l, "only/a.txt", "a"); put(l, "only/b/c.txt", "c"); put(r, "extra.txt", "extra")
        put(l, "clash.txt", "1234"); put(r, "clash.txt", "12345"); put(l, ".DS_Store", "x")
        put(l, "quiet.txt", "aaaa"); put(r, "quiet.txt", "bbbb")
        return (d, l, r)
    }
    private func states(_ c: FolderComparison) -> [String: CompareEntry.State] { Dictionary(uniqueKeysWithValues: c.entries.map { ($0.path, $0.state) }) }

    @Test func compare() throws {
        let (d, l, r) = pair(); defer { try? FileManager.default.removeItem(atPath: d) }
        let c = try FolderCompare.run(l, r)
        #expect(states(c) == ["new.txt": .leftNewer, "sub/older.txt": .rightNewer, "only": .onlyLeft, "extra.txt": .onlyRight, "clash.txt": .different])
        #expect(c.same == 4 && c.isComplete)
        #expect(states(try FolderCompare.run(l, r, exact: true))["quiet.txt"] == .different)
        #expect(states(try FolderCompare.run(l, r, slow: true))["touched.txt"] == .leftNewer)
        #expect(throws: FileError.self) { try FolderCompare.run(l, d + "/nothing") }
    }
    @Test func unreadableIsNotMissing() throws {
        let (d, l, r) = pair(); defer { chmod(r + "/sub", 0o755); try? FileManager.default.removeItem(atPath: d) }
        chmod(r + "/sub", 0)
        let e = try FolderCompare.run(l, r).entries.first { $0.path == "sub" }
        #expect(e?.state == .unreadable)
        for m in SyncMode.allCases { #expect(m.step(e!) == nil) }
    }
    @Test func syncAndUndo() throws {
        let (d, l, r) = pair(); defer { Trash.replacement = nil; try? FileManager.default.removeItem(atPath: d) }
        Trash.replacement = d + "/bin"
        func steps(_ m: SyncMode) throws -> [SyncStep] { try FolderCompare.run(l, r).entries.compactMap { e in m.step(e).map { SyncStep(e.path, $0) } } }
        // Both ways leaves clashes alone.
        var done = FileOperations.sync(try steps(.both), l, r)
        #expect(done.errors.isEmpty)
        #expect(text(r + "/new.txt") == "new!" && text(l + "/sub/older.txt") == "newer" && text(r + "/only/b/c.txt") == "c" && text(l + "/extra.txt") == "extra")
        #expect(states(try FolderCompare.run(l, r)) == ["clash.txt": .different])
        #expect(FileOperations.undo(done.undo).errors.isEmpty)
        #expect(text(r + "/new.txt") == "old" && !Paths.exists(r + "/only") && !Paths.exists(l + "/extra.txt") && text(l + "/sub/older.txt") == "old")
        // A mirror makes the other side the same, whatever is newer.
        done = FileOperations.sync(try steps(.mirrorRight), l, r)
        #expect(done.errors.isEmpty && !Paths.exists(r + "/extra.txt") && text(r + "/sub/older.txt") == "old" && text(r + "/clash.txt") == "1234")
        #expect(try FolderCompare.run(l, r).entries.isEmpty)
        #expect(FileOperations.undo(done.undo).errors.isEmpty)
        #expect(text(r + "/extra.txt") == "extra" && text(r + "/sub/older.txt") == "newer")
    }

    @Test func squares() {
        let area = CGRect(x: 10, y: 20, width: 600, height: 400), a = [6.0, 6, 4, 3, 2, 2, 1]
        let r = SpaceMap.squarify(a, in: area)
        #expect(r.count == a.count)
        for (x, s) in zip(r, a) { #expect(abs(x.width * x.height - s * 10000) < 1); #expect(area.insetBy(dx: -0.01, dy: -0.01).contains(x)); #expect(max(x.width / x.height, x.height / x.width) < 4) }
        for i in r.indices { for j in r.indices where j > i { let o = r[i].intersection(r[j]); #expect(o.isNull || o.width * o.height < 0.01) } }
    }
    @Test func map() throws {
        let d = temp(); defer { try? FileManager.default.removeItem(atPath: d) }
        put(d, "big/a.bin", String(repeating: "x", count: 60_000)); put(d, "big/b.bin", String(repeating: "x", count: 20_000)); put(d, "c.bin", String(repeating: "x", count: 20_000)); put(d, "odd/x", "x")
        for i in 0..<50 { put(d, "tiny\(i)", "x") }
        let m = try SpaceMap.make(d, in: CGRect(x: 0, y: 0, width: 800, height: 600), sizes: { $0 == d ? ["big": 80_000] : [:] })
        #expect(m.total == 100_050 && m.unknown == ["odd"])
        #expect(m.tiles.prefix(3).map(\.name) == ["big", "a.bin", "b.bin"] && m.tiles[0].isOpen)
        #expect(m.tiles.last?.name == "" && m.tiles.last?.count == 50)
    }

    @Test func rotate() throws {
        let d = temp(); defer { try? FileManager.default.removeItem(atPath: d) }
        let c = CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(red: 0, green: 0, blue: 1, alpha: 1); c.fill([CGRect(x: 0, y: 0, width: 40, height: 20)])
        // A red corner, top left.
        c.setFillColor(red: 1, green: 0, blue: 0, alpha: 1); c.fill([CGRect(x: 0, y: 10, width: 10, height: 10)])
        for (type, name) in [("public.png", "a.png"), ("public.jpeg", "a.jpg"), ("public.heic", "a.heic")] {
            let p = d + "/" + name, out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: p) as CFURL, type as CFString, 1, nil)!
            CGImageDestinationAddImage(out, c.makeImage()!, nil); #expect(CGImageDestinationFinalize(out))
            func corner() -> (w: Int, h: Int, at: String) {
                let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, nil)!
                let o = ((CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any])?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
                let i = ImageRotation.redraw(CGImageSourceCreateImageAtIndex(s, 0, nil)!, orientation: o)!
                let x = CGContext(data: nil, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: i.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                x.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
                let b = x.data!.assumingMemoryBound(to: UInt8.self)
                func red(_ px: Int, _ py: Int) -> Bool { b[(py * i.width + px) * 4] > 150 && b[(py * i.width + px) * 4 + 2] < 100 }
                return (i.width, i.height, red(3, 3) ? "top left" : red(i.width - 4, 3) ? "top right" : red(3, i.height - 4) ? "bottom left" : red(i.width - 4, i.height - 4) ? "bottom right" : "none")
            }
            #expect(corner() == (40, 20, "top left"), "\(name)")
            try ImageRotation.turn(p, quarters: 1); #expect(corner() == (20, 40, "top right"), "\(name)")
            try ImageRotation.turn(p, quarters: 1); #expect(corner() == (40, 20, "bottom right"), "\(name)")
            _ = FileOperations.undo([.turned(p, quarters: 1)]); #expect(corner() == (20, 40, "top right"), "\(name)")
        }
        #expect(ImageRotation.turned(5, 4) == 5 && ImageRotation.turned(1, -1) == 8)
        #expect(throws: (any Error).self) { try ImageRotation.turn("/etc/hosts", quarters: 1) }
        #expect((try? FileManager.default.contentsOfDirectory(atPath: d))?.count == 3)
    }
}
