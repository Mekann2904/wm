// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "mac-overflow-overview",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "OverflowKit",
            path: "Sources",
            exclude: ["CLI", "SelfTests"],
            swiftSettings: [.unsafeFlags(["-enable-testing"])]
        ),
        .target(name: "OverflowSelfTests", dependencies: ["OverflowKit"], path: "Sources/SelfTests"),
        .executableTarget(
            name: "mac-overflow-overview",
            dependencies: ["OverflowKit", "OverflowSelfTests"],
            path: "Sources/CLI"
        ),
        .testTarget(
            name: "OverflowKitTests",
            dependencies: ["OverflowKit", "OverflowSelfTests"],
            path: "Tests/OverflowKitTests"
        ),
    ]
)
