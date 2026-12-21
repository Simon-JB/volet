// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "FastFinder",
    platforms: [.macOS(.v14)],
    targets: [
        // File engine: no UI, fully testable.
        .target(name: "FastFinderCore", dependencies: ["CArchive"]),
        // Declarations for the archive library that ships with macOS.
        .target(name: "CArchive", linkerSettings: [.linkedLibrary("archive")]),
        // AppKit interface.
        .executableTarget(name: "FastFinder", dependencies: ["FastFinderCore"]),
        .testTarget(name: "FastFinderCoreTests", dependencies: ["FastFinderCore"]),
    ]
)
