// swift-tools-version: 6.0
import PackageDescription
// The XPC contract between the app, the command line tool, the daemon and the system extensions: every message type, the
// one wire coder, the request versions, the typed failures and the service names (`PolicyWire`), and the agent-role client
// (`AgentClient`). The server (listeners, coordinator, stores) is `PolicyService`, which depends on this package.
let package = Package(
    name: "PolicyWire", platforms: [.macOS(.v15)],
    products: [
        .library(name: "PolicyWire", targets: ["PolicyWire"]), .library(name: "AgentClient", targets: ["AgentClient"]),
        // Fixed values for golden files, shared with the PolicyService tests. Never linked into a product that ships.
        .library(name: "PolicyWireTestSupport", targets: ["PolicyWireTestSupport"])
    ],
    dependencies: [.package(path: "../policy-core"), .package(path: "../process-identity"), .package(path: "../ports")],
    targets: [
        .target(
            name: "PolicyWire",
            dependencies: [
                .product(name: "PolicyCore", package: "policy-core"), .product(name: "ProcessIdentityBoundary", package: "process-identity")
            ]),
        .target(
            name: "AgentClient",
            dependencies: [
                "PolicyWire", .product(name: "PolicyCore", package: "policy-core"), .product(name: "ProcessIdentityBoundary", package: "process-identity")
            ]),
        .target(
            name: "PolicyWireTestSupport",
            dependencies: [
                "PolicyWire", .product(name: "PolicyCore", package: "policy-core"), .product(name: "ProcessIdentityBoundary", package: "process-identity")
            ]),
        .testTarget(
            name: "PolicyWireTests",
            dependencies: [
                "PolicyWire", "PolicyWireTestSupport", .product(name: "PolicyCore", package: "policy-core"),
                .product(name: "ProcessIdentityBoundary", package: "process-identity"), .product(name: "SharedTestSupport", package: "ports")
            ]),
        .testTarget(
            name: "AgentClientTests",
            dependencies: [
                "AgentClient", "PolicyWire", .product(name: "PolicyCore", package: "policy-core"),
                .product(name: "ProcessIdentityBoundary", package: "process-identity"),
                .product(name: "SharedTestSupport", package: "ports")
            ])
    ]
)
