// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SubscriptionUpdater",
    platforms: [.macOS(.v15)],
    products: [.library(name: "SubscriptionUpdater", targets: ["SubscriptionUpdater"])],
    dependencies: [.package(path: "../clone")],
    targets: [
        .target(name: "SubscriptionUpdater", dependencies: [.product(name: "PolicyCore", package: "clone")], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "SubscriptionUpdaterTests", dependencies: ["SubscriptionUpdater"], swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)
