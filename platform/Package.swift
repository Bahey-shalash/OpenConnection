// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "OpenConnectionFilterPlatform", platforms: [.macOS("15.4")],
    products: [.library(name: "FilterPlatform", targets: ["FilterPlatform"])],
    dependencies: [
        .package(path: "../service"), .package(path: "../clone"), .package(path: "../identity"), .package(path: "../monitor"), .package(path: "../resolver")
    ],
    targets: [
        .target(
            name: "FilterPlatform",
            dependencies: [
                .product(name: "PolicyService", package: "service"), .product(name: "PolicyCore", package: "clone"),
                .product(name: "ProcessIdentityBoundary", package: "identity"), .product(name: "ConnectionHistory", package: "monitor"),
                .product(name: "DNSResolver", package: "resolver")
            ], path: ".", exclude: ["Tests", "Verification", "README.md", "WORKLOG.md"],
            sources: [
                "FilterDataProvider.swift", "XPCDecisionBridge.swift", "DNSProxySettings.swift", "DNSProxyCore.swift", "DNSProxyFlows.swift",
                "DNSProxyTelemetry.swift", "DNSProxyRoutingModel.swift", "DNSProxyRouting.swift", "DNSProxyProvider.swift"
            ]),
        .testTarget(
            name: "FilterPlatformTests",
            dependencies: [
                "FilterPlatform", .product(name: "PolicyService", package: "service"), .product(name: "PolicyCore", package: "clone"),
                .product(name: "ProcessIdentityBoundary", package: "identity"), .product(name: "ConnectionHistory", package: "monitor"),
                .product(name: "DNSResolver", package: "resolver")
            ])
    ], swiftLanguageModes: [.v5]
)
