// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SubscriptionUpdater",
    platforms: [.macOS(.v15)],
    products: [.library(name: "SubscriptionUpdater", targets: ["SubscriptionUpdater"])],
    dependencies: [.package(path: "../policy-core"), .package(path: "../ports")],
    targets: [
        .target(
            name: "SubscriptionUpdater",
            dependencies: [
                .product(name: "PolicyCore", package: "policy-core"), .product(name: "Clocks", package: "ports"),
                .product(name: "FileSystemPort", package: "ports"), .product(name: "HTTPTransport", package: "ports")
            ]),
        .testTarget(
            name: "SubscriptionUpdaterTests",
            dependencies: [
                "SubscriptionUpdater", .product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports"),
                .product(name: "HTTPTransport", package: "ports"), .product(name: "PortsTestSupport", package: "ports"),
                .product(name: "SharedTestSupport", package: "ports")
            ])
    ]
)
