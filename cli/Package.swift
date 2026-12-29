// swift-tools-version: 6.0
import PackageDescription
// Original command line client for the OpenConnection policy service. No swift-argument-parser: the parser is small and local.
// The client and the messages come from the wire package; the tests also run the real service, so only they depend on it.
let package = Package(
    name: "OpenConnectionCLI", platforms: [.macOS(.v15)],
    products: [.executable(name: "openconnection", targets: ["openconnection"]), .library(name: "OpenConnectionCLI", targets: ["OpenConnectionCLI"])],
    dependencies: [
        .package(path: "../policy-wire"), .package(path: "../policy-core"), .package(path: "../policy-service"), .package(path: "../traffic-stats"),
        .package(path: "../process-identity"),
        .package(path: "../ports")
    ],
    targets: [
        .target(
            name: "OpenConnectionCLI",
            dependencies: [
                .product(name: "AgentClient", package: "policy-wire"), .product(name: "PolicyWire", package: "policy-wire"),
                .product(name: "PolicyCore", package: "policy-core"), .product(name: "TrafficStats", package: "traffic-stats"),
                .product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports")
            ]),
        .executableTarget(name: "openconnection", dependencies: ["OpenConnectionCLI", .product(name: "Clocks", package: "ports")]),
        .testTarget(
            name: "OpenConnectionCLITests",
            dependencies: [
                "OpenConnectionCLI", .product(name: "AgentClient", package: "policy-wire"), .product(name: "PolicyWire", package: "policy-wire"),
                .product(name: "PolicyCore", package: "policy-core"), .product(name: "PolicyService", package: "policy-service"),
                .product(name: "PolicyServiceTestSupport", package: "policy-service"), .product(name: "ProcessIdentityBoundary", package: "process-identity"),
                .product(name: "Clocks", package: "ports"), .product(name: "PortsTestSupport", package: "ports"),
                .product(name: "SharedTestSupport", package: "ports")
            ])
    ]
)
