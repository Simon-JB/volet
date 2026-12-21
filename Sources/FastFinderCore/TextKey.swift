import Foundation

public enum TextKey {
    /// Lowercased, accent-free UTF-8, so "Été" sorts and matches as "ete".
    public static func fold(_ s: String) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(s.utf8.count)
        for b in s.utf8 {
            if b >= 0x80 {
                return Array(s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).utf8)
            }
            out.append(b >= 65 && b <= 90 ? b + 32 : b)
        }
        return out
    }

    @inline(__always) static func isDigit(_ b: UInt8) -> Bool { b >= 48 && b <= 57 }
    @inline(__always) static func isWord(_ b: UInt8) -> Bool { isDigit(b) || (b >= 97 && b <= 122) || b >= 0x80 }

    /// Orders "file2" before "file10". Returns <0, 0 or >0.
    public static func naturalCompare(_ lhs: [UInt8], _ rhs: [UInt8]) -> Int {
        lhs.withUnsafeBufferPointer { a in
            rhs.withUnsafeBufferPointer { b in
                var i = 0, j = 0
                while i < a.count && j < b.count {
                    let x = a[i], y = b[j]
                    if isDigit(x) && isDigit(y) {
                        while i < a.count && a[i] == 48 { i += 1 }
                        while j < b.count && b[j] == 48 { j += 1 }
                        let si = i, sj = j
                        while i < a.count && isDigit(a[i]) { i += 1 }
                        while j < b.count && isDigit(b[j]) { j += 1 }
                        if i - si != j - sj { return (i - si) - (j - sj) }
                        var k = 0
                        while k < i - si {
                            if a[si + k] != b[sj + k] { return Int(a[si + k]) - Int(b[sj + k]) }
                            k += 1
                        }
                        continue
                    }
                    if x != y { return Int(x) - Int(y) }
                    i += 1; j += 1
                }
                let rest = (a.count - i) - (b.count - j)
                return rest != 0 ? rest : a.count - b.count
            }
        }
    }
}

/// Ranks names against what was typed. A query matches as a substring ("find"), or as
/// pieces that each start a word ("ff", "fasfin" → "fast-finder"). Letters scattered
/// mid-word never match, which keeps results free of noise.
public enum Matcher {
    public typealias Bytes = UnsafeBufferPointer<UInt8>

    public static func tokens(_ query: String) -> [[UInt8]] {
        query.split(separator: " ").map { TextKey.fold(String($0)) }.filter { !$0.isEmpty }
    }

    public static func score(_ q: [UInt8], _ target: [UInt8]) -> Int? {
        q.withUnsafeBufferPointer { qb in target.withUnsafeBufferPointer { score(qb, $0) } }
    }

    public static func score(_ q: Bytes, _ t: Bytes) -> Int? {
        if let s = substring(q, t) { return s.score }
        var budget = 400
        return pieces(q, t, 0, 0, fresh: true, &budget, nil) ? 400 - min(t.count, 100) : nil
    }

    /// Best substring occurrence: start of name, then start of a word, then anywhere.
    static func substring(_ q: Bytes, _ t: Bytes) -> (score: Int, at: Int)? {
        let n = q.count, m = t.count
        if n == 0 { return (0, 0) }
        if n > m { return nil }
        let first = q[0]
        var anywhere = -1
        var i = 0
        while i <= m - n {
            if t[i] == first {
                var k = 1
                while k < n && t[i + k] == q[k] { k += 1 }
                if k == n {
                    let slack = min(m - n, 100)
                    if i == 0 { return (m == n ? 1000 : 900 - slack, 0) }
                    if !TextKey.isWord(t[i - 1]) { return (750 - slack, i) }
                    if anywhere < 0 { anywhere = i }
                }
            }
            i += 1
        }
        return anywhere >= 0 ? (600 - min(m - n, 100), anywhere) : nil
    }

    private static func pieces(_ q: Bytes, _ t: Bytes, _ qi: Int, _ ti: Int, fresh: Bool,
                               _ budget: inout Int, _ hits: UnsafeMutablePointer<[Int]>?) -> Bool {
        if qi == q.count { return true }
        budget -= 1
        if budget < 0 { return false }
        if !fresh, ti < t.count, t[ti] == q[qi] {
            hits?.pointee.append(ti)
            if pieces(q, t, qi + 1, ti + 1, fresh: false, &budget, hits) { return true }
            _ = hits?.pointee.popLast()
        }
        var i = ti
        while i < t.count {
            if t[i] == q[qi], i == 0 || !TextKey.isWord(t[i - 1]) {
                hits?.pointee.append(i)
                if pieces(q, t, qi + 1, i + 1, fresh: false, &budget, hits) { return true }
                _ = hits?.pointee.popLast()
            }
            i += 1
        }
        return false
    }

    /// UTF-16 ranges of `name` to highlight. Only called for rows on screen.
    public static func highlights(_ query: [[UInt8]], in name: String) -> [NSRange] {
        var bytes: [UInt8] = []
        var origin: [NSRange] = []
        var offset = 0
        for ch in name {
            let s = String(ch)
            let range = NSRange(location: offset, length: s.utf16.count)
            for b in TextKey.fold(s) { bytes.append(b); origin.append(range) }
            offset += s.utf16.count
        }
        var out: [NSRange] = []
        for token in query {
            let positions: [Int] = token.withUnsafeBufferPointer { q in
                bytes.withUnsafeBufferPointer { t in
                    if let s = substring(q, t) { return Array(s.at..<(s.at + q.count)) }
                    var hits: [Int] = []
                    var budget = 400
                    return pieces(q, t, 0, 0, fresh: true, &budget, &hits) ? hits : []
                }
            }
            out.append(contentsOf: positions.map { origin[$0] })
        }
        return out
    }
}
