// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "OpenConnectionService", platforms: [.macOS(.v15)], products: [.library(name: "PolicyService", targets: ["PolicyService"])],
    dependencies: [
        .package(path: "../wire"), .package(path: "../clone"), .package(path: "../identity"), .package(path: "../monitor"), .package(path: "../ports")
    ],
    targets: [
        .target(
            name: "PolicyService",
            dependencies: [
                .product(name: "PolicyWire", package: "wire"), .product(name: "PolicyCore", package: "clone"),
                .product(name: "ProcessIdentityBoundary", package: "identity"), .product(name: "ConnectionHistory", package: "monitor"),
                .product(name: "TrafficStats", package: "monitor"), .product(name: "Clocks", package: "ports"),
                .product(name: "FileSystemPort", package: "ports"), .product(name: "GroupMembershipPort", package: "ports")
            ]),
        .testTarget(
            name: "PolicyServiceTests",
            dependencies: [
                "PolicyService", .product(name: "PolicyWire", package: "wire"), .product(name: "PolicyWireTestSupport", package: "wire"),
                .product(name: "PolicyCore", package: "clone"), .product(name: "ProcessIdentityBoundary", package: "identity"),
                .product(name: "ProcessIdentityTestSupport", package: "identity"), .product(name: "ConnectionHistory", package: "monitor"),
                .product(name: "TrafficStats", package: "monitor"), .product(name: "Clocks", package: "ports"),
                .product(name: "FileSystemPort", package: "ports"), .product(name: "GroupMembershipPort", package: "ports"),
                .product(name: "PortsTestSupport", package: "ports")
            ])
    ])
