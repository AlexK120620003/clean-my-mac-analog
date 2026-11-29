// swift-tools-version: 6.0
// Root package: builds the app executable and the CLI with plain SwiftPM (works with
// Command Line Tools only). `scripts/build-app.sh` wraps the executable into CleanAnalog.app.
// When full Xcode is installed, `xcodegen` + project.yml produce an Xcode project from the same sources.
import PackageDescription

let package = Package(
    name: "CleanAnalog",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "CleanAnalog", targets: ["CleanAnalog"]),
        .executable(name: "cleanctl", targets: ["cleanctl"]),
    ],
    dependencies: [
        .package(path: "Packages/CleanCoreKit"),
        .package(path: "Packages/CleanMacKit"),
        .package(path: "Packages/CleanUI"),
    ],
    targets: [
        .executableTarget(
            name: "CleanAnalog",
            dependencies: [
                .product(name: "CleanCoreKit", package: "CleanCoreKit"),
                .product(name: "CleanMacKit", package: "CleanMacKit"),
                .product(name: "CleanUI", package: "CleanUI"),
            ],
            path: "App/Sources"
        ),
        .executableTarget(
            name: "cleanctl",
            dependencies: [
                .product(name: "CleanCoreKit", package: "CleanCoreKit"),
                .product(name: "CleanMacKit", package: "CleanMacKit"),
            ],
            path: "Tools/cleanctl"
        ),
    ]
)
