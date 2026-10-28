// swift-tools-version: 6.0
import PackageDescription
// Source of the Endpoint Security system extension (everything except its entry point, deployment/Sources/EndpointSecurityMain.swift).
// The extension cannot run without the com.apple.developer.endpoint-security.client entitlement; the tests use a fake event source
// and synthesised es_message_t structures. The deployment project compiles these same files directly into the extension target.
let package = Package(
    name: "OpenConnectionEndpointSecurity", platforms: [.macOS("15.4")],
    products: [.library(name: "EndpointSecurityPlatform", targets: ["EndpointSecurityPlatform"])],
    dependencies: [.package(path: "../service"), .package(path: "../clone"), .package(path: "../identity"), .package(path: "../monitor")],
    targets: [
        .target(
            name: "EndpointSecurityPlatform",
            dependencies: [
                .product(name: "PolicyService", package: "service"), .product(name: "PolicyCore", package: "clone"),
                .product(name: "ProcessIdentityBoundary", package: "identity")
            ],
            path: ".", exclude: ["Tests", "README.md", "WORKLOG.md", "Verification"],
            sources: [
                "ProcessLifecycleSource.swift", "ESEventConversion.swift", "EndpointSecurityClient.swift", "ProcessLifecycleRelay.swift",
                "XPCLifecycleSender.swift", "EndpointSecurityRuntime.swift"
            ],
            linkerSettings: [.linkedLibrary("EndpointSecurity"), .linkedLibrary("bsm")]),
        .testTarget(
            name: "EndpointSecurityPlatformTests",
            dependencies: [
                "EndpointSecurityPlatform", .product(name: "PolicyService", package: "service"), .product(name: "PolicyCore", package: "clone"),
                .product(name: "ProcessIdentityBoundary", package: "identity")
            ])
    ], swiftLanguageModes: [.v5]
)
