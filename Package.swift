// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "inlook",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "inlook", targets: ["inlook"]),
    ],
    targets: [
        .target(
            name: "CSMTP",
            linkerSettings: [.linkedLibrary("curl")]
        ),
        .target(
            name: "MyMailCore",
            dependencies: ["CSMTP"],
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
        .testTarget(
            name: "MyMailCoreTests",
            dependencies: ["MyMailCore"],
            path: "Tests/MyMailCoreTests",
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
