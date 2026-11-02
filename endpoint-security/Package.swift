// swift-tools-version: 6.0
import PackageDescription
// Source of the Endpoint Security system extension (everything except its entry point, deployment/Sources/EndpointSecurityMain.swift).
// The extension cannot run without the com.apple.developer.endpoint-security.client entitlement; the tests use a fake event source
// and synthesised es_message_t structures. The deployment project compiles these same files directly into the extension target.
let package = Package(
    name: "EndpointSecurityPlatform", platforms: [.macOS("15.4")],
    products: [.library(name: "EndpointSecurityPlatform", targets: ["EndpointSecurityPlatform"])],
    dependencies: [
        .package(path: "../policy-wire"), .package(path: "../policy-service"), .package(path: "../policy-core"),
        .package(path: "../process-identity"), .package(path: "../traffic-stats"),
        .package(path: "../ports")
    ],
    targets: [
        .target(
            name: "EndpointSecurityPlatform",
            dependencies: [
                .product(name: "PolicyWire", package: "policy-wire"), .product(name: "PolicyCore", package: "policy-core"),
                .product(name: "ProcessIdentityBoundary", package: "process-identity"), .product(name: "Clocks", package: "ports")
            ],
            path: ".", exclude: ["Tests", "README.md", "WORKLOG.md", "Verification"],
            sources: [
                "ProcessLifecycleSource.swift", "ESEventConversion.swift", "EndpointSecurityClient.swift", "ProcessLifecycleRelay.swift",
                "XPCLifecycleSender.swift", "EndpointSecurityRuntime.swift", "ReviewedSendables.swift"
            ],
            linkerSettings: [.linkedLibrary("EndpointSecurity"), .linkedLibrary("bsm")]),
        // The tests send batches to the real lifecycle listener.
        .testTarget(
            name: "EndpointSecurityPlatformTests",
            dependencies: [
                "EndpointSecurityPlatform", .product(name: "PolicyWire", package: "policy-wire"), .product(name: "PolicyService", package: "policy-service"),
                .product(name: "PolicyCore", package: "policy-core"),
                .product(name: "ProcessIdentityBoundary", package: "process-identity"), .product(name: "Clocks", package: "ports"),
                .product(name: "PortsTestSupport", package: "ports"),
                .product(name: "SharedTestSupport", package: "ports")
            ])
    ], swiftLanguageModes: [.v6]
)
