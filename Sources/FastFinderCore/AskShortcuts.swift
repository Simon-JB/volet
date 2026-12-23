import Foundation

/// What can be told about files without the language model, which needs about a second for each one. Anything
/// that isn't plain is left to it: these say nil rather than guess.
public enum AskShortcuts {
    /// Types of document, each with the words that name it.
    private static let types: [[String]] = [
        ["facture", "invoice", "bill"], ["devis", "quote", "quotation"], ["bail", "lease", "tenancy"], ["contrat", "contract", "agreement"], ["releve", "statement"], ["attestation", "certificate"],
        ["bulletin", "paie", "payslip", "salaire"], ["cv", "curriculum", "resume"], ["recette", "recipe"], ["passeport", "passport"], ["diplome", "diploma"], ["ordonnance", "prescription"], ["billet", "ticket", "boarding"],
    ].map { $0.map(AskSearch.stem) }
    private static func type(_ stem: String) -> Int? { types.firstIndex { $0.contains(stem) } }
    private static func stems(_ s: some StringProtocol) -> [String] { AskSearch.cut(String(s)).map(AskSearch.stem) }

    /// Whether a file is about a subject, or nil when it takes reading.
    public static func fits(_ subject: String, path: String, text: String) -> Bool? {
        let search = AskSearch(subject), wanted = search.wanted
        guard !wanted.isEmpty else { return nil }
        let inPath = stems(path), name = Set(inPath), body = Set(stems(text))
        if wanted.allSatisfy({ $0.contains(where: name.contains) }) { return true }
        guard let asked = wanted.compactMap({ type($0[0]) }).first else {
            // One that starts with the subject is about it.
            let first = Set(stems(text.prefix(150)))
            return wanted.allSatisfy { $0.contains(where: first.contains) } ? true : nil
        }
        // What the document calls itself: in its name, else in its first words.
        let said = stems((path as NSString).lastPathComponent).compactMap(type), found = said.isEmpty ? stems(text.prefix(250)).compactMap(type).first.map { [$0] } ?? [] : said
        // A document that never says what it is may be one; a text without the word anywhere is not.
        guard !found.isEmpty else { return !text.isEmpty && types[asked].allSatisfy { !body.contains($0) } ? false : nil }
        guard found.contains(asked) else { return Set(found + [asked]).isSuperset(of: [2, 3]) ? nil : false }
        let rest = wanted.filter { type($0[0]) == nil }, there = rest.filter { $0.contains { name.contains($0) || body.contains($0) } }
        if there.count == rest.count { return found.count == 1 ? true : nil }
        return there.isEmpty && !text.isEmpty ? false : nil
    }

    /// Whether words are written in a file or its name, whatever the case, accents and spaces.
    public static func has(_ words: String, name: String, text: String) -> Bool {
        func flat(_ s: String) -> String { AskChecks.plain(s.precomposedStringWithCanonicalMapping).split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let w = flat(words)
        guard let first = w.first else { return true }
        let start = first.isLetter || first.isNumber ? "(?<![\\p{L}\\p{N}])" : ""
        return [name, text].contains { flat($0).range(of: start + NSRegularExpression.escapedPattern(for: w), options: .regularExpression) != nil }
    }
    /// The same for many files, by their names first: when some have the whole subject in their names, the others
    /// are only worth reading if they have its words inside.
    public static func fit(_ subject: String, _ files: [(path: String, text: String)]) -> [Bool?] {
        let sure = files.map { fits(subject, path: $0.path, text: $0.text) }, wanted = AskSearch(subject).wanted
        guard wanted.count > 1, sure.contains(true), !wanted.contains(where: { type($0[0]) != nil }) else { return sure }
        return zip(files, sure).map { f, s in
            guard s == nil else { return s }
            let there = Set(stems(f.path) + stems(f.text))
            return wanted.allSatisfy { $0.contains(where: there.contains) } ? nil : false
        }
    }

    /// The only one of these folders whose name is in a file's own name.
    public static func folder(_ folders: [String], for name: String) -> String? {
        let some = folders.filter { AskChecks.isNamed($0, name) }
        return some.count == 1 ? some[0] : nil
    }

    // MARK: Dates

    public enum Part: Int, Sendable { case year = 4, month = 7, day = 10 }
    private static let months = "(jan(?:vier|uary|v)?|f[eé]v(?:rier|r)?|feb(?:ruary)?|mar(?:s|ch)?|avr(?:il)?|apr(?:il)?|mai|may|juin|june?|juil(?:let)?|july?|ao[uû]t|aug(?:ust)?|sept?(?:embre|ember)?|oct(?:obre|ober)?|nov(?:embre|ember)?|d[eé]c(?:embre|ember)?)\\.?"
    private static func month(_ w: String) -> Int? {
        let p = AskChecks.plain(w)
        return [["jan"], ["fev", "feb"], ["mar"], ["avr", "apr"], ["mai", "may"], ["juin", "jun"], ["juil", "jul"], ["aou", "aug"], ["sep"], ["oct"], ["nov"], ["dec"]].firstIndex { $0.contains(where: p.hasPrefix) }.map { $0 + 1 }
    }
    /// Dates written in a text, as YYYY-MM-DD or YYYY-MM. Nil if one of them can be read in two ways.
    static func dates(in text: String, _ part: Part, dayFirst: Bool = false) -> [(date: String, before: String)]? {
        let t = text.lowercased(), ns = t as NSString, year = "((?:19|20)[0-9]{2})"
        var out: [(Int, String)] = [], taken: [NSRange] = [], unclear = false
        func each(_ p: String, _ make: ([String]) -> String?) {
            guard let r = try? NSRegularExpression(pattern: "(?<![0-9a-zà-ÿ])(?:\(p))(?![0-9])") else { return }
            for m in r.matches(in: t, range: NSRange(location: 0, length: ns.length)) where !taken.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) {
                guard let d = make((1..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }) else { continue }
                taken.append(m.range); out.append((m.range.location, d))
            }
        }
        func whole(_ y: String, _ m: Int?, _ d: Int?) -> String? { guard let m, (1...12).contains(m), let d, (1...31).contains(d) else { return nil }; return String(format: "%@-%02d-%02d", y, m, d) }
        each("\(year)[-_./]([0-9]{1,2})[-_./]([0-9]{1,2})") { whole($0[0], Int($0[1]), Int($0[2])) }
        each("([0-9]{1,2})[-_./ ]([0-9]{1,2})[-_./ ]\(year)") { p in
            guard let a = Int(p[0]), let b = Int(p[1]) else { return nil }
            if b > 12 { return whole(p[2], a, b) }
            if a <= 12, a != b, part != .year, !dayFirst { unclear = true }
            return whole(p[2], b, a)
        }
        each("([0-9]{1,2})(?:er|st|nd|rd|th)?[ _-]?\(months),?[ _-]?\(year)") { whole($0[2], month($0[1]), Int($0[0])) }
        each("\(months)[ _-]?([0-9]{1,2})(?:st|nd|rd|th)?,?[ _-]\(year)") { whole($0[2], month($0[0]), Int($0[1])) }
        each("\(months)[ _-]?\(year)") { p in month(p[0]).map { String(format: "%@-%02d", p[1], $0) } }
        each("\(year)[-_.](0[1-9]|1[0-2])") { "\($0[0])-\($0[1])" }
        each("(0[1-9]|1[0-2])/\(year)") { "\($0[1])-\($0[0])" }
        if unclear { return nil }
        return out.sorted { $0.0 < $1.0 }.map { at, d in (d, ns.substring(with: NSRange(location: max(0, at - 30), length: min(30, at)))) }
    }
    /// The date of a document as far as it is needed, when its name or its text leaves no doubt.
    public static func date(name: String, text: String, _ part: Part) -> String? {
        if let named = dates(in: name, part), let first = named.first?.date, first.count >= part.rawValue, Set(named.map { $0.date.prefix(part.rawValue) }).count == 1 { return first }
        guard let all = dates(in: String(text.prefix(5000)), part), let first = all.first?.date, first.count >= part.rawValue, Set(all.map { $0.date.prefix(part.rawValue) }).count == 1 else { return nil }
        // Alone, but when something ends or someone was born.
        if all.allSatisfy({ $0.before.range(of: "[eé]ch[eé]ance|avant|jusqu|expir|\\bdue\\b|\\bby\\b|before|until|naissance|n[eé]e? le|born|birth|\\bfin\\b|\\bends?\\b", options: .regularExpression) != nil }) { return nil }
        return String(first.prefix(max(part.rawValue, 7)))
    }

    // MARK: Summaries

    /// What a request for a summary is about, when it asks for nothing else.
    public static func summary(_ request: String) -> AskStep? {
        guard AskChecks.asksForSummary(request), !AskChecks.asksForChanges(AskChecks.plain(request)), !AskChecks.asksForDeletion(request) else { return nil }
        let other: Set = ["summarize", "summarise", "summary", "please", "can", "could", "you", "give", "make", "what", "is", "are", "do", "have", "resumer", "resumez", "resumes", "peux", "tu", "pouvez", "vous", "fais", "fait", "faire", "donne", "short", "brief", "quick", "bref", "court", "petit", "stp", "svp", "plait", "il", "te", "que", "quoi", "qu", "est", "ce", "contient", "contiennent", "parle", "parlent", "agit", "synthetise", "about", "sur", "and", "et", "for", "pour", "nous", "us", "mon", "ma", "current", "actuel", "all", "toute", "sont", "ya"]
        let named = AskChecks.typeWords.filter { t in AskChecks.words(request).contains { t.words.split(separator: "|").contains(Substring($0)) } }
        let typed = Set(named.flatMap { $0.words.split(separator: "|").map(String.init) })
        let about = AskSearch.cut(request).filter { $0.count > 1 && !other.contains($0) && !AskChecks.generic.contains($0) && !AskChecks.place.contains($0) && !AskSearch.skipped.contains($0) && !typed.contains($0) }
        return AskStep(.summarize, files: named.isEmpty ? "*" : named.map(\.files).joined(separator: ", "), about: about.joined(separator: " "))
    }

    public struct Group: Sendable { public let first: Int, count: Int; public init(first: Int, count: Int) { self.first = first; self.count = count } }
    /// Files that only differ by a number or a month in their names, as one: "payslip 2026-01" to "payslip 2026-12".
    public static func alike(_ paths: [String]) -> [Group] {
        var at: [String: Int] = [:], out: [(Int, Int)] = []
        for (i, p) in paths.enumerated() {
            let key = AskChecks.plain(p).replacingOccurrences(of: "\\b\(months)\\b", with: "#", options: .regularExpression).replacingOccurrences(of: "[0-9]+", with: "#", options: .regularExpression)
            if key.contains("#"), let g = at[key] { out[g].1 += 1 } else { at[key] = out.count; out.append((i, 1)) }
        }
        return out.map { Group(first: $0.0, count: $0.1) }
    }
}
