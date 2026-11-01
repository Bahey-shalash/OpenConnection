// swift-tools-version: 6.0
import PackageDescription
// Package checks only. The product itself is built by generate.py / build.py as a native Xcode project; this manifest
// exists so the app-settings to DNS-proxy-settings conversion (Sources/DNSSettingsConversion.swift) can be unit-tested
// with SwiftPM. It builds nothing that ships.
let package = Package(
    name: "OpenConnectionDeploymentChecks", platforms: [.macOS("15.4")],
    dependencies: [
        .package(path: "../app"), .package(path: "../wire"), .package(path: "../platform"), .package(path: "../resolver"), .package(path: "../ports")
    ],
    targets: [
        .target(
            name: "DNSSettingsConversion",
            dependencies: [
                .product(name: "DNSProxyCore", package: "platform"), .product(name: "OpenConnectionKit", package: "app"),
                .product(name: "PolicyWire", package: "wire"), .product(name: "DNSResolver", package: "resolver"), .product(name: "Clocks", package: "ports")
            ],
            path: "Sources",
            exclude: [
                "DeploymentActivator.swift", "DeploymentController.swift", "FilterMain.swift", "EndpointSecurityMain.swift", "TrafficStatsBundleShim.swift"
            ], sources: ["DNSSettingsConversion.swift", "DeploymentSupport.swift"]),
        .testTarget(
            name: "DNSSettingsConversionTests",
            dependencies: [
                "DNSSettingsConversion", .product(name: "DNSProxyCore", package: "platform"), .product(name: "OpenConnectionKit", package: "app"),
                .product(name: "DNSResolver", package: "resolver"), .product(name: "Clocks", package: "ports"),
                .product(name: "PortsTestSupport", package: "ports"), .product(name: "SharedTestSupport", package: "ports")
            ])
    ], swiftLanguageModes: [.v5]
)
