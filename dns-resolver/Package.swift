// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "DNSResolver", platforms: [.macOS(.v15)], products: [.library(name: "DNSResolver", targets: ["DNSResolver"])],
    dependencies: [.package(path: "../policy-core"), .package(path: "../ports")],
    targets: [
        .target(name: "DNSResolver", dependencies: [.product(name: "PolicyCore", package: "policy-core"), .product(name: "Clocks", package: "ports")]),
        .testTarget(
            name: "DNSResolverTests",
            dependencies: [
                "DNSResolver", .product(name: "PolicyCore", package: "policy-core"), .product(name: "Clocks", package: "ports"),
                .product(name: "PortsTestSupport", package: "ports"), .product(name: "SharedTestSupport", package: "ports")
            ], resources: [.copy("Fixtures")])
    ])
