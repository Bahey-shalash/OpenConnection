import Clocks
import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import ProcessIdentityTestSupport
import Security
import Testing

@testable import PolicyService

/// What the guard may check and store for each kind of signature.
struct ApplicationIdentityGuardTests {
    /// BUG-IDN-01 in the service: an unclassified signature (`SignatureKind.unknown`) is "could not be checked", never a basis for a
    /// stored requirement, and stored records keep decoding, old ones and ones that carry the new value.
    @Test("an unclassified signature could not be checked")
    func anUnclassifiedSignatureCouldNotBeChecked() throws {
        #expect(!(ApplicationIdentityGuard.isCheckable(.unknown)))
        for kind in [SignatureKind.unsigned, .adHoc, .apple, .developer, .otherAnchor, .invalid] {
            #expect(ApplicationIdentityGuard.isCheckable(kind), "\(kind.rawValue)")
        }
        #expect(!(ApplicationIdentityGuard.mayStoreRequirement(for: .unknown)))
        #expect(!(ApplicationIdentityGuard.mayStoreRequirement(for: .unsigned)))
        #expect(!(ApplicationIdentityGuard.mayStoreRequirement(for: .invalid)))
        for kind in [SignatureKind.adHoc, .apple, .developer, .otherAnchor] {
            #expect(ApplicationIdentityGuard.mayStoreRequirement(for: kind), "\(kind.rawValue)")
        }
        // invariants.md D08: the record's `signatureKind` is the raw string. Every value written before `unknown` existed still decodes.
        for raw in ["unsigned", "adHoc", "apple", "developer", "otherAnchor", "invalid", "unknown"] {
            let head = #"{"key":"k","path":"/p","requirement":"cdhash H\"00\"","signatureKind":""#
            let json = head + raw + #"","createdAt":"2027-01-15T08:00:00Z","updatedAt":"2027-01-15T08:00:00Z","acceptedModifications":0}"#
            let record = try WireCoding.decoder.decode(CodeRequirementRecord.self, from: Data(json.utf8))
            #expect(record.signatureKind.rawValue == raw)
        }
    }

    // MARK: a passed check is remembered

    private static let token = Data(repeating: 7, count: 32)

    /// A running developer-signed program whose executable is a real file, so that the guard can watch it, with its requirement stored.
    private struct Program {
        let signing = FakeCodeSigning()
        let clock = ManualClock()
        let path: String
        var code = FakeCode.developer(identifier: "com.example.busy", team: "TEAM000001")
        let applicationGuard: ApplicationIdentityGuard

        init() async throws {
            path = FileManager.default.temporaryDirectory.appendingPathComponent("oc-guard-\(UUID().uuidString)").path
            try Data("one".utf8).write(to: URL(fileURLWithPath: path))
            code.executablePath = path
            signing.register(code, auditToken: ApplicationIdentityGuardTests.token)
            applicationGuard = ApplicationIdentityGuard(store: try await CodeRequirementStore(), codeSigning: signing, clock: clock)
            _ = await connect()
            #expect(try await applicationGuard.remember(await applicationGuard.requirements(flowID: "0")).count == 1)
            await applicationGuard.forget(flowID: "0")
        }

        /// One new connection: the state of the process, and whether its signature was looked up for it.
        func connect(_ flow: String = "0") async -> (state: CodeRequirementState?, checked: Bool) {
            let before = signing.lookedUpTokens.count
            let assessment = await applicationGuard.assess(flowID: flow, processToken: ApplicationIdentityGuardTests.token, processPath: path)
            return (assessment.process, signing.lookedUpTokens.count > before)
        }
        func remove() { try? FileManager.default.removeItem(atPath: path) }
    }

    @Test("a program that opens many connections is checked once")
    func aBusyProgramIsCheckedOnce() async throws {
        let program = try await Program()
        defer { program.remove() }
        #expect(await program.connect("1") == (.satisfied, true))
        #expect(await program.connect("2") == (.satisfied, false))
        program.clock.advance(by: 59)
        #expect(await program.connect("3") == (.satisfied, false))
        program.clock.advance(by: 1)
        #expect(await program.connect("4") == (.satisfied, true), "an answer is kept for under a minute")
        program.clock.advance(by: -3600)
        #expect(await program.connect("5") == (.satisfied, true), "a clock set back makes it old")
    }

    @Test("a change to the process, its file or the stored requirement is seen on the next connection")
    func aChangeIsSeenOnTheNextConnection() async throws {
        var program = try await Program()
        defer { program.remove() }
        _ = await program.connect("1")

        program.code.dynamicStatus = 0x1000_0000  // a debugger attached
        program.signing.register(program.code, auditToken: Self.token)
        #expect(await program.connect("2") == (.satisfied, true))

        try Data("two, longer".utf8).write(to: URL(fileURLWithPath: program.path))
        #expect(await program.connect("3") == (.satisfied, true), "the file was rewritten")

        let record = try #require(await program.applicationGuard.store.all().first)
        var other = record
        other.requirement = "identifier \"com.example.other\""
        try await program.applicationGuard.store.replace(other)
        #expect(await program.connect("4").state == .unsatisfied)
        #expect(await program.connect("5") == (.unsatisfied, true), "a failed check is never remembered")
        try await program.applicationGuard.store.replace(record)
        #expect(await program.connect("6").state == .satisfied)

        program.signing.register(program.code.failing(with: errSecCSSignatureFailed), auditToken: Self.token)
        #expect(await program.connect("7") == (.unsatisfied, true), "the kernel no longer calls the code valid")

        program.signing.end(auditToken: Self.token)
        #expect(await program.connect("8") == (.unsatisfied, true), "the process is gone")
    }
}
