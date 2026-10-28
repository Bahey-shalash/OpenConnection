// swift-tools-version: 6.0
import PackageDescription
// Package checks only. The product itself is built by generate.py / build.py as a native Xcode project; this manifest
// exists so the app-settings to DNS-proxy-settings conversion (Sources/DNSSettingsConversion.swift) can be unit-tested
// with SwiftPM. It builds nothing that ships.
let package = Package(
    name: "OpenConnectionDeploymentChecks", platforms: [.macOS("15.4")],
    dependencies: [.package(path: "../app"), .package(path: "../platform"), .package(path: "../resolver")],
    targets: [
        .target(
            name: "DNSSettingsConversion",
            dependencies: [
                .product(name: "FilterPlatform", package: "platform"), .product(name: "OpenConnectionKit", package: "app"),
                .product(name: "DNSResolver", package: "resolver")
            ],
            path: "Sources",
            exclude: [
                "DeploymentActivator.swift", "DeploymentController.swift", "FilterMain.swift", "EndpointSecurityMain.swift", "TrafficStatsBundleShim.swift"
            ], sources: ["DNSSettingsConversion.swift", "DeploymentSupport.swift"]),
        .testTarget(
            name: "DNSSettingsConversionTests",
            dependencies: [
                "DNSSettingsConversion", .product(name: "FilterPlatform", package: "platform"), .product(name: "OpenConnectionKit", package: "app"),
                .product(name: "DNSResolver", package: "resolver")
            ])
    ], swiftLanguageModes: [.v5]
)
