import Foundation

/// Folders named after a date: "2026", "2026-03", "03 - Mars", "T1". What is remembered is the pattern, so that next
/// year's files don't go to this year's folder.
public enum DatedFolders {
    /// A date as far as it is known: "2026", "2026-03" or "2026-03-12".
    struct Day {
        let y: String, m: Int?, d: Int?
        init?(_ s: String) {
            let p = s.split(separator: "-").map(String.init)
            guard let f = p.first, f.count == 4, Int(f) != nil else { return nil }
            y = f; m = p.count > 1 ? Int(p[1]).flatMap { (1...12).contains($0) ? $0 : nil } : nil; d = p.count > 2 ? Int(p[2]) : nil
        }
    }
    private static let french = ["janvier", "février", "mars", "avril", "mai", "juin", "juillet", "août", "septembre", "octobre", "novembre", "décembre"]
    private static let english = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    private static func plain(_ s: String) -> String { AskChecks.plain(s.precomposedStringWithCanonicalMapping) }
    private static func two(_ n: Int) -> String { String(format: "%02d", n) }

    /// "2026-03" cut into "2026", "-" and "03".
    private static func runs(_ s: String) -> [String] {
        func kind(_ c: Character) -> Int { c.isNumber ? 0 : c.isLetter ? 1 : 2 }
        return s.reduce(into: []) { out, c in if let l = out.last?.last, kind(l) == kind(c) { out[out.count - 1].append(c) } else { out.append(String(c)) } }
    }
    /// The pattern of one folder's name for a file of that day, nil when the name isn't only that date.
    /// A month alone counts only within a year.
    static func pattern(_ name: String, _ day: Day, inYear: Bool) -> String? {
        let all = runs(name.precomposedStringWithCanonicalMapping)
        guard inYear || all.contains(where: { $0 == day.y || ($0.count > 4 && $0.hasPrefix(day.y)) }) else { return nil }
        var out = "", hasMonth = false, i = 0
        while i < all.count {
            let r = all[i]
            if r.first!.isNumber {
                if r == day.y { out += "{y}" }
                else if let m = day.m, r == day.y + two(m), !hasMonth { out += "{y}{mm}"; hasMonth = true }
                else if let m = day.m, r == two(m), !out.contains("{mm}") { out += "{mm}"; hasMonth = true }
                else if let m = day.m, r == String(m), !hasMonth { out += "{m}"; hasMonth = true }
                else if let d = day.d, hasMonth, r == two(d) { out += "{dd}" }
                else { return nil }
            } else if r.first!.isLetter {
                guard let m = day.m else { return nil }
                if ["T", "Q"].contains(r), i + 1 < all.count, all[i + 1] == String((m + 2) / 3) { out += r + "{q}"; hasMonth = true; i += 2; continue }
                let l = r.lowercased(), style = r == r.uppercased() ? "u" : r == l ? "l" : "c"
                if l == french[m - 1] { out += "{f\(style)}" } else if l == plain(french[m - 1]) { out += "{n\(style)}" } else if l == english[m - 1] { out += "{e\(style)}" } else { return nil }
                hasMonth = true
            } else { out += r }
            i += 1
        }
        return out
    }
    private static func fill(_ pattern: String, _ day: Day) -> String? {
        var s = pattern.replacingOccurrences(of: "{y}", with: day.y)
        if let m = day.m {
            s = s.replacingOccurrences(of: "{mm}", with: two(m)).replacingOccurrences(of: "{m}", with: String(m)).replacingOccurrences(of: "{q}", with: String((m + 2) / 3))
            for (k, w) in [("f", french[m - 1]), ("n", plain(french[m - 1])), ("e", english[m - 1])] {
                s = s.replacingOccurrences(of: "{\(k)l}", with: w).replacingOccurrences(of: "{\(k)u}", with: w.uppercased()).replacingOccurrences(of: "{\(k)c}", with: w.prefix(1).uppercased() + w.dropFirst())
            }
        }
        if let d = day.d { s = s.replacingOccurrences(of: "{dd}", with: two(d)) }
        return s.contains("{") ? nil : s
    }
    private static func isPattern(_ s: String) -> Bool { s.range(of: "\\{[a-z]{1,2}\\}", options: .regularExpression) != nil }

    /// What to remember of a folder a file was put in: "/P/Factures/2026" is "/P/Factures/{y}". It goes by the date of
    /// the document, or else by the day it arrived, which "a:" stands for.
    public static func learned(_ folder: String, written: String, arrived: String) -> String {
        func with(_ s: String) -> (String, Int) {
            guard let day = Day(s) else { return (folder, 0) }
            var n = 0
            let parts = folder.split(separator: "/").map { c -> String in
                guard let p = pattern(String(c), day, inYear: n > 0) else { return String(c) }
                n += 1
                return p
            }
            return n == 0 ? (folder, 0) : ("/" + parts.joined(separator: "/"), n)
        }
        let w = with(written), a = with(arrived)
        return a.1 > w.1 ? "a:" + a.0 : w.0
    }
    /// The folder for a file of these days. `isMissing` when it has yet to be made: only date folders, and what is in them, ever are.
    public static func folder(_ learned: String, written: String, arrived: String, exists: (String) -> Bool) -> (path: String, isMissing: Bool)? {
        let byArrival = learned.hasPrefix("a:"), path = byArrival ? String(learned.dropFirst(2)) : learned
        let day = Day(byArrival ? arrived : written) ?? Day(arrived)
        var out = "", isDated = false
        for c in path.split(separator: "/").map(String.init) {
            if isPattern(c) {
                if !isDated, !exists(out.isEmpty ? "/" : out) { return nil }
                guard let day, let f = fill(c, day) ?? (written.isEmpty ? nil : Day(arrived).flatMap { a in a.y == day.y ? fill(c, a) : nil }) else { return nil }
                out += "/" + f; isDated = true
            } else {
                // "Factures 2026" may have a sister for another year. If not, it could be the name of one project.
                if let day, let r = c.range(of: "(?<![0-9])20[0-9]{2}(?![0-9])", options: .regularExpression), c[r] != day.y {
                    let sister = out + "/" + c.replacingCharacters(in: r, with: day.y)
                    if exists(sister) { out = sister; continue }
                }
                out += "/" + c
            }
        }
        return exists(out) ? (out, false) : isDated ? (out, true) : nil
    }

    /// The last date in a name, as far as it is written. A year alone counts if it isn't ahead of `arrived`: "IMG_2041" has none.
    public static func written(in name: String, arrived: String, yearAlone: Bool = true) -> String {
        guard let r = try? NSRegularExpression(pattern: "(?<![0-9])((?:19|20)[0-9]{2})(?:[-_.]?(0[1-9]|1[0-2])(?:[-_.]?(0[1-9]|[12][0-9]|3[01]))?)?(?![0-9])") else { return "" }
        let s = name as NSString, last = (Int(arrived.prefix(4)) ?? 2100) + 1
        return r.matches(in: name, range: NSRange(location: 0, length: s.length)).compactMap { m -> String? in
            let p = (1...3).compactMap { m.range(at: $0).location == NSNotFound ? nil : s.substring(with: m.range(at: $0)) }
            guard let y = Int(p[0]), y > 1989, y <= last, yearAlone || p.count > 1 else { return nil }
            return p.joined(separator: "-")
        }.last ?? ""
    }
    /// "Factures/2026" rather than "2026", which says little by itself.
    public static func shown(_ path: String) -> String? {
        func isDate(_ s: String) -> Bool {
            let r = runs(s.precomposedStringWithCanonicalMapping)
            return r.contains { !$0.first!.isWhitespace && !$0.first!.isPunctuation } && r.allSatisfy { x in
                x.first!.isNumber ? x.count <= 8 : !x.first!.isLetter || ["T", "Q"].contains(x) || (french + english).contains { plain($0) == plain(x) }
            }
        }
        let parts = path.split(separator: "/").map(String.init)
        guard let last = parts.last, isDate(last), let i = parts.lastIndex(where: { !isDate($0) }) else { return nil }
        return parts[i...].joined(separator: "/")
    }
}
