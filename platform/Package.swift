// swift-tools-version: 6.0
import PackageDescription
// Two targets. DNSProxyCore is the DNS proxy's logic with no NetworkExtension import: the filter extension and the host app link it.
// FilterPlatform is the NetworkExtension side, the filter and DNS proxy providers and their XPC transports; the deployment project
// compiles its files directly into the filter extension.
let package = Package(
    name: "OpenConnectionFilterPlatform", platforms: [.macOS("15.4")],
    products: [
        .library(name: "FilterPlatform", targets: ["FilterPlatform"]), .library(name: "DNSProxyCore", targets: ["DNSProxyCore"])
    ],
    dependencies: [
        .package(path: "../wire"), .package(path: "../service"), .package(path: "../clone"), .package(path: "../identity"), .package(path: "../monitor"),
        .package(path: "../resolver"), .package(path: "../ports")
    ],
    targets: [
        .target(
            name: "DNSProxyCore",
            dependencies: [
                .product(name: "PolicyWire", package: "wire"), .product(name: "PolicyCore", package: "clone"),
                .product(name: "DNSResolver", package: "resolver"),
                .product(name: "Clocks", package: "ports")
            ], path: "DNSProxyCore"),
        .target(
            name: "FilterPlatform",
            dependencies: [
                "DNSProxyCore", .product(name: "PolicyWire", package: "wire"), .product(name: "PolicyCore", package: "clone"),
                .product(name: "ProcessIdentityBoundary", package: "identity"), .product(name: "DNSResolver", package: "resolver"),
                .product(name: "Clocks", package: "ports")
            ], path: ".", exclude: ["DNSProxyCore", "Tests", "Verification", "README.md", "WORKLOG.md"],
            sources: [
                "ClockTimer.swift", "CapturedFlow.swift", "FailMode.swift", "DecisionBridge.swift", "FlowDecisionTable.swift", "BridgeConnection.swift",
                "FilterDataProvider.swift", "XPCDecisionBridge.swift", "DNSStoredSettings.swift", "DNSProxySystemResolvers.swift", "NEDNSFlowIO.swift",
                "XPCDNSObservationSink.swift", "XPCDNSServiceRoles.swift", "DNSProxyProvider.swift", "ReviewedSendables.swift"
            ],
            // Swift 5 mode with Swift 6's complete concurrency checking. Swift 6 mode hides the pre-macOS-15 datagram calls of
            // NEAppProxyUDPFlow that NEUDPFlowIO uses; their replacements are a change to the live DNS path, to be made and tested apart.
            swiftSettings: [.swiftLanguageMode(.v5), .enableUpcomingFeature("StrictConcurrency")]),
        // The tests run the provider transport against the real service listener.
        .testTarget(
            name: "FilterPlatformTests",
            dependencies: [
                "FilterPlatform", "DNSProxyCore", .product(name: "PolicyWire", package: "wire"), .product(name: "PolicyService", package: "service"),
                .product(name: "PolicyCore", package: "clone"),
                .product(name: "ProcessIdentityBoundary", package: "identity"), .product(name: "TrafficStats", package: "monitor"),
                .product(name: "DNSResolver", package: "resolver"), .product(name: "Clocks", package: "ports"),
                .product(name: "PortsTestSupport", package: "ports"), .product(name: "SharedTestSupport", package: "ports")
            ],
            // The doubles and task helpers predate Swift 6 mode (TST-PLAT-03); the suites are Swift Testing and work in either mode.
            swiftSettings: [.swiftLanguageMode(.v5)])
    ], swiftLanguageModes: [.v6]
)
