// swift-tools-version: 6.0
import PackageDescription

// Ports every package may import: they depend on nothing in the repository. Each process builds the live adapters once in
// its composition root; tests use the fakes in PortsTestSupport, which also holds the contract suites both must pass.
// SharedTestSupport is the one place the Swift Testing helpers of every package live (the integration tag, golden files,
// scratch folders, awaited occurrences); it imports only Foundation and Testing and ships in no product.
let package = Package(
    name: "Ports",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "Clocks", targets: ["Clocks"]),
        .library(name: "FileSystemPort", targets: ["FileSystemPort"]),
        .library(name: "HTTPTransport", targets: ["HTTPTransport"]),
        .library(name: "GroupMembershipPort", targets: ["GroupMembershipPort"]),
        .library(name: "PortsTestSupport", targets: ["PortsTestSupport"]),
        .library(name: "SharedTestSupport", targets: ["SharedTestSupport"])
    ],
    targets: [
        .target(name: "Clocks"),
        .target(name: "FileSystemPort"),
        .target(name: "HTTPTransport"),
        .target(name: "GroupMembershipPort"),
        .target(name: "SharedTestSupport"),
        .target(name: "PortsTestSupport", dependencies: ["Clocks", "FileSystemPort", "HTTPTransport", "GroupMembershipPort"]),
        .testTarget(
            name: "PortsTests", dependencies: ["Clocks", "FileSystemPort", "HTTPTransport", "GroupMembershipPort", "PortsTestSupport", "SharedTestSupport"])
    ]
)
