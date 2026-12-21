import AppKit
import UniformTypeIdentifiers

/// Standing in for Finder: which app opens folders, and which one answers "Show in Finder".
enum DefaultManager {
    private static let finder = "com.apple.finder"
    /// Undocumented but long-standing: the app that `activateFileViewerSelecting` talks to.
    private static let viewerKey = "NSFileViewer"

    static var isDefault: Bool {
        guard let id = Bundle.main.bundleIdentifier, let app = NSWorkspace.shared.urlForApplication(toOpen: .folder) else { return false }
        return Bundle(url: app)?.bundleIdentifier == id
    }

    /// Makes this app the default, or hands folders back to Finder.
    static func set(_ on: Bool, done: @escaping (Error?) -> Void) {
        guard let id = Bundle.main.bundleIdentifier, let app = on ? Bundle.main.bundleURL : NSWorkspace.shared.urlForApplication(withBundleIdentifier: finder) else {
            done(CocoaError(.fileNoSuchFile))
            return
        }
        NSWorkspace.shared.setDefaultApplication(at: app, toOpen: .folder) { error in
            DispatchQueue.main.async {
                if error == nil {
                    // No value at all means Finder.
                    CFPreferencesSetValue(viewerKey as CFString, on ? id as CFString : nil, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                    CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                }
                done(error)
            }
        }
    }

    /// Shows items in Finder itself, even while this app is the default.
    static func showInFinder(_ paths: [String]) {
        // This app's own setting wins over the system-wide one.
        UserDefaults.standard.set(finder, forKey: viewerKey)
        NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
    }
}
