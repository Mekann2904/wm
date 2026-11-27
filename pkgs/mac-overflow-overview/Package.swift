// swift-tools-version:5.9
import Foundation
import PackageDescription

let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Sources")
let directories = (try? FileManager.default.contentsOfDirectory(atPath: sources.path)) ?? []
let plugins = directories.filter { $0.hasPrefix("Plugin") }.sorted()

let pluginTargets: [Target] = plugins.map { directory in
    .target(
        name: directory,
        dependencies: ["OverflowKit", "OverflowSelfTests"],
        path: "Sources/\(directory)",
        swiftSettings: [.unsafeFlags(["-enable-testing"])]
    )
}

let package = Package(
    name: "mac-overflow-overview",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "OverflowKit",
            path: "Sources",
            exclude: ["CLI", "SelfTests"] + plugins,
            swiftSettings: [.unsafeFlags(["-enable-testing"])]
        ),
        .target(name: "OverflowSelfTests", dependencies: ["OverflowKit"], path: "Sources/SelfTests"),
        .executableTarget(
            name: "mac-overflow-overview",
            dependencies: ["OverflowKit", "OverflowSelfTests"] + plugins.map { .target(name: $0) },
            path: "Sources/CLI"
        ),
        .testTarget(
            name: "OverflowKitTests",
            dependencies: ["OverflowKit", "OverflowSelfTests"],
            path: "tests/OverflowKitTests"
        ),
    ] + pluginTargets
)
