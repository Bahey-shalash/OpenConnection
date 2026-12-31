import Foundation
import PortsTestSupport
import ProcessIdentityTestSupport
import Security
import Testing

@testable import ProcessIdentityBoundary

/// TST-IDN-02: the checker's outcomes, reached with a scripted inspector. The real signed code, built executables and running
/// children are in `CodeSignatureCheckerIntegrationTests`.
struct CodeSignatureCheckerTests {
    struct Anchor: Sendable, CustomTestStringConvertible {
        let code: FakeCode
        let kind: SignatureKind
        let team: String?
        var testDescription: String { code.identifier ?? "" }
    }

    private let token = AuditTokenFixtures.synthetic(pid: 4242)
    private let fake = FakeCodeSigning()
    private let clock = ManualClock()

    private var checker: CodeSignatureChecker { CodeSignatureChecker(inspector: fake, clock: clock) }

    @Test(
        "each anchor is classified as its own kind",
        arguments: [
            Anchor(code: .apple(identifier: "com.apple.fake"), kind: .apple, team: nil),
            Anchor(code: .developer(identifier: "org.example.dev", team: "ABCDE12345"), kind: .developer, team: "ABCDE12345"),
            Anchor(code: .otherAnchor(identifier: "org.example.self"), kind: .otherAnchor, team: nil),
            Anchor(code: .adHoc(identifier: "adhoc"), kind: .adHoc, team: nil)
        ])
    func eachAnchorIsClassifiedAsItsOwnKind(anchor: Anchor) throws {
        fake.register(anchor.code, auditToken: token)
        let report = try checker.inspect(auditToken: token)
        #expect(report.running.kind == anchor.kind, "\(anchor.code.identifier ?? "")")
        #expect(report.running.teamIdentifier == anchor.team, "\(anchor.code.identifier ?? "")")
        #expect(report.runningValidity == .valid)
        #expect(report.runningMetadataValidated)
        #expect(report.onDisk?.facts.kind == anchor.kind, "the file on disk is classified by the same table")
    }

    @Test("another anchor does not satisfy an Apple or developer requirement")
    func anotherAnchorDoesNotSatisfyAnAppleOrDeveloperRequirement() throws {
        fake.register(.otherAnchor(identifier: "org.example.self"), auditToken: token)
        #expect(try checker.evaluate(requirement: "anchor apple", auditToken: token) == .unsatisfied(status: errSecCSReqFailed))
        #expect(try checker.evaluate(requirement: "anchor apple generic", auditToken: token) == .unsatisfied(status: errSecCSReqFailed))
        #expect(try checker.evaluate(requirement: "identifier \"org.example.self\"", auditToken: token) == .satisfied)
        #expect(!checker.isAppleProgram(auditToken: token))
    }

    @Test("a requirement check interrupted by an exit is indeterminate and not remembered")
    func requirementCheckInterruptedByAnExitIsIndeterminateAndNotRemembered() throws {
        fake.register(.apple(identifier: "com.apple.fake").failing(afterChecks: 1, with: errSecCSNoSuchCode), auditToken: token)
        let checker = self.checker
        #expect(try checker.evaluate(requirement: "anchor apple", auditToken: token) == .indeterminate(status: errSecCSNoSuchCode))
        #expect(checker.cacheStatistics.requirementEntries == 0, "an indeterminate answer says nothing durable")
        #expect(!checker.isAppleProgram(auditToken: token), "a process that exits mid-check is not taken for Apple's")
    }

    @Test("requirements are checked against the file on disk and malformed text is refused")
    func requirementsAreCheckedAgainstTheFileOnDiskAndMalformedTextIsRefused() throws {
        fake.register(disk: .developer(identifier: "org.example.app", team: "ABCDE12345"), atPath: "/Apps/Example.app")
        fake.register(disk: .unsigned(path: "/Apps/Plain"), atPath: "/Apps/Plain")
        let checker = self.checker
        #expect(checker.evaluate(requirement: "identifier \"org.example.app\" and anchor apple generic", path: "/Apps/Example.app") == .satisfied)
        #expect(
            checker.evaluate(requirement: "certificate leaf[subject.OU] = \"OTHERTEAM1\"", path: "/Apps/Example.app")
                == .unsatisfied(status: errSecCSReqFailed))
        #expect(checker.evaluate(requirement: "anchor apple", path: "/Apps/Plain") == .unsatisfied(status: errSecCSUnsigned))
        #expect(checker.evaluate(requirement: "(((", path: "/Apps/Example.app") == .malformedRequirement(status: errSecCSReqInvalid))
        #expect(checker.evaluate(requirement: "anchor apple", path: "/Apps/Missing.app") == .indeterminate(status: errSecCSNoSuchCode))
        #expect(try checker.inspect(path: "/Apps/Example.app").facts.kind == .developer)
        #expect(try checker.inspect(path: "/Apps/Plain").facts.kind == .unsigned)
        #expect(throws: (any Error).self) { try checker.inspect(path: "/Apps/Missing.app") }
    }

    @Test("the cache uses the injected clock")
    func cacheUsesTheInjectedClock() {
        fake.register(disk: .apple(identifier: "com.apple.fake"), atPath: "/Apps/Fake")
        let checker = CodeSignatureChecker(inspector: fake, timeToLive: 60, clock: clock)
        #expect(checker.evaluate(requirement: "anchor apple", path: "/Apps/Fake") == .satisfied)
        #expect(checker.evaluate(requirement: "anchor apple", path: "/Apps/Fake") == .satisfied)
        #expect(checker.cacheStatistics.hits == 1)
        clock.advance(by: 61)
        #expect(checker.evaluate(requirement: "anchor apple", path: "/Apps/Fake") == .satisfied)
        #expect(checker.cacheStatistics.hits == 1, "an entry older than the time to live is recomputed")
    }

    /// The file is the same, but its certificate was withdrawn meanwhile: only a new check notices.
    @Test("an outcome from before the clock was set back is checked again")
    func outcomeFromAClockThatWasAheadIsCheckedAgain() {
        let code = FakeCode.developer(identifier: "org.example.app", team: "ABCDE12345")
        fake.register(disk: code, atPath: "/Apps/Example.app")
        let checker = CodeSignatureChecker(inspector: fake, timeToLive: 60, clock: clock)
        #expect(checker.evaluate(requirement: "anchor apple generic", path: "/Apps/Example.app") == .satisfied)
        fake.register(disk: code.failing(with: errSecCSReqFailed), atPath: "/Apps/Example.app")
        #expect(checker.evaluate(requirement: "anchor apple generic", path: "/Apps/Example.app") == .satisfied, "it is still remembered")
        clock.advance(by: -86_400)
        #expect(checker.evaluate(requirement: "anchor apple generic", path: "/Apps/Example.app") == .unsatisfied(status: errSecCSReqFailed))
    }

    @Test("an Apple platform binary is Apple's even without the anchor")
    func applePlatformBinaryIsAppleEvenWithoutTheAnchor() {
        var code = FakeCode.apple(identifier: "com.apple.platform")
        code.anchor = .none
        code.dynamicStatus = 0x0400_0000  // CS_PLATFORM_BINARY
        fake.register(code, auditToken: token)
        #expect(checker.isAppleProgram(auditToken: token))
        code.dynamicStatus = 0
        let other = AuditTokenFixtures.synthetic(pid: 4243)
        fake.register(code, auditToken: other)
        #expect(!checker.isAppleProgram(auditToken: other))
    }
}
