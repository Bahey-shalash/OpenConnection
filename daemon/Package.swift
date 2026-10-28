// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "OpenConnectionDaemon", platforms: [.macOS(.v15)],
    products: [.library(name: "DaemonHost", targets: ["DaemonHost"]), .executable(name: "openconnection-daemon", targets: ["OpenConnectionDaemon"])],
    dependencies: [
        .package(path: "../clone"), .package(path: "../service"), .package(path: "../monitor"), .package(path: "../subscriptions"),
        .package(path: "../identity"), .package(path: "../geo")
    ],
    targets: [
        .target(
            name: "DaemonHost",
            dependencies: [
                .product(name: "PolicyCore", package: "clone"), .product(name: "PolicyService", package: "service"),
                .product(name: "ConnectionHistory", package: "monitor"), .product(name: "TrafficStats", package: "monitor"),
                .product(name: "SubscriptionUpdater", package: "subscriptions"), .product(name: "GeoLookup", package: "geo")
            ],
            linkerSettings: [.linkedFramework("Security"), .linkedFramework("LocalAuthentication"), .linkedFramework("Network"), .linkedFramework("CoreWLAN")]),
        .executableTarget(name: "OpenConnectionDaemon", dependencies: ["DaemonHost"]),
        .testTarget(
            name: "DaemonHostTests",
            dependencies: [
                "DaemonHost", .product(name: "PolicyCore", package: "clone"), .product(name: "PolicyService", package: "service"),
                .product(name: "ConnectionHistory", package: "monitor"), .product(name: "TrafficStats", package: "monitor"),
                .product(name: "SubscriptionUpdater", package: "subscriptions"), .product(name: "GeoLookup", package: "geo"),
                .product(name: "ProcessIdentityBoundary", package: "identity")
            ])
    ])
