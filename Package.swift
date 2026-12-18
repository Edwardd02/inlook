// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "inlook",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "inlook", targets: ["inlook"]),
        .executable(name: "inlook-mcp", targets: ["inlook-mcp"]),
    ],
    targets: [
        .target(
            name: "CSMTP",
            linkerSettings: [.linkedLibrary("curl")]
        ),
        // Shared by the app and the stdio helper: socket path, line framing, peer checks (spec 008).
        .target(name: "InlookBridge"),
        .executableTarget(
            name: "inlook-mcp",
            dependencies: ["InlookBridge"],
            path: "Sources/inlook-mcp"
        ),
        .target(
            name: "MyMailCore",
            dependencies: ["CSMTP", "InlookBridge"],
            path: "Sources/MyMailCore",
            resources: [.process("Resources")],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "inlook",
            dependencies: ["MyMailCore"],
            path: "Sources/inlook"
        ),
        .testTarget(name: "InlookTests", dependencies: ["inlook"]),
        .testTarget(name: "InlookBridgeTests", dependencies: ["InlookBridge", "inlook-mcp"]),
        .testTarget(
            name: "MyMailCoreTests",
            dependencies: ["MyMailCore"],
            path: "Tests/MyMailCoreTests",
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
