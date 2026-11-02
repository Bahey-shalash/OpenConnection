// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "OpenConnectionDaemon", platforms: [.macOS(.v15)],
    products: [.library(name: "DaemonHost", targets: ["DaemonHost"]), .executable(name: "openconnection-daemon", targets: ["OpenConnectionDaemon"])],
    dependencies: [
        .package(path: "../clone"), .package(path: "../wire"), .package(path: "../service"), .package(path: "../monitor"), .package(path: "../subscriptions"),
        .package(path: "../identity"), .package(path: "../geo"), .package(path: "../ports")
    ],
    targets: [
        .target(
            name: "DaemonHost",
            dependencies: [
                .product(name: "PolicyCore", package: "clone"), .product(name: "PolicyWire", package: "wire"),
                .product(name: "PolicyService", package: "service"), .product(name: "TrafficStats", package: "monitor"),
                .product(name: "SubscriptionUpdater", package: "subscriptions"),
                .product(name: "GeoLookup", package: "geo"), .product(name: "ProcessIdentityBoundary", package: "identity"),
                .product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports"),
                .product(name: "HTTPTransport", package: "ports"), .product(name: "GroupMembershipPort", package: "ports")
            ],
            linkerSettings: [.linkedFramework("Security"), .linkedFramework("LocalAuthentication"), .linkedFramework("Network"), .linkedFramework("CoreWLAN")]),
        // The composition root: the one place that builds the live clock, file system, HTTP transport, code-signing and group-membership adapters.
        .executableTarget(
            name: "OpenConnectionDaemon",
            dependencies: [
                "DaemonHost", .product(name: "ProcessIdentityBoundary", package: "identity"), .product(name: "Clocks", package: "ports"),
                .product(name: "FileSystemPort", package: "ports"), .product(name: "HTTPTransport", package: "ports"),
                .product(name: "GroupMembershipPort", package: "ports")
            ]),
        .testTarget(
            name: "DaemonHostTests",
            dependencies: [
                "DaemonHost", .product(name: "PolicyCore", package: "clone"), .product(name: "PolicyWire", package: "wire"),
                .product(name: "PolicyWireTestSupport", package: "wire"), .product(name: "TrafficStatsTestSupport", package: "monitor"),
                .product(name: "PolicyService", package: "service"), .product(name: "TrafficStats", package: "monitor"),
                .product(name: "SubscriptionUpdater", package: "subscriptions"), .product(name: "GeoLookup", package: "geo"),
                .product(name: "ProcessIdentityBoundary", package: "identity"), .product(name: "Clocks", package: "ports"),
                .product(name: "FileSystemPort", package: "ports"), .product(name: "HTTPTransport", package: "ports"),
                .product(name: "GroupMembershipPort", package: "ports"), .product(name: "PortsTestSupport", package: "ports"),
                .product(name: "SharedTestSupport", package: "ports")
            ])
    ])
