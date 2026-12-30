import Foundation
import SharedTestSupport
import Testing
@testable import OpenConnectionKit

/// Reads the real code signature of a system program through Security, so it needs the machine's own `/bin/ls`.
@Suite(.tags(.integration))
struct CodeSignatureInfoIntegrationTests {
    @Test("the code signature of a system program is Apple's")
    func codeSignatureOfASystemProgramIsApple() {
        let ls = CodeSignatureInfo.read(path: "/bin/ls")
        #expect(ls?.identifier == "com.apple.ls")
        #expect(ls?.signerDescription == "Apple (part of macOS)")
        #expect(ls?.appleSigned == true)
        #expect(CodeSignatureInfo.read(path: "/no/such/program") == nil)
        // Only there with Apple's developer tools: signed by Apple, and not part of macOS.
        if let git = CodeSignatureInfo.read(path: "/Library/Developer/CommandLineTools/usr/bin/git") {
            #expect(git.appleSigned && !git.platformBinary)
            #expect(AppSubject(path: "/git", signature: git).isApple)
        }
    }

    /// Anyone can write Apple's platform number into a signature. The app believed it, and ticked the program in the list of apps to allow.
    @Test("a program that only claims to be part of macOS is not shown as Apple's and does not start chosen")
    func aClaimedPlatformNumberIsNotBelieved() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oc-signature-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("tool")
        try FileManager.default.copyItem(atPath: "/bin/echo", toPath: copy.path)
        let codesign = Process()
        codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        codesign.arguments = ["--force", "--sign", "-", "--platform-identifier", "1", copy.path]
        codesign.standardError = FileHandle.nullDevice
        try codesign.run()
        codesign.waitUntilExit()
        try #require(codesign.terminationStatus == 0)
        let signature = try #require(CodeSignatureInfo.read(path: copy.path))
        #expect(!signature.platformBinary && !signature.appleSigned && signature.signer == nil && signature.adHoc)
        #expect(!InstalledAppsAllowing.startsChosen(signature))
    }
}
