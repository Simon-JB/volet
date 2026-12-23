import Foundation
import Testing
@testable import FastFinderCore

/// A made-up vocabulary: every byte, and a few longer pieces.
private let small: Tokens = {
    var letters = (0..<256).map { b in (33...126).contains(b) || (161...172).contains(b) || (174...255).contains(b) ? UInt32(b) : 0 }, next: UInt32 = 256
    for b in 0..<256 where letters[b] == 0 { letters[b] = next; next += 1 }
    var vocab = Dictionary(uniqueKeysWithValues: letters.enumerated().map { (String(UnicodeScalar($1)!), $0) })
    let merges = [["a", "b"], ["ab", "c"], ["\"", ","], ["\"", "}"], ["\"", "*"], ["\"}", ","]]
    for m in merges { vocab[m.joined()] = vocab.count }
    let d: [String: Any] = ["normalizer": ["type": "NFC"], "pre_tokenizer": ["type": "Split", "pattern": ["Regex": "\\p{L}+|[^\\p{L}]+"]], "model": ["vocab": vocab, "merges": merges], "added_tokens": [["id": vocab.count, "content": "<|end|>"]]]
    return Tokens(try! JSONSerialization.data(withJSONObject: d))!
}()
/// Wants to say one thing whatever it is asked, going on from wherever the answer stands.
private final class Parrot: Predictor {
    let start: Int, wish: [UInt8]
    init(_ wish: String, after prompt: Int) { self.wish = Array(wish.utf8); start = prompt }
    func scores(after t: [Int32], last: Int) async throws -> [[Float16]] { (0..<last).reversed().map { one(Array(t.dropLast($0))) } }
    func one(_ t: [Int32]) -> [Float16] {
        var s = [Float16](repeating: 0, count: small.bytes.count)
        let said = t.dropFirst(start).flatMap { small.bytes[Int($0)] }
        for (i, b) in small.bytes.enumerated() where !b.isEmpty && said.count <= wish.count && wish.dropFirst(said.count).starts(with: b) { s[i] = 20 + Float16(b.count) }
        s[small.bytes.count - 1] = 99
        return s
    }
}
/// Only knows how to go on from text cut the way it was taught, as real models do.
private final class Pupil: Predictor {
    let lesson: [Int32]
    init(_ s: String) { lesson = [0] + small.encode(s) }
    func scores(after t: [Int32], last: Int) async throws -> [[Float16]] {
        (0..<last).reversed().map { n in
            var s = [Float16](repeating: 0, count: small.bytes.count)
            // Lost, it says "]" or "x".
            s[Int(small.encode("]")[0])] = 2; s[Int(small.encode("x")[0])] = 1
            let k = t.count - n
            if k < lesson.count, Array(t.prefix(k)) == Array(lesson.prefix(k)) { s[Int(lesson[k])] = 20 }
            return s
        }
    }
}
private func write(_ shape: Shape, wish: String) async throws -> String { try await Writer.write(shape, small, Parrot(wish, after: 1), prompt: [0]) }

@Suite struct WriterTests {
    @Test func tokens() {
        #expect(small.encode("abc") .map { small.bytes[Int($0)] } == [Array("abc".utf8)])
        #expect(small.decode(small.encode("é 1\n<|end|>")) == "é 1\n<|end|>")
        #expect(small.mark("<|end|>") == Int32(small.bytes.count - 1) && !small.encode("<|end|>").contains(small.mark("<|end|>")!))
    }
    @Test func shapes() async throws {
        let s = Shape.object([("steps", .list(.either("action", [("find", [("about", .text(40))]), ("fix", [("how", .choice(["one", "two"]))])]), 1, 3))])
        let wish = #"{"steps": [{"action": "find", "about": "a \"b\" é"}, {"action": "fix", "how": "two"}]}"#
        let got = try await write(s, wish: wish)
        #expect(got == wish)
    }
    @Test func sharedTokens() async throws {
        // `"*` and `"},` are each one token: what is written for the model has to give way to them.
        let s = Shape.object([("steps", .list(.object([("files", .text(20))]), 1, 3))])
        for wish in [#"{"steps": [{"files": "*.jpg"}, {"files": "abc"}]}"#, #"{"steps": [{"files": "*"}]}"#, #"{"steps": [{"files": ""}, {"files": "a*"}]}"#] {
            let got = try await Writer.write(s, small, Pupil(wish), prompt: [0])
            #expect(got == wish)
        }
    }
    @Test func onlyWhatFits() async throws {
        // Whatever the model would rather say, the answer has the right shape.
        for wish in ["nonsense", "{\"a\": \"\n\n", ""] {
            let got = try await write(.object([("a", .choice(["yes", "no"])), ("b", .text(5)), ("c", .list(.text(3), 1, 2))]), wish: wish)
            let d = try JSONSerialization.jsonObject(with: Data(got.utf8)) as? [String: Any]
            #expect(["yes", "no"].contains(d?["a"] as? String) && (d?["b"] as? String)?.count ?? 99 <= 5 && (1...2).contains((d?["c"] as? [String])?.count ?? 0), "\(got)")
        }
        #expect(try await write(.object([("a", .text(3))]), wish: #"{"a": "abcabc"}"#) == #"{"a": "abc"}"#)
    }
    /// Against pieces made by the model's own tools: FF_TOKENS is a folder with tokenizer.json and expected.json.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FF_TOKENS"] != nil)) func realTokens() throws {
        let f = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FF_TOKENS"]!)
        let t = try #require(Tokens(Data(contentsOf: f.appendingPathComponent("tokenizer.json"))))
        struct Case: Decodable { let text: String, ids: [Int32] }
        let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: f.appendingPathComponent("expected.json")))
        for c in cases { #expect(t.encode(c.text) == c.ids, "\(c.text.prefix(60))") }
        #expect(cases.count > 20)
    }
}
