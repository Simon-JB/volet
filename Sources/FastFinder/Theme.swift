import AppKit

enum Theme {
    private static func color(_ dark: UInt32, _ light: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        func make(_ v: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: alpha)
        }
        let d = make(dark), l = make(light)
        return NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? d : l }
    }
    static let background = color(0x1D2229, 0xFFFFFF)
    static let stripe = color(0x20262E, 0xF7F8FA)
    static let chrome = color(0x171B21, 0xEEF0F3)
    static let border = color(0x2D343E, 0xD9DDE3)
    static let text = color(0xE6E9EE, 0x1B1F26)
    static let dim = color(0x929CAB, 0x66707D)
    static let faint = color(0x66707F, 0x8C95A1)
    static let cursor = color(0x2B62D9, 0x2F6BE8)
    static let cursorInactive = color(0x2E3641, 0xE1E5EB)
    static let mark = color(0xFFA24A, 0xC2560A)
    static let markFill = color(0xFFA24A, 0xF08A2B, 0.10)
    static let match = color(0x7DB2FF, 0x1F5FD6)
    static let panel = color(0x262C35, 0xFFFFFF)
    static let key = color(0x2A313B, 0xFFFFFF)
    static let done = color(0x6BCB8B, 0x1F8A48)
    static let error = color(0xFF7B72, 0xC62F26)

    static let rowHeight: CGFloat = 26
    static let name = NSFont.systemFont(ofSize: 13)
    static let nameBold = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let detail = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    static let small = NSFont.systemFont(ofSize: 11.5)
    static let smallBold = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
    static let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
}

extension NSFont {
    var lineHeight: CGFloat { ceil(ascender - descender) }
}

/// Single-line text, vertically centred in `rect`.
func drawText(_ s: String, in rect: NSRect, font: NSFont, color: NSColor, align: NSTextAlignment = .left,
              mode: NSLineBreakMode = .byTruncatingTail, highlight: [NSRange] = [], highlightColor: NSColor = Theme.match) {
    guard rect.width > 4 else { return }
    let p = NSMutableParagraphStyle()
    p.alignment = align
    p.lineBreakMode = mode
    let a = NSMutableAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
    for r in highlight where NSMaxRange(r) <= a.length {
        a.addAttributes([.foregroundColor: highlightColor, .font: NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)], range: r)
    }
    let h = font.lineHeight
    a.draw(with: NSRect(x: rect.minX, y: rect.midY - h / 2, width: rect.width, height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
}

func textWidth(_ s: String, _ font: NSFont) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: font]).width) }

/// How far to move text in `font` down so that it sits on the same line as names beside it.
func baselineShift(_ font: NSFont) -> CGFloat {
    func baseline(_ f: NSFont) -> CGFloat { f.ascender - f.lineHeight / 2 }
    return baseline(Theme.name) - baseline(font)
}

/// Behind a row: rounded, and clear of the edges.
func fillRow(_ r: NSRect, _ color: NSColor) {
    color.setFill()
    NSBezierPath(roundedRect: NSRect(x: r.minX + 5, y: r.minY, width: r.width - 10, height: r.height), xRadius: 6, yRadius: 6).fill()
}

/// A close button, level with the capitals of text drawn at the same height rather than with the bar.
func drawClose(in rect: NSRect, beside font: NSFont, size: CGFloat, color: NSColor) {
    let y = rect.midY - font.lineHeight / 2 + font.ascender - font.capHeight / 2, r = size / 2
    let p = NSBezierPath()
    p.move(to: NSPoint(x: rect.midX - r, y: y - r)); p.line(to: NSPoint(x: rect.midX + r, y: y + r))
    p.move(to: NSPoint(x: rect.midX + r, y: y - r)); p.line(to: NSPoint(x: rect.midX - r, y: y + r))
    p.lineWidth = 1.3
    p.lineCapStyle = .round
    color.setStroke(); p.stroke()
}

/// Top-left origin view that draws itself and reports clicks.
class DrawnView: NSView {
    override var isFlipped: Bool { true }
    var onDraw: ((NSRect) -> Void)?
    var onClick: ((NSPoint) -> Void)?
    override func draw(_ dirtyRect: NSRect) { onDraw?(bounds) }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2, let onDoubleClick { onDoubleClick(p) } else if let onClick { onClick(p) } else { super.mouseDown(with: event) }
    }
    var onDoubleClick: ((NSPoint) -> Void)?, onMiddleClick: ((NSPoint) -> Void)?, onMenu: ((NSPoint) -> NSMenu?)?
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2, let onMiddleClick { onMiddleClick(convert(event.locationInWindow, from: nil)) } else { super.otherMouseDown(with: event) }
    }
    /// Takes sideways scrolling, and says whether it did.
    var onScroll: ((CGFloat) -> Bool)?
    override func scrollWheel(with e: NSEvent) {
        // A plain wheel only goes up and down.
        let d = abs(e.scrollingDeltaX) >= abs(e.scrollingDeltaY) ? e.scrollingDeltaX : e.scrollingDeltaY
        if onScroll?(e.hasPreciseScrollingDeltas ? d : d * 12) != true { super.scrollWheel(with: e) }
    }
    /// Text shown when the mouse rests on parts of the view.
    var tips: [(rect: NSRect, text: String)] = [] {
        didSet {
            guard !tips.elementsEqual(oldValue, by: { $0 == $1 }) else { return }
            removeAllToolTips()
            // Views don't keep the owner themselves.
            tipTexts = tips.map { $0.text as NSString }
            for (t, text) in zip(tips, tipTexts) { addToolTip(t.rect, owner: text, userData: nil) }
        }
    }
    private var tipTexts: [NSString] = []
    override func menu(for event: NSEvent) -> NSMenu? { onMenu.map { $0(convert(event.locationInWindow, from: nil)) } ?? super.menu(for: event) }
}

enum Format {
    static func size(_ n: Int64) -> String {
        if n < 1000 { return "\(n) B" }
        let units = ["KB", "MB", "GB", "TB", "PB"]
        var v = Double(n) / 1000, i = 0
        while v >= 999.5 && i < units.count - 1 { v /= 1000; i += 1 }
        return v < 9.95 ? String(format: "%.1f %@", v, units[i]) : String(format: "%.0f %@", v, units[i])
    }

    /// The interface is English, so month names are too; the clock follows the system's 12/24-hour setting.
    private static func english(_ format: String) -> DateFormatter {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.dateFormat = format; return f
    }
    private static let time: DateFormatter = {
        let local = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "HH"
        return english(local.contains("a") ? "h:mm a" : "HH:mm")
    }()
    private static let thisYear = english("d MMM"), older = english("d MMM yyyy")
    private static var dayStart: TimeInterval = 0, yearStart: TimeInterval = 0, computed: TimeInterval = 0

    static func date(_ t: TimeInterval) -> String {
        let now = Date().timeIntervalSince1970
        if now - computed > 30 {
            computed = now
            dayStart = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
            yearStart = Calendar.current.dateInterval(of: .year, for: Date())?.start.timeIntervalSince1970 ?? 0
        }
        let d = Date(timeIntervalSince1970: t)
        if t >= dayStart && t < dayStart + 86400 { return "Today " + time.string(from: d) }
        if t >= dayStart - 86400 && t < dayStart { return "Yesterday " + time.string(from: d) }
        return t >= yearStart && t <= now ? thisYear.string(from: d) + " " + time.string(from: d) : older.string(from: d)
    }

    static func duration(_ s: Double) -> String {
        let n = Int(s.rounded())
        return n < 60 ? "\(n) s" : n < 3600 ? "\(n / 60) min \(n % 60) s" : "\(n / 3600) h \(n % 3600 / 60) min"
    }
    static func remaining(_ s: Double) -> String {
        s < 5 ? "a few seconds left" : s < 60 ? "\(Int(s / 5) * 5) s left" : s < 3600 ? "\(Int((s / 60).rounded())) min left" : "\(Int(s / 3600)) h \(Int(s.truncatingRemainder(dividingBy: 3600) / 60)) min left"
    }

    static func count(_ n: Int, _ noun: String) -> String { "\(n.formatted()) \(noun)\(n == 1 ? "" : "s")" }
    static func items(_ paths: [String]) -> String {
        paths.count == 1 ? "“\((paths[0] as NSString).lastPathComponent)”" : count(paths.count, "item")
    }
}
