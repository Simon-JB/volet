import Foundation

/// Finds the files, and the passages in them, that a question is about, by the words they share. It takes no
/// language model, which would need seconds for every few files: that is kept for reading what is found here.
public struct AskSearch: Sendable {
    public struct Hit: Sendable {
        public let index: Int, score: Double
        /// It has every word of the question that any file here has.
        public let hasAll: Bool
    }
    /// Each word of the question, in every form that counts as the same.
    let wanted: [[String]]
    public var isEmpty: Bool { wanted.isEmpty }

    static let skipped: Set = ["le", "la", "les", "un", "une", "des", "de", "du", "au", "aux", "et", "ou", "en", "dans", "sur", "pour", "par", "avec", "ce", "cet", "cette", "ces", "mon", "ma", "mes", "ton", "ta", "tes", "son", "sa", "ses", "notre", "nos", "votre", "vos", "leur", "leurs", "je", "tu", "il", "elle", "on", "nous", "vous", "ils", "me", "moi", "est", "sont", "ai", "as", "ont", "suis", "etait", "quel", "quelle", "quels", "quelles", "qui", "que", "quoi", "quand", "combien", "comment", "ou", "dont", "ne", "pas", "se", "fait", "dit", "disent", "y", "a", "d", "l", "s", "t", "m", "n", "c", "j", "qu", "parle", "parlent", "peux", "peut",
        "the", "an", "of", "to", "in", "on", "at", "for", "by", "with", "from", "and", "or", "is", "are", "was", "were", "be", "do", "does", "did", "have", "has", "had", "my", "your", "his", "her", "our", "their", "this", "that", "these", "those", "it", "i", "you", "he", "she", "we", "they", "what", "which", "who", "whose", "when", "where", "how", "much", "many", "why", "about", "there", "can", "could", "say", "says", "tell", "me", "file", "files", "fichier", "fichiers", "document", "documents", "dossier", "folder"]
    /// Words documents and questions often don't have in common, mostly because one is French and the other English.
    private static let same: [[String]] = [
        ["facture", "invoice", "bill"], ["devis", "quote", "quotation"], ["bail", "lease", "tenancy", "location"], ["loyer", "rent"], ["contrat", "contract", "agreement"],
        ["prix", "price", "cost", "coute", "cout", "montant", "amount", "valeur", "value", "tarif"], ["estime", "estimation", "estimate", "valuation", "evaluation"], ["appartement", "apartment", "flat", "logement", "bien"], ["maison", "house", "home"],
        ["proprietaire", "landlord", "owner", "bailleur"], ["locataire", "tenant"], ["vol", "flight"], ["billet", "ticket", "boarding"], ["reservation", "booking"], ["salaire", "salary", "paie", "payslip", "wage"],
        ["impot", "impots", "tax", "taxe", "taxes"], ["assurance", "insurance"], ["banque", "bank"], ["releve", "statement"], ["pret", "loan", "mortgage", "credit", "emprunt"], ["echeance", "deadline", "due"], ["termine", "fin", "end", "ends", "expire", "expires"],
        ["debut", "start", "starts", "commence"], ["naissance", "birth", "ne"], ["adresse", "address"], ["voiture", "car", "vehicule", "vehicle"], ["doit", "owe", "owes", "unpaid", "impaye"], ["paye", "paid", "pay"], ["recette", "recipe"], ["reunion", "meeting"], ["learning", "learnings", "lesson", "lessons", "takeaway", "takeaways", "enseignement", "enseignements", "apprentissage", "rex", "bilan"], ["entretien", "maintenance"], ["electricite", "electricity"], ["carte", "card"], ["identite", "identity", "id"], ["passeport", "passport"], ["permis", "licence", "license"],
        // Months, which files often write as numbers.
        ["janvier", "january", "01"], ["fevrier", "february", "02"], ["mars", "march", "03"], ["avril", "april", "04"], ["mai", "may", "05"], ["juin", "june", "06"], ["juillet", "july", "07"], ["aout", "august", "08"], ["septembre", "september", "09"], ["octobre", "october", "10"], ["novembre", "november", "11"], ["decembre", "december", "12"],
    ].map { $0.map(stem) }

    public init(_ question: String) {
        var seen = Set<String>()
        wanted = Self.cut(question).filter { !Self.skipped.contains($0) && ($0.count > 1 || $0.first!.isNumber) }.map(Self.stem).filter { seen.insert($0).inserted }.map { w in
            [w] + Self.same.filter { $0.contains(w) }.flatMap { $0 }.filter { $0 != w }
        }
    }
    static func cut(_ s: String) -> [String] { AskChecks.plain(s).split { !$0.isLetter && !$0.isNumber }.map(String.init) }
    /// Enough of a word for its other forms to match: "estimé" and "estimation".
    static func stem(_ w: String) -> String {
        guard w.count > 3, !w.contains(where: \.isNumber) else { return w }
        let s = w.hasSuffix("s") || w.hasSuffix("x") ? String(w.dropLast()) : w
        return String(s.prefix(max(5, min(7, s.count - 3))))
    }

    /// The files that fit best, best first. A word few of the files have says more than one they all have.
    public func rank(_ files: [(path: String, text: String)]) -> [Hit] {
        let paths = files.map { Set(Self.cut($0.path).map(Self.stem)) }
        let texts = files.map { f in Self.cut(f.text).reduce(into: [String: Int]()) { $0[Self.stem($1), default: 0] += 1 } }
        var scores = [Double](repeating: 0, count: files.count), missing = [Bool](repeating: false, count: files.count)
        for forms in wanted {
            // The word itself, or another for the same thing, which says a little less.
            let here = files.indices.map { i -> Double in
                var best = 0.0
                for (k, f) in forms.enumerated() {
                    let n = Double(texts[i][f] ?? 0), v = (paths[i].contains(f) ? 1.5 : 0) + n / (n + 1)
                    best = max(best, k == 0 ? v : v * 0.8)
                }
                return best
            }
            let having = here.filter { $0 > 0 }.count
            guard having > 0 else { continue }
            let weight = log(1 + Double(files.count) / Double(having))
            for i in files.indices { scores[i] += here[i] * weight; if here[i] == 0 { missing[i] = true } }
        }
        return files.indices.filter { scores[$0] > 0 }.map { Hit(index: $0, score: scores[$0], hasAll: !missing[$0]) }.sorted { ($0.score, -$0.index) > ($1.score, -$1.index) }
    }

    /// For a question about a whole document: its start, what has the question's words, then parts from all along it.
    public func spread(_ text: String, length: Int) -> String {
        let t = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard t.count > length else { return t }
        let all = Array(t), size = 300, slots = max(3, length / size)
        var taken = Set([0]), count = all.count / size
        if count * size < all.count { count += 1 }
        let scores = (0..<count).map { i -> Int in
            let there = Set(Self.cut(String(all[i * size..<min((i + 1) * size, all.count)])).map(Self.stem))
            return wanted.reduce(0) { $0 + ($1.contains(where: there.contains) ? 1 : 0) }
        }
        // With what follows it, as a title comes before what it announces.
        for i in scores.indices.filter({ scores[$0] > 0 }).sorted(by: { (scores[$0], -$0) > (scores[$1], -$1) }) where taken.count < slots * 2 / 3 { taken.insert(i); if i + 1 < count { taken.insert(i + 1) } }
        let left = slots - taken.count
        if left > 0 { for k in 0..<left { taken.insert(min(count - 1, (2 * k + 1) * count / (2 * left))) } }
        var out = "", last = -1
        for i in taken.sorted() { out += (i > last + 1 ? " … " : "") + String(all[i * size..<min((i + 1) * size, all.count)]); last = i }
        return out
    }

    /// The few words around those asked about, to show next to a file.
    public func line(_ text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace), size = 14
        var best = (score: 0.0, at: 0)
        for at in stride(from: 0, to: words.count, by: 3) {
            let there = Set(words[at..<min(at + size, words.count)].flatMap { Self.cut(String($0)) }.map(Self.stem))
            let some = wanted.reduce(0.0) { $0 + ($1.contains(where: there.contains) ? 1 : 0) }
            let score = some + (some > 0 && there.contains { $0.contains(where: \.isNumber) } ? 0.5 : 0)
            if score > best.score { best = (score, at) }
        }
        guard best.score > 0 else { return "" }
        // Not in the middle of a figure: "312 000 EUR".
        var end = min(best.at + size, words.count)
        while end < words.count, end < best.at + size + 4, words[end - 1].contains(where: \.isNumber) { end += 1 }
        return (best.at > 0 ? "… " : "") + words[best.at..<end].joined(separator: " ")
    }

    /// About how many tokens a text makes: figures and marks take one each.
    public static func weight(_ s: String) -> Int { let letters = s.reduce(0) { $0 + ($1.isLetter ? 1 : 0) }; return letters / 3 + (s.count - letters) * 2 / 3 }

    /// The start of a text, which says what it is, then the parts that have the most of the question's words.
    public func passages(_ text: String, length: Int = 720) -> String {
        let t = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard t.count > length else { return t }
        let all = Array(t), start = min(160, length / 3), size = 280
        let places = Array(stride(from: start, to: all.count, by: size / 2))
        let there = places.map { Set(Self.cut(String(all[$0..<min($0 + size, all.count)])).map(Self.stem)) }
        // A word that is all over the text says less about where to look than one that is there once.
        let having = wanted.map { forms in there.filter { forms.contains(where: $0.contains) }.count }
        let windows = places.indices.map { i -> (at: Int, score: Double) in
            var some = 0.0
            for (k, forms) in wanted.enumerated() where forms.contains(where: there[i].contains) { some += log(1 + Double(places.count) / Double(having[k])) }
            // Figures are what most questions are after.
            return (places[i], some + (some > 0 && there[i].contains { $0.contains(where: \.isNumber) } ? 0.5 : 0))
        }
        var taken: [Int] = []
        // Between equals the later one, which has what comes after the word: "Total: 84 EUR".
        for w in windows.sorted(by: { ($0.score, $0.at) > ($1.score, $1.at) }) where taken.count < max(1, (length - start) / size) && !taken.contains(where: { abs($0 - w.at) < size }) { taken.append(w.at) }
        var out = String(all[..<start]), end = start
        for at in taken.sorted() { out += (at > end ? " … " : "") + String(all[at..<min(at + size, all.count)]); end = at + size }
        return out
    }
}
