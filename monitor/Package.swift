// swift-tools-version: 6.0
import PackageDescription
// Two stores of connection history: `TrafficStats` (the one that stays, history-store-design.md) and `ConnectionHistory`, which is
// retired once its archive is imported. The history's wire values live in `PolicyWire`, so only `ConnectionHistory` depends on wire.
let package = Package(
    name: "OpenConnectionMonitor",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ConnectionHistory", targets: ["ConnectionHistory"]),
        .library(name: "TrafficStats", targets: ["TrafficStats"])
    ],
    dependencies: [.package(path: "../ports"), .package(path: "../wire")],
    targets: [
        .target(
            name: "ConnectionHistory",
            dependencies: [
                .product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports"), .product(name: "PolicyWire", package: "wire")
            ]),
        .testTarget(
            name: "ConnectionHistoryTests",
            dependencies: [
                "ConnectionHistory", .product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports"),
                .product(name: "PortsTestSupport", package: "ports"), .product(name: "PolicyWire", package: "wire")
            ]),
        .target(
            name: "TrafficStats",
            dependencies: [.product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports")],
            resources: [
                .copy("Resources/public_suffix_list.dat"),
                .copy("Resources/public_suffix_list.source.json")
            ]),
        .testTarget(
            name: "TrafficStatsTests",
            dependencies: [
                "TrafficStats", .product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports"),
                .product(name: "PortsTestSupport", package: "ports")
            ])
    ])
