// swift-tools-version: 6.0
import PackageDescription
// Two targets. DNSProxyCore is the DNS proxy's logic with no NetworkExtension import: the filter extension and the host app link it.
// FilterPlatform is the NetworkExtension side, the filter and DNS proxy providers and their XPC transports; the deployment project
// compiles its files directly into the filter extension.
let package = Package(
    name: "FilterPlatform", platforms: [.macOS("15.4")],
    products: [
        .library(name: "FilterPlatform", targets: ["FilterPlatform"]), .library(name: "DNSProxyCore", targets: ["DNSProxyCore"])
    ],
    dependencies: [
        .package(path: "../policy-wire"), .package(path: "../policy-service"), .package(path: "../policy-core"),
        .package(path: "../process-identity"), .package(path: "../traffic-stats"),
        .package(path: "../dns-resolver"), .package(path: "../ports")
    ],
    targets: [
        .target(
            name: "DNSProxyCore",
            dependencies: [
                .product(name: "PolicyWire", package: "policy-wire"), .product(name: "PolicyCore", package: "policy-core"),
                .product(name: "DNSResolver", package: "dns-resolver"),
                .product(name: "Clocks", package: "ports")
            ], path: "DNSProxyCore"),
        .target(
            name: "FilterPlatform",
            dependencies: [
                "DNSProxyCore", .product(name: "PolicyWire", package: "policy-wire"), .product(name: "PolicyCore", package: "policy-core"),
                .product(name: "ProcessIdentityBoundary", package: "process-identity"), .product(name: "DNSResolver", package: "dns-resolver"),
                .product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports")
            ], path: ".", exclude: ["DNSProxyCore", "Tests", "Verification", "README.md", "WORKLOG.md"],
            sources: [
                "ClockTimer.swift", "CapturedFlow.swift", "FailMode.swift", "SavedFailMode.swift", "DecisionBridge.swift", "FlowDecisionTable.swift",
                "FlowNames.swift", "RecentAnswers.swift",
                "BridgeConnection.swift", "FilterDataProvider.swift", "XPCDecisionBridge.swift", "DNSStoredSettings.swift", "DNSSavedSettings.swift",
                "DNSProxySystemResolvers.swift", "NetworkChangeWatch.swift", "NEDNSFlowIO.swift",
                "XPCDNSObservationSink.swift", "XPCDNSServiceRoles.swift", "DNSProxyProvider.swift", "ReviewedSendables.swift"
            ],
            // Swift 5 mode with Swift 6's complete concurrency checking. Swift 6 mode hides the pre-macOS-15 datagram calls of
            // NEAppProxyUDPFlow that NEUDPFlowIO uses; their replacements are a change to the live DNS path, to be made and tested apart.
            swiftSettings: [.swiftLanguageMode(.v5), .enableUpcomingFeature("StrictConcurrency")]),
        // The tests run the provider transport against the real service listener.
        .testTarget(
            name: "FilterPlatformTests",
            dependencies: [
                "FilterPlatform", "DNSProxyCore", .product(name: "PolicyWire", package: "policy-wire"),
                .product(name: "PolicyService", package: "policy-service"),
                .product(name: "PolicyCore", package: "policy-core"),
                .product(name: "ProcessIdentityBoundary", package: "process-identity"), .product(name: "TrafficStats", package: "traffic-stats"),
                .product(name: "DNSResolver", package: "dns-resolver"), .product(name: "Clocks", package: "ports"),
                .product(name: "PortsTestSupport", package: "ports"), .product(name: "SharedTestSupport", package: "ports")
            ],
            // The doubles and task helpers predate Swift 6 mode (TST-PLAT-03); the suites are Swift Testing and work in either mode.
            swiftSettings: [.swiftLanguageMode(.v5)])
    ], swiftLanguageModes: [.v6]
)
