import AppKit
import FastFinderCore

/// Carries out one request: has the model make a plan, reads the files it needs, and keeps the answer or the
/// changes to review. It never touches a file itself.
@MainActor final class AskRunner {
    struct Found { let path: String; var note = "", size: Int64 = 0, modified: TimeInterval = 0, isFolder = false }
    let root: String, marked: [String]
    private(set) var steps: [AskStep] = [], answer = "", found: [Found] = [], plan: AskChanges?
    /// Things worth knowing about how it went.
    private(set) var notes: [String] = []
    private(set) var doing = "", done = 0, total = 0, failed = false
    var onUpdate: (() -> Void)?
    /// Files in the folder itself, or those marked: what plans are about.
    private var loose: [String] = [], others: [String] = []
    private(set) var folders: [String] = []
    private var facts: [String: AskFacts] = [:]
    private var showsSizes = false
    /// Files a step was about, whether or not it had enough to go on.
    private var fitting = Set<String>()
    private static let months = { let f = DateFormatter(); f.locale = Locale.current; return f.standaloneMonthSymbols ?? [] }()

    init(root: String, marked: [String]) { self.root = root; self.marked = marked; look() }
    private func look() {
        let items = ((try? DirectoryLoader.load(root)) ?? []).filter { !$0.isHidden }.sorted { TextKey.naturalCompare($0.key, $1.key) < 0 }
        folders = items.filter(\.isBrowsable).map(\.name)
        let unfinished: Set = ["crdownload", "download", "part", "partial"], chosen = Set(marked)
        let files = items.filter { !$0.isBrowsable }.map(\.name)
        loose = files.filter { !$0.hasPrefix("~$") && !unfinished.contains(($0 as NSString).pathExtension.lowercased()) && (marked.isEmpty || chosen.contains(Paths.join(root, $0))) }.map { Paths.join(root, $0) }
        let mine = Set(loose.map(Paths.name))
        // Hidden names count as taken too.
        others = files.filter { !mine.contains($0) }
    }
    var count: Int { loose.count }

    private func say(_ s: String, _ n: Int = 0) { doing = s; total = n; done = 0; onUpdate?() }
    private func off<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { c in DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: work()) } }
    }

    func run(_ request: String) async {
        do { try await work(request) } catch is CancellationError {} catch {
            if (error as? URLError)?.code != .cancelled { answer = error.localizedDescription; failed = true }
        }
        doing = ""
        onUpdate?()
    }
    private func work(_ request: String) async throws {
        if AskChecks.isQuestion(request), try await direct(request) { return }
        // Nothing to plan either.
        if let s = AskShortcuts.summary(request) { steps = [s]; try await summarize(s, request); return }
        try await understand(request)
        if answer.isEmpty { try await carryOut(request) }
    }
    /// Has the model make the plan.
    private func understand(_ request: String) async throws {
        let model = LocalModel.shared
        say(model.isLoaded ? "Understanding…" : model.isPrepared ? "Starting the model…" : "Preparing the model for this Mac, a minute or two the first time…")
        let types = Array(Set(loose.map { ($0 as NSString).pathExtension.lowercased() }.filter { !$0.isEmpty })).sorted()
        let text = try await model.ask(AskPrompt.system, AskPrompt.user(request, types: types, folders: folders), schema: AskPrompt.schema)
        guard let made = AskStep.parse(text) else { throw AskError("That request couldn’t be turned into a plan. Try saying it another way") }
        steps = AskChecks.apply(made, request: request)
        if steps.contains(where: { $0.action == .cannot }) || AskChecks.asksForDeletion(request) {
            let why = AskChecks.asksForDeletion(request) ? "Ask never deletes files." : "Ask can’t do \(steps.count == 1 ? "that" : "all of that")."
            notes.append(why)
            if steps.allSatisfy({ $0.action == .cannot }) { answer = why + " It can find files, answer questions about them, rename them, sort them into folders and make folders."; notes = []; return }
        }
    }
    private func carryOut(_ request: String) async throws {
        if steps.contains(where: \.action.changesFiles) { plan = AskChanges(loose, folders: folders, others: others) }
        for s in steps {
            try Task.checkCancellation()
            switch s.action {
            case .cannot: break
            case .biggest: showsSizes = true; sizes()
            case .find: try await find(s)
            case .answer: try await reply(s, request)
            case .summarize: try await summarize(s, request)
            default: try await change(s)
            }
            onUpdate?()
        }
        if let plan {
            let left = fitting.subtracting(plan.changes.map(\.source)).count
            if left > 0, !plan.changes.isEmpty { notes.append("\(Format.count(left, "file")) \(left == 1 ? "stays as it is" : "stay as they are")" + (steps.contains { $0.action == .sortExisting } ? ", no folder fits" : steps.contains { $0.needsCompany || $0.needsDate } ? ", no company or date found" : "")) }
        }
        if let plan, plan.changes.isEmpty, plan.newFolders.isEmpty, answer.isEmpty { answer = "Nothing to change: no file \(marked.isEmpty ? "in this folder" : "that is marked") fits, or they already are as asked." }
    }

    // MARK: Questions

    /// Looks for the answer in the likeliest passages, in one go. False when no file has the words asked about.
    private func direct(_ question: String) async throws -> Bool {
        say("Looking through the files…")
        let root = root, marked = marked, search = AskSearch(question)
        guard !search.isEmpty else { return false }
        let closest = await off { () -> [(file: Found, text: String, hasAll: Bool)] in
            var all = Self.walk(root, marked)
            // Of a great many, those that Spotlight or their names point to.
            if all.count > 400 { all = Self.likeliest(all, AskChanges.words(question).filter { $0.count > 2 }, root) }
            // Many pictures are photos, with nothing to read in them.
            let pictures = all.filter { AskKind.of($0.path) == .image }.count
            var texts = [String](repeating: "", count: all.count)
            texts.withUnsafeMutableBufferPointer { b in
                let out = SendableBox(b)
                DispatchQueue.concurrentPerform(iterations: all.count) { i in if pictures <= 40 || AskKind.of(all[i].path) != .image { out.value[i] = FileText.read(all[i].path, quick: true) } }
            }
            let files = all.indices.map { (path: String(all[$0].path.dropFirst(root.count)), text: texts[$0]) }
            let ranked = search.rank(files)
            if !ranked.isEmpty { return ranked.prefix(12).map { (all[$0.index], texts[$0.index], $0.hasAll) } }
            // Nothing has any of its words. A few different files are worth a look, as they may say it in others.
            let some = all.indices.filter { !texts[$0].isEmpty }.sorted { all[$0].modified > all[$1].modified }
            return AskShortcuts.alike(some.map { files[$0].path }).prefix(6).map { (all[some[$0.first]], texts[some[$0.first]], false) }
        }
        try Task.checkCancellation()
        guard !closest.isEmpty else { answer = "No file here has text about that."; steps = [AskStep(.answer)]; return true }
        steps = [AskStep(.answer)]
        // One whose text can't be read says nothing: its name alone would have the model make something up.
        let mute = closest.filter { $0.text.isEmpty }.map { r -> Found in var f = r.file; f.note = "its text can’t be read here"; return f }
        let readable = closest.filter { !$0.text.isEmpty }
        // Those with every word of the question come first and on their own: next to them, the model may answer
        // from notes on the budget of another project.
        let whole = readable.filter(\.hasAll).map { (file: $0.file, text: $0.text) }, partly = readable.filter { !$0.hasAll }.map { (file: $0.file, text: $0.text) }
        let ranked = whole + partly
        guard !ranked.isEmpty else { answer = "The closest files have no text that can be read here."; found = Array(mute.prefix(6)); return true }
        // These need no model, so they can be there at once.
        func shown(_ some: [(file: Found, text: String)]) -> [Found] { some.map { var f = $0.file; f.note = search.line($0.text); return f } }
        found = shown(Array(ranked.prefix(6)))
        // The six likeliest nearly always have it; six more are a second chance.
        for some in [whole, partly].flatMap({ all in stride(from: 0, to: all.count, by: 6).map { Array(all[$0..<min($0 + 6, all.count)]) } }) {
            say(LocalModel.shared.isLoaded ? "Reading the \(Format.count(some.count, "likeliest file"))…" : LocalModel.shared.isPrepared ? "Starting the model…" : "Preparing the model for this Mac, a minute or two the first time…")
            let isBroad = AskChecks.isBroad(question)
            let passages = await off { () -> [(name: String, text: String)] in
                var out: [(name: String, text: String)] = [], weight = 0
                for (n, f) in some.enumerated() {
                    // Further into the few that were chosen, and with more care if they are scans.
                    let text = FileText.read(f.file.path, deep: true)
                    let p = isBroad ? search.spread(text, length: n == 0 ? 4200 : 900) : search.passages(text, length: n == 0 ? 1400 : 600)
                    weight += AskSearch.weight(p)
                    // Kept short: reading takes time and memory.
                    if out.isEmpty || weight < (isBroad ? 1900 : 1300) { out.append((String(f.file.path.dropFirst(root.count).drop { $0 == "/" }), p)) }
                }
                return out
            }
            let parts: [String] = passages.map { "\($0.name)\n\($0.text)" }
            let source = ([question] + parts).joined(separator: "\n")
            if isBroad {
                let json = try await LocalModel.shared.ask(AskPrompt.points(question, passages), longest: 500, progress: live("answer", source))
                try Task.checkCancellation()
                doing = ""
                let o = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
                let named = o?["file"] as? String ?? ""
                guard let n = Int(named.dropFirst(4)), passages.indices.contains(n - 1) else { answer = ""; continue }
                answer = AskChecks.withoutInvented(AskPrompt.shown(json, "answer"), in: source, by: "\n")
                guard !answer.isEmpty else { continue }
                found = [some[n - 1].file] + shown(some).filter { $0.path != some[n - 1].file.path }
                found[0].note = FileText.isQuick(found[0].path) ? "the answer is from this scan, check the figures" : "the answer is from here"
                return true
            }
            let json = try await LocalModel.shared.ask(AskPrompt.direct(question, passages), longest: 300)
            let said = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: String] ?? [:]
            guard let n = said["file"].flatMap({ Int($0.dropFirst(4)) }), passages.indices.contains(n - 1), let text = said["answer"]?.trimmingCharacters(in: .whitespacesAndNewlines), !AskChecks.isNoAnswer(text) else { continue }
            let from = some[n - 1]
            // A figure that isn't in what was read is one the model made up.
            let isWritten = AskChecks.figuresAreWritten(text, in: source)
            #if FF_TRACE
            if !isWritten { print("rejected: \(text)") }
            #endif
            answer = isWritten ? text : "No answer that can be trusted. The files below may have it."
            found = [from.file] + shown(some).filter { $0.path != from.file.path }
            found[0].note = !isWritten ? "open it to check" : FileText.isQuick(from.file.path) ? "the answer is from this scan, check the figures" : "the answer is from here"
            return true
        }
        answer = "No answer found in the files that seem closest to the question."
        found = shown(Array(ranked.prefix(6)))
        return true
    }
    /// Shows an answer as it is written, by the word, and without a figure until it is whole.
    private func live(_ key: String, _ source: String) -> (String) -> Void {
        var last = 0
        return { [weak self] json in
            guard json.count >= last + 14 else { return }
            last = json.count
            let all = AskPrompt.shown(json, key)
            guard let end = all.lastIndex(of: " ") else { return }
            let some = AskChecks.withoutInvented(String(all[..<end]), in: source, by: "\n")
            Task { @MainActor in
                guard let self, self.doing != "", some.count > self.answer.count else { return }
                self.answer = some
                self.onUpdate?()
            }
        }
    }
    private struct SendableBox<T>: @unchecked Sendable { let value: T; init(_ v: T) { value = v } }

    // MARK: Changes

    private func change(_ s: AskStep) async throws {
        guard var p = plan else { return }
        var chosen = p.chosen(s)
        if s.action != .makeFolder {
            if !s.text.isEmpty { chosen = try await having(s.text, chosen) }
            if !s.about.isEmpty { chosen = try await match(s.about, chosen) }
            if s.action == .sortExisting { try await sort(chosen) }
            if s.needsCompany { try await companies(chosen) }
            if s.needsDate { try await dates(chosen, s.pattern.contains("{date}") ? .day : s.by.contains(.month) ? .month : .year) }
        }
        do { try p.apply(s, to: Set(chosen), facts: facts, months: Self.months) } catch let e as AskChanges.Problem {
            switch e {
            case .noFolder: throw AskError("Which folder? Name it in the request")
            case .outside(let f): throw AskError("“\(f)” is outside this folder. Plans stay inside the one that is open")
            case .isFile(let f): throw AskError("“\(f)” is a file here, so there can’t be a folder of that name")
            }
        }
        plan = p
        if s.action != .makeFolder { fitting.formUnion(chosen) }
    }

    // MARK: Reading

    /// Goes through files a few at a time.
    private func batches(_ files: [String], _ what: String, length: Int, _ ask: ([(name: String, text: String)]) -> AskPrompt.Reading, _ take: (String, String) -> Void) async throws {
        guard !files.isEmpty else { return }
        say(what, files.count)
        for i in stride(from: 0, to: files.count, by: 8) {
            try Task.checkCancellation()
            let some = Array(files[i..<min(i + 8, files.count)])
            defer { doing = what }
            // With the folders it is in, which often say what it is.
            let root = root
            let texts = await off { some.map { (name: String($0.dropFirst($0.hasPrefix(root) ? root.count : 0).drop { $0 == "/" }), text: FileText.start($0, length)) } }
            try Task.checkCancellation()
            guard let values = AskPrompt.values(try await LocalModel.shared.ask(ask(texts)), count: some.count) else { throw AskError("The model gave an answer that can’t be used") }
            for (f, v) in zip(some, values) { take(f, v.trimmingCharacters(in: .whitespacesAndNewlines)) }
            done = min(files.count, i + 8)
            onUpdate?()
        }
    }
    /// The words of many files at once, read the quick way.
    private func texts(_ files: [String]) async -> [String] {
        say("Looking through the files…")
        return await off { Self.texts(files) }
    }
    nonisolated private static func texts(_ files: [String]) -> [String] {
        var out = [String](repeating: "", count: files.count)
        out.withUnsafeMutableBufferPointer { b in
            let all = SendableBox(b)
            DispatchQueue.concurrentPerform(iterations: files.count) { all.value[$0] = FileText.read(files[$0], quick: true) }
        }
        return out
    }
    private func inside(_ f: String) -> String { String(f.dropFirst(f.hasPrefix(root) ? root.count : 0)) }

    /// Those with these words in them, which takes no model.
    private func having(_ words: String, _ files: [String]) async throws -> [String] {
        let read = await texts(files)
        try Task.checkCancellation()
        return await off { zip(files, read).filter { AskShortcuts.has(words, name: Paths.name($0), text: $1) }.map(\.0) }
    }
    private func match(_ about: String, _ files: [String]) async throws -> [String] {
        let read = await texts(files), paths = files.map(inside)
        try Task.checkCancellation()
        let sure = await off { AskShortcuts.fit(about, zip(paths, read).map { (path: $0, text: $1) }) }
        var out = Set(zip(files, sure).filter { $1 == true }.map(\.0))
        let unsure = zip(files, sure).filter { $1 == nil }.map(\.0)
        try await batches(unsure, "Looking for “\(about)”", length: 300, { AskPrompt.match(about, $0) }) { f, v in if v == "yes" { out.insert(f) } }
        return files.filter(out.contains)
    }
    private func sort(_ files: [String]) async throws {
        guard !folders.isEmpty else { throw AskError("There are no folders here to sort into. Try “group by company” or “by year”") }
        let some = Array(folders.prefix(80))
        var left: [String] = []
        for f in files { if let d = AskShortcuts.folder(some, for: Paths.name(f)) { facts[f, default: AskFacts()].folder = d } else { left.append(f) } }
        _ = await texts(left)
        try await batches(left, "Choosing folders", length: 300, { AskPrompt.sort(some, $0) }) { f, v in facts[f, default: AskFacts()].folder = some.contains(v) ? v : "" }
    }
    private func companies(_ files: [String]) async throws {
        _ = await texts(files)
        var left = files, known: [String] = []
        // One that was found in a file is looked for in the names of the others before they are read.
        while !left.isEmpty {
            var said: [String: String] = [:]
            let some = Array(left.prefix(8))
            left.removeFirst(some.count)
            try await batches(some, "Reading who they are from", length: 300, { AskPrompt.company($0) }) { said[$0] = $1 }
            let all = said
            let kept = await off { all.reduce(into: [String: String]()) { $0[$1.key] = AskChanges.writtenCompany($1.value, in: Paths.name($1.key) + " " + FileText.read($1.key, quick: true)) } }
            for (f, v) in kept { facts[f, default: AskFacts()].company = v; if v.count > 2, !known.contains(v) { known.append(v) } }
            left.removeAll { f in
                let named = known.filter { AskChecks.isNamed($0, Paths.name(f)) }
                guard named.count == 1 else { return false }
                facts[f, default: AskFacts()].company = named[0]
                return true
            }
        }
    }
    private func dates(_ files: [String], _ part: AskShortcuts.Part) async throws {
        let pictures = files.filter { [.image, .video].contains(AskKind.of($0)) }, rest = files.filter { !pictures.contains($0) }
        let taken = await off { pictures.map(FileText.taken) }
        for (f, d) in zip(pictures, taken) { facts[f, default: AskFacts()].date = d }
        let read = await texts(rest)
        let sure = await off { zip(rest, read).map { AskShortcuts.date(name: Paths.name($0), text: $1, part) } }
        for (f, d) in zip(rest, sure) { if let d { facts[f, default: AskFacts()].date = d; facts[f]!.isFileDate = false } }
        var said: [String: String] = [:]
        try await batches(zip(rest, sure).filter { $1 == nil }.map(\.0), "Reading dates", length: 450, { AskPrompt.date($0) }) { said[$0] = $1 }
        let all = said
        let kept = await off { all.map { f, v -> (String, String, Bool) in
            let d = AskChanges.writtenDate(v, in: Paths.name(f) + " " + FileText.read(f, quick: true))
            return d.isEmpty ? (f, FileText.taken(f), true) : (f, d, false)
        } }
        for (f, d, isFile) in kept { facts[f, default: AskFacts()].date = d; facts[f]!.isFileDate = isFile }
    }

    // MARK: Answers

    /// Files in this folder and those inside it, or only those marked.
    private func everywhere(_ s: AskStep) async throws -> [Found] {
        say("Looking through the files…")
        let root = root, marked = marked, wild = s.files
        var all = await off { Self.walk(root, marked).filter { AskChanges.matches(Paths.name($0.path), wild) } }
        try Task.checkCancellation()
        if !s.text.isEmpty {
            if all.count > 1000 { let some = all, words = AskChanges.words(s.text); all = await off { Self.likeliest(some, words, root) }; notes.append("Looked closely at the \(all.count) likeliest of \(some.count.formatted()) files") }
            let hits = Set(try await having(s.text, all.map(\.path)))
            all = all.filter { hits.contains($0.path) }
        }
        guard !s.about.isEmpty else { return all }
        var some = all
        if all.count > 60 {
            // Too many to have the model look at each: the likeliest by name and by what Spotlight knows of their text.
            var words = AskChanges.words(s.about)
            if let more = try? JSONSerialization.jsonObject(with: Data(try await LocalModel.shared.ask(AskPrompt.words(s.about), longest: 200).utf8)) as? [String: [String]] { words += (more["words"] ?? []).flatMap(AskChanges.words) }
            try Task.checkCancellation()
            var seen = Set<String>()
            let list = words.filter { $0.count > 2 && seen.insert($0).inserted }.prefix(10)
            let from = all
            some = await off { Self.likeliest(from, list.map { $0 }, root) }
            notes.append("Looked closely at the \(some.count) likeliest of \(all.count.formatted()) files")
        }
        let hits = Set(try await match(s.about, some.map(\.path)))
        return some.filter { hits.contains($0.path) }
    }
    nonisolated private static func walk(_ root: String, _ marked: [String]) -> [Found] {
        var out: [Found] = []
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey]
        func add(_ u: URL, _ v: URLResourceValues) { out.append(Found(path: u.path, size: Int64(v.fileSize ?? 0), modified: v.contentModificationDate?.timeIntervalSince1970 ?? 0)) }
        for start in marked.isEmpty ? [root] : marked {
            let u = URL(fileURLWithPath: start)
            guard let v = try? u.resourceValues(forKeys: keys) else { continue }
            guard v.isDirectory == true, v.isPackage != true else { add(u, v); continue }
            guard let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let f as URL in e {
                if out.count >= 100_000 { return out }
                guard let v = try? f.resourceValues(forKeys: keys) else { continue }
                if v.isDirectory == true, v.isPackage != true { if FolderIndex.skipped.contains(f.lastPathComponent) || f.path == NSHomeDirectory() + "/Library" { e.skipDescendants() } } else { add(f, v) }
            }
        }
        return out
    }
    nonisolated private static func likeliest(_ all: [Found], _ words: [String], _ root: String) -> [Found] {
        var score: [String: Double] = [:]
        for (i, w) in words.enumerated() {
            // The subject's own words come first, then those the model thought of.
            let weight = 1 / Double(i + 2)
            for f in all where AskChanges.fold(f.path.dropFirst(root.count)).contains(w) { score[f.path, default: 0] += 2 * weight }
            for p in Spotlight.find(Spotlight.textQuery(w), under: root, limit: 400) { score[p, default: 0] += weight }
        }
        return Array(all.filter { score[$0.path] != nil }.sorted { (score[$0.path]!, $0.modified) > (score[$1.path]!, $1.modified) }.prefix(60))
    }

    private func find(_ s: AskStep) async throws {
        var hits = try await everywhere(s)
        switch s.order {
        case .none, .newest: hits.sort { $0.modified > $1.modified }
        case .oldest: hits.sort { $0.modified < $1.modified }
        case .largest: hits.sort { $0.size > $1.size }
        case .smallest: hits.sort { $0.size < $1.size }
        }
        found = hits
        guard let first = hits.first else { answer = "No file found" + (s.about.isEmpty ? "" : " about “\(s.about)”") + "."; return }
        let size = Format.size(hits.reduce(0) { $0 + $1.size })
        answer = "\(Format.count(hits.count, "file")), \(size)" + (s.about.isEmpty ? "" : ", about “\(s.about)”") + "."
        if s.order != .none { answer = "\(s.order.rawValue.capitalized): \(Paths.name(first.path)), \([.largest, .smallest].contains(s.order) ? Format.size(first.size) : Format.date(first.modified)).  " + answer }
        else if s.about.isEmpty, s.files == "*" {
            let kinds = Dictionary(grouping: hits) { AskKind.of($0.path) }.sorted { $0.value.count > $1.value.count }.prefix(4)
            answer += "  " + kinds.map { "\($0.key.plural): \($0.value.count.formatted())" }.joined(separator: ", ")
        }
    }

    private func reply(_ s: AskStep, _ question: String) async throws {
        let hits = try await everywhere(s), limit = s.calc == .total ? 40 : 12
        guard !hits.isEmpty else { answer = "No file found" + (s.about.isEmpty ? "" : " about “\(s.about)”") + "."; return }
        if hits.count > limit { notes.append("Read \(limit) of the \(hits.count) files that fit") }
        say("Reading", min(limit, hits.count))
        var sums: [String: Decimal] = [:], counted = 0, unsure = 0, replies: [String] = []
        for h in hits.prefix(limit) {
            try Task.checkCancellation()
            let path = h.path, text = await off { FileText.read(path) }
            var f = h
            if text.isEmpty { f.note = "no text to read" } else {
                let r = AskPrompt.answer(question, name: Paths.name(path), text: String(text.prefix(5000)), total: s.calc == .total)
                let json = try await LocalModel.shared.ask(r, longest: 300)
                let said = (((try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: String])?["answer"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if said.isEmpty { f.note = "nothing about it" }
                // A figure that isn't in the file is one the model made up.
                else if !AskChecks.figuresAreWritten(said, in: Paths.name(path) + "\n" + text) { f.note = "unsure, open it to check"; unsure += 1 }
                else if s.calc == .total {
                    if let a = AskChecks.amount(said) { sums[a.currency, default: 0] += a.value; counted += 1; f.note = said } else { f.note = "no amount found" }
                } else { f.note = said; replies.append(said) }
            }
            found.append(f)
            done += 1
            onUpdate?()
        }
        // Those that answer come first.
        if s.calc == .total {
            answer = counted == 0 ? "No amount found in \(Format.count(found.count, "file"))." : "Total: " + sums.sorted { $0.key < $1.key }.map { NSDecimalNumber(decimal: $1).doubleValue.formatted(.number.precision(.fractionLength(2))) + ($0.isEmpty ? "" : " " + $0) }.joined(separator: " and ") + ", from \(Format.count(counted, "file"))."
            if counted < found.count, counted > 0 { notes.append("\(Format.count(found.count - counted, "file")) not counted") }
        } else {
            found = found.filter { replies.contains($0.note) } + found.filter { !replies.contains($0.note) }
            var one = replies.first ?? ""
            if replies.count > 1 {
                say("Putting it together…")
                let from = found.prefix(replies.count).map { (name: Paths.name($0.path), text: $0.note) }
                let said = (try? JSONSerialization.jsonObject(with: Data(try await LocalModel.shared.ask(AskPrompt.combine(question, from)).utf8))) as? [String: String]
                one = AskChecks.withoutInvented(said?["answer"] ?? "", in: question + "\n" + from.map { $0.name + " " + $0.text }.joined(separator: "\n"), by: ". ")
            }
            answer = replies.isEmpty ? (unsure > 0 ? "No answer that can be trusted. The files below may have it." : "The files about it don’t say.") : one.isEmpty ? "What each file says:" : one
        }
    }

    /// An overview from how each file starts, in one go. It shows as it is written.
    private func summarize(_ s: AskStep, _ request: String) async throws {
        say("Looking through the files…")
        let root = root, marked = marked, wild = s.files, about = s.about, limit = 200
        let (all, files, read) = await off { () -> (Int, [Found], [String]) in
            var some = Self.walk(root, marked).filter { AskChanges.matches(Paths.name($0.path), wild) }
            let all = some.count
            if about.isEmpty, all > limit { some = Array(some.sorted { $0.modified > $1.modified }.prefix(limit)) }
            else if all > 1000 { some = Self.likeliest(some, AskChanges.words(about), root) }
            some.sort { TextKey.naturalCompare(TextKey.fold($0.path), TextKey.fold($1.path)) < 0 }
            var read = Self.texts(some.map(\.path))
            if !about.isEmpty {
                let sure = zip(some, read).map { AskShortcuts.fits(about, path: String($0.path.dropFirst(root.count)), text: $1) }
                var kept = some.indices.filter { sure[$0] == true }
                // None says so outright: those that have its words.
                if kept.isEmpty { let r = AskSearch(about).rank(zip(some, read).map { (String($0.path.dropFirst(root.count)), $1) }); kept = r.filter { $0.score > (r.first?.score ?? 0) / 2 }.prefix(12).map(\.index).sorted() }
                read = kept.map { read[$0] }; some = kept.map { some[$0] }
            }
            return (all, some, read)
        }
        try Task.checkCancellation()
        guard !files.isEmpty else { answer = "No file found" + (about.isEmpty ? "" : " about “\(about)”") + "."; return }
        if about.isEmpty, all > limit { notes.append("From the \(limit) most recent of \(all.formatted()) files") }
        func short(_ t: String, _ n: Int) -> String { String(t.prefix(n * 2).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(n)) }
        found = zip(files, read).map { var f = $0; f.note = short($1, 110); return f }
        let names = files.map { String(inside($0.path).drop { $0 == "/" }) }
        // A few files alike are each worth reading.
        var groups = files.count <= 6 ? files.indices.map { AskShortcuts.Group(first: $0, count: 1) } : AskShortcuts.alike(names)
        if groups.count > 50 { groups = Array(groups.sorted { ($0.count, files[$0.first].modified) > ($1.count, files[$1.first].modified) }.prefix(50)); notes.append("Written from \(groups.count) of them, the names of the others are too different to group") }
        let each = max(60, min(900, 3600 / groups.count))
        let from = groups.map { (name: names[$0.first], alike: $0.count, text: short(read[$0.first], each)) }
        let source = Paths.name(root) + "\n" + names.joined(separator: "\n") + "\n" + from.map(\.text).joined(separator: "\n")
        say(LocalModel.shared.isLoaded ? "Writing the summary…" : LocalModel.shared.isPrepared ? "Starting the model…" : "Preparing the model for this Mac, a minute or two the first time…")
        let json = try await LocalModel.shared.ask(AskPrompt.overview(request, folder: Paths.name(root), from), longest: 500, progress: live("overview", source))
        try Task.checkCancellation()
        // Nothing late may replace it.
        doing = ""
        answer = AskChecks.withoutInvented(AskPrompt.shown(json, "overview"), in: source, by: "\n")
        if answer.isEmpty { answer = "\(Format.count(files.count, "file")). How each one starts:" }
    }

    /// Again whenever more sizes are known.
    func sizes() {
        guard showsSizes else { return }
        var items = ((try? DirectoryLoader.load(root)) ?? []).filter { !$0.isSymlink }
        FolderSizes.apply(to: &items, in: root)
        let unknown = items.filter { $0.isDirectory && !$0.isMeasured }.map(\.name)
        let missing = unknown.filter { FolderSizes.shared.without[root]?.contains($0) != true }
        if !missing.isEmpty, !FolderSizes.shared.filling.contains(root) { FolderSizes.shared.fill(root, missing) }
        found = items.filter { !$0.isDirectory || $0.isMeasured }.sorted { $0.size > $1.size }.prefix(40).map { Found(path: Paths.join(root, $0.name), size: $0.size, modified: $0.modified, isFolder: $0.isBrowsable) }
        answer = found.first.map { "\(Paths.name($0.path)) takes the most room here: \(Format.size($0.size))." } ?? "Nothing here yet."
        if !missing.isEmpty { answer = "Working out the sizes of \(Format.count(missing.count, "folder"))…" + (found.isEmpty ? "" : "  So far, " + answer) }
        onUpdate?()
    }
}
