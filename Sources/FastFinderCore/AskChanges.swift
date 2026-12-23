import Foundation

/// What was read about one file.
public struct AskFacts: Equatable, Sendable {
    public var company = ""
    /// YYYY-MM-DD, YYYY-MM or YYYY; empty if unknown.
    public var date = ""
    /// The date is only when the file was last changed, not one written in it.
    public var isFileDate = false
    /// Existing folder picked for it, if any.
    public var folder = ""
    public init(company: String = "", date: String = "", isFileDate: Bool = false, folder: String = "") { self.company = company; self.date = date; self.isFileDate = isFileDate; self.folder = folder }
}

/// One file's change, before and after.
public struct AskChange: Equatable, Sendable {
    public let source: String
    /// Relative to the folder the plan is about: "Folder/Sub/name.pdf".
    public var target: String
    public var note = ""
    public var isOn = true
    public init(source: String, target: String, note: String = "", isOn: Bool = true) { self.source = source; self.target = target; self.note = note; self.isOn = isOn }
    /// "A/B/c.pdf" → "A/B"; "" when it stays at the top.
    public var folder: String { target.lastIndex(of: "/").map { String(target[..<$0]) } ?? "" }
    public var name: String { target.lastIndex(of: "/").map { String(target[target.index(after: $0)...]) } ?? target }
}

/// Turns steps into a new place and name for each file. Steps follow on from each other, as if the earlier
/// ones had been carried out, and nothing on the disk changes.
public struct AskChanges {
    public private(set) var files: [AskChange]
    /// Folders to make even if nothing goes in them.
    public private(set) var newFolders: [String] = []
    private let folders: [String], taken: Set<String>

    /// `sources` are in `root` itself. `others` are names there that the plan is not about.
    public init(_ sources: [String], folders: [String], others: [String] = []) {
        files = sources.map { AskChange(source: $0, target: Paths.name($0)) }
        self.folders = folders
        taken = Set((others + folders).map(Self.key))
    }
    public static func fold(_ s: some StringProtocol) -> String { key(String(s)) }
    public static func words(_ s: String) -> [String] { AskChecks.words(s) }
    static func key(_ s: String) -> String { String(decoding: TextKey.fold(s.precomposedStringWithCanonicalMapping), as: UTF8.self) }

    /// Files a step's wildcards take, by the names they have at that point.
    public func chosen(_ step: AskStep) -> [String] { files.filter { Self.matches($0.name, step.files) }.map(\.source) }
    public static func matches(_ name: String, _ wildcards: String) -> Bool {
        let parts = wildcards.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return parts.isEmpty || parts.contains { w in
            let same = ["*.jpg": ["*.jpeg"], "*.jpeg": ["*.jpg"], "*.tif": ["*.tiff"]][w.lowercased()] ?? []
            return ([w] + same).contains { fnmatch(key($0), key(name), 0) == 0 }
        }
    }

    /// Makes one part of a path out of any text.
    public static func clean(_ s: String, limit: Int = 200) -> String {
        var t = String(s.precomposedStringWithCanonicalMapping.map { c -> Character in "/:".contains(c) || c.isNewline || c == "\t" ? "-" : c }.filter { !$0.unicodeScalars.allSatisfy { $0.value < 32 || $0.value == 127 } })
        while t.contains("  ") { t = t.replacingOccurrences(of: "  ", with: " ") }
        while let c = t.first, c == "." || c == " " { t.removeFirst() }
        while t.count > limit || t.utf8.count > 230 { t.removeLast() }
        return t.trimmingCharacters(in: .whitespaces)
    }
    /// A folder as asked for, spelled as the one that exists if there is one, or nil if it would be somewhere else.
    func place(_ asked: String) -> String? {
        if asked.hasPrefix("/") || asked.hasPrefix("~") { return nil }
        let parts = asked.split(separator: "/").map(String.init).filter { $0 != "." }
        guard !parts.contains("..") else { return nil }
        var out = parts.map { Self.clean($0) }.filter { !$0.isEmpty }
        guard let first = out.first else { return nil }
        out[0] = folders.first { Self.key(Self.clean($0)) == Self.key(first) } ?? first
        return out.joined(separator: "/")
    }

    public enum Problem: Error, Equatable { case noFolder, outside(String), isFile(String) }

    public mutating func apply(_ step: AskStep, to chosen: Set<String>, facts: [String: AskFacts], months: [String] = []) throws {
        let picked = files.indices.filter { chosen.contains(files[$0].source) }
        func destination() throws -> String {
            if step.folder.trimmingCharacters(in: .whitespaces).isEmpty { throw Problem.noFolder }
            guard let p = place(step.folder) else { throw Problem.outside(step.folder) }
            let top = String(p.split(separator: "/")[0])
            if !folders.contains(top), taken.contains(Self.key(top)) || files.contains(where: { $0.folder.isEmpty && Self.key($0.name) == Self.key(top) }) { throw Problem.isFile(top) }
            return p
        }
        switch step.action {
        case .biggest, .find, .answer, .cannot, .summarize: return
        case .makeFolder:
            let d = try destination()
            if !folders.contains(d), !newFolders.contains(d) { newFolders.append(d) }
        case .moveInto:
            let d = try destination()
            for i in picked { put(i, d) }
        case .sortExisting:
            for i in picked { if let f = facts[files[i].source]?.folder, folders.contains(f) { put(i, f) } }
        case .groupBy:
            let base = step.folder.isEmpty ? "" : try destination()
            let spelled = Self.canonical(picked.map { facts[files[$0].source]?.company ?? "" })
            for i in picked {
                let f = facts[files[i].source] ?? AskFacts(), d = Self.date(f.date)
                var parts: [String] = []
                for g in step.by {
                    let v: String
                    switch g {
                    case .company: v = Self.clean(spelled[Self.key(f.company)] ?? f.company, limit: 60)
                    case .kind: v = AskKind.of(files[i].name).plural
                    case .year: v = d?.y ?? ""
                    case .month: v = d?.m.map { m in
                        let word = months.indices.contains(Int(m)! - 1) ? "\(m) \(months[Int(m)! - 1])" : m
                        return step.by.contains(.year) ? word : "\(d!.y)-\(m)" } ?? ""
                    }
                    // Groups below an unknown one would mean something else.
                    if v.isEmpty { break }
                    parts.append(v)
                }
                // Without its first group a file stays where it is.
                guard !parts.isEmpty else { continue }
                if base.isEmpty { parts[0] = place(parts[0]) ?? parts[0] } else { parts.insert(base, at: 0) }
                put(i, parts.joined(separator: "/"))
                if step.needsDate, f.isFileDate, ![.image, .video].contains(AskKind.of(files[i].name)) { files[i].note = "no date written, uses the file’s"; files[i].isOn = false }
            }
        case .rename:
            let spelled = Self.canonical(picked.map { facts[files[$0].source]?.company ?? "" })
            // One more digit when there are too many files for those asked for.
            let digits = String(picked.count).count
            for (n, i) in picked.enumerated() {
                let old = files[i].name, ext = (old as NSString).pathExtension, f = facts[files[i].source] ?? AskFacts()
                var stem = ext.isEmpty ? old : (old as NSString).deletingPathExtension
                if !step.find.isEmpty { stem = stem.replacingOccurrences(of: step.find, with: step.with, options: .caseInsensitive) }
                let company = Self.clean(spelled[Self.key(f.company)] ?? f.company, limit: 60)
                if (step.pattern.contains("{date}") && f.date.isEmpty && !step.pattern.contains("{company}")) || (step.pattern.contains("{company}") && company.isEmpty && !step.pattern.contains("{date}")) || (step.pattern.contains("{company}") && company.isEmpty && f.date.isEmpty) { continue }
                var new = step.pattern.isEmpty ? "{name}" : step.pattern
                // Only holes the pattern itself has: a file's own name may contain anything.
                var filled = ""
                while let r = new.range(of: "\\{[a-z]+\\}", options: .regularExpression) {
                    filled += new[..<r.lowerBound]
                    let hole = new[r].dropFirst().dropLast()
                    switch hole {
                    case "name": filled += stem
                    case "date": filled += f.date
                    case "company": filled += company
                    case _ where hole.allSatisfy { $0 == "n" }: filled += String(repeating: "0", count: max(0, (hole.count == 1 ? 1 : max(hole.count, digits)) - String(n + 1).count)) + String(n + 1)
                    default: break
                    }
                    new = String(new[r.upperBound...])
                }
                filled += new
                if step.letters != .keep { filled = step.letters == .lower ? filled.lowercased() : filled.uppercased() }
                filled = Self.clean(filled)
                // Left by a part that is unknown.
                if f.date.isEmpty || company.isEmpty, step.needsDate || step.needsCompany { filled = filled.trimmingCharacters(in: CharacterSet(charactersIn: " -_")) }
                if !ext.isEmpty, filled.lowercased().hasSuffix("." + ext.lowercased()) { filled = String(filled.dropLast(ext.count + 1)) }
                guard !filled.isEmpty else { continue }
                files[i].target = (files[i].folder.isEmpty ? "" : files[i].folder + "/") + filled + (ext.isEmpty ? "" : "." + ext)
                if step.needsDate, f.isFileDate, ![.image, .video].contains(AskKind.of(old)) { files[i].note = "no date written, uses the file’s"; files[i].isOn = false }
            }
        }
    }
    private mutating func put(_ i: Int, _ folder: String) { files[i].target = folder + "/" + files[i].name }

    /// Files that end up elsewhere or with another name, each with a target of its own.
    public var changes: [AskChange] {
        var used = Set<String>(), out: [AskChange] = []
        for f in files where f.target == Paths.name(f.source) { used.insert(Self.key(f.target)) }
        for var f in files where f.target != Paths.name(f.source) {
            let ext = (f.target as NSString).pathExtension, stem = ext.isEmpty ? f.target : String(f.target.dropLast(ext.count + 1))
            var n = 2
            while used.contains(Self.key(f.target)) || taken.contains(Self.key(f.target)) { f.target = "\(stem) \(n)" + (ext.isEmpty ? "" : "." + ext); n += 1 }
            used.insert(Self.key(f.target))
            out.append(f)
        }
        return out
    }

    /// What someone typed as "Folder/name.ext", kept inside the folder and with the file's own extension.
    public static func typed(_ s: String, source: String) -> String? {
        let parts = s.split(separator: "/").map(String.init)
        guard var stem = parts.last, !parts.contains("..") else { return nil }
        let ext = (source as NSString).pathExtension
        if !ext.isEmpty, stem.lowercased().hasSuffix("." + ext.lowercased()) { stem = String(stem.dropLast(ext.count + 1)) }
        stem = clean(stem)
        if stem.isEmpty { return nil }
        return (parts.dropLast().map { clean($0) }.filter { !$0.isEmpty } + [ext.isEmpty ? stem : stem + "." + ext]).joined(separator: "/")
    }

    /// One spelling per company: "BNP" and "BNP Paribas" share a folder.
    static func canonical(_ names: [String]) -> [String: String] {
        var shown: [String: String] = [:]
        for n in names where !n.isEmpty && shown[key(n)] == nil { shown[key(n)] = n }
        let keys = shown.keys.sorted { ($0.count, $0) < ($1.count, $1) }
        return Dictionary(uniqueKeysWithValues: keys.map { k in (k, shown[keys.first { $0.count >= 3 && $0 != k && k.hasPrefix($0 + " ") } ?? k]!) })
    }

    // MARK: Facts have to be written in the file

    static func date(_ s: String) -> (y: String, m: String?, d: String?)? {
        let p = s.split(separator: "-").map(String.init)
        guard let first = p.first, first.count == 4, let y = Int(first), (1900...2100).contains(y) else { return nil }
        let m = p.count > 1 ? Int(p[1]).flatMap { (1...12).contains($0) ? String(format: "%02d", $0) : nil } : nil
        let d = m != nil && p.count > 2 ? Int(p[2]).flatMap { (1...31).contains($0) ? String(format: "%02d", $0) : nil } : nil
        return (first, m, d)
    }
    private static let monthWords = ["jan", "f[eé]v|feb", "mar", "avr|apr", "mai|may", "juin|jun", "juil|jul", "ao[uû]t|aug", "sep", "oct", "nov", "d[eé]c"]
    /// Keeps only the parts of a date that are written: the whole of it, or just its month or year.
    public static func writtenDate(_ date: String, in text: String) -> String {
        guard let d = Self.date(date) else { return "" }
        let t = text.lowercased(), y = d.y, yy = "(?:\(y)|\(y.suffix(2)))"
        func has(_ p: String) -> Bool { t.range(of: "(?<![0-9])(?:\(p))(?![0-9])", options: .regularExpression) != nil }
        if let m = d.m {
            let word = "(?:\(monthWords[Int(m)! - 1]))[a-zéû]*\\.?", mm = "0?\(Int(m)!)", s = "[ ./_-]{0,3}"
            if let day = d.d {
                let dd = "0?\(Int(day)!)(?:er|st|nd|rd|th)?"
                if has("\(y)\(s)\(mm)\(s)\(dd)") || has("\(dd)\(s)\(mm)\(s)\(yy)") || has("\(mm)[./-]\(dd)[./-]\(yy)") || has("\(dd) ?\(word),? ?\(yy)") || has("\(word) ?\(dd),? ?\(yy)") { return "\(y)-\(m)-\(day)" }
            }
            if has("\(word)[ _-]?\(y)") || has("\(mm)[./_-]\(y)") || has("\(y)[._-]\(m)") { return "\(y)-\(m)" }
        }
        return has(y) ? y : ""
    }
    /// Whether a day is written in a way that can only be read as that one: "17-05-11" has two readings.
    static func isClear(day date: String, in text: String, dayFirst: Bool) -> Bool {
        guard let d = Self.date(date), let m = d.m, let day = d.d else { return false }
        let t = text.lowercased(), y = d.y, mm = "0?\(Int(m)!)", dd = "0?\(Int(day)!)", word = "(?:\(monthWords[Int(m)! - 1]))[a-zéû]*\\.?", one = dayFirst || Int(day)! > 12 || day == m
        var ways = ["\(y)[ ./_-]?\(mm)[ ./_-]?\(dd)", "\(dd)(?:er|st|nd|rd|th)?[ _-]?\(word),?[ _-]?(?:\(y)|\(y.suffix(2)))", "\(word) ?\(dd)(?:st|nd|rd|th)?,? ?\(y)"]
        if one { ways += ["\(dd)[ ./_-]{1,3}\(mm)[ ./_-]{1,3}\(y)", "\(dd)[./]\(mm)[./]\(y.suffix(2))"] }
        if Int(day)! > 12 { ways.append("\(mm)[./-]\(dd)[./-]\(y)") }
        return ways.contains { t.range(of: "(?<![0-9])(?:\($0))(?![0-9])", options: .regularExpression) != nil }
    }
    public static func writtenCompany(_ value: String, in text: String) -> String {
        func words(_ s: String) -> [String] { key(s).split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let w = words(value), there = Set(words(text))
        return !w.isEmpty && w.contains { $0.contains(where: \.isLetter) } && w.allSatisfy(there.contains) ? value.trimmingCharacters(in: .whitespaces) : ""
    }
}
