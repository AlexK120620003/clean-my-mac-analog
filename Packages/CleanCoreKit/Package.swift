// swift-tools-version: 6.0
// Pure logic, no AppKit/SwiftUI. Must build and test on Linux with `swift test`.
import PackageDescription

let package = Package(
    name: "CleanCoreKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CleanCoreKit", targets: ["CleanCoreKit"]),
    ],
    targets: [
        .target(
            name: "CleanCoreKit",
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "CleanCoreKitTests",
            dependencies: ["CleanCoreKit"]
        ),
    ]
)
