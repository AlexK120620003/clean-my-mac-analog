// swift-tools-version: 6.0
// Design system: tokens (colors, type, spacing, radii) and shared SwiftUI components.
import PackageDescription

let package = Package(
    name: "CleanUI",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CleanUI", targets: ["CleanUI"]),
    ],
    dependencies: [
        .package(path: "../CleanCoreKit"),
    ],
    targets: [
        .target(name: "CleanUI", dependencies: ["CleanCoreKit"]),
    ]
)
