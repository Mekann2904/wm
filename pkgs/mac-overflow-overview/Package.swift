// swift-tools-version:5.9
import Foundation
import PackageDescription

let pluginsRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("plugins")
let directories = (try? FileManager.default.contentsOfDirectory(atPath: pluginsRoot.path)) ?? []
let plugins = directories
    .filter { name in
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: pluginsRoot.appendingPathComponent(name).path, isDirectory: &directory)
            && directory.boolValue
    }
    .sorted()

let pluginTargets: [Target] = plugins.map { directory in
    .target(
        name: directory,
        dependencies: ["OverflowKit", "OverflowSelfTests"],
        path: "plugins/\(directory)"
    )
}

let package = Package(
    name: "mac-overflow-overview",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "OverflowKit",
            swiftSettings: [.unsafeFlags(["-enable-testing"])]
        ),
        .target(name: "OverflowSelfTests", dependencies: ["OverflowKit"]),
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
        .executableTarget(
            name: "overflow-diagnostics",
            dependencies: ["OverflowKit", "OverflowSelfTests"] + plugins.map { .target(name: $0) },
            path: "tests",
            exclude: ["OverflowKitTests", "RuntimeLatencyMonitor.swift"]
        ),
    ] + pluginTargets
)
