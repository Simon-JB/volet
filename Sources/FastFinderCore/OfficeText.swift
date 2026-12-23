import CArchive
import Foundation

/// The words in PowerPoint, Excel and OpenDocument files, which are zips of XML.
public enum OfficeText {
    public static let types: Set = ["pptx", "ppsx", "potx", "xlsx", "xlsm", "odp", "ods"]

    /// Stops once it has about `limit` characters. Empty if the file can't be read.
    public static func read(_ path: String, limit: Int) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        var parts: [String: String] = [:], size = 0
        func isWanted(_ p: String) -> Bool {
            switch ext {
            case "odp", "ods": p == "content.xml"
            case "xlsx", "xlsm": p == "xl/sharedStrings.xml" || (p.hasPrefix("xl/worksheets/sheet") && p.hasSuffix(".xml"))
            default: (p.hasPrefix("ppt/slides/slide") || p.hasPrefix("ppt/notesSlides/notesSlide")) && p.hasSuffix(".xml")
            }
        }
        try? Archive.each(path) { e, a in
            guard !e.isFolder, !e.isEncrypted, isWanted(e.path) else { return true }
            // No single part of a real document is that large, and all of them together stay small in memory.
            var d = Data()
            while d.count < 8_000_000 {
                var block: UnsafeRawPointer?, n = 0, offset: Int64 = 0
                guard archive_read_data_block(a, &block, &n, &offset) >= FF_ARCHIVE_WARN, let block, n > 0 else { break }
                d.append(block.assumingMemoryBound(to: UInt8.self), count: n)
            }
            size += d.count
            parts[e.path] = String(decoding: d, as: UTF8.self)
            return size < 40_000_000
        }
        func number(_ p: String) -> Int { Int((p as NSString).lastPathComponent.filter(\.isNumber)) ?? 0 }
        if ext.hasPrefix("xls") {
            let shared = parts["xl/sharedStrings.xml"].map { each("si", in: $0).map { words(in: $0, tag: "t") } } ?? []
            var out = ""
            for p in parts.keys.filter({ $0.hasPrefix("xl/worksheets/") }).sorted(by: { number($0) < number($1) }) {
                for row in each("row", in: parts[p]!) {
                    let cells = pieces("<c[ >](?:[^<]|<(?!/c>))*</c>", in: row).compactMap { c -> String? in
                        if c.contains("t=\"inlineStr\"") { return words(in: c, tag: "t") }
                        guard let v = each("v", in: c).first else { return nil }
                        return c.contains("t=\"s\"") ? Int(v).flatMap { shared.indices.contains($0) ? shared[$0] : nil } : v
                    }.filter { !$0.isEmpty }
                    if !cells.isEmpty { out += cells.joined(separator: " | ") + "\n" }
                    if out.count > limit { return String(out.prefix(limit)) }
                }
            }
            return out
        }
        if ext.hasPrefix("od") { return String(plain(parts["content.xml"] ?? "", ends: "</text:p>|</text:h>|</table:table-row>").prefix(limit)) }
        var out = ""
        for p in parts.keys.filter({ $0.hasPrefix("ppt/slides/") }).sorted(by: { number($0) < number($1) }) {
            let n = number(p)
            for (label, part) in [("Slide \(n)", parts[p]), ("Notes", parts["ppt/notesSlides/notesSlide\(n).xml"])] {
                guard let part else { continue }
                let lines = each("a:p", in: part).map { words(in: $0, tag: "a:t") }.filter { t in t.contains(where: \.isLetter) || t.count > 3 }
                if !lines.isEmpty { out += "\(label): " + lines.joined(separator: "\n") + "\n" }
            }
            if out.count > limit { break }
        }
        return String(out.prefix(limit))
    }

    private static func pieces(_ pattern: String, in s: String, group: Int = 0) -> [String] {
        guard let r = try? NSRegularExpression(pattern: pattern, options: .dotMatchesLineSeparators) else { return [] }
        let ns = s as NSString
        return r.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: group)) }
    }
    /// What is inside each element of this name.
    private static func each(_ tag: String, in s: String) -> [String] { pieces("<\(tag)(?: [^>]*[^/>])?>(.*?)</\(tag)>", in: s, group: 1) }
    /// Runs of one paragraph follow on without a space.
    private static func words(in s: String, tag: String) -> String { decoded(each(tag, in: s).joined()) }
    private static func plain(_ s: String, ends: String) -> String {
        decoded(s.replacingOccurrences(of: ends, with: "\n", options: .regularExpression).replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression))
    }
    private static func decoded(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var t = s
        for (a, b) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&#10;", "\n"), ("&#39;", "'"), ("&amp;", "&")] { t = t.replacingOccurrences(of: a, with: b) }
        return t
    }
}
