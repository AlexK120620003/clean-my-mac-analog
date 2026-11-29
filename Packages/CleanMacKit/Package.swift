// swift-tools-version: 6.0
// macOS implementations of the CleanCoreKit protocols (FileManager, NSWorkspace, IOKit, launchd, ...).
import PackageDescription

let package = Package(
    name: "CleanMacKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CleanMacKit", targets: ["CleanMacKit"]),
    ],
    dependencies: [
        .package(path: "../CleanCoreKit"),
    ],
    targets: [
        .target(name: "CleanMacKit", dependencies: ["CleanCoreKit"]),
        .testTarget(name: "CleanMacKitTests", dependencies: ["CleanMacKit", "CleanCoreKit"]),
    ]
)
