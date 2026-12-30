// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "OpenConnectionApp", platforms: [.macOS(.v15)],
    products: [
        .library(name: "OpenConnectionKit", targets: ["OpenConnectionKit"]), .executable(name: "OpenConnectionApp", targets: ["OpenConnectionApp"])
    ],
    dependencies: [
        .package(path: "../policy-core"), .package(path: "../policy-wire"), .package(path: "../policy-service"),
        .package(path: "../process-identity"), .package(path: "../traffic-stats"),
        .package(path: "../app-updater"), .package(path: "../geo-lookup"), .package(path: "../ports")
    ],
    targets: [
        // Models (view models, stores, protocols) and SwiftUI views. Kept out of the executable so the tests can reach them. The service is
        // reached through the wire package's `AgentClient`; only the tests link `PolicyService`, to run a real one.
        .target(
            name: "OpenConnectionKit",
            dependencies: [
                .product(name: "AgentClient", package: "policy-wire"), .product(name: "PolicyWire", package: "policy-wire"),
                .product(name: "PolicyCore", package: "policy-core"),
                .product(name: "TrafficStats", package: "traffic-stats"), .product(name: "ProcessIdentityBoundary", package: "process-identity"),
                .product(name: "OpenConnectionUpdater", package: "app-updater"),
                .product(name: "GeoLookup", package: "geo-lookup"), .product(name: "Clocks", package: "ports"),
                .product(name: "FileSystemPort", package: "ports")
            ],
            // A SwiftPM build never ships, so it always has the developer switches and the demonstration (deployment/README.md).
            swiftSettings: [.define("OPENCONNECTION_DEVELOPMENT")]),
        .executableTarget(
            name: "OpenConnectionApp",
            dependencies: ["OpenConnectionKit", .product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports")]),
        .testTarget(
            name: "OpenConnectionKitTests",
            dependencies: [
                "OpenConnectionKit", .product(name: "AgentClient", package: "policy-wire"), .product(name: "PolicyWire", package: "policy-wire"),
                .product(name: "PolicyCore", package: "policy-core"), .product(name: "PolicyService", package: "policy-service"),
                .product(name: "PolicyServiceTestSupport", package: "policy-service"), .product(name: "ProcessIdentityBoundary", package: "process-identity"),
                .product(name: "TrafficStats", package: "traffic-stats"), .product(name: "OpenConnectionUpdater", package: "app-updater"),
                .product(name: "GeoLookup", package: "geo-lookup"), .product(name: "Clocks", package: "ports"),
                .product(name: "FileSystemPort", package: "ports"), .product(name: "PortsTestSupport", package: "ports"),
                .product(name: "SharedTestSupport", package: "ports")
            ])
    ]
)
