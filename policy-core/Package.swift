// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenConnection",
    platforms: [.macOS(.v15)],
    products: [.library(name: "PolicyCore", targets: ["PolicyCore"]), .executable(name: "connection-policy", targets: ["PolicyCLI"])],
    dependencies: [.package(path: "../ports")],
    targets: [
        .target(name: "PolicyCore"), .executableTarget(name: "PolicyCLI", dependencies: ["PolicyCore"]),
        .testTarget(
            name: "PolicyCoreTests", dependencies: ["PolicyCore", .product(name: "SharedTestSupport", package: "ports")],
            resources: [.copy("Fixtures")])
    ]
)
