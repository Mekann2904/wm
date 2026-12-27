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

/// Whether a Swift file under `directory`, outside `excluding`, names `module` in an import line.
func imports(_ module: String, under directory: URL, excluding: String? = nil) -> Bool {
    guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else { return false }
    for case let file as URL in files where file.pathExtension == "swift" {
        if let excluded = excluding, file.path.contains("/\(excluded)/") { continue }
        if let text = try? String(contentsOf: file, encoding: .utf8),
           text.split(separator: "\n").contains(where: { $0.trimmingCharacters(in: .whitespaces) == "import \(module)" }) {
            return true
        }
    }
    return false
}

func hasSuite(_ name: String, under root: URL) -> Bool {
    var directory: ObjCBool = false
    return FileManager.default.fileExists(atPath: root.appendingPathComponent("\(name)/Tests").path, isDirectory: &directory)
        && directory.boolValue
}

// A product target is built with testing enabled so that its own suite reaches its internals.
func targets(_ name: String, directory: String, under root: String) -> [Target] {
    let folder = URL(fileURLWithPath: root).appendingPathComponent(directory)
    // The widget module is a dependency of each half whose files import it.
    let widgets = imports("WmWidgets", under: folder, excluding: "Tests")
    let suite = hasSuite(directory, under: URL(fileURLWithPath: root))
    var targets: [Target] = [
        .target(
            name: name,
            dependencies: ["WmCore"] + (widgets ? ["WmWidgets"] : []),
            path: "\(root)/\(directory)",
            exclude: suite ? ["plugin.json", "Tests"] : ["plugin.json"],
            swiftSettings: [.unsafeFlags(["-enable-testing"])]
        )
    ]
    if suite {
        targets.append(
            .target(
                name: "\(name)Tests",
                dependencies: [.target(name: name), "WmSelfTests"]
                    + (imports("WmWidgets", under: folder.appendingPathComponent("Tests")) ? ["WmWidgets"] : []),
                path: "\(root)/\(directory)/Tests"
            )
        )
    }
    return targets
}

let pluginTargets: [Target] = plugins.flatMap { targets($0, directory: $0, under: "plugins") }
let fixtureTargets: [Target] = targets("Fixture", directory: "fixture-plugin", under: "tests")

let testScripts = (try FileManager.default.contentsOfDirectory(
    atPath: pluginsRoot.deletingLastPathComponent().appendingPathComponent("tests").path
)).filter { $0.hasSuffix(".sh") || $0.hasSuffix(".nix") }

let package = Package(
    name: "wm",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "wm", targets: ["WmCLI"]),
        .executable(name: "wm-diagnostics", targets: ["wm-diagnostics"]),
    ],
    targets: [
        .target(name: "WmCore"),
        .target(name: "WmKernel", dependencies: ["WmCore"]),
        .target(name: "WmDarwin", dependencies: ["WmCore", "WmKernel"]),
        .target(name: "WmRuntime", dependencies: ["WmCore", "WmKernel", "WmDarwin"]),
        .target(name: "WmBarHost", dependencies: ["WmCore"]),
        .target(name: "WmWidgets", dependencies: ["WmCore"]),
        .target(name: "WmSelfTests", dependencies: ["WmCore", "WmWidgets", "WmKernel", "WmBarHost", "WmRuntime", "WmDarwin"]),
        .executableTarget(
            name: "WmCLI",
            dependencies: ["WmCore", "WmKernel", "WmDarwin", "WmRuntime", "WmBarHost"] + plugins.map { .target(name: $0) },
            path: "Sources/CLI"
        ),
        .testTarget(
            name: "WmCoreTests",
            dependencies: ["WmCore", "WmKernel", "WmSelfTests"],
            path: "tests/WmCoreTests"
        ),
        .executableTarget(
            name: "wm-diagnostics",
            dependencies: ["WmCore", "WmKernel", "WmDarwin", "WmSelfTests"]
                + pluginTargets.map { .target(name: $0.name) }
                + ["Fixture", "FixtureTests"],
            path: "tests",
            exclude: [
                "WmCoreTests", "fixture-plugin", "RuntimeLatencyMonitor.swift", "pan-bleed.swift",
                "grid-off-focus.swift", "ring-drag-capture.swift",
            ] + testScripts
        ),
    ] + pluginTargets + fixtureTargets
)
