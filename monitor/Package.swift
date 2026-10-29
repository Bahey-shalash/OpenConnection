// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "OpenConnectionMonitor",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ConnectionHistory", targets: ["ConnectionHistory"]),
        .library(name: "TrafficStats", targets: ["TrafficStats"])
    ],
    dependencies: [.package(path: "../ports")],
    targets: [
        .target(
            name: "ConnectionHistory",
            dependencies: [.product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports")]),
        .testTarget(
            name: "ConnectionHistoryTests",
            dependencies: [
                "ConnectionHistory", .product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports"),
                .product(name: "PortsTestSupport", package: "ports")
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
