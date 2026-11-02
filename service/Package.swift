// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "OpenConnectionService", platforms: [.macOS(.v15)],
    products: [
        .library(name: "PolicyService", targets: ["PolicyService"]), .library(name: "PolicyServiceTestSupport", targets: ["PolicyServiceTestSupport"])
    ],
    dependencies: [
        .package(path: "../wire"), .package(path: "../clone"), .package(path: "../identity"), .package(path: "../monitor"), .package(path: "../ports")
    ],
    targets: [
        .target(
            name: "PolicyService",
            dependencies: [
                .product(name: "PolicyWire", package: "wire"), .product(name: "PolicyCore", package: "clone"),
                .product(name: "ProcessIdentityBoundary", package: "identity"), .product(name: "TrafficStats", package: "monitor"),
                .product(name: "Clocks", package: "ports"),
                .product(name: "FileSystemPort", package: "ports"), .product(name: "GroupMembershipPort", package: "ports")
            ]),
        // `TrustedFlowResolver.resolve`; the client packages' tests import it to run a real service and resolve their own token.
        .target(
            name: "PolicyServiceTestSupport", dependencies: ["PolicyService"]),
        .testTarget(
            name: "PolicyServiceTests",
            dependencies: [
                "PolicyService", "PolicyServiceTestSupport", .product(name: "PolicyWire", package: "wire"),
                .product(name: "PolicyWireTestSupport", package: "wire"),
                .product(name: "PolicyCore", package: "clone"), .product(name: "ProcessIdentityBoundary", package: "identity"),
                .product(name: "ProcessIdentityTestSupport", package: "identity"), .product(name: "TrafficStats", package: "monitor"),
                .product(name: "TrafficStatsTestSupport", package: "monitor"),
                .product(name: "Clocks", package: "ports"),
                .product(name: "FileSystemPort", package: "ports"), .product(name: "GroupMembershipPort", package: "ports"),
                .product(name: "PortsTestSupport", package: "ports"), .product(name: "SharedTestSupport", package: "ports")
            ])
    ])
