// swift-tools-version: 6.0
import PackageDescription
// Original command line client for the OpenConnection policy service. No swift-argument-parser: the parser is small and local.
let package = Package(
    name: "OpenConnectionCLI", platforms: [.macOS(.v15)],
    products: [.executable(name: "openconnection", targets: ["openconnection"]), .library(name: "OpenConnectionCLI", targets: ["OpenConnectionCLI"])],
    dependencies: [
        .package(path: "../app"), .package(path: "../clone"), .package(path: "../service"), .package(path: "../monitor"), .package(path: "../identity")
    ],
    targets: [
        .target(
            name: "OpenConnectionCLI",
            dependencies: [
                .product(name: "AgentClient", package: "app"), .product(name: "PolicyCore", package: "clone"),
                .product(name: "PolicyService", package: "service"), .product(name: "ConnectionHistory", package: "monitor")
            ]),
        .executableTarget(name: "openconnection", dependencies: ["OpenConnectionCLI"]),
        .testTarget(
            name: "OpenConnectionCLITests",
            dependencies: [
                "OpenConnectionCLI", .product(name: "AgentClient", package: "app"), .product(name: "PolicyCore", package: "clone"),
                .product(name: "PolicyService", package: "service"), .product(name: "ConnectionHistory", package: "monitor"),
                .product(name: "ProcessIdentityBoundary", package: "identity")
            ])
    ]
)
