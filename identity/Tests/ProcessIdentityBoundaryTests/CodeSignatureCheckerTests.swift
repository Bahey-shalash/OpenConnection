import Foundation
import XCTest
import Darwin
@testable import ProcessIdentityBoundary
import AuditTokenSupport

/// Runs against real signed system code on this Mac and against executables built by the test itself with the
/// toolchain linker: one left unsigned (`-no_adhoc_codesign`) and one ad hoc signed. Nothing is signed by hand,
/// no identity is used, no app is launched.
final class CodeSignatureCheckerTests: XCTestCase {
    private static let helperSource = """
        import Foundation
        var token = audit_token_t()
        var count = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &token) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count) }
        }
        precondition(status == KERN_SUCCESS)
        let bytes = withUnsafeBytes(of: &token) { Array($0) }
        print(bytes.map { String(format: "%02x", $0) }.joined())
        fflush(stdout)
        sleep(120)
        // VARIANT
        """

    private var directory: URL!
    private var children: [Process] = []

    override func setUpWithError() throws {
        directory = URL(fileURLWithPath: "/private/tmp/oc-identity-checker-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    override func tearDown() {
        for child in children where child.isRunning {
            child.terminate()
            child.waitUntilExit()
        }
        children.removeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: fixtures

    /// Compiles the helper. `unsigned` asks the linker not to add its ad hoc signature. `variant` changes the bytes.
    private func build(_ name: String, unsigned: Bool = false, variant: String = "a") throws -> URL {
        let source = directory.appendingPathComponent(name + ".swift")
        let output = directory.appendingPathComponent(name)
        try Self.helperSource.replacingOccurrences(of: "// VARIANT", with: "// variant \(variant)\nlet marker = \"\(variant)\"; _ = marker").write(
            to: source, atomically: true, encoding: .utf8)
        let swiftc = Process()
        swiftc.executableURL = URL(fileURLWithPath: "/usr/bin/swiftc")
        var arguments = ["-O", "-module-cache-path", directory.appendingPathComponent("modules").path, source.path, "-o", output.path]
        if unsigned { arguments += ["-Xlinker", "-no_adhoc_codesign"] }
        swiftc.arguments = arguments
        let sink = Pipe()
        swiftc.standardOutput = sink
        swiftc.standardError = sink
        do { try swiftc.run() } catch { throw XCTSkip("swiftc is not available: \(error)") }
        // Drain so a chatty compiler can never block on a full pipe.
        let log = sink.fileHandleForReading.readDataToEndOfFile()
        swiftc.waitUntilExit()
        guard swiftc.terminationStatus == 0 else { throw XCTSkip("swiftc could not build the fixture: \(String(decoding: log, as: UTF8.self))") }
        return output
    }

    /// Starts the helper and reads its own audit token from the first line it prints.
    private func launch(_ executable: URL) throws -> (process: Process, token: Data) {
        let process = Process()
        process.executableURL = executable
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        children.append(process)
        var line = Data()
        let handle = out.fileHandleForReading
        while !line.contains(0x0a) {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            line.append(chunk)
        }
        let hex = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        var token = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { break }
            token.append(byte)
            index = next
        }
        XCTAssertEqual(token.count, AuditProcessIdentity.auditTokenByteCount, "helper did not print its audit token: \(hex)")
        return (process, token)
    }

    // MARK: real system code

    func testSystemToolOnDiskIsAppleSignedWithIdentifierCDHashAndRequirement() throws {
        let checker = CodeSignatureChecker()
        let result = try checker.inspect(path: "/usr/bin/true")
        XCTAssertEqual(result.facts.kind, .apple)
        XCTAssertEqual(result.facts.identifier, "com.apple.true")
        XCTAssertNil(result.facts.teamIdentifier, "operating-system code has no team identifier")
        XCTAssertTrue(result.facts.isPlatformBinary)
        XCTAssertEqual(result.facts.cdHash?.count, 20)
        XCTAssertTrue(result.cdHashes.contains(try XCTUnwrap(result.facts.cdHash)))
        XCTAssertEqual(result.validity, .valid)
        XCTAssertEqual(result.validationStatus, 0)
        let requirement = try XCTUnwrap(result.facts.designatedRequirement)
        XCTAssertTrue(requirement.contains("com.apple.true"), requirement)
        XCTAssertTrue(CodeSignatureChecker.isWellFormedRequirement(requirement))
    }

    func testApplicationBundleIsCheckedAsABundle() throws {
        let checker = CodeSignatureChecker()
        let result = try checker.inspect(path: "/System/Applications/Calculator.app")
        XCTAssertEqual(result.path, "/System/Applications/Calculator.app")
        XCTAssertEqual(result.facts.identifier, "com.apple.calculator")
        XCTAssertEqual(result.facts.kind, .apple)
        XCTAssertEqual(result.validity, .valid)
        XCTAssertFalse(result.resourcesValidated)
        XCTAssertTrue(try XCTUnwrap(result.facts.designatedRequirement).contains("com.apple.calculator"))
    }

    func testFullDepthAlsoHashesResources() throws {
        let checker = CodeSignatureChecker(depth: .full)
        let result = try checker.inspect(path: "/System/Applications/Calculator.app")
        XCTAssertTrue(result.resourcesValidated)
        XCTAssertEqual(result.validity, .valid)
    }

    func testStoredRequirementIsSatisfiedByItsOwnCodeAndNotByOthers() throws {
        let checker = CodeSignatureChecker()
        let trueRequirement = try XCTUnwrap(checker.inspect(path: "/usr/bin/true").facts.designatedRequirement)
        XCTAssertEqual(checker.evaluate(requirement: trueRequirement, path: "/usr/bin/true"), .satisfied)
        XCTAssertEqual(checker.evaluate(requirement: "identifier \"com.apple.true\" and anchor apple", path: "/usr/bin/true"), .satisfied)
        // Another Apple program does not satisfy it, and neither does a developer-team requirement.
        guard case .unsatisfied = checker.evaluate(requirement: trueRequirement, path: "/usr/bin/false") else {
            return XCTFail("false must not satisfy the requirement of true")
        }
        guard case .unsatisfied = checker.evaluate(requirement: "anchor apple generic and certificate leaf[subject.OU] = \"ABCDE12345\"", path: "/usr/bin/true")
        else { return XCTFail() }
        XCTAssertEqual(checker.evaluate(requirement: trueRequirement, path: "/System/Applications/Calculator.app"), .unsatisfied(status: errSecCSReqFailed))
        guard case .malformedRequirement = checker.evaluate(requirement: "identifier (", path: "/usr/bin/true") else { return XCTFail() }
        XCTAssertFalse(CodeSignatureChecker.isWellFormedRequirement(""))
        XCTAssertFalse(CodeSignatureChecker.isWellFormedRequirement("not a requirement ("))
        XCTAssertTrue(CodeSignatureChecker.isWellFormedRequirement("anchor apple"))
    }

    func testIsAppleProgramIsTrueForRunningSystemCodeAndFalseForEverythingElse() throws {
        let checker = CodeSignatureChecker()
        // A running Apple platform binary (the token comes from the kernel for the child's pid).
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["60"]
        try sleeper.run()
        children.append(sleeper)
        var appleToken = Data(count: AuditProcessIdentity.auditTokenByteCount)
        let found = appleToken.withUnsafeMutableBytes { oc_audit_token_for_pid(sleeper.processIdentifier, $0.baseAddress, $0.count) }
        guard found == 0 else { throw XCTSkip("no audit token for the child process (\(found))") }
        XCTAssertTrue(checker.isAppleProgram(auditToken: appleToken))
        // An ad hoc signed program of our own is not Apple's, however it names itself.
        let adhoc = try launch(try build("apple-adhoc"))
        XCTAssertFalse(checker.isAppleProgram(auditToken: adhoc.token))
        // A token that names no process, a short token and an empty one are not Apple's.
        var gone = appleToken
        gone.withUnsafeMutableBytes { $0.storeBytes(of: Int32.max, toByteOffset: 20, as: Int32.self) }
        XCTAssertFalse(checker.isAppleProgram(auditToken: gone))
        XCTAssertFalse(checker.isAppleProgram(auditToken: appleToken.prefix(8)))
        XCTAssertFalse(checker.isAppleProgram(auditToken: Data()))
        // Once the process has ended the same token no longer resolves.
        sleeper.terminate()
        sleeper.waitUntilExit()
        XCTAssertFalse(checker.isAppleProgram(auditToken: appleToken))
    }

    func testMissingPathIsAnErrorNotAFabricatedIdentity() {
        let checker = CodeSignatureChecker()
        XCTAssertThrowsError(try checker.inspect(path: "/nonexistent/OpenConnection-test.app"))
        guard case .indeterminate = checker.evaluate(requirement: "anchor apple", path: "/nonexistent/OpenConnection-test.app") else { return XCTFail() }
    }

    // MARK: cache by (path, CDHash)

    func testStaticFactsAreCachedByPathAndCDHash() throws {
        let checker = CodeSignatureChecker()
        _ = try checker.inspect(path: "/usr/bin/true")
        let first = checker.cacheStatistics
        XCTAssertEqual(first.entries, 1)
        XCTAssertEqual(first.misses, 1)
        XCTAssertEqual(first.hits, 0)
        _ = try checker.inspect(path: "/usr/bin/true")
        _ = try checker.inspect(path: "/usr/bin/true")
        XCTAssertEqual(checker.cacheStatistics.hits, 2)
        XCTAssertEqual(checker.cacheStatistics.entries, 1)
        _ = try checker.inspect(path: "/usr/bin/false")
        XCTAssertEqual(checker.cacheStatistics.entries, 2, "a different path (and CDHash) is a different entry")
    }

    func testRequirementOutcomesAreCachedAndExpire() throws {
        let clockLock = NSLock()
        nonisolated(unsafe) var now = Date(timeIntervalSince1970: 1_800_000_000)
        let checker = CodeSignatureChecker(
            timeToLive: 60,
            clock: {
                clockLock.lock()
                defer { clockLock.unlock() }
                return now
            })
        let requirement = "identifier \"com.apple.true\" and anchor apple"
        XCTAssertEqual(checker.evaluate(requirement: requirement, path: "/usr/bin/true"), .satisfied)
        let afterFirst = checker.cacheStatistics
        XCTAssertEqual(afterFirst.requirementEntries, 1)
        XCTAssertEqual(checker.evaluate(requirement: requirement, path: "/usr/bin/true"), .satisfied)
        XCTAssertEqual(checker.cacheStatistics.hits, afterFirst.hits + 1)
        clockLock.lock()
        now = now.addingTimeInterval(61)
        clockLock.unlock()
        XCTAssertEqual(checker.evaluate(requirement: requirement, path: "/usr/bin/true"), .satisfied)
        XCTAssertEqual(checker.cacheStatistics.misses, afterFirst.misses + 1, "an entry older than the time to live is recomputed")
    }

    func testCacheIsBounded() throws {
        let checker = CodeSignatureChecker(cacheCapacity: 2)
        for path in ["/usr/bin/true", "/usr/bin/false", "/bin/ls", "/bin/cat"] { _ = try checker.inspect(path: path) }
        XCTAssertEqual(checker.cacheStatistics.entries, 2)
        checker.clearCache()
        XCTAssertEqual(checker.cacheStatistics.entries, 0)
    }

    // MARK: our own executables: unsigned and ad hoc

    func testUnsignedExecutableIsReportedUnsignedAndSatisfiesNothing() throws {
        let unsigned = try build("unsigned-fixture", unsigned: true)
        let checker = CodeSignatureChecker()
        let result = try checker.inspect(path: unsigned.path)
        XCTAssertEqual(result.facts.kind, .unsigned)
        XCTAssertEqual(result.validity, .unsigned)
        XCTAssertEqual(result.validationStatus, errSecCSUnsigned)
        XCTAssertNil(result.facts.cdHash)
        XCTAssertNil(result.facts.teamIdentifier)
        XCTAssertNil(result.facts.designatedRequirement)
        XCTAssertEqual(checker.evaluate(requirement: "anchor apple", path: unsigned.path), .unsatisfied(status: errSecCSUnsigned))
        XCTAssertEqual(checker.evaluate(requirement: "identifier \"unsigned-fixture\"", path: unsigned.path), .unsatisfied(status: errSecCSUnsigned))
    }

    func testAdHocExecutableOnDisk() throws {
        let adhoc = try build("adhoc-fixture")
        let result = try CodeSignatureChecker().inspect(path: adhoc.path)
        XCTAssertEqual(result.facts.kind, .adHoc)
        XCTAssertEqual(result.validity, .valid)
        XCTAssertNil(result.facts.teamIdentifier)
        XCTAssertFalse(result.facts.isPlatformBinary)
        XCTAssertEqual(result.facts.cdHash?.count, 20)
        // An ad hoc signature has no identity to anchor a requirement to: it designates the exact build.
        let requirement = try XCTUnwrap(result.facts.designatedRequirement)
        let hex = try XCTUnwrap(result.facts.cdHash).map { String(format: "%02x", $0) }.joined()
        XCTAssertTrue(requirement.contains(hex), requirement)
    }

    func testRunningAdHocProcessIsCheckedDynamicallyAndItsBundleStatically() throws {
        let adhoc = try build("running-fixture")
        let (_, token) = try launch(adhoc)
        let checker = CodeSignatureChecker()
        let report = try checker.inspect(auditToken: token)
        XCTAssertEqual(report.executablePath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }, adhoc.resolvingSymlinksInPath().path)
        XCTAssertEqual(report.running.kind, .adHoc)
        XCTAssertEqual(report.runningValidity, .valid)
        XCTAssertTrue(report.runningMetadataValidated)
        XCTAssertNil(report.running.teamIdentifier)
        XCTAssertEqual(report.running.identifier, "running-fixture")
        XCTAssertEqual(report.running.cdHash?.count, 20)
        let disk = try XCTUnwrap(report.onDisk)
        XCTAssertEqual(disk.validity, .valid)
        XCTAssertEqual(disk.facts.cdHash, report.running.cdHash)
        XCTAssertEqual(report.onDiskMatchesRunning, true)
        XCTAssertEqual(report.running.designatedRequirement, disk.facts.designatedRequirement)
        // The stored requirement of this process is satisfied by it, a different one is not.
        let designated = try XCTUnwrap(report.running.designatedRequirement)
        XCTAssertEqual(try checker.evaluate(requirement: designated, auditToken: token), .satisfied)
        XCTAssertEqual(try checker.evaluate(requirement: "identifier \"running-fixture\"", auditToken: token), .satisfied)
        guard case .unsatisfied = try checker.evaluate(requirement: "identifier \"some.other.program\"", auditToken: token) else { return XCTFail() }
        guard case .unsatisfied = try checker.evaluate(requirement: "anchor apple", auditToken: token) else {
            return XCTFail("ad hoc code is not anchored in Apple")
        }
        guard case .malformedRequirement = try checker.evaluate(requirement: "(((", auditToken: token) else { return XCTFail() }
        // And it agrees with the existing resolver.
        let resolved = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        XCTAssertEqual(resolved.codeDirectoryHash, report.running.cdHash)
        XCTAssertEqual(resolved.codeIdentifier, report.running.identifier)
    }

    /// Updaters replace a program by renaming a new file over the old one. The running image keeps the unlinked inode, and
    /// Security can then no longer name its code: the lookup fails (observed OSStatus 100002, ENOENT). The point of
    /// the test is the safety property: the old process is never reported with the new file's identity.
    func testReplacingTheFileUnderARunningProcessNeverYieldsTheNewFilesIdentity() throws {
        let adhoc = try build("replaced-fixture", variant: "old")
        let (_, token) = try launch(adhoc)
        let checker = CodeSignatureChecker()
        let before = try checker.inspect(auditToken: token)
        XCTAssertEqual(before.onDiskMatchesRunning, true)
        let designated = try XCTUnwrap(before.running.designatedRequirement)
        let oldHash = try XCTUnwrap(before.running.cdHash)
        let replacement = try build("replaced-fixture-next", variant: "new")
        _ = try FileManager.default.replaceItemAt(adhoc, withItemAt: replacement)
        do {
            let after = try checker.inspect(auditToken: token)
            // If a later OS can still name the old image, it must be reported as such, and the file as different.
            XCTAssertEqual(after.running.cdHash, oldHash)
            XCTAssertEqual(after.onDiskMatchesRunning, false)
        } catch IdentityResolutionError.guestLookupFailed(let status) {
            XCTAssertNotEqual(status, 0)
        }
        // A new launch from that path does not satisfy the requirement stored for the old build.
        let disk = try checker.inspect(path: adhoc.path)
        XCTAssertNotEqual(disk.facts.cdHash, oldHash)
        guard case .unsatisfied = checker.evaluate(requirement: designated, path: adhoc.path) else {
            return XCTFail("a replaced ad hoc binary must not satisfy the old pin")
        }
    }

    // MARK: tokens and our own process

    func testOwnProcessAgreesWithTheResolver() throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let report = try CodeSignatureChecker().inspect(auditToken: token)
        let resolved = try AuditProcessIdentity.resolveTrustedAuditToken(token)
        XCTAssertEqual(report.running.cdHash, resolved.codeDirectoryHash)
        XCTAssertEqual(report.running.identifier, resolved.codeIdentifier)
        XCTAssertEqual(report.running.teamIdentifier, resolved.teamIdentifier)
        XCTAssertEqual(report.executablePath, resolved.executablePath)
        XCTAssertEqual(report.runningMetadataValidated, resolved.signature.metadataValidatedAgainstRunningCode)
        if report.running.kind == .apple { XCTAssertNil(report.running.teamIdentifier) }
        if let requirement = report.running.designatedRequirement {
            XCTAssertEqual(try CodeSignatureChecker().evaluate(requirement: requirement, auditToken: token), .satisfied)
        }
        print(
            "Own process: kind \(report.running.kind.rawValue), identifier \(report.running.identifier ?? "-"), team "
                + "\(report.running.teamIdentifier ?? "-"), on disk matches: \(String(describing: report.onDiskMatchesRunning))."
        )
    }

    func testStaleOrMalformedTokensAreRejectedWithoutPIDFallback() throws {
        let checker = CodeSignatureChecker()
        XCTAssertThrowsError(try checker.inspect(auditToken: Data(count: 3)))
        XCTAssertThrowsError(try checker.inspect(auditToken: Data(count: AuditProcessIdentity.auditTokenByteCount)))
        XCTAssertThrowsError(try checker.evaluate(requirement: "anchor apple", auditToken: Data(count: 3)))
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let actual = try AuditProcessIdentity.inspectToken(token)
        var mismatched: Data?
        for index in token.indices {
            var modified = token
            modified[index] ^= 0x80
            if let parsed = try? AuditProcessIdentity.inspectToken(modified), parsed.pid == actual.pid, parsed.pidVersion != actual.pidVersion {
                mismatched = modified
                break
            }
        }
        let stale = try XCTUnwrap(mismatched)
        XCTAssertThrowsError(try checker.inspect(auditToken: stale)) { error in
            guard case IdentityResolutionError.guestLookupFailed = error else { return XCTFail("\(error)") }
        }
        XCTAssertThrowsError(try checker.evaluate(requirement: "anchor apple", auditToken: stale))
    }
}
