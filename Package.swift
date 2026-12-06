// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Snag",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Snag", targets: ["Snag"]),
        // Sparkle, wrapped. The app doesn't link it: a released app loads this library at run time
        // (Updater.swift), so `Snag --mcp`, `swift run`, the tests and the renders never load Sparkle.
        // scripts/build-app.sh puts it in Contents/Frameworks.
        .library(name: "SnagUpdates", type: .dynamic, targets: ["SnagUpdates"]),
    ],
    dependencies: [
        // The one third-party dependency: in-app updates.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    ],
    targets: [
        // Pure logic: models, the prompt, the Claude Code call, simulator capture. No SwiftUI. Tested.
        .target(name: "SnagCore", path: "Sources/SnagCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "Snag", dependencies: ["SnagCore"], path: "Sources/Snag", swiftSettings: [.swiftLanguageMode(.v5)]),
        // Talks to Sparkle and nothing else of ours; the app reaches it through a small C interface.
        .target(name: "SnagUpdates", dependencies: [.product(name: "Sparkle", package: "Sparkle")],
                path: "Sources/SnagUpdates", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "SnagCoreTests", dependencies: ["SnagCore"], path: "Tests/SnagCoreTests", swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
