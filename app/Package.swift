// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "OpenConnectionApp", platforms: [.macOS(.v15)],
    products: [
        .library(name: "AgentClient", targets: ["AgentClient"]), .library(name: "OpenConnectionKit", targets: ["OpenConnectionKit"]),
        .executable(name: "OpenConnectionApp", targets: ["OpenConnectionApp"])
    ],
    dependencies: [
        .package(path: "../clone"), .package(path: "../service"), .package(path: "../identity"), .package(path: "../monitor"), .package(path: "../updater"),
        .package(path: "../geo")
    ],
    targets: [
        .target(
            name: "AgentClient",
            dependencies: [
                .product(name: "PolicyService", package: "service"), .product(name: "PolicyCore", package: "clone"),
                .product(name: "ProcessIdentityBoundary", package: "identity"), .product(name: "ConnectionHistory", package: "monitor")
            ]),
        // Models (view models, stores, protocols) and SwiftUI views. Kept out of the executable so XCTest can reach them.
        .target(
            name: "OpenConnectionKit",
            dependencies: [
                "AgentClient", .product(name: "PolicyCore", package: "clone"), .product(name: "PolicyService", package: "service"),
                .product(name: "ConnectionHistory", package: "monitor"), .product(name: "TrafficStats", package: "monitor"),
                .product(name: "ProcessIdentityBoundary", package: "identity"), .product(name: "OpenConnectionUpdater", package: "updater"),
                .product(name: "GeoLookup", package: "geo")
            ]),
        .executableTarget(name: "OpenConnectionApp", dependencies: ["OpenConnectionKit"]),
        .testTarget(
            name: "AgentClientTests",
            dependencies: [
                "AgentClient", .product(name: "PolicyService", package: "service"), .product(name: "PolicyCore", package: "clone"),
                .product(name: "ProcessIdentityBoundary", package: "identity")
            ]),
        .testTarget(
            name: "OpenConnectionKitTests",
            dependencies: [
                "OpenConnectionKit", "AgentClient", .product(name: "PolicyCore", package: "clone"), .product(name: "ConnectionHistory", package: "monitor"),
                .product(name: "PolicyService", package: "service"), .product(name: "ProcessIdentityBoundary", package: "identity"),
                .product(name: "TrafficStats", package: "monitor"), .product(name: "OpenConnectionUpdater", package: "updater"),
                .product(name: "GeoLookup", package: "geo")
            ])
    ]
)
