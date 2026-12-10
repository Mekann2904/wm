// swift-tools-version:5.9
import Foundation
import PackageDescription

// A plugin is a directory under plugins/: its product sources at the root and its suite under
// Tests/ (docs/development.md, Writing a plugin). The product `wm` links the product targets and no suite;
// a suite is a target of its own, `<Name>Tests`, that links into wm-diagnostics alone. The
// fixture plugin under tests/ is an external plugin's stand-in and gets the same two targets.
let pluginsRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("plugins")
let directories = (try? FileManager.default.contentsOfDirectory(atPath: pluginsRoot.path)) ?? []
let plugins = directories
    .filter { name in
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: pluginsRoot.appendingPathComponent(name).path, isDirectory: &directory)
            && directory.boolValue
    }
    .sorted()

func hasSuite(_ name: String, under root: URL) -> Bool {
    var directory: ObjCBool = false
    return FileManager.default.fileExists(atPath: root.appendingPathComponent("\(name)/Tests").path, isDirectory: &directory)
        && directory.boolValue
}

// A product target is built with testing enabled so that its own suite reaches its internals.
func targets(_ name: String, directory: String, under root: String) -> [Target] {
    var targets: [Target] = [
        .target(
            name: name,
            dependencies: ["WmCore"],
            path: "\(root)/\(directory)",
            exclude: ["Tests"],
            swiftSettings: [.unsafeFlags(["-enable-testing"])]
        )
    ]
    if hasSuite(directory, under: URL(fileURLWithPath: root)) {
        targets.append(
            .target(
                name: "\(name)Tests", dependencies: [.target(name: name), "WmSelfTests"], path: "\(root)/\(directory)/Tests"
            )
        )
    }
    return targets
}

let pluginTargets: [Target] = plugins.flatMap { targets($0, directory: $0, under: "plugins") }
let fixtureTargets: [Target] = targets("Fixture", directory: "fixture-plugin", under: "tests")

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
            dependencies: ["WmCore"] + plugins.map { .target(name: $0) },
            path: "Sources/CLI"
        ),
        .testTarget(
            name: "WmCoreTests",
            dependencies: ["WmCore", "WmSelfTests"],
            path: "tests/WmCoreTests"
        ),
        .executableTarget(
            name: "wm-diagnostics",
            dependencies: ["WmCore", "WmSelfTests"]
                + plugins.flatMap { name in [.target(name: name), .target(name: "\(name)Tests")] }
                + ["Fixture", "FixtureTests"],
            path: "tests",
            exclude: [
                "WmCoreTests", "fixture-plugin", "RuntimeLatencyMonitor.swift", "pan-bleed.swift",
                "grid-off-focus.swift", "ring-drag-capture.swift",
            ]
        ),
    ] + pluginTargets + fixtureTargets
)
