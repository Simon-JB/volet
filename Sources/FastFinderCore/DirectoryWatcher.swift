import CoreServices
import Foundation

/// Reports changes to the direct contents of one folder, on the main queue.
public final class DirectoryWatcher {
    private var stream: FSEventStreamRef?
    private let target: String
    private let onChange: () -> Void

    public init(path: String, onChange: @escaping () -> Void) {
        target = Paths.real(path)
        self.onChange = onChange
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, rawPaths, flags, _ in
            guard let info else { return }
            let me = Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths = rawPaths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            let coarse = UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)
            for i in 0..<count {
                var p = String(cString: paths[i])
                if p.count > 1 && p.hasSuffix("/") { p.removeLast() }
                // The stream is recursive; ignore everything happening deeper down.
                if p == me.target || flags[i] & coarse != 0 { me.onChange(); return }
            }
        }
        stream = FSEventStreamCreate(nil, callback, &context, [target] as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.1,
                                     UInt32(kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
