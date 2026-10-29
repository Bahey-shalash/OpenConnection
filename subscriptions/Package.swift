// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SubscriptionUpdater",
    platforms: [.macOS(.v15)],
    products: [.library(name: "SubscriptionUpdater", targets: ["SubscriptionUpdater"])],
    dependencies: [.package(path: "../clone"), .package(path: "../ports")],
    targets: [
        .target(
            name: "SubscriptionUpdater",
            dependencies: [
                .product(name: "PolicyCore", package: "clone"), .product(name: "Clocks", package: "ports"),
                .product(name: "FileSystemPort", package: "ports"), .product(name: "HTTPTransport", package: "ports")
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(
            name: "SubscriptionUpdaterTests",
            dependencies: [
                "SubscriptionUpdater", .product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports"),
                .product(name: "HTTPTransport", package: "ports"), .product(name: "PortsTestSupport", package: "ports")
            ],
            swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)
