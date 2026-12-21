import Foundation

/// A folder drawn as rectangles as large as what they stand for, with folders holding what's inside them.
public struct SpaceMap: Sendable {
    public struct Tile: Sendable {
        /// Empty name: the many items too small to draw.
        public let path: String, name: String, size: Int64, rect: CGRect, depth: Int
        public let isFolder: Bool, isOpen: Bool, count: Int
    }
    public var tiles: [Tile] = [], total: Int64 = 0, count = 0
    /// Folders right here whose size isn't known.
    public var unknown: [String] = []

    public init() {}

    public static let titleHeight: CGFloat = 20
    private static let least: CGFloat = 5

    /// Reads only folders that come out large enough to look into, so even a whole disk takes milliseconds.
    /// `sizes` tells how large the folders inside a folder are.
    public static func make(_ dir: String, in area: CGRect, depth: Int = 5, sizes: (String) -> [String: Int64], stop: () -> Bool = { false }) throws -> SpaceMap {
        var map = SpaceMap()
        func lay(_ dir: String, _ area: CGRect, _ level: Int) throws {
            var inside: [(name: String, size: Int64, isFolder: Bool)] = [], known: [String: Int64]?
            try DirectoryLoader.entries(dir) { name, type, _, here, size, _ in
                if type == 2 {
                    if known == nil { known = sizes(dir) }
                    if let s = known![name] { inside.append((name, s, true)) } else if level == 0, name != ".Trashes", name != "Volumes" || dir != "/" { map.unknown.append(name) }
                } else if here { inside.append((name, size, false)) }
            }
            inside.sort { $0.size != $1.size ? $0.size > $1.size : $0.name < $1.name }
            let all = inside.reduce(Int64(0)) { $0 + $1.size }
            if level == 0 { map.total = all; map.count = inside.count }
            guard all > 0, area.width > 4, area.height > 4 else { return }
            // Whatever would come out as a sliver is gathered into one last tile.
            let scale = Double(area.width * area.height) / Double(all)
            var shown = inside.firstIndex { Double($0.size) * scale < Double(least * least) } ?? inside.count
            if inside.count - shown == 1 { shown = inside.count }
            let rest = inside[shown...].reduce(Int64(0)) { $0 + $1.size }
            var amounts = inside[..<shown].map { Double($0.size) }
            if rest > 0 { amounts.append(Double(rest)) }
            for (i, r) in squarify(amounts, in: area).enumerated() {
                if stop() { return }
                guard i < shown else {
                    map.tiles.append(Tile(path: dir, name: "", size: rest, rect: r, depth: level, isFolder: false, isOpen: false, count: inside.count - shown)); continue
                }
                let e = inside[i], path = Paths.join(dir, e.name)
                let opens = e.isFolder && level + 1 < depth && r.width > 60 && r.height > 48 && !PackageTypes.isPackage(name: e.name)
                map.tiles.append(Tile(path: path, name: e.name, size: e.size, rect: r, depth: level, isFolder: e.isFolder, isOpen: opens, count: 1))
                if opens { try? lay(path, CGRect(x: r.minX + 3, y: r.minY + titleHeight, width: r.width - 6, height: r.height - titleHeight - 3), level + 1) }
            }
        }
        try lay(dir, area, 0)
        return map
    }

    /// Rectangles in proportion to `amounts`, largest first, kept as close to squares as possible.
    public static func squarify(_ amounts: [Double], in area: CGRect) -> [CGRect] {
        var out: [CGRect] = [], left = area, i = 0
        let all = amounts.reduce(0, +)
        guard all > 0 else { return amounts.map { _ in CGRect(origin: area.origin, size: .zero) } }
        let scale = Double(area.width * area.height) / all
        while i < amounts.count {
            let side = Double(min(left.width, left.height))
            func worst(_ sum: Double, _ big: Double, _ small: Double) -> Double { let s = sum * sum, w = side * side; return max(w * big / s, s / (w * small)) }
            var j = i, sum = 0.0, best = Double.infinity
            while j < amounts.count {
                let a = max(amounts[j] * scale, 1e-6), next = worst(sum + a, max(amounts[i] * scale, 1e-6), a)
                if next > best { break }
                best = next; sum += a; j += 1
            }
            let across = left.width >= left.height, thick = side > 0 ? CGFloat(sum / side) : 0
            var at = across ? left.minY : left.minX
            for k in i..<j {
                let long = thick > 0 ? CGFloat(max(amounts[k] * scale, 1e-6)) / thick : 0
                out.append(across ? CGRect(x: left.minX, y: at, width: thick, height: long) : CGRect(x: at, y: left.minY, width: long, height: thick))
                at += long
            }
            if across { left.origin.x += thick; left.size.width = max(0, left.width - thick) } else { left.origin.y += thick; left.size.height = max(0, left.height - thick) }
            i = j
        }
        return out
    }
}
