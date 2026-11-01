// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ProcessIdentityBoundary",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ProcessIdentityBoundary", targets: ["ProcessIdentityBoundary"]),
        .library(name: "ProcessIdentityTestSupport", targets: ["ProcessIdentityTestSupport"])
    ],
    dependencies: [.package(path: "../ports")],
    targets: [
        .target(name: "AuditTokenSupport", linkerSettings: [.linkedLibrary("bsm")]),
        .target(
            name: "ProcessIdentityBoundary", dependencies: ["AuditTokenSupport", .product(name: "Clocks", package: "ports")],
            linkerSettings: [.linkedFramework("Security")]),
        // The fake `CodeSigningInspecting` and the contract suites; other packages' tests import it to script a process.
        .target(name: "ProcessIdentityTestSupport", dependencies: ["ProcessIdentityBoundary"]),
        .testTarget(
            name: "ProcessIdentityBoundaryTests",
            dependencies: [
                "ProcessIdentityBoundary", "ProcessIdentityTestSupport", "AuditTokenSupport", .product(name: "Clocks", package: "ports"),
                .product(name: "PortsTestSupport", package: "ports"), .product(name: "SharedTestSupport", package: "ports")
            ])
    ]
)
