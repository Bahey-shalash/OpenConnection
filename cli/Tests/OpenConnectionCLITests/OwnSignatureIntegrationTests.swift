import Foundation
import PolicyWire
import Security
import SharedTestSupport
import Testing

@testable import OpenConnectionCLI

private final class BundleAnchor {}

/// Pins invariants.md X46: the tool knows itself by its signature, not by the folder it was started from. No test can sign with a certificate, so a
/// program of macOS stands in for the signed tool, with its own identifier.
@Suite(.tags(.integration))
struct OwnSignatureIntegrationTests {
    private let scratch = ScratchFolder("own-signature")

    /// Runs `work` with the running program, which waits for its input meanwhile.
    private func whileRunning(_ path: String, _ arguments: [String] = [], _ work: (SecCode) throws -> Void) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer {
            process.terminate()
            process.waitUntilExit()
        }
        var code: SecCode?
        let attributes = [kSecGuestAttributePid as String: process.processIdentifier] as CFDictionary
        #expect(SecCodeCopyGuestWithAttributes(nil, attributes, SecCSFlags(), &code) == errSecSuccess)
        try work(try #require(code))
    }

    @Test("a program is known by its signature through a link and through a linked folder")
    func aLinkChangesNothing() throws {
        let folder = try scratch.directory()
        let link = folder.appendingPathComponent("tool")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/bin/cat"))
        let linkedFolder = folder.appendingPathComponent("bin")
        try FileManager.default.createSymbolicLink(at: linkedFolder, withDestinationURL: URL(fileURLWithPath: "/bin"))
        for path in ["/bin/cat", link.path, linkedFolder.appendingPathComponent("cat").path] {
            try whileRunning(path) { code in
                #expect(CLIEnvironment.isSigned(code, as: "com.apple.cat"), "\(path)")
                #expect(!CLIEnvironment.isSigned(code, as: ServiceNames.commandLineBundleIdentifier), "\(path) has another identifier")
            }
        }
    }

    @Test("a tool with the right identifier and no certificate is not the signed one, not even in an app's folder")
    func aToolWithoutACertificateIsNotTheSignedOne() throws {
        let built = Bundle(for: BundleAnchor.self).bundleURL.deletingLastPathComponent().appendingPathComponent("openconnection")
        let helpers = try scratch.directory().appendingPathComponent("Some.app/Contents/Helpers")
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        let tool = helpers.appendingPathComponent("openconnection")
        try FileManager.default.copyItem(at: built, to: tool)
        let codesign = Process()
        codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        codesign.arguments = ["--force", "--sign", "-", "--identifier", ServiceNames.commandLineBundleIdentifier, tool.path]
        codesign.standardError = FileHandle.nullDevice
        try codesign.run()
        codesign.waitUntilExit()
        #expect(codesign.terminationStatus == 0)
        try whileRunning(tool.path, ["restore-model"]) { code in
            #expect(!CLIEnvironment.isSigned(code, as: ServiceNames.commandLineBundleIdentifier))
        }
    }

    @Test("the program these tests run in names no service")
    func anotherProgramNamesNoService() { #expect(CLIEnvironment.ownTeam() == nil) }
}
