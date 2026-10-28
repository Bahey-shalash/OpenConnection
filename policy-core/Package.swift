// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenConnection",
    platforms: [.macOS(.v15)],
    products: [.library(name: "PolicyCore", targets: ["PolicyCore"]), .executable(name: "connection-policy", targets: ["PolicyCLI"])],
    targets: [
        .target(name: "PolicyCore"), .executableTarget(name: "PolicyCLI", dependencies: ["PolicyCore"]),
        .testTarget(name: "PolicyCoreTests", dependencies: ["PolicyCore"], resources: [.copy("Fixtures")])
    ]
)
