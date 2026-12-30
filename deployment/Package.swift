// swift-tools-version: 6.0
import PackageDescription
// Package checks only. The product itself is built by generate.py / build.py as a native Xcode project; this manifest
// exists so the app-settings to DNS-proxy-settings conversion (Sources/DNSSettingsConversion.swift) and the deployment controller
// behind its ports (Sources/DeploymentController.swift, DeploymentPorts.swift, DeploymentPlatform.swift) can be unit-tested
// with SwiftPM. It builds nothing that ships.
let package = Package(
    name: "OpenConnectionDeploymentChecks", platforms: [.macOS("15.4")],
    dependencies: [
        .package(path: "../app"), .package(path: "../policy-wire"), .package(path: "../filter-platform"), .package(path: "../dns-resolver"),
        .package(path: "../ports")
    ],
    targets: [
        .target(
            name: "DNSSettingsConversion",
            dependencies: [
                .product(name: "DNSProxyCore", package: "filter-platform"), .product(name: "OpenConnectionKit", package: "app"),
                .product(name: "PolicyWire", package: "policy-wire"), .product(name: "DNSResolver", package: "dns-resolver"),
                .product(name: "Clocks", package: "ports")
            ],
            path: "Sources",
            exclude: ["FilterMain.swift", "EndpointSecurityMain.swift", "TrafficStatsBundleShim.swift"],
            sources: [
                "DNSSettingsConversion.swift", "DeploymentSupport.swift", "DeploymentPorts.swift", "DeploymentController.swift", "DeploymentPlatform.swift",
                "DeploymentActivator.swift"
            ]),
        .testTarget(
            name: "DNSSettingsConversionTests",
            dependencies: [
                "DNSSettingsConversion", .product(name: "DNSProxyCore", package: "filter-platform"), .product(name: "OpenConnectionKit", package: "app"),
                .product(name: "PolicyWire", package: "policy-wire"), .product(name: "DNSResolver", package: "dns-resolver"),
                .product(name: "Clocks", package: "ports"),
                .product(name: "PortsTestSupport", package: "ports"), .product(name: "SharedTestSupport", package: "ports")
            ])
    ], swiftLanguageModes: [.v5]
)
