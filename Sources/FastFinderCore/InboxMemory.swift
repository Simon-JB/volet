import Foundation

/// What Inbox remembers: which files were dealt with, and where files of each sort were put. It never leaves the Mac.
public struct InboxMemory: Codable, Equatable, Sendable {
    /// Nil until Inbox is turned on. Files that came before are the older ones.
    public var since: Date?
    /// Files dealt with, by the number the disk gives them, which a new name doesn't change.
    public var handled: Set<String> = []
    /// For each sort of file, how many went to which folder.
    public var places: [String: [String: Int]] = [:]
    /// The person's own mail domains, and senders already met.
    public var own: Set<String> = [], known: Set<String> = []
    /// The folders to watch, once someone changed the usual ones.
    public var folders: [String]?
    /// Where the files dealt with are, and when they were made: many apps save a document as a new file with a new number.
    public var marks: Set<String>?
    public init() {}

    public static func mark(_ path: String, made: Date) -> String { "\(Int(made.timeIntervalSince1970))|\(path)" }
    /// Goes by what is there now. Returns whether anything changed. `isWhole` is false when a folder couldn't be read.
    @discardableResult public mutating func settle(_ there: [(id: String, path: String, made: Date)], keeping gone: Set<String>, isWhole: Bool) -> Bool {
        let before = self
        for f in there where !handled.contains(f.id) && marks?.contains(Self.mark(f.path, made: f.made)) == true { handled.insert(f.id) }
        let now = Set(there.filter { handled.contains($0.id) }.map { Self.mark($0.path, made: $0.made) })
        if isWhole { handled.formIntersection(Set(there.map(\.id)).union(gone)); marks = now } else { marks = now.union(marks ?? []) }
        return self != before
    }

    public struct Place: Equatable, Sendable {
        public let folder: String, count: Int, why: String
        /// It is a date folder that has yet to be made.
        public var isMissing = false
        /// The word of the title it goes by, if that is what it goes by.
        public var word: String?
        public var isSure: Bool { count > 2 }
    }

    /// The ways to describe a file, from the closest to the broadest. `titles` are its names, old and new: their words
    /// come last, since any one of them says little.
    public static func keys(who: String, type: String, name: String, titles: [String] = []) -> [String] {
        let w = AskChanges.fold(who), t = AskChanges.fold(type), ext = (name as NSString).pathExtension.lowercased()
        return (w.isEmpty || t.isEmpty ? [] : ["\(w)|\(t)"]) + (w.isEmpty ? [] : ["\(w)|"]) + (t.isEmpty ? [] : ["|\(t)"]) + (ext.isEmpty || common.contains(ext) ? [] : ["." + ext]) + words(titles).map { "w:" + $0.key }
    }
    /// The telling words of some names, without the figures and what cameras, scanners and browsers write.
    static func words(_ names: [String]) -> [(key: String, word: String)] {
        var seen = Set<String>()
        return names.flatMap { n -> [(key: String, word: String)] in
            let s = (n as NSString).deletingPathExtension
            return s.split { !$0.isLetter && !$0.isNumber }.compactMap { w in
                let k = AskChecks.plain(String(w))
                guard k.count > 2, !k.contains(where: \.isNumber), !AskSearch.skipped.contains(k), !idle.contains(k) else { return nil }
                let key = AskSearch.stem(k)
                return seen.insert(key).inserted ? (key, String(w)) : nil
            }
        }
    }
    private static let idle: Set = ["capture", "ecran", "screenshot", "screen", "shot", "cleanshot", "img", "image", "photo", "scan", "document", "doc", "download", "telechargement", "file", "fichier", "copie", "copy", "final", "page", "sans", "titre", "untitled", "new", "nouveau", "pdf",
        "janvier", "fevrier", "mars", "avril", "mai", "juin", "juillet", "aout", "septembre", "octobre", "novembre", "decembre", "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    /// Types that say nothing of where a file belongs.
    private static let common: Set = ["pdf", "png", "jpg", "jpeg", "webp", "heic", "gif", "csv", "xlsx", "xls", "docx", "doc", "pptx", "txt", "html", "htm", "zip", "json", "mp4", "mov"]

    public mutating func learn(_ keys: [String], _ folder: String) {
        for k in keys { places[k, default: [:]][folder, default: 0] += 1 }
        // Words seen once are many, and say nothing yet.
        if places.count > 6000 { places = places.filter { !$0.key.hasPrefix("w:") || $0.value.values.reduce(0, +) > 1 } }
    }
    /// A move that was undone teaches nothing.
    public mutating func unlearn(_ keys: [String], _ folder: String) {
        for k in keys {
            guard let n = places[k]?[folder] else { continue }
            places[k]![folder] = n > 1 ? n - 1 : nil
            if places[k]!.isEmpty { places[k] = nil }
        }
    }
    /// Where files like this one went, if most went to the same place. The broader the likeness, the more of them it takes.
    public func place(who: String, type: String, name: String, titles: [String] = [], written: String = "", arrived: String = "", exists: (String) -> Bool) -> Place? {
        typealias Habit = (folder: String, isMissing: Bool, count: Int)
        func habit(_ k: String, _ least: Int) -> Habit? {
            guard let all = places[k] else { return nil }
            // Patterns that lead this file to the same folder count together.
            var sums: [String: Habit] = [:]
            for (f, n) in all { if let r = DatedFolders.folder(f, written: written, arrived: arrived, exists: exists) { sums[r.path] = (r.path, r.isMissing, (sums[r.path]?.count ?? 0) + n) } }
            guard let best = sums.values.max(by: { ($0.count, $1.folder) < ($1.count, $0.folder) }), best.count >= least, best.count * 5 >= all.values.reduce(0, +) * 3 else { return nil }
            return best
        }
        for k in Self.keys(who: who, type: type, name: name) {
            guard let best = habit(k, k.hasPrefix(".") ? 3 : k.hasPrefix("|") ? 2 : 1) else { continue }
            let what = k.hasPrefix(".") ? "\(k.dropFirst().uppercased()) file" : k.hasPrefix("|") ? "“\(type)”" : k.hasSuffix("|") ? "file from \(who)" : "“\(type)” from \(who)"
            return Place(folder: best.folder, count: best.count, why: best.count == 1 ? "your last \(what) went there" : "\(best.count) \(what.contains("file") ? what.replacingOccurrences(of: "file", with: "files") : what) went there", isMissing: best.isMissing)
        }
        // The folder most words lead to, then the word seen most.
        let found = Self.words(titles).compactMap { w in habit("w:" + w.key, 2).map { (word: w.word, habit: $0) } }
        let votes = Dictionary(found.map { ($0.habit.folder, 1) }, uniquingKeysWith: +)
        guard let best = found.max(by: { (votes[$0.habit.folder]!, $0.habit.count, $1.habit.folder) < (votes[$1.habit.folder]!, $1.habit.count, $0.habit.folder) }) else { return nil }
        return Place(folder: best.habit.folder, count: best.habit.count, why: "\(best.habit.count) with “\(best.word)” went there", isMissing: best.habit.isMissing, word: best.word)
    }
    public mutating func folderMoved(_ from: String, _ to: String) {
        folders = folders?.map { $0 == from || $0.hasPrefix(from + "/") ? to + $0.dropFirst(from.count) : $0 }
        func moved(_ p: String) -> String? {
            let mark = p.hasPrefix("a:") ? "a:" : "", f = p.dropFirst(mark.count)
            return f == from || f.hasPrefix(from + "/") ? mark + to + f.dropFirst(from.count) : nil
        }
        guard places.values.contains(where: { $0.keys.contains { moved($0) != nil } }) else { return }
        places = places.mapValues { all in Dictionary(all.map { (moved($0.key) ?? $0.key, $0.value) }, uniquingKeysWith: +) }
    }
    /// For folders learned before patterns were: this year's folder becomes that of the file's year.
    public mutating func generalize(_ today: String) {
        places = places.mapValues { all in Dictionary(all.map { ($0.key.contains("{") ? $0.key : DatedFolders.learned($0.key, written: today, arrived: today), $0.value) }, uniquingKeysWith: +) }
    }
    /// Files that haven't finished arriving, and what other apps leave for a moment.
    public static func isPassing(_ name: String) -> Bool {
        name.hasPrefix(".") || name.hasPrefix("~$") || ["crdownload", "part", "partial", "download", "tmp", "opdownload", "aria2"].contains((name as NSString).pathExtension.lowercased())
    }
    /// A name typed by hand: nil when it can't be one. Keeps the extension when it was left out.
    public static func typed(_ s: String, for old: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines), ext = (old as NSString).pathExtension
        guard !t.isEmpty, !t.hasPrefix("."), !t.contains("/"), !t.contains("\0"), t.utf8.count < 250 else { return nil }
        return ext.isEmpty || (t as NSString).pathExtension.lowercased() == ext.lowercased() ? t : t + "." + ext
    }
}

extension FileOperations {
    /// Gives files a name and a folder in one go. Only the folders in `making` are made if they are missing. Nothing is ever replaced: a taken name gets a number.
    public static func putAway(_ moves: [(source: String, folder: String, name: String)], making: Set<String> = [], progress: OperationProgress = OperationProgress()) -> OperationResult {
        var result = OperationResult()
        for m in moves {
            if !progress.checkpoint() { result.cancelled = true; break }
            progress.setCurrent(name: Paths.name(m.source))
            let wanted = Paths.join(m.folder, m.name)
            if wanted == m.source { result.produced.append(m.source); continue }
            do {
                try validate(m.name)
                guard Paths.exists(m.source) else { throw FileError(ENOENT, m.source) }
                if making.contains(m.folder), !Paths.exists(m.folder) {
                    var missing = [m.folder]
                    while let p = missing.last.map(Paths.parent), p.count > 1, !Paths.exists(p) { missing.append(p) }
                    for d in missing.reversed() {
                        guard mkdir(d, 0o755) == 0 else { throw FileError(errno, d) }
                        result.undo.append(.created(d))
                    }
                }
                guard Paths.isDirectory(m.folder) else { throw FileError(ENOENT, m.folder) }
                var to = wanted
                // Another case of the same name isn't taken by anything but the file itself.
                if Paths.exists(to), Paths.real(to).lowercased() != Paths.real(m.source).lowercased() { to = uniquePath(to) }
                try relocate(m.source, to, progress)
                result.undo.append(.moved(from: m.source, to: to))
                result.produced.append(to)
            } catch { result.errors.append(error.localizedDescription); result.failed.append(m.source) }
        }
        return result
    }
}
