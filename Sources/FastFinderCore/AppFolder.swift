import Foundation

public enum AppFolder {
    /// Where the app keeps a folder of its own, brought over from the name it had before.
    /// Stays with the old one while `inUse`, or if it can't be moved, so nothing is ever lost or split in two.
    public static func adopt(_ old: String, as new: String, inUse: Bool) -> String {
        guard !Paths.exists(new), Paths.exists(old) else { return new }
        if inUse { return old }
        try? FileManager.default.createDirectory(atPath: Paths.parent(new), withIntermediateDirectories: true)
        return rename(old, new) == 0 ? new : old
    }
}
