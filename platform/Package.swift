// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "OpenConnectionFilterPlatform", platforms: [.macOS("15.4")],
    products: [.library(name: "FilterPlatform", targets: ["FilterPlatform"])],
    dependencies: [
        .package(path: "../wire"), .package(path: "../service"), .package(path: "../clone"), .package(path: "../identity"), .package(path: "../monitor"),
        .package(path: "../resolver"), .package(path: "../ports")
    ],
    targets: [
        .target(
            name: "FilterPlatform",
            dependencies: [
                .product(name: "PolicyWire", package: "wire"), .product(name: "PolicyCore", package: "clone"),
                .product(name: "ProcessIdentityBoundary", package: "identity"), .product(name: "ConnectionHistory", package: "monitor"),
                .product(name: "DNSResolver", package: "resolver"), .product(name: "Clocks", package: "ports")
            ], path: ".", exclude: ["Tests", "Verification", "README.md", "WORKLOG.md"],
            sources: [
                "FilterDataProvider.swift", "XPCDecisionBridge.swift", "DNSProxySettings.swift", "DNSProxyCore.swift", "DNSProxyFlows.swift",
                "DNSProxyTelemetry.swift", "DNSProxyRoutingModel.swift", "DNSProxyRouting.swift", "DNSProxyProvider.swift"
            ]),
        // The tests run the provider transport against the real service listener.
        .testTarget(
            name: "FilterPlatformTests",
            dependencies: [
                "FilterPlatform", .product(name: "PolicyWire", package: "wire"), .product(name: "PolicyService", package: "service"),
                .product(name: "PolicyCore", package: "clone"),
                .product(name: "ProcessIdentityBoundary", package: "identity"), .product(name: "ConnectionHistory", package: "monitor"),
                .product(name: "DNSResolver", package: "resolver"), .product(name: "Clocks", package: "ports"),
                .product(name: "PortsTestSupport", package: "ports")
            ])
    ], swiftLanguageModes: [.v5]
)
