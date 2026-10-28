// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenConnectionUpdater",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "OpenConnectionUpdater", targets: ["OpenConnectionUpdater"]),
        .executable(name: "make-appcast", targets: ["make-appcast"])
    ],
    targets: [
        .target(name: "OpenConnectionUpdater", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "make-appcast", dependencies: ["OpenConnectionUpdater"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "OpenConnectionUpdaterTests", dependencies: ["OpenConnectionUpdater"], swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)
