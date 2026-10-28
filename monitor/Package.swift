// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "OpenConnectionMonitor",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ConnectionHistory", targets: ["ConnectionHistory"]),
        .library(name: "TrafficStats", targets: ["TrafficStats"])
    ],
    targets: [
        .target(name: "ConnectionHistory"),
        .testTarget(name: "ConnectionHistoryTests", dependencies: ["ConnectionHistory"]),
        .target(
            name: "TrafficStats",
            resources: [
                .copy("Resources/public_suffix_list.dat"),
                .copy("Resources/public_suffix_list.source.json")
            ]),
        .testTarget(name: "TrafficStatsTests", dependencies: ["TrafficStats"])
    ])
