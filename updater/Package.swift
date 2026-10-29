// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenConnectionUpdater",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "OpenConnectionUpdater", targets: ["OpenConnectionUpdater"]),
        .executable(name: "make-appcast", targets: ["make-appcast"])
    ],
    dependencies: [.package(path: "../ports")],
    targets: [
        .target(
            name: "OpenConnectionUpdater",
            dependencies: [
                .product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports"),
                .product(name: "HTTPTransport", package: "ports")
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(
            name: "make-appcast", dependencies: ["OpenConnectionUpdater", .product(name: "Clocks", package: "ports")],
            swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(
            name: "OpenConnectionUpdaterTests",
            dependencies: [
                "OpenConnectionUpdater", .product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports"),
                .product(name: "HTTPTransport", package: "ports"), .product(name: "PortsTestSupport", package: "ports")
            ],
            swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)
