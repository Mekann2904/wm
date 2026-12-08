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
        dependencies: ["WmCore", "WmSelfTests"],
        path: "plugins/\(directory)"
    )
}

let package = Package(
    name: "wm",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "wm", targets: ["WmCLI"]),
        .executable(name: "wm-diagnostics", targets: ["wm-diagnostics"]),
    ],
    targets: [
        .target(
            name: "WmCore",
            swiftSettings: [.unsafeFlags(["-enable-testing"])]
        ),
        .target(name: "WmSelfTests", dependencies: ["WmCore"]),
        .executableTarget(
            name: "WmCLI",
            dependencies: ["WmCore", "WmSelfTests"] + plugins.map { .target(name: $0) },
            path: "Sources/CLI"
        ),
        .testTarget(
            name: "WmCoreTests",
            dependencies: ["WmCore", "WmSelfTests"],
            path: "tests/WmCoreTests"
        ),
        .executableTarget(
            name: "wm-diagnostics",
            dependencies: ["WmCore", "WmSelfTests"] + plugins.map { .target(name: $0) },
            path: "tests",
            exclude: ["WmCoreTests", "RuntimeLatencyMonitor.swift", "pan-bleed.swift", "grid-off-focus.swift", "ring-drag-capture.swift"]
        ),
    ] + pluginTargets
)
