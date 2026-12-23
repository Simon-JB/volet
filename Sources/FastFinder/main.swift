import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var browser: Browser!
    /// Items that arrive before the window exists, when opening them starts the app.
    private var waiting: [String] = []

    /// Folders to open and files to show. macOS sends both the same way.
    func application(_ application: NSApplication, open urls: [URL]) {
        let paths = urls.filter(\.isFileURL).map(\.path)
        if let browser { browser.receive(paths) } else { waiting += paths }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if let dark = ProcessInfo.processInfo.environment["FF_DARK"] { NSApp.appearance = NSAppearance(named: dark == "0" ? .aqua : .darkAqua) }
        #endif
        #if BENCH
        Bench.mark("didFinishLaunching")
        #endif
        NSApp.mainMenu = buildMenu()
        #if BENCH
        Bench.mark("menu")
        #endif
        browser = Browser()
        #if BENCH
        Bench.mark("browser")
        #endif
        browser.showWindow(nil)
        #if BENCH
        Bench.mark("window")
        #endif
        NSApp.activate()
        if !waiting.isEmpty { browser.receive(waiting); waiting = [] }
        #if BENCH
        RunLoop.main.add(Timer(timeInterval: 0, repeats: false) { _ in Bench.run(self.browser) }, forMode: .common)
        #endif
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.browser.handle(e) == true ? nil : e }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard browser.hasUnfinishedFiles else { return .terminateNow }
        browser.askToQuit()
        return .terminateCancel
    }
    func applicationWillTerminate(_ notification: Notification) { browser.shutDown() }

    @objc private func performAction(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let a = Action(rawValue: raw) { browser.perform(a) }
    }
    @objc private func goToPin(_ sender: NSMenuItem) { browser.goToPin(sender.tag) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(goToPin(_:)) { return !browser.isTyping }
        if let raw = item.representedObject as? String, let a = Action(rawValue: raw) {
            if a == .makeDefault { item.state = DefaultManager.isDefault ? .on : .off }
            if a == .hidden { item.state = Store.shared.state.showHidden ? .on : .off }
            if a == .sidebar { item.state = Store.shared.state.showSidebar == true ? .on : .off }
            if a == .foldersFirst { item.state = Store.shared.state.foldersFirst != false ? .on : .off }
            if let mode = a.viewMode { item.state = Store.shared.view(browser.active.path).mode == mode ? .on : .off }
            return browser.isAvailable(a)
        }
        return true
    }

    private func buildMenu() -> NSMenu {
        let main = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let item = NSMenuItem(), m = NSMenu(title: title)
            item.submenu = m
            main.addItem(item)
            return m
        }
        let app = menu("Volet")
        app.addItem(withTitle: "About Volet", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        var menus: [String: NSMenu] = ["App": app]
        app.addItem(.separator())
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "Services")
        app.addItem(services)
        NSApp.servicesMenu = services.submenu
        NSApp.registerServicesMenuSendTypes([.fileURL, .init("NSFilenamesPboardType")], returnTypes: [])
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Volet", action: #selector(NSApplication.hide(_:)), keyEquivalent: "")
        app.addItem(withTitle: "Quit Volet", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        for name in ["File", "Edit", "Go", "Tools", "View", "Help"] { menus[name] = menu(name) }
        let edit = menus["Edit"]!
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())

        for a in Action.allCases {
            let s = a.spec
            let item = NSMenuItem(title: s.title, action: #selector(performAction(_:)), keyEquivalent: s.key)
            item.keyEquivalentModifierMask = s.mods
            item.allowsAutomaticKeyEquivalentLocalization = false
            item.target = self
            item.representedObject = a.rawValue
            if s.menu == "App" { app.insertItem(item, at: 2) } else { menus[s.menu]!.addItem(item) }
        }
        let go = menus["Go"]!
        go.addItem(.separator())
        for i in 0..<9 {
            let item = NSMenuItem(title: "Pinned Folder \(i + 1)", action: #selector(goToPin(_:)), keyEquivalent: "\(i + 1)")
            item.target = self
            item.tag = i
            go.addItem(item)
        }
        return main
    }
}

#if BENCH
Bench.mark("main")
#endif
if CommandLine.arguments.contains(InboxHelper.argument) { InboxHelper.serve() }
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
