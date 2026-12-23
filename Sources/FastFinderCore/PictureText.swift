import Foundation

/// The words recognised in a picture, without the menu bar, tabs and address of the browser it may show.
public struct PictureText: Sendable {
    /// `box` goes from 0 to 1, from the bottom left, as Vision gives it.
    public struct Line: Sendable {
        public var text: String, box: CGRect
        public init(_ text: String, _ box: CGRect) { self.text = text; self.box = box }
    }
    public var text = "", largest = "", site = ""

    private static let menus: Set = ["file", "edit", "view", "tabs", "tab", "bookmarks", "history", "extensions", "window", "help", "profiles", "spaces", "archive", "format", "insert", "tools", "go", "develop", "store",
        "fichier", "edition", "affichage", "presentation", "onglets", "onglet", "signets", "favoris", "historique", "fenetre", "aide", "insertion", "outils", "aller", "profils", "developpement"]
    /// `isScreen` when it may be a picture of a screen: a letter with its address at the top must keep it.
    public init(_ lines: [Line], isScreen: Bool) {
        var lines = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        if isScreen {
            // Everything at the height of a menu bar, or above.
            func row(_ l: Line) -> [Line] { lines.filter { abs($0.box.midY - l.box.midY) < max(l.box.height, 0.008) * 0.7 } }
            let bar = lines.filter { $0.box.midY > 0.85 }.first { l in Set(row(l).flatMap { AskChecks.plain($0.text).split { !$0.isLetter }.map(String.init) }).intersection(Self.menus).count > 2 }
            if let bar { let floor = bar.box.midY - max(bar.box.height, 0.008) * 0.7; lines.removeAll { $0.box.midY > floor } }
            // Then the tabs, down to the address.
            if let a = lines.first(where: { $0.box.midY > (bar == nil ? 0.9 : 0.8) && Self.address($0.text) != nil }) {
                site = Self.address(a.text)!
                let floor = a.box.midY - max(a.box.height, 0.008) * 0.7
                lines.removeAll { $0.box.midY > floor }
            }
        }
        lines = Self.withoutLogos(lines)
        text = lines.map(\.text).joined(separator: "\n")
        var last: CGRect?
        let telling = lines.filter { !InboxNames.telling($0.text).isEmpty && $0.text.count < 120 }
        if let top = telling.map(\.box.height).max() {
            // A heading over two lines is one title. A site's name in a corner and the heading of its page are two.
            for l in telling.filter({ $0.box.height > top * 0.85 }).prefix(2) {
                let isBelow = last.map { abs($0.minX - l.box.minX) < 0.05 || abs($0.midX - l.box.midX) < 0.05 } == true && last!.minY - l.box.maxY < l.box.height
                largest += (largest.isEmpty ? "" : isBelow ? " " : " – ") + l.text
                last = l.box
            }
        }
    }
    /// A logo is often read as a few letters before the name beside it: "Œtr Lunatab". The name is known for one when
    /// another line has it within a sentence, with its capital, and those letters are nowhere else.
    private static func withoutLogos(_ lines: [Line]) -> [Line] {
        func words(_ s: String) -> [String] { s.split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let all = lines.map { words($0.text) }
        return lines.indices.map { i in
            let w = all[i], parts = lines[i].text.split(separator: " ", maxSplits: 1)
            guard (2...4).contains(w.count), parts.count == 2, parts[0].count < 5, w[1].count > 3, w[1].first!.isUppercase, words(String(parts[0])).count < 2, words(String(parts[1])).first == w[1] else { return lines[i] }
            let others = all.indices.filter { $0 != i }, odd = AskChecks.plain(w[0])
            guard others.contains(where: { o in all[o].indices.dropFirst().contains { all[o][$0] == w[1] && all[o][$0 - 1].first!.isLowercase } }), !others.contains(where: { all[$0].contains { AskChecks.plain($0) == odd } }) else { return lines[i] }
            return Line(String(parts[1]), lines[i].box)
        }
    }
    /// "espace.banque.fr/comptes" alone on its line, perhaps after a padlock read as a letter.
    static func address(_ s: String) -> String? {
        // A slash is often read as a letter: "banque.frlcomptes".
        let t = s.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "\\.(fr|com|net|org|eu|io|app|co\\.uk|de|be|ch)[l|i!](?=[^ .]*$)", with: ".$1/", options: .regularExpression)
        guard let r = t.range(of: "^(?:.{1,2} )?(?:https?://)?((?:[a-z0-9-]+\\.)+[a-z]{2,10})(?:[/?#][^ ]*)?(?: .{1,2})?$", options: .regularExpression), !t.contains("@") else { return nil }
        let host = String(t[r]).replacingOccurrences(of: "^(?:.{1,2} )?(?:https?://)?", with: "", options: .regularExpression).prefix { !"/?# ".contains($0) }
        return ["pdf", "png", "jpg", "jpeg", "csv", "xlsx", "docx", "pptx", "zip", "html", "txt"].contains(host.split(separator: ".").last ?? "") ? nil : String(host)
    }
}
