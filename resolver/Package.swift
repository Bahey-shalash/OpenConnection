// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "OpenConnectionResolver", platforms: [.macOS(.v15)], products: [.library(name: "DNSResolver", targets: ["DNSResolver"])],
    dependencies: [.package(path: "../clone")],
    targets: [
        .target(name: "DNSResolver", dependencies: [.product(name: "PolicyCore", package: "clone")]),
        .testTarget(name: "DNSResolverTests", dependencies: ["DNSResolver", .product(name: "PolicyCore", package: "clone")], resources: [.copy("Fixtures")])
    ], swiftLanguageModes: [.v5])
