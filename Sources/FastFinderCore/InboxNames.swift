import Foundation

/// A clear name for a file that has just arrived, "EDF – Facture – 2026-03-12", from where it came from and what is
/// written in it. By rules alone: when they find nothing that is sure enough, the file keeps its name.
public struct Arrival: Sendable {
    public var name: String, arrived: String, sources: [String], text: String, title: String, isScreenshot: Bool
    /// `arrived` is YYYY-MM-DD. `sources` are the addresses macOS noted down, the file's own first.
    public init(name: String, arrived: String, sources: [String] = [], text: String = "", title: String = "", isScreenshot: Bool = false) {
        self.name = name; self.arrived = arrived; self.sources = sources; self.text = text; self.title = title; self.isScreenshot = isScreenshot
    }
}

public struct InboxName: Equatable, Sendable {
    public enum Trust: String, Sendable { case sure, likely, clear, unknown }
    public var name: String, trust: Trust, why: String
    /// Who it is from, when a model found that out.
    public var who = ""
    public init(name: String, trust: Trust, why: String) { self.name = name; self.trust = trust; self.why = why }
}

public enum InboxNames {
    /// `own` are the domains of the person's own mail: their company is who a document is for, not who it is from.
    /// `known` are senders met before, as they write their names.
    public static func suggest(_ a: Arrival, own: Set<String> = [], known: Set<String> = []) -> InboxName {
        let ext = (a.name as NSString).pathExtension, stem = (a.name as NSString).deletingPathExtension
        func named(_ parts: [String], _ trust: InboxName.Trust, _ why: String) -> InboxName {
            let base = joined(parts, keeping: stem, a)
            let full = ext.isEmpty ? base : base + "." + ext
            return full == a.name ? InboxName(name: a.name, trust: .clear, why: "already clear") : InboxName(name: full, trust: trust, why: why)
        }
        if a.isScreenshot {
            let t = title(a.title)
            return t.isEmpty ? InboxName(name: a.name, trust: .unknown, why: "no words to go by") : named([t, a.arrived], .likely, "largest words in the picture")
        }
        if isClear(stem) { return InboxName(name: a.name, trust: .clear, why: "already clear") }
        let kind = AskKind.of(a.name), isDocument = [.pdf, .document, .image].contains(kind) && !["ppt", "pptx", "key", "odp", "html", "htm", "md"].contains(ext.lowercased())
        if isDocument, let type = type(name: stem, text: a.text) {
            let from = sender(a, own: own, known: known), date = date(a, type)
            let whys = [from.map(\.why), "“\(type.said)” \(type.isInName ? "in its name" : "in the document")", date.isEmpty ? "no sure date" : nil].compactMap { $0 }.joined(separator: ", ")
            // A type alone says little more than what is there.
            if from == nil, date.isEmpty { return InboxName(name: a.name, trust: .unknown, why: "says “\(type.said)”, but not from whom or when") }
            return named([from?.name ?? "", type.label, date], from?.isSure == true && !date.isEmpty ? .sure : .likely, whys)
        }
        let t = title(a.title)
        if !t.isEmpty { return named([t], .likely, "title of the document") }
        if let host = a.sources.reversed().lazy.compactMap({ brand($0) }).first {
            let who = spelled(host, in: a.text).name
            switch kind {
            case .image: return named([who, "Image", a.arrived], .likely, "from \(host), nothing written in it")
            case .spreadsheet: return named([who, "Export", period(stem) ?? a.arrived], .likely, "from \(host)")
            default: break
            }
        }
        return InboxName(name: a.name, trust: .unknown, why: "nothing sure to go by")
    }

    /// The parts of a name, with whatever the old one said that they don't: "Churn" stays.
    private static func joined(_ parts: [String], keeping stem: String, _ a: Arrival) -> String {
        var parts = parts.filter { !$0.isEmpty }
        let there = Set(AskSearch.cut(parts.joined(separator: " ")).map(AskSearch.stem)), all = flat(parts.joined()).filter { $0.isLetter || $0.isNumber }
        var seen = Set<String>()
        let kept = telling(stem).filter { w in
            let p = flat(w)
            // That it is a screenshot shows.
            if a.isScreenshot, ["capture", "ecran", "d'ecran", "screenshot", "screen", "shot", "cleanshot"].contains(p) { return false }
            return !there.contains(AskSearch.stem(p)) && !all.contains(p) && seen.insert(p).inserted
        }.prefix(8).joined(separator: " ")
        // The date stays last.
        if !kept.isEmpty { parts.insert(kept, at: parts.last?.range(of: "^[0-9]{4}-[0-9]{2}", options: .regularExpression) != nil ? parts.count - 1 : parts.count) }
        return AskChanges.clean(parts.joined(separator: " – "), limit: 140)
    }
    /// "20240201-20261101", what an export covers.
    static func period(_ stem: String) -> String? {
        guard let r = try? NSRegularExpression(pattern: "(?<![0-9])(20[0-9]{2})[-_.]?(0[1-9]|1[0-2])[-_.]?(0[1-9]|[12][0-9]|3[01])(?![0-9])") else { return nil }
        let s = stem as NSString, all = r.matches(in: stem, range: NSRange(location: 0, length: s.length)).map { m in (1...3).map { s.substring(with: m.range(at: $0)) }.joined(separator: "-") }
        return all.isEmpty ? nil : all.count == 1 ? all[0] : all.count == 2 && all[0] < all[1] ? all[0] + " to " + all[1] : nil
    }

    /// Who a file is from and what it is, as far as rules can tell. What it is only counts for documents.
    public static func facts(_ a: Arrival, own: Set<String> = [], known: Set<String> = []) -> (who: String, type: String) {
        let stem = (a.name as NSString).deletingPathExtension, isPaper = [.pdf, .document, .image].contains(AskKind.of(a.name)) && !a.isScreenshot
        let site = a.sources.reversed().lazy.compactMap { brand($0) }.first { !own.contains($0) }
        return ((isPaper ? sender(a, own: own, known: known)?.name : nil) ?? site.map { spelled($0, in: a.text).name } ?? "", isPaper ? type(name: stem, text: a.text)?.label ?? "" : "")
    }

    // MARK: With a language model

    /// A name from what a small model made of the file. It only fills in what the rules don't know, and nothing it
    /// says counts unless it can be found in the file, its name or its address. `seen` is for a picture it looked at:
    /// what kind of thing it is, and the day of the file. What it shows may then be said without being written.
    public static func suggest(_ a: Arrival, sender said: String, title words: String, date when: String, own: Set<String> = [], known: Set<String> = [], person: Set<String> = [], seen: (kind: String, day: String)? = nil) -> InboxName? {
        let ext = (a.name as NSString).pathExtension, stem = (a.name as NSString).deletingPathExtension
        let source = a.name + "\n" + a.title + "\n" + a.sources.joined(separator: "\n") + "\n" + a.text, there = Set(AskSearch.cut(source).map(AskSearch.stem)), run = flat(source).filter { $0.isLetter || $0.isNumber }
        func isThere(_ s: String, _ share: Double) -> Bool { let w = AskSearch.cut(s).filter { $0.count > 2 && !AskSearch.skipped.contains($0) }; return !w.isEmpty && Double(w.filter { there.contains(AskSearch.stem($0)) }.count) >= share * Double(w.count) }
        let type = type(name: stem, text: a.text), sure = sender(a, own: own, known: known)
        var who = sure?.name ?? ""
        // "Orange Facture" is Orange.
        var s = said.split(whereSeparator: \.isWhitespace).filter { first(flat(String($0))) == nil }.joined(separator: " ")
        // An address is not a name: "app.revenuecat.com" is Revenuecat.
        if s.contains("."), !s.contains(" "), let b = brand(s) { s = spelled(b, in: a.text).name }
        // Whose files they are says nothing about any of them.
        let named = AskSearch.cut(s).filter { !["m", "mr", "mme", "mrs", "ms", "monsieur", "madame"].contains($0) }, mine = named.filter(person.contains).count
        if mine > 1 || (mine > 0 && mine == named.count) { s = "" }
        // A name has a capital: "ligne 5" is only some words.
        if s.first?.isLowercase == true { s = "" }
        // Several at once are only mentioned.
        if s.contains(",") { s = "" }
        let sKey = flat(s).filter { $0.isLetter || $0.isNumber }
        // A page has its maker at the top. Further down are those it talks about.
        if a.isScreenshot, !flat(([a.title] + a.sources + a.text.split(separator: "\n").prefix(3).map(String.init)).joined(separator: " ")).filter({ $0.isLetter || $0.isNumber }).contains(sKey) { s = "" }
        if sure?.isSure != true, !s.isEmpty, s.count > 1, s.count < 40, sKey.count > 1, isThere(s, seen == nil ? 1 : 0.6) || (sKey.count > 3 && run.contains(sKey)), !own.contains(sKey), brand(sKey + ".com") != nil { who = s }
        var what = words.split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " .,:;–—-|\"“”"))
        if what.lowercased().hasSuffix("." + ext.lowercased()) { what = String(what.dropLast(ext.count + 1)) }
        what = what.replacingOccurrences(of: "_", with: " ")
        // The model tends to run the two parts of a title together.
        func letters(_ s: String) -> String { flat(s).filter { $0.isLetter || $0.isNumber } }
        if a.title.contains(" – "), letters(what) == letters(a.title) { what = a.title.trimmingCharacters(in: .whitespaces) }
        if let seen, !isThere(what, 0.5) || telling(what).isEmpty {
            // Not written in it, so only what it shows: no names, no figures.
            func shows(_ s: String) -> String? {
                let t = s.split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " .,:;–—-|\"“”")).replacingOccurrences(of: article, with: "", options: .regularExpression), w = t.split(separator: " ")
                return t.count > 2 && t.count <= 60 && !t.contains(where: \.isNumber) && !telling(t).isEmpty && w.dropFirst().allSatisfy({ $0.first?.isUppercase != true || isThere(String($0), 1) || (flat(String($0)).filter(\.isLetter).count < 5 && flat(source).contains(flat(String($0)))) }) ? capital(t) : nil
            }
            guard let it = shows(what) ?? shows(seen.kind) else { return nil }
            let full = joined([who, it, seen.day], keeping: stem, a) + (ext.isEmpty ? "" : "." + ext)
            guard full != a.name else { return nil }
            var out = InboxName(name: full, trust: .likely, why: "what Apple’s model sees in it")
            out.who = who
            return out
        }
        if seen != nil { what = capital(what.replacingOccurrences(of: article, with: "", options: .regularExpression)) }
        guard what.count > 2, what.count <= 90, isThere(what, 0.5), AskChecks.figuresAreWritten(what, in: source + "\n" + (period(stem) ?? "")), what.filter(\.isLetter).count * 2 > what.count - days(in: what).count * 10 else { return nil }
        let isFrench = flat(source).range(of: "\\b(le|du|des|une|votre|montant|vous|aux)\\b", options: .regularExpression) != nil, span = period(stem) ?? ""
        func only(_ d: String) -> String { d.count < 10 || AskChanges.isClear(day: d, in: source, dayFirst: isFrench) ? d : "" }
        for d in days(in: what) where !span.contains(d) && only(d).isEmpty { what = what.replacingOccurrences(of: d, with: "").trimmingCharacters(in: CharacterSet(charactersIn: " –—-:|,")) }
        guard what.count > 2 else { return nil }
        let from = who
        // Once is enough, for the sender as for the day.
        if !who.isEmpty, flat(what).hasPrefix(flat(who) + " ") { what = capital(String(what.dropFirst(who.count)).trimmingCharacters(in: CharacterSet(charactersIn: " –—-:|,"))) }
        let inTitle = Set(AskSearch.cut(what).map(AskSearch.stem)), ofWho = AskSearch.cut(who).filter { $0.count > 2 }
        if !who.isEmpty, flat(what).contains(flat(who)) || (ofWho.count > 1 && ofWho.filter { inTitle.contains(AskSearch.stem($0)) }.count * 3 >= ofWho.count * 2) { who = "" }
        let day = [type.map { date(a, $0) } ?? "", AskKind.of(a.name) == .spreadsheet ? period(stem) ?? "" : "", when.range(of: "^20[0-9]{2}-[0-9]{2}(-[0-9]{2})?$", options: .regularExpression) != nil ? only(AskChanges.writtenDate(when, in: withoutCopies(source))) : ""].first { $0.count > 6 } ?? ""
        let base = joined([who, what, what.contains(day) || !day.isEmpty && AskChanges.writtenDate(day, in: what) == day ? "" : day], keeping: stem, a)
        let full = ext.isEmpty ? base : base + "." + ext
        guard full != a.name else { return nil }
        var out = InboxName(name: full, trust: .likely, why: "Apple’s model")
        out.who = from
        return out
    }

    /// A name the model wrote by itself, only made safe for the disk. `isWritten` is false when it has words or figures
    /// that are nowhere in the file, its name or its address.
    public static func alone(_ a: Arrival, _ said: String) -> (name: String, isWritten: Bool)? {
        let ext = (a.name as NSString).pathExtension
        var t = said.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !ext.isEmpty, t.lowercased().hasSuffix("." + ext.lowercased()) { t = String(t.dropLast(ext.count + 1)) }
        t = AskChanges.clean(t, limit: 120)
        guard t.contains(where: \.isLetter) else { return nil }
        let source = a.name + "\n" + a.title + "\n" + a.sources.joined(separator: "\n") + "\n" + a.text, there = Set(AskSearch.cut(source).map(AskSearch.stem)), run = flat(source).filter { $0.isLetter || $0.isNumber }
        // Dates may be written another way.
        let words = AskSearch.cut(t).filter { $0.count > 2 && $0.contains(where: \.isLetter) && !AskSearch.skipped.contains($0) }
        return (ext.isEmpty ? t : t + "." + ext, words.allSatisfy { there.contains(AskSearch.stem($0)) || run.contains($0) } && days(in: t).allSatisfy { AskChanges.writtenDate($0, in: source) == $0 || (period((a.name as NSString).deletingPathExtension) ?? "").contains($0) })
    }

    private static func days(in s: String) -> [String] {
        guard let r = try? NSRegularExpression(pattern: "(?<![0-9])[0-9]{4}-[0-9]{2}-[0-9]{2}(?![0-9])") else { return [] }
        return r.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s).map { String(s[$0]) } }
    }

    // MARK: Names that are fine

    private static let empty: Set = ["document", "documents", "doc", "file", "fichier", "download", "downloads", "telechargement", "image", "images", "img", "photo", "picture", "export", "exports", "data", "untitled", "sans", "titre", "scan", "scanned", "numerisation", "new", "nouveau", "copy", "copie", "pdf", "unnamed", "attachment", "piece", "jointe", "output", "result", "print", "impression", "page", "temp", "tmp", "dsc", "unknown", "original", "the", "les", "des", "and", "pour", "for",
        "facture", "invoice", "recu", "receipt", "devis", "quote", "releve", "statement", "contrat", "contract", "attestation", "bulletin", "paie", "billet", "ticket", "eticket", "ebillet", "report", "rapport", "order", "commande", "chatgpt", "gemini", "generated", "avis"]
    /// Two words that say something, and none of what machines put in names.
    public static func isClear(_ stem: String) -> Bool {
        let s = stem.precomposedStringWithCanonicalMapping
        guard s.range(of: "%[0-9A-F]{2}|[0-9]{9,}|(?i)[0-9a-f]{8}-[0-9a-f]{4}|(?<![\\p{L}\\p{N}])(?=[0-9a-fA-F]*[0-9])(?=[0-9a-fA-F]*[a-fA-F])[0-9a-fA-F]{8,}(?![\\p{L}\\p{N}])", options: .regularExpression) == nil else { return false }
        // One word in camel case counts for as many as it has.
        return telling(s).reduce(0) { $0 + 1 + ($1.count > 9 && $1.range(of: "\\p{Ll}{2}\\p{Lu}\\p{Ll}{2}", options: .regularExpression) != nil ? 1 : 0) } > 1
    }
    /// The words of a name that say something.
    public static func telling(_ s: String) -> [String] {
        // Letters and figures in one go are references: "INV2B7X".
        s.precomposedStringWithCanonicalMapping.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { w in
            let p = AskChecks.plain(w), letters = w.filter(\.isLetter).count
            return letters > 2 && letters * 2 > w.count && !empty.contains(p.filter { !$0.isNumber }) && p.contains { "aeiouy".contains($0) } && w.range(of: "\\p{Ll}\\p{Lu}\\p{Ll}?\\p{Lu}", options: .regularExpression) == nil
        }
    }

    // MARK: What it is

    struct Kind { let label: String, words: String; var isMonthly = false, isAhead = false }
    private static let kinds: [Kind] = [
        Kind(label: "Relevé de compte", words: "releves? de comptes?|releve bancaire|releve d'operations", isMonthly: true), Kind(label: "RIB", words: "releve d'identite bancaire|rib"),
        Kind(label: "Bulletin de paie", words: "bulletins? de (?:paie|paye|salaire)|fiche de (?:paie|paye)", isMonthly: true), Kind(label: "Avis d’impôt", words: "avis d'impo(?:t|sition)s?|avis de taxes?|taxes? foncieres?"),
        Kind(label: "Quittance de loyer", words: "quittance(?: de loyer)?", isMonthly: true), Kind(label: "Carte d’embarquement", words: "carte d'embarquement", isAhead: true), Kind(label: "Billet", words: "e-?billet|billet (?:electronique|de train|d'avion)|billets?", isAhead: true),
        Kind(label: "Confirmation de réservation", words: "confirmation de (?:votre )?reservation", isAhead: true), Kind(label: "Confirmation de commande", words: "confirmation de (?:votre )?commande"), Kind(label: "Bon de commande", words: "bon de commande"),
        Kind(label: "Facture", words: "factures?"), Kind(label: "Reçu", words: "recu (?:de|n|pour)[^\\n]*|recu"), Kind(label: "Devis", words: "devis"), Kind(label: "Attestation", words: "attestation"), Kind(label: "Avenant", words: "avenant"), Kind(label: "Contrat", words: "contrat"),
        Kind(label: "Ordonnance", words: "ordonnance"), Kind(label: "Compte rendu", words: "compte[- ]rendu"), Kind(label: "Procès-verbal", words: "proces[- ]verbal"), Kind(label: "Conditions générales", words: "conditions generales(?: de vente| d'utilisation)?"), Kind(label: "CV", words: "curriculum vitae|cv"), Kind(label: "Relevé", words: "releve", isMonthly: true),
        Kind(label: "Bank Statement", words: "(?:bank|account) statement|statement of account", isMonthly: true), Kind(label: "Payslip", words: "pay ?slip|earnings statement", isMonthly: true), Kind(label: "Boarding Pass", words: "boarding pass", isAhead: true), Kind(label: "Ticket", words: "e-?ticket", isAhead: true),
        Kind(label: "Booking Confirmation", words: "(?:booking|reservation) confirmation", isAhead: true), Kind(label: "Order Confirmation", words: "order confirmation"), Kind(label: "Purchase Order", words: "purchase order"), Kind(label: "Invoice", words: "(?:tax )?invoice"), Kind(label: "Receipt", words: "receipt"), Kind(label: "Quote", words: "quotation|quote"),
        Kind(label: "Certificate", words: "certificate"), Kind(label: "Lease", words: "lease agreement|tenancy agreement"), Kind(label: "Contract", words: "(?:service |employment )?(?:agreement|contract)"),
    ]
    private static func flat(_ s: String) -> String { AskChecks.plain(s.precomposedStringWithCanonicalMapping).replacingOccurrences(of: "’", with: "'") }
    private static func first(_ s: String) -> (kind: Kind, said: String, at: Int)? {
        var best: (kind: Kind, said: String, at: Int)?
        for k in kinds {
            guard let r = s.range(of: "(?<![a-z0-9])(?:" + k.words + ")(?![a-z0-9])", options: .regularExpression) else { continue }
            let at = s.distance(from: s.startIndex, to: r.lowerBound)
            if best == nil || at < best!.at { best = (k, String(s[r]), at) }
        }
        return best
    }
    /// What the file calls itself: in its name, else in a short line near the top. In a sentence it is only mentioned.
    static func type(name: String, text: String) -> (label: String, said: String, isInName: Bool, isMonthly: Bool, isAhead: Bool)? {
        func out(_ f: (kind: Kind, said: String, at: Int), _ inName: Bool) -> (String, String, Bool, Bool, Bool) { (f.kind.label, f.said.trimmingCharacters(in: .whitespaces), inName, f.kind.isMonthly, f.kind.isAhead) }
        let inText = flat(String(text.prefix(3000))).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(30).lazy.compactMap { line -> (kind: Kind, said: String, at: Int)? in
            guard line.count <= 60, let f = first(line), f.at < 25 else { return nil }
            return f
        }.first
        // The document's own words say it best, and in its own language.
        if let inText { return out(inText, false) }
        return first(flat(name).replacingOccurrences(of: "_", with: " ")).map { out($0, true) }
    }

    // MARK: Who it is from

    /// Places that pass on the files of others.
    private static let carriers: Set = ["google", "googleusercontent", "gmail", "gstatic", "outlook", "office", "office365", "live", "microsoft", "sharepoint", "onedrive", "yahoo", "icloud", "apple", "dropbox", "dropboxusercontent", "wetransfer", "slack", "notion", "amazonaws", "cloudfront", "cloudflare", "azure", "windows", "akamai", "akamaized", "fastly", "firebaseapp", "firebasestorage", "googleapis", "stripe", "hubspot", "hubspotusercontent", "docusign", "yousign", "whatsapp", "telegram", "messenger", "facebook", "linkedin", "claude", "claudeusercontent", "anthropic", "chatgpt", "openai", "oaiusercontent", "perplexity", "localhost", "superhuman", "missive", "front", "intercom", "zendesk", "atlassian", "trello", "airtable", "figma", "canva", "vercel", "netlify", "herokuapp", "github", "githubusercontent", "gitlab", "supabase", "duckduckgo", "bing", "wikimedia", "smallpdf", "ilovepdf", "calendly", "typeform", "mailchimp", "sendgrid", "proton", "protonmail", "hotmail", "wanadoo", "laposte", "sfr", "free", "bbox", "aol", "gmx", "msn", "adobe", "w3", "example"]
    private static let middles: Set = ["co", "com", "gouv", "gov", "org", "net", "ac", "asso", "edu"]
    /// "https://espace-client.edf.fr/x" is "edf". Nil for carriers, figures and what isn't a site.
    static func brand(_ address: String) -> String? {
        var h = address.lowercased()
        if let r = h.range(of: "://") { guard h.hasPrefix("http") || h.hasPrefix("blob:http") else { return nil }; h = String(h[r.upperBound...]) } else if h.contains(" ") || h.contains("/") { return nil }
        h = String(h.prefix { !"/:?#".contains($0) })
        var parts = h.split(separator: ".").map(String.init)
        guard parts.count > 1, parts.last!.allSatisfy(\.isLetter) else { return nil }
        parts.removeLast()
        if parts.count > 1, middles.contains(parts.last!) { parts.removeLast() }
        guard let b = parts.last, b.count > 1, b.contains(where: \.isLetter), !carriers.contains(b) else { return nil }
        return b
    }
    /// Whether an address says who a file is from.
    public static func suggestedSite(_ address: String) -> Bool { brand(address) != nil }
    /// As the document writes it: "labanquepostale" is "La Banque Postale".
    static func spelled(_ brand: String, in text: String) -> (name: String, isWritten: Bool) {
        let key = flat(brand).filter { $0.isLetter || $0.isNumber }
        let words = text.prefix(12_000).split { !$0.isLetter && !$0.isNumber && !"&'’".contains($0) }.prefix(1500).map(String.init), keys = words.map { flat($0).filter { $0.isLetter || $0.isNumber } }
        var seen: [String: Int] = [:]
        for i in words.indices {
            var joined = ""
            for n in 0..<4 where i + n < words.count {
                joined += keys[i + n]
                guard key.hasPrefix(joined) else { break }
                if joined == key { seen[words[i...(i + n)].joined(separator: " "), default: 0] += 1; break }
            }
        }
        // Addresses write everything small. The usual spelling has capitals, though not only because it is a heading.
        let good = seen.filter { $0.key.contains(where: \.isUppercase) }
        if let best = (good.isEmpty ? seen : good).max(by: { ($0.key.contains(where: \.isLowercase) ? 1 : 0, $0.value, $1.key) < ($1.key.contains(where: \.isLowercase) ? 1 : 0, $1.value, $0.key) })?.key {
            return (best == best.lowercased() ? capital(best) : best == best.uppercased() && best.count > 5 ? best.lowercased().split(separator: " ").map { capital(String($0)) }.joined(separator: " ") : best, true)
        }
        let plain = brand.replacingOccurrences(of: "-", with: " ")
        return (plain.count <= 3 ? plain.uppercased() : plain.split(separator: " ").map { capital(String($0)) }.joined(separator: " "), false)
    }
    private static func capital(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    /// Who a file is surely from, to know them again in one that has no address.
    public static func knownSender(_ a: Arrival, own: Set<String> = []) -> String? { sender(a, own: own, known: []).flatMap { $0.isSure ? $0.name : nil } }
    static func sender(_ a: Arrival, own: Set<String>, known: Set<String>) -> (name: String, why: String, isSure: Bool)? {
        let site = a.sources.reversed().lazy.compactMap { b in brand(b).map { (brand: $0, name: spelled($0, in: a.text)) } }.first
        if let site, site.name.isWritten, !own.contains(site.brand) { return (site.name.name, "from \(site.brand), also in the text", true) }
        // Sites and mail addresses in the text, the one written most.
        var count: [String: Int] = [:], order: [String] = []
        if let r = try? NSRegularExpression(pattern: "(?:https?://|www\\.|@)((?:[a-z0-9-]+\\.)+[a-z]{2,10})\\b", options: .caseInsensitive) {
            let t = String(a.text.prefix(12_000)) as NSString
            for m in r.matches(in: t as String, range: NSRange(location: 0, length: t.length)) {
                guard let b = brand(t.substring(with: m.range(at: 1))), !own.contains(b) else { continue }
                if count[b] == nil { order.append(b) }
                count[b, default: 0] += 1
            }
        }
        if let b = order.max(by: { count[$0]! < count[$1]! || (count[$0]! == count[$1]! && order.firstIndex(of: $0)! > order.firstIndex(of: $1)!) }) {
            let s = spelled(b, in: a.text)
            return (s.name, "its text has \(b)’s address", s.isWritten && count.count == 1)
        }
        // In the heading, with its capital: "Orange", not "orange".
        let heading = " " + a.text.prefix(300).split { !$0.isLetter && !$0.isNumber && !"&'’".contains($0) }.joined(separator: " ") + " "
        if let k = known.filter({ $0.count > 2 && (heading.contains(" \($0) ") || heading.contains(" \($0.uppercased()) ")) }).max(by: { ($0.count, $1) < ($1.count, $0) }) { return (k, "\(k) is a sender you have other files from", false) }
        // "Garage Petit SARL", near the top.
        if let r = try? NSRegularExpression(pattern: "(?m)([\\p{Lu}][\\p{L}\\p{N}&'’.-]*(?:[ \\t]+(?:[\\p{Lu}&][\\p{L}\\p{N}&'’.-]*|de|du|des|et|and|of)){0,3}),?[ \\t]+(?:SASU?|SARL|S\\.A\\.S\\.?|S\\.A\\.R\\.L\\.?|SA|EURL|SNC|SCI|Ltd|LLC|Inc|GmbH|B\\.?V|Limited)\\b") {
            let t = String(a.text.prefix(2500))
            for m in r.matches(in: t, range: NSRange(t.startIndex..., in: t)) {
                guard let at = Range(m.range(at: 1), in: t) else { continue }
                let n = String(t[at])
                if n.count > 2, !own.contains(flat(n).filter { $0.isLetter || $0.isNumber }) { return (n == n.uppercased() && n.count > 5 ? n.lowercased().split(separator: " ").map { capital(String($0)) }.joined(separator: " ") : n, "company named in the text", false) }
            }
        }
        if let site, !own.contains(site.brand) { return (site.name.name, "from \(site.brand)", false) }
        return nil
    }

    private static let article = "^(?i)(?:(?:une?|les?|la|an?|the) |l['’])"
    /// Whether what is said of a picture names something that is written in it: "partition de He's a Pirate".
    public static func names(_ shows: String, in a: Arrival) -> Bool {
        shows.split(separator: " ").dropFirst().contains { $0.first?.isUppercase == true && isWritten(String($0), in: a) }
    }
    /// Whether a maker's name can be found in the file.
    public static func isWritten(_ maker: String, in a: Arrival) -> Bool {
        let w = AskSearch.cut(maker).filter { $0.count > 2 }, there = Set(AskSearch.cut(a.text).map(AskSearch.stem))
        return !w.isEmpty && Double(w.filter { there.contains(AskSearch.stem($0)) }.count) >= 0.6 * Double(w.count)
    }

    // MARK: When

    /// Without "downloaded by … on Dec 2": the day of a copy is not that of the document.
    public static func withoutCopies(_ s: String) -> String {
        s.split(separator: "\n", omittingEmptySubsequences: false).filter { $0.count > 250 || flat(String($0)).range(of: "down.{1,3}ded (on|by|from)|copies down|telecharge(e|s)? (le|sur|par|depuis)|imprime(e|s)? (le|par)|printed (on|by|from)|consulte(e|s)? le", options: .regularExpression) == nil }.joined(separator: "\n")
    }

    static func date(_ a: Arrival, _ type: (label: String, said: String, isInName: Bool, isMonthly: Bool, isAhead: Bool)) -> String {
        let t = withoutCopies(String(a.text.prefix(4000))), f = flat(t), isFrench = f.range(of: "\\b(le|du|des|une|votre|montant|vous)\\b", options: .regularExpression) != nil
        func short(_ d: String) -> String { type.isMonthly ? String(d.prefix(7)) : d }
        func year(_ d: String) -> Int { Int(d.prefix(4)) ?? 0 }
        let now = year(a.arrived), limit = String(a.arrived.prefix(4)) + "-12-31"
        // A day more, for time zones.
        func fits(_ d: String) -> Bool { type.isAhead ? year(d) >= now - 1 && year(d) <= now + 2 : year(d) > now - 15 && (d.count < 10 ? d <= String(a.arrived.prefix(7)) : d <= next(a.arrived) && d <= limit) }
        if let named = AskShortcuts.dates(in: (a.name as NSString).deletingPathExtension.replacingOccurrences(of: "_", with: " "), .day, dayFirst: isFrench), named.count == 1, fits(named[0].date) { return short(named[0].date) }
        guard let all = AskShortcuts.dates(in: t, .day, dayFirst: isFrench) else { return "" }
        func has(_ p: String, _ s: String) -> Bool { flat(s).range(of: p, options: .regularExpression) != nil }
        let good = all.filter { fits($0.date) && !has("echeance|avant le|jusqu|expir|\\bdue\\b|until|naissance|\\bnee? le|\\bborn|birth|payer le|preleve|livraison|validite|valable|depuis|since", $0.before) }
        if type.isAhead { return good.first { $0.date >= a.arrived }?.date ?? "" }
        if let said = good.first(where: { has("(date( de| d'| of)?( la| l')? ?(facture|facturation|emission|devis|document|commande|invoice|issue|paiement|payment)?|emise? le|etablie? le|issued?( on)?|fait a .{0,20},? le|invoice date|periode( de paie)?|period)\\W*(du|le|au)?\\W*$", $0.before) }) { return short(said.date) }
        // Else the first, when it is near the top or alone.
        guard let one = good.first else { return "" }
        let days = Set(good.map(\.date))
        return days.count <= 2 || (AskShortcuts.dates(in: String(t.prefix(900)), .day, dayFirst: isFrench)?.contains { $0.date == one.date } ?? false) ? short(one.date) : ""
    }
    private static func next(_ d: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.date(from: d).map { f.string(from: $0.addingTimeInterval(93_600)) } ?? d
    }

    // MARK: Titles

    /// A title fit for a name, or nothing: many are leftovers of the program that made the file.
    public static func title(_ s: String) -> String {
        var t = s.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ").replacingOccurrences(of: "^(Microsoft (Word|PowerPoint|Excel) - |Slide 1: ?)", with: "", options: .regularExpression)
        if t.range(of: "\\.(docx?|pptx?|xlsx?|pdf|indd|html?|rtf|odt|ai|psd|tex|dvi)$", options: [.regularExpression, .caseInsensitive]) != nil { t = (t as NSString).deletingPathExtension }
        guard isClear(t), !t.contains("://"), !t.contains("\\"), t.range(of: "(?i)^(untitled|sans titre|pr[eé]sentation powerpoint|powerpoint presentation|new document|print|template)|_", options: .regularExpression) == nil else { return "" }
        if t == t.uppercased(), t.filter(\.isLetter).count > 12 { t = capital(t.lowercased()) }
        guard t.count > 80 else { return t.trimmingCharacters(in: CharacterSet(charactersIn: " .,:;–—-|")) }
        let cut = t.prefix(80)
        return String(cut[..<(cut.lastIndex(of: " ") ?? cut.endIndex)]).trimmingCharacters(in: CharacterSet(charactersIn: " .,:;–—-|"))
    }
}
