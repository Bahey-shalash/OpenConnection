// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "PolicyService", platforms: [.macOS(.v15)],
    products: [
        .library(name: "PolicyService", targets: ["PolicyService"]), .library(name: "PolicyServiceTestSupport", targets: ["PolicyServiceTestSupport"])
    ],
    dependencies: [
        .package(path: "../policy-wire"), .package(path: "../policy-core"), .package(path: "../process-identity"), .package(path: "../traffic-stats"),
        .package(path: "../ports")
    ],
    targets: [
        .target(
            name: "PolicyService",
            dependencies: [
                .product(name: "PolicyWire", package: "policy-wire"), .product(name: "PolicyCore", package: "policy-core"),
                .product(name: "ProcessIdentityBoundary", package: "process-identity"), .product(name: "TrafficStats", package: "traffic-stats"),
                .product(name: "Clocks", package: "ports"),
                .product(name: "FileSystemPort", package: "ports"), .product(name: "GroupMembershipPort", package: "ports")
            ]),
        // `TrustedFlowResolver.resolve`; the client packages' tests import it to run a real service and resolve their own token.
        .target(
            name: "PolicyServiceTestSupport", dependencies: ["PolicyService"]),
        .testTarget(
            name: "PolicyServiceTests",
            dependencies: [
                "PolicyService", "PolicyServiceTestSupport", .product(name: "PolicyWire", package: "policy-wire"),
                .product(name: "PolicyWireTestSupport", package: "policy-wire"),
                .product(name: "PolicyCore", package: "policy-core"), .product(name: "ProcessIdentityBoundary", package: "process-identity"),
                .product(name: "ProcessIdentityTestSupport", package: "process-identity"), .product(name: "TrafficStats", package: "traffic-stats"),
                .product(name: "TrafficStatsTestSupport", package: "traffic-stats"),
                .product(name: "Clocks", package: "ports"),
                .product(name: "FileSystemPort", package: "ports"), .product(name: "GroupMembershipPort", package: "ports"),
                .product(name: "PortsTestSupport", package: "ports"), .product(name: "SharedTestSupport", package: "ports")
            ])
    ])
