// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "OpenConnectionResolver", platforms: [.macOS(.v15)], products: [.library(name: "DNSResolver", targets: ["DNSResolver"])],
    dependencies: [.package(path: "../clone"), .package(path: "../ports")],
    targets: [
        .target(name: "DNSResolver", dependencies: [.product(name: "PolicyCore", package: "clone"), .product(name: "Clocks", package: "ports")]),
        .testTarget(
            name: "DNSResolverTests",
            dependencies: [
                "DNSResolver", .product(name: "PolicyCore", package: "clone"), .product(name: "Clocks", package: "ports"),
                .product(name: "PortsTestSupport", package: "ports"), .product(name: "SharedTestSupport", package: "ports")
            ], resources: [.copy("Fixtures")])
    ])
