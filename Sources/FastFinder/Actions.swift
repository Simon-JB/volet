import AppKit

/// Every command. The menus, the action panel and the shortcut hints are all built from this.
enum Action: String, CaseIterable {
    case goTo, findFiles, findActions, back, forward, parent, home, pin
    case trashFolder, connect
    case open, openWith, preview, info, newFolder, newFile, rename, duplicate
    case copyOther, moveOther, copyTo, moveTo, pasteMove, trash, putBack, deleteForGood, emptyTrash, lock, eject
    case extract, compress, folderSizes, allSizes
    case rotateLeft, rotateRight, createPDF, convertImage, removeBackground
    case ask, inbox, spaceMap, duplicates, compare
    case copyPath, reveal, terminal
    case mark, invert
    case openInTab, newPane, newTab, closeTab, nextTab, previousTab, openNextPane, previousPane, closePane, switchPane, sendToOther, swapPanes, singlePane
    case sidebar, viewList, viewSmall, viewBig
    case sortName, sortModified, sortSize, sortKind, foldersFirst, hidden, refresh
    case commandLine, operations, actions, shortcuts, tour, settings, cancel, makeDefault

    struct Spec {
        let title: String, menu: String, key: String, mods: NSEvent.ModifierFlags, display: String?
    }

    var spec: Spec {
        func s(_ t: String, _ m: String, _ k: String = "", _ mods: NSEvent.ModifierFlags = .command, show: String? = nil) -> Spec {
            Spec(title: t, menu: m, key: k, mods: mods, display: show)
        }
        func arrow(_ c: Int) -> String { String(UnicodeScalar(c)!) }
        switch self {
        case .goTo: return s("Go to Folder…", "Go", "p")
        case .findFiles: return s("Find Files…", "Go", "p", [.command, .shift])
        case .findActions: return s("Find Actions…", "Go", "k", [.command, .shift])
        case .back: return s("Back", "Go", Keyboard.label(33, fallback: "["))
        case .forward: return s("Forward", "Go", Keyboard.label(30, fallback: "]"))
        case .parent: return s("Parent Folder", "Go", arrow(NSUpArrowFunctionKey), show: "⌫")
        case .home: return s("Home", "Go", "h", [.command, .shift])
        case .pin: return s("Pin or Unpin This Folder", "Go", "t", [.command, .control])
        case .trashFolder: return s("Go to Trash", "Go", "\u{8}", [.command, .control])
        case .connect: return s("Connect to Server…", "Go", "k", [.command, .control])
        case .open: return s("Open", "File", show: "↩")
        case .openWith: return s("Open With…", "File", "\r")
        case .preview: return s("Quick Look", "File", show: "Space")
        case .info: return s("Info", "File", "i")
        case .newFolder: return s("New Folder…", "File", "n", [.command, .shift])
        case .newFile: return s("New File…", "File", "n", [.command, .option])
        case .rename: return s("Rename", "File", "r")
        case .duplicate: return s("Duplicate", "File", "d")
        case .copyOther: return s("Copy to Other Pane", "File")
        case .moveOther: return s("Move to Other Pane", "File")
        case .copyTo: return s("Copy to Folder…", "File", "c", [.command, .shift])
        case .moveTo: return s("Move to Folder…", "File", "m", [.command, .shift])
        case .pasteMove: return s("Paste and Move Here", "Edit", "v", [.command, .option])
        case .trash: return s("Move to Trash", "File", "\u{8}")
        case .putBack: return s("Put Back", "File", show: "⌘⌫")
        case .deleteForGood: return s("Delete for Good…", "File", "\u{8}", [.command, .option])
        case .emptyTrash: return s("Empty Trash…", "File", "\u{8}", [.command, .shift])
        case .lock: return s("Lock or Unlock", "File")
        case .eject: return s("Eject or Disconnect Drive", "File")
        case .extract: return s("Extract Archive Here", "File", "e")
        case .compress: return s("Compress to Zip", "File", "e", [.command, .shift])
        case .folderSizes: return s("Work Out Folder Size", "Tools", "s", [.command, .shift])
        case .allSizes: return s("Work Out All Folder Sizes Here", "Tools", "s", [.command, .option])
        case .rotateLeft: return s("Rotate Left", "Tools", arrow(NSLeftArrowFunctionKey), [.command, .control], show: "⌃⌘←")
        case .rotateRight: return s("Rotate Right", "Tools", arrow(NSRightArrowFunctionKey), [.command, .control], show: "⌃⌘→")
        case .createPDF: return s("Create PDF", "Tools")
        case .convertImage: return s("Convert Image…", "Tools")
        case .removeBackground: return s("Remove Background", "Tools")
        case .ask: return s("Ask About Files or Plan Changes…", "Tools", "a", [.command, .shift])
        case .inbox: return s("Inbox: Name and Put Away New Files", "Tools", "6", .option)
        case .spaceMap: return s("Map of Disk Space", "Tools", "4", .option)
        case .duplicates: return s("Find Duplicates", "Tools", "5", .option)
        case .compare: return s("Compare and Sync Panes", "Tools", "c", [.command, .control])
        case .copyPath: return s("Copy Path", "Edit", "c", [.command, .option])
        case .reveal: return s("Show in Finder", "File", "r", [.command, .shift])
        case .terminal: return s("Open Terminal Here", "Go", "t", [.command, .option])
        case .mark: return s("Mark or Unmark", "Edit", show: "⇧Space")
        case .invert: return s("Invert Marks", "Edit", "i", [.command, .shift])
        case .openInTab: return s("Open in New Tab", "File", "t", [.command, .shift])
        case .newPane: return s("New Pane", "View", "n")
        case .newTab: return s("New Tab", "View", "t")
        case .closeTab: return s("Close Tab", "View", "w")
        case .nextTab: return s("Next Tab", "View", "\t", .control)
        case .previousTab: return s("Previous Tab", "View", "\u{19}", [.control, .shift], show: "⌃⇧⇥")
        case .openNextPane: return s("Open or Preview in Next Pane", "View", arrow(NSRightArrowFunctionKey), show: "⌘→")
        case .previousPane: return s("Close Preview or Go to Previous Pane", "View", arrow(NSLeftArrowFunctionKey), show: "⌘←")
        case .closePane: return s("Close Pane", "View", "w", [.command, .shift])
        case .switchPane: return s("Switch Pane", "View", show: "⇥")
        case .sendToOther: return s("Open Here in Other Pane", "View", "o", [.command, .option])
        case .swapPanes: return s("Swap Panes", "View", "u")
        case .singlePane: return s("Show One or All Panes", "View", Keyboard.label(42, fallback: "\\"))
        case .sidebar: return s("Show or Hide Sidebar", "View", "s", [.command, .control])
        case .viewList: return s("View as List", "View", "1", .option)
        case .viewSmall: return s("View as Small Grid", "View", "2", .option)
        case .viewBig: return s("View as Big Grid", "View", "3", .option)
        case .sortName: return s("Sort by Name", "View", "1", [.command, .option])
        case .sortModified: return s("Sort by Date Modified", "View", "2", [.command, .option])
        case .sortSize: return s("Sort by Size", "View", "3", [.command, .option])
        case .sortKind: return s("Sort by Type", "View", "4", [.command, .option])
        case .foldersFirst: return s("Keep Folders on Top", "View", "f", [.command, .option])
        case .settings: return s("Settings…", "App", ",")
        case .hidden: return s("Show or Hide Hidden Files", "View", ".", [.command, .shift])
        case .refresh: return s("Refresh", "View", "r", [.command, .option])
        case .commandLine: return s("Command Line", "View", "l")
        case .operations: return s("File Operations", "View", "j")
        case .actions: return s("Go to, Find or Do…", "Go", "k")
        case .shortcuts: return s("Keyboard Shortcuts", "Help", show: "?")
        case .tour: return s("Welcome Tour", "Help")
        case .makeDefault: return s("Use or Stop Using as Default File Manager", "File")
        case .cancel: return s("Cancel Latest File Operation", "File", ".")
        }
    }

    var shortcut: String {
        let s = spec
        if let d = s.display { return d }
        if s.key.isEmpty { return "" }
        var out = ""
        if s.mods.contains(.control) { out += "⌃" }
        if s.mods.contains(.option) { out += "⌥" }
        if s.mods.contains(.shift) { out += "⇧" }
        if s.mods.contains(.command) { out += "⌘" }
        let names = ["\r": "↩", "\t": "⇥", "\u{8}": "⌫"]
        return out + (names[s.key] ?? s.key.uppercased())
    }

    /// Open a search panel; while one is open, they switch it instead.
    var isSearch: Bool { [.actions, .goTo, .findFiles, .findActions].contains(self) }

    var viewMode: ViewMode? { [.viewList: .list, .viewSmall: .small, .viewBig: .big][self] }

    /// Function keys, as in Marta and other commanders. Not shown anywhere but the shortcut page.
    static let functionKeys: [UInt16: Action] = [120: .rename, 96: .copyOther, 97: .moveOther, 98: .newFolder, 100: .trash]

    /// Still available while typing in a field.
    var worksWhileTyping: Bool { self == .cancel || self == .commandLine || self == .operations || self == .settings }

    /// Replace the panes until closed.
    var isTool: Bool { [.ask, .inbox, .spaceMap, .duplicates, .compare].contains(self) }
    /// Changes or reads pictures and PDFs, so only offered on those.
    var isQuickAction: Bool { [.rotateLeft, .rotateRight, .createPDF, .convertImage, .removeBackground].contains(self) }

    /// Acts on the selected files, so it must not fire while the operations panel has the keyboard.
    var actsOnFiles: Bool {
        [.open, .openInTab, .openWith, .preview, .info, .lock, .putBack, .deleteForGood, .newFile, .newFolder, .rename, .duplicate, .copyOther, .moveOther, .copyTo, .moveTo, .pasteMove, .trash, .mark, .invert, .extract, .compress, .folderSizes, .allSizes].contains(self) || isQuickAction
    }

    /// Would change what's inside an archive, which can only be read.
    /// Makes no sense in the Trash, where things are put back or deleted.
    var isBlockedInTrash: Bool { [.newFolder, .newFile, .rename, .duplicate, .pasteMove, .extract, .compress, .lock].contains(self) || isQuickAction }
    var changesFolder: Bool { [.lock, .newFile, .newFolder, .rename, .duplicate, .moveOther, .moveTo, .pasteMove, .trash, .compress].contains(self) || isQuickAction }
}
