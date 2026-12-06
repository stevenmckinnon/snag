// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Snag",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Snag", targets: ["Snag"])],
    targets: [
        // Pure logic: models, the prompt, the Claude Code call, simulator capture. No SwiftUI. Tested.
        .target(name: "SnagCore", path: "Sources/SnagCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "Snag", dependencies: ["SnagCore"], path: "Sources/Snag", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "SnagCoreTests", dependencies: ["SnagCore"], path: "Tests/SnagCoreTests", swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
