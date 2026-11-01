import Foundation

/// What the machine running the tests offers, for the `.enabled(if:)` trait of an integration suite that needs a tool.
///
///     @Suite(.tags(.integration), .enabled(if: IntegrationEnvironment.hasSwiftCompiler, "swiftc is not installed"))
public enum IntegrationEnvironment {
    public static let swiftCompilerPath = "/usr/bin/swiftc"

    /// Whether `swiftc` is installed, so a test can build a small program to run as a child process.
    public static var hasSwiftCompiler: Bool { FileManager.default.isExecutableFile(atPath: swiftCompilerPath) }
}
