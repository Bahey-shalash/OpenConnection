import AuditTokenSupport
import Darwin
import Foundation
import Security
import SharedTestSupport
import Testing

@testable import ProcessIdentityBoundary

/// Classification and fail-closed branches of `CodeSignatureChecker`, pinned with binaries built by the test (never signed by hand, no
/// identity used). `.developer` and `.otherAnchor` need a certificate-anchored signature and are not covered here. The status tables
/// themselves are in `DynamicSignatureValidityTests` and `SignatureKindTests`.
extension CodeSignatureCheckerIntegrationTests {
    /// Pins invariants.md K27 (BUG-IDN-01) with a real token: a process that has exited is never given a signature kind of `unsigned`.
    @Test("an exited process is never reported unsigned")
    func exitedProcessIsNeverReportedUnsigned() throws {
        let token = try fixtures.tokenOfAnExitedProcess()
        if let report = try? CodeSignatureChecker().inspect(auditToken: token) {
            #expect(report.running.kind != .unsigned, "\(report.runningValidationStatus)")
        }
    }

    /// Pins invariants.md TST-IDN-02: a modified ad hoc signed program is `invalid` (not unsigned, not ad hoc) and satisfies no requirement.
    @Test("a modified ad hoc program is invalid and satisfies nothing")
    func modifiedAdHocBinaryIsInvalidAndSatisfiesNothing() throws {
        let directory = try fixtures.directory()
        let original = try fixtures.buildAdHocExecutable("classified", in: directory)
        let checker = CodeSignatureChecker()
        let before = try checker.inspect(path: original.path)
        #expect(before.facts.kind == .adHoc)
        let designated = try #require(before.facts.designatedRequirement)
        var bytes = try Data(contentsOf: original)
        bytes[bytes.count / 8] ^= 0xFF  // inside the executable pages, before the signature at the end of the file
        let tampered = directory.appendingPathComponent("classified-modified")
        try bytes.write(to: tampered)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tampered.path)
        let after = try CodeSignatureChecker().inspect(path: tampered.path)
        #expect(after.validity == .invalid)
        #expect(after.facts.kind == .invalid)
        #expect(after.validationStatus != errSecSuccess)
        #expect(
            CodeSignatureChecker().evaluate(requirement: designated, path: tampered.path).isUnsatisfied,
            "a modified program must not satisfy the requirement of the original")
        #expect(CodeSignatureChecker().evaluate(requirement: "anchor apple", path: tampered.path).isUnsatisfied)
    }

    /// Pins invariants.md TST-IDN-02: code Security cannot check (a bundle with no executable) is never reported as satisfying a requirement.
    @Test("a bundle without an executable satisfies nothing")
    func bundleWithoutExecutableSatisfiesNothing() throws {
        let app = try fixtures.directory().appendingPathComponent("Broken.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": "org.example.broken", "CFBundleExecutable": "Missing", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        let checker = CodeSignatureChecker()
        let outcome = checker.evaluate(requirement: "anchor apple", path: app.path)
        #expect(!outcome.isSatisfied, "\(outcome)")
        if let facts = try? checker.inspect(path: app.path) {
            #expect(facts.validity != .valid)
            #expect(facts.facts.kind != .apple)
            #expect(facts.facts.kind != .developer)
            #expect(facts.facts.kind != .adHoc)
        }
    }

    /// Pins invariants.md TST-IDN-02 (today's behaviour for a status the validity table does not name): an ad hoc signed bundle whose sealed
    /// Info.plist was edited fails with errSecCSInfoPlistFailed, which is `unknown` as a validity and `invalid` as a kind (the ad hoc branch
    /// of the classifier runs first). K27's branch (a non-ad-hoc signature with an unnamed status reported as unsigned) needs a code signed
    /// with a certificate and is not reachable here.
    @Test("an unnamed status on an ad hoc bundle is an unknown validity and an invalid kind")
    func unnamedStatusOnAnAdHocBundleIsUnknownValidityAndInvalidKind() throws {
        let directory = try fixtures.directory()
        let app = directory.appendingPathComponent("Sealed.app")
        let executable = try fixtures.buildAdHocExecutable("sealed", in: directory)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: executable, to: app.appendingPathComponent("Contents/MacOS/sealed"))
        let plist: [String: Any] = ["CFBundleIdentifier": "org.example.sealed", "CFBundleExecutable": "sealed", "CFBundlePackageType": "APPL"]
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: plistURL)
        let codesign = Process()
        codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        codesign.arguments = ["--force", "--sign", "-", app.path]  // ad hoc: no identity is used
        let sink = Pipe()
        codesign.standardOutput = sink
        codesign.standardError = sink
        try codesign.run()
        _ = sink.fileHandleForReading.readDataToEndOfFile()
        codesign.waitUntilExit()
        guard codesign.terminationStatus == 0 else { try Test.cancel("codesign could not seal the fixture bundle") }
        let sealed = try CodeSignatureChecker().inspect(path: app.path)
        #expect(sealed.facts.kind == .adHoc)
        #expect(sealed.validity == .valid)
        var edited = plist
        edited["CFBundleName"] = "Changed"
        try PropertyListSerialization.data(fromPropertyList: edited, format: .xml, options: 0).write(to: plistURL)
        let broken = try CodeSignatureChecker().inspect(path: app.path)
        #expect(broken.validationStatus == errSecCSInfoPlistFailed)
        #expect(broken.validity == .unknown)
        #expect(broken.facts.kind == .invalid)
        #expect(!CodeSignatureChecker().evaluate(requirement: "anchor apple", path: app.path).isSatisfied)
    }

    /// Pins invariants.md TST-IDN-02: a token of a process that has exited fails closed (lookup error, never a fabricated identity).
    @Test("the token of an exited process fails closed")
    func tokenOfAnExitedProcessFailsClosed() throws {
        let token = try fixtures.tokenOfAnExitedProcess()
        let checker = CodeSignatureChecker()
        let error = #expect(throws: IdentityResolutionError.self) { try checker.inspect(auditToken: token) }
        guard case .guestLookupFailed(let status) = error else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(status != errSecSuccess)
        #expect(throws: (any Error).self) { try checker.evaluate(requirement: "anchor apple", auditToken: token) }
        #expect(!checker.isAppleProgram(auditToken: token))
    }

    /// Pins invariants.md TST-IDN-02: a malformed requirement is reported as malformed (not thrown) before the code or token is read.
    @Test("a malformed requirement is never satisfied")
    func malformedRequirementIsNeverSatisfied() throws {
        let program = try fixtures.buildAdHocExecutable("malformed-requirement", in: try fixtures.directory())
        let checker = CodeSignatureChecker()
        for text in ["", "(((", "identifier", String(repeating: "a", count: 17 * 1024)] {
            let path = checker.evaluate(requirement: text, path: program.path)
            #expect(path.isMalformed, "path: \(text.prefix(20)) gave \(path)")
            let byToken = try checker.evaluate(requirement: text, auditToken: Data(count: 3))
            #expect(byToken.isMalformed, "token: \(text.prefix(20)) gave \(byToken)")
        }
        #expect(checker.evaluate(requirement: "", path: program.path) == .malformedRequirement(status: errSecCSReqInvalid))
    }
}
