// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "OpenConnectionService", platforms: [.macOS(.v15)], products: [.library(name: "PolicyService", targets: ["PolicyService"])],
    dependencies: [.package(path: "../clone"), .package(path: "../identity"), .package(path: "../monitor")],
    targets: [
        .target(
            name: "PolicyService",
            dependencies: [
                .product(name: "PolicyCore", package: "clone"), .product(name: "ProcessIdentityBoundary", package: "identity"),
                .product(name: "ConnectionHistory", package: "monitor"), .product(name: "TrafficStats", package: "monitor")
            ]),
        .testTarget(
            name: "PolicyServiceTests",
            dependencies: [
                "PolicyService", .product(name: "PolicyCore", package: "clone"), .product(name: "ProcessIdentityBoundary", package: "identity"),
                .product(name: "ConnectionHistory", package: "monitor"), .product(name: "TrafficStats", package: "monitor")
            ])
    ])
