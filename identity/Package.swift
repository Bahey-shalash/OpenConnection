// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ProcessIdentityBoundary",
    platforms: [.macOS(.v15)],
    products: [.library(name: "ProcessIdentityBoundary", targets: ["ProcessIdentityBoundary"])],
    targets: [
        .target(name: "AuditTokenSupport", linkerSettings: [.linkedLibrary("bsm")]),
        .target(name: "ProcessIdentityBoundary", dependencies: ["AuditTokenSupport"], linkerSettings: [.linkedFramework("Security")]),
        .testTarget(name: "ProcessIdentityBoundaryTests", dependencies: ["ProcessIdentityBoundary", "AuditTokenSupport"])
    ]
)
