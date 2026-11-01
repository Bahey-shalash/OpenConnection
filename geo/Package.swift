// swift-tools-version: 6.0
import PackageDescription
// Original IP-to-location package. Reads a compact database built from the freely licensed DB-IP "IP to City Lite" CSV (CC BY 4.0).
// No third-party code, no vendor data.
let package = Package(
    name: "OpenConnectionGeo", platforms: [.macOS(.v15)],
    products: [.library(name: "GeoLookup", targets: ["GeoLookup"]), .executable(name: "geo-build", targets: ["geo-build"])],
    dependencies: [.package(path: "../ports")],
    targets: [
        .target(
            name: "GeoLookup",
            dependencies: [.product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports")],
            linkerSettings: [.linkedLibrary("compression")]),
        .executableTarget(
            name: "geo-build",
            dependencies: ["GeoLookup", .product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports")]),
        .testTarget(
            name: "GeoLookupTests",
            dependencies: [
                "GeoLookup", .product(name: "Clocks", package: "ports"), .product(name: "FileSystemPort", package: "ports"),
                .product(name: "PortsTestSupport", package: "ports"), .product(name: "SharedTestSupport", package: "ports")
            ])
    ],
    swiftLanguageModes: [.v6]
)
