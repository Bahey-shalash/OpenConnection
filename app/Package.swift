// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "OpenConnectionApp", platforms: [.macOS(.v15)],
    products: [
        .library(name: "OpenConnectionKit", targets: ["OpenConnectionKit"]), .executable(name: "OpenConnectionApp", targets: ["OpenConnectionApp"])
    ],
    dependencies: [
        .package(path: "../clone"), .package(path: "../wire"), .package(path: "../service"), .package(path: "../identity"), .package(path: "../monitor"),
        .package(path: "../updater"), .package(path: "../geo"), .package(path: "../ports")
    ],
    targets: [
        // Models (view models, stores, protocols) and SwiftUI views. Kept out of the executable so the tests can reach them. The service is
        // reached through the wire package's `AgentClient`; only the tests link `PolicyService`, to run a real one.
        .target(
            name: "OpenConnectionKit",
            dependencies: [
                .product(name: "AgentClient", package: "wire"), .product(name: "PolicyWire", package: "wire"), .product(name: "PolicyCore", package: "clone"),
                .product(name: "TrafficStats", package: "monitor"), .product(name: "ProcessIdentityBoundary", package: "identity"),
                .product(name: "OpenConnectionUpdater", package: "updater"),
                .product(name: "GeoLookup", package: "geo"), .product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports")
            ]),
        .executableTarget(
            name: "OpenConnectionApp",
            dependencies: ["OpenConnectionKit", .product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports")]),
        .testTarget(
            name: "OpenConnectionKitTests",
            dependencies: [
                "OpenConnectionKit", .product(name: "AgentClient", package: "wire"), .product(name: "PolicyWire", package: "wire"),
                .product(name: "PolicyCore", package: "clone"), .product(name: "PolicyService", package: "service"),
                .product(name: "PolicyServiceTestSupport", package: "service"), .product(name: "ProcessIdentityBoundary", package: "identity"),
                .product(name: "TrafficStats", package: "monitor"), .product(name: "OpenConnectionUpdater", package: "updater"),
                .product(name: "GeoLookup", package: "geo"), .product(name: "Clocks", package: "ports"),
                .product(name: "FileSystemPort", package: "ports"), .product(name: "PortsTestSupport", package: "ports"),
                .product(name: "SharedTestSupport", package: "ports")
            ])
    ]
)
