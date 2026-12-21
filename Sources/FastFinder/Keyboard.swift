import AppKit
import Carbon.HIToolbox

/// Shortcuts tied to a key's position rather than its character. On layouts such as French
/// AZERTY, digits need Shift and brackets need Option, so matching characters would fail.
enum Keyboard {
    private static let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

    enum Command { case action(Action), pin(Int) }

    static func command(_ e: NSEvent) -> Command? {
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        let digit = digits.firstIndex(of: e.keyCode)
        switch mods {
        case .command:
            if let digit { return .pin(digit) }
            switch e.keyCode {
            case 33: return .action(.back)
            case 30: return .action(.forward)
            case 42: return .action(.singlePane)
            default: return nil
            }
        case [.command, .option]:
            let sorts: [Action] = [.sortName, .sortModified, .sortSize, .sortKind]
            return digit.flatMap { $0 < sorts.count ? .action(sorts[$0]) : nil }
        case .option:
            let views: [Action] = [.viewList, .viewSmall, .viewBig, .spaceMap, .duplicates]
            return digit.flatMap { $0 < views.count ? .action(views[$0]) : nil }
        default: return nil
        }
    }

    /// What is printed on a key in the current layout, for showing shortcuts.
    static func label(_ keyCode: UInt16, fallback: String) -> String {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return fallback }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { p in
            UCKeyTranslate(p.bindMemory(to: UCKeyboardLayout.self).baseAddress!, keyCode, UInt16(kUCKeyActionDisplay), 0,
                           UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &chars)
        }
        guard status == noErr, length > 0 else { return fallback }
        return String(utf16CodeUnits: chars, count: length)
    }
}
