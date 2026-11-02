// swift-tools-version: 6.0
import PackageDescription
// The one store of connection history, `TrafficStats` (history-store-design.md). It also reads the retired history store's archive
// once, for its import (`LegacyConnectionHistoryArchive`); the history's wire values live in `PolicyWire`, so the store needs no wire.
let package = Package(
    name: "OpenConnectionMonitor",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "TrafficStats", targets: ["TrafficStats"]),
        .library(name: "TrafficStatsTestSupport", targets: ["TrafficStatsTestSupport"])
    ],
    dependencies: [.package(path: "../ports")],
    targets: [
        .target(
            name: "TrafficStats",
            dependencies: [.product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports")],
            resources: [
                .copy("Resources/public_suffix_list.dat"),
                .copy("Resources/public_suffix_list.source.json")
            ]),
        // The in-memory generation counter; other packages' tests import it to run the store without a counter file.
        .target(name: "TrafficStatsTestSupport", dependencies: ["TrafficStats"]),
        .testTarget(
            name: "TrafficStatsTests",
            dependencies: [
                "TrafficStats", "TrafficStatsTestSupport", .product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports"),
                .product(name: "PortsTestSupport", package: "ports"), .product(name: "SharedTestSupport", package: "ports")
            ])
    ])
