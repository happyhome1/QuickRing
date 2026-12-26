// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "QuickRing",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "QuickRing", targets: ["QuickRing"])],
    targets: [
        .target(name: "QuickRingCore", path: "Core"),
        .target(name: "QuickRingLark", dependencies: ["QuickRingCore"], path: "Integrations/Lark"),
        .executableTarget(
            name: "QuickRingFeishu", dependencies: ["QuickRingCore", "QuickRingLark"], path: "FeishuService"),
        .executableTarget(name: "QuickRing", dependencies: ["QuickRingCore"], path: "AppHost"),
        // Runs on a Command Line Tools install as well as Xcode. No XCTest runtime required.
        .executableTarget(
            name: "QuickRingChecks", dependencies: ["QuickRingCore", "QuickRingLark"], path: "Tests/Core"),
    ]
)
