import Darwin
import Foundation
import Security
import XCTest

@testable import ProcessIdentityBoundary
import AuditTokenSupport

/// Classification and fail-closed branches of `CodeSignatureChecker`, pinned with the status table and with binaries built by the test
/// (never signed by hand, no identity used). `.developer` and `.otherAnchor` need a certificate-anchored signature and are not covered here.
final class CodeSignatureClassificationTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = URL(fileURLWithPath: "/private/tmp/oc-identity-classification-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    override func tearDown() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let children = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
        while let url = children?.nextObject() as? URL {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
        try? FileManager.default.removeItem(at: directory)
    }

    /// Builds a small ad hoc signed executable with the toolchain linker.
    private func buildAdHocExecutable(_ name: String) throws -> URL {
        let source = directory.appendingPathComponent(name + ".swift")
        let output = directory.appendingPathComponent(name)
        let text = "import Foundation\nlet text = \"\(name)\"\nprint(text, String(repeating: \"x\", count: 20_000))\n"
        try text.write(to: source, atomically: true, encoding: .utf8)
        let swiftc = Process()
        swiftc.executableURL = URL(fileURLWithPath: "/usr/bin/swiftc")
        swiftc.arguments = ["-O", "-module-cache-path", directory.appendingPathComponent("modules").path, source.path, "-o", output.path]
        let sink = Pipe()
        swiftc.standardOutput = sink
        swiftc.standardError = sink
        do { try swiftc.run() } catch { throw XCTSkip("swiftc is not available: \(error)") }
        let log = sink.fileHandleForReading.readDataToEndOfFile()
        swiftc.waitUntilExit()
        guard swiftc.terminationStatus == 0 else { throw XCTSkip("swiftc could not build the fixture: \(String(decoding: log, as: UTF8.self))") }
        return output
    }

    /// Pins invariants.md K27 (the table half): the validity table for every status the code names, and statuses it does not name.
    func testValidityTableForNamedAndUnnamedStatuses() {
        let valid: [OSStatus] = [errSecSuccess]
        let unsigned: [OSStatus] = [errSecCSUnsigned]
        let invalid: [OSStatus] = [
            errSecCSSignatureFailed, errSecCSBadResource, errSecCSResourcesInvalid, errSecCSReqFailed, errSecCSStaticCodeChanged,
            errSecCSSignatureInvalid, errSecCSResourceRulesInvalid, errSecCSBadObjectFormat
        ]
        let unknown: [OSStatus] = [
            errSecCSNoSuchCode, errSecCSInfoPlistFailed, errSecCSBadBundleFormat, errSecInternalComponent, errSecIO, 13, -1,
            123_456
        ]
        for status in valid { XCTAssertEqual(DynamicSignatureValidity(securityStatus: status), .valid, "\(status)") }
        for status in unsigned { XCTAssertEqual(DynamicSignatureValidity(securityStatus: status), .unsigned, "\(status)") }
        for status in invalid { XCTAssertEqual(DynamicSignatureValidity(securityStatus: status), .invalid, "\(status)") }
        for status in unknown { XCTAssertEqual(DynamicSignatureValidity(securityStatus: status), .unknown, "\(status)") }
    }

    /// Pins invariants.md K27 (BUG-IDN-01): a status the validity table does not name is `unknown` as a kind, never `unsigned`, so a process that
    /// exits between the guest lookup and the validity check cannot raise a "became unsigned" alarm. A named invalid status stays `invalid`, and
    /// an unsigned program stays `unsigned`.
    func testUnnamedStatusIsAnUnknownKindNotUnsigned() {
        let checker = CodeSignatureChecker()
        let anchored: (SecRequirement?) -> Bool = { _ in false }
        for status in [errSecCSNoSuchCode, errSecCSInfoPlistFailed, errSecCSBadBundleFormat, errSecInternalComponent, errSecIO, 13, -1, 123_456] {
            XCTAssertEqual(checker.kind(info: [:], status: status, anchored: anchored), .unknown, "\(status)")
        }
        for status in [errSecCSSignatureFailed, errSecCSSignatureInvalid, errSecCSResourceRulesInvalid, errSecCSBadObjectFormat, errSecCSReqFailed] {
            XCTAssertEqual(checker.kind(info: [:], status: status, anchored: anchored), .invalid, "\(status)")
        }
        XCTAssertEqual(checker.kind(info: [:], status: errSecCSUnsigned, anchored: anchored), .unsigned)
        // An ad hoc signature that fails with any status is still reported as invalid, as before.
        let adHoc: [String: Any] = [kSecCodeInfoFlags as String: NSNumber(value: SecCodeSignatureFlags.adhoc.rawValue)]
        XCTAssertEqual(checker.kind(info: adHoc, status: 123_456, anchored: anchored), .invalid)
        XCTAssertEqual(checker.kind(info: adHoc, status: errSecSuccess, anchored: anchored), .adHoc)
        XCTAssertEqual(checker.kind(info: [:], status: errSecSuccess, anchored: anchored), .otherAnchor)
        XCTAssertEqual(checker.kind(info: [:], status: errSecSuccess, anchored: { _ in true }), .apple)
    }

    /// Pins invariants.md K27 (BUG-IDN-01) with a real token: a process that has exited is never given a signature kind of `unsigned`.
    func testExitedProcessIsNeverReportedUnsigned() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["60"]
        try child.run()
        var token = Data(count: AuditProcessIdentity.auditTokenByteCount)
        let found = token.withUnsafeMutableBytes { oc_audit_token_for_pid(child.processIdentifier, $0.baseAddress, $0.count) }
        guard found == 0 else {
            child.terminate()
            throw XCTSkip("no audit token for the child process (\(found))")
        }
        child.terminate()
        child.waitUntilExit()
        if let report = try? CodeSignatureChecker().inspect(auditToken: token) {
            XCTAssertNotEqual(report.running.kind, .unsigned, "\(report.runningValidationStatus)")
        }
    }

    /// Pins invariants.md BUG-IDN-02: `AuditProcessIdentity` and `CodeSignatureChecker` use one status table. The resolver takes its validity
    /// from `DynamicSignatureValidity(securityStatus:)` and no longer lists statuses itself. (Security cannot be made to return
    /// `errSecCSSignatureInvalid` for a live token here, so this is a source pin; the table itself is pinned above.)
    func testResolverUsesTheSharedValidityTable() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ProcessIdentityBoundary/AuditProcessIdentity.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        XCTAssertTrue(text.contains("DynamicSignatureValidity(securityStatus: status)"))
        XCTAssertFalse(text.contains("case errSecCSSignatureFailed"), "the resolver keeps its own, shorter status list")
    }

    /// Pins invariants.md TST-IDN-02: a modified ad hoc signed program is `invalid` (not unsigned, not ad hoc) and satisfies no requirement.
    func testModifiedAdHocBinaryIsInvalidAndSatisfiesNothing() throws {
        let original = try buildAdHocExecutable("classified")
        let checker = CodeSignatureChecker()
        let before = try checker.inspect(path: original.path)
        XCTAssertEqual(before.facts.kind, .adHoc)
        let designated = try XCTUnwrap(before.facts.designatedRequirement)
        var bytes = try Data(contentsOf: original)
        bytes[bytes.count / 8] ^= 0xFF  // inside the executable pages, before the signature at the end of the file
        let tampered = directory.appendingPathComponent("classified-modified")
        try bytes.write(to: tampered)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tampered.path)
        let after = try CodeSignatureChecker().inspect(path: tampered.path)
        XCTAssertEqual(after.validity, .invalid)
        XCTAssertEqual(after.facts.kind, .invalid)
        XCTAssertNotEqual(after.validationStatus, errSecSuccess)
        guard case .unsatisfied = CodeSignatureChecker().evaluate(requirement: designated, path: tampered.path) else {
            return XCTFail("a modified program must not satisfy the requirement of the original")
        }
        guard case .unsatisfied = CodeSignatureChecker().evaluate(requirement: "anchor apple", path: tampered.path) else { return XCTFail() }
    }

    /// Pins invariants.md TST-IDN-02: code Security cannot check (a bundle with no executable) is never reported as satisfying a requirement.
    func testBundleWithoutExecutableSatisfiesNothing() throws {
        let app = directory.appendingPathComponent("Broken.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": "org.example.broken", "CFBundleExecutable": "Missing", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        let checker = CodeSignatureChecker()
        let outcome = checker.evaluate(requirement: "anchor apple", path: app.path)
        XCTAssertFalse(outcome.isSatisfied, "\(outcome)")
        if let facts = try? checker.inspect(path: app.path) {
            XCTAssertNotEqual(facts.validity, .valid)
            XCTAssertNotEqual(facts.facts.kind, .apple)
            XCTAssertNotEqual(facts.facts.kind, .developer)
            XCTAssertNotEqual(facts.facts.kind, .adHoc)
        }
    }

    /// Pins invariants.md TST-IDN-02 (today's behaviour for a status the validity table does not name): an ad hoc signed bundle whose sealed
    /// Info.plist was edited fails with errSecCSInfoPlistFailed, which is `unknown` as a validity and `invalid` as a kind (the ad hoc branch
    /// of the classifier runs first). K27's branch (a non-ad-hoc signature with an unnamed status reported as unsigned) needs a code signed
    /// with a certificate and is not reachable here.
    func testUnnamedStatusOnAnAdHocBundleIsUnknownValidityAndInvalidKind() throws {
        let app = directory.appendingPathComponent("Sealed.app")
        let executable = try buildAdHocExecutable("sealed")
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
        guard codesign.terminationStatus == 0 else { throw XCTSkip("codesign could not seal the fixture bundle") }
        let sealed = try CodeSignatureChecker().inspect(path: app.path)
        XCTAssertEqual(sealed.facts.kind, .adHoc)
        XCTAssertEqual(sealed.validity, .valid)
        var edited = plist
        edited["CFBundleName"] = "Changed"
        try PropertyListSerialization.data(fromPropertyList: edited, format: .xml, options: 0).write(to: plistURL)
        let broken = try CodeSignatureChecker().inspect(path: app.path)
        XCTAssertEqual(broken.validationStatus, errSecCSInfoPlistFailed)
        XCTAssertEqual(broken.validity, .unknown)
        XCTAssertEqual(broken.facts.kind, .invalid)
        XCTAssertFalse(CodeSignatureChecker().evaluate(requirement: "anchor apple", path: app.path).isSatisfied)
    }

    /// Pins invariants.md TST-IDN-02: a token of a process that has exited fails closed (lookup error, never a fabricated identity).
    func testTokenOfAnExitedProcessFailsClosed() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["60"]
        try child.run()
        var token = Data(count: AuditProcessIdentity.auditTokenByteCount)
        let found = token.withUnsafeMutableBytes { oc_audit_token_for_pid(child.processIdentifier, $0.baseAddress, $0.count) }
        guard found == 0 else {
            child.terminate()
            throw XCTSkip("no audit token for the child process (\(found))")
        }
        child.terminate()
        child.waitUntilExit()
        let checker = CodeSignatureChecker()
        XCTAssertThrowsError(try checker.inspect(auditToken: token)) { error in
            guard case IdentityResolutionError.guestLookupFailed(let status) = error else { return XCTFail("\(error)") }
            XCTAssertNotEqual(status, errSecSuccess)
        }
        XCTAssertThrowsError(try checker.evaluate(requirement: "anchor apple", auditToken: token))
        XCTAssertFalse(checker.isAppleProgram(auditToken: token))
    }

    /// Pins invariants.md TST-IDN-02: a malformed requirement is reported as malformed (not thrown) before the code or token is read.
    func testMalformedRequirementIsNeverSatisfied() throws {
        let program = try buildAdHocExecutable("malformed-requirement")
        let checker = CodeSignatureChecker()
        for text in ["", "(((", "identifier", String(repeating: "a", count: 17 * 1024)] {
            let path = checker.evaluate(requirement: text, path: program.path)
            guard case .malformedRequirement = path else { return XCTFail("path: \(text.prefix(20)) gave \(path)") }
            let byToken = try checker.evaluate(requirement: text, auditToken: Data(count: 3))
            guard case .malformedRequirement = byToken else { return XCTFail("token: \(text.prefix(20)) gave \(byToken)") }
        }
        XCTAssertEqual(checker.evaluate(requirement: "", path: program.path), .malformedRequirement(status: errSecCSReqInvalid))
    }
}
