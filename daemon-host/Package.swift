// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "DaemonHost", platforms: [.macOS(.v15)],
    products: [.library(name: "DaemonHost", targets: ["DaemonHost"]), .executable(name: "openconnection-daemon", targets: ["OpenConnectionDaemon"])],
    dependencies: [
        .package(path: "../policy-core"), .package(path: "../policy-wire"), .package(path: "../policy-service"), .package(path: "../traffic-stats"),
        .package(path: "../subscription-updater"),
        .package(path: "../process-identity"), .package(path: "../geo-lookup"), .package(path: "../ports")
    ],
    targets: [
        .target(
            name: "DaemonHost",
            dependencies: [
                .product(name: "PolicyCore", package: "policy-core"), .product(name: "PolicyWire", package: "policy-wire"),
                .product(name: "PolicyService", package: "policy-service"), .product(name: "TrafficStats", package: "traffic-stats"),
                .product(name: "SubscriptionUpdater", package: "subscription-updater"),
                .product(name: "GeoLookup", package: "geo-lookup"), .product(name: "ProcessIdentityBoundary", package: "process-identity"),
                .product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports"),
                .product(name: "HTTPTransport", package: "ports"), .product(name: "GroupMembershipPort", package: "ports")
            ],
            linkerSettings: [
                .linkedFramework("Security"), .linkedFramework("LocalAuthentication"), .linkedFramework("Network"), .linkedFramework("CoreWLAN"),
                .linkedFramework("SystemConfiguration")
            ]),
        // The composition root: the one place that builds the live clock, file system, HTTP transport, code-signing and group-membership adapters.
        .executableTarget(
            name: "OpenConnectionDaemon",
            dependencies: [
                "DaemonHost", .product(name: "ProcessIdentityBoundary", package: "process-identity"), .product(name: "Clocks", package: "ports"),
                .product(name: "FileSystemPort", package: "ports"), .product(name: "HTTPTransport", package: "ports"),
                .product(name: "GroupMembershipPort", package: "ports"), .product(name: "PolicyWire", package: "policy-wire")
            ]),
        .testTarget(
            name: "DaemonHostTests",
            dependencies: [
                "DaemonHost", .product(name: "PolicyCore", package: "policy-core"), .product(name: "PolicyWire", package: "policy-wire"),
                .product(name: "PolicyWireTestSupport", package: "policy-wire"), .product(name: "TrafficStatsTestSupport", package: "traffic-stats"),
                .product(name: "PolicyService", package: "policy-service"), .product(name: "TrafficStats", package: "traffic-stats"),
                .product(name: "SubscriptionUpdater", package: "subscription-updater"), .product(name: "GeoLookup", package: "geo-lookup"),
                .product(name: "ProcessIdentityBoundary", package: "process-identity"),
                .product(name: "ProcessIdentityTestSupport", package: "process-identity"), .product(name: "Clocks", package: "ports"),
                .product(name: "FileSystemPort", package: "ports"), .product(name: "HTTPTransport", package: "ports"),
                .product(name: "GroupMembershipPort", package: "ports"), .product(name: "PortsTestSupport", package: "ports"),
                .product(name: "SharedTestSupport", package: "ports")
            ])
    ])
