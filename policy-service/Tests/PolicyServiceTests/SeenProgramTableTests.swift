import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import ProcessIdentityTestSupport
import Security
import Testing

@testable import PolicyService

/// What the app learns about the programs that connected: the identity the rules were compared with, never more.
struct SeenProgramTableTests {
    private static let path = "/Applications/App.app/Contents/MacOS/App"
    private func process(_ path: String = path, team: String? = "TEAM123456") -> ProcessIdentity {
        ProcessIdentity(path: path, codeIdentifier: team.map { _ in "org.example.app" }, teamIdentifier: team, signatureTrusted: team.map { _ in true })
    }
    private func flow(_ process: ProcessIdentity, helper: ProcessIdentity? = nil, user: UInt32 = 501) -> Flow {
        var process = process
        process.instanceID = UUID().uuidString
        var flow = Flow(
            id: UUID().uuidString, process: process, userID: user, direction: .outgoing, transport: .tcp, remoteAddress: "203.0.113.1", remotePort: 443,
            timestamp: Date(timeIntervalSince1970: 1_000))
        flow.helper = helper
        return flow
    }
    private func programs(_ table: SeenProgramTable, for user: UInt32 = 501, system: Bool = false) -> [SeenProgram]? {
        table.answer(SeenProgramsQuery(), for: user, systemAccounts: system).programs
    }

    @Test("a program seen the same way again changes nothing, and a caller that is up to date is told nothing")
    func theSameAgainIsNoNews() {
        var table = SeenProgramTable()
        table.note(flow(process()))
        let first = table.answer(SeenProgramsQuery(), for: 501, systemAccounts: false)
        #expect(first.programs == [SeenProgram(identity: process())], "without the process instance")
        table.note(flow(process()))
        let again = table.answer(SeenProgramsQuery(known: first.revision), for: 501, systemAccounts: false)
        #expect(again == SeenProgramsReply(revision: first.revision, programs: nil))
    }

    @Test("a program seen with and without its signature varies, in either order, and keeps the signature", arguments: [true, false])
    func bothWaysVary(signedFirst: Bool) {
        var table = SeenProgramTable()
        for signed in [signedFirst, !signedFirst, signedFirst] { table.note(flow(process(team: signed ? "TEAM123456" : nil))) }
        #expect(programs(table) == [SeenProgram(identity: process(), varies: true)])
    }

    @Test("another developer's program at the same path varies too")
    func anotherDeveloperVaries() {
        var table = SeenProgramTable()
        table.note(flow(process()))
        table.note(flow(process(team: "OTHER00000")))
        #expect(programs(table) == [SeenProgram(identity: process(team: "OTHER00000"), varies: true)])
    }

    @Test("the helper is a program of its own, and one that cannot be identified is none")
    func helpersAndUnknownPrograms() {
        var table = SeenProgramTable()
        let helper = ProcessIdentity(path: "/usr/bin/curl", codeIdentifier: "com.apple.curl", signatureTrusted: true)
        table.note(flow(process(ProcessIdentity.unknownProgramPrefix + "60-1", team: nil), helper: helper))
        #expect(programs(table) == [SeenProgram(identity: helper)])
        #expect(programs(table)?.first?.hasDeveloper == false, "Apple's own programs have no team")
    }

    @Test("each person is told about their own programs, an administrator about the system accounts' too")
    func programsOfOthersStayTheirs() {
        var table = SeenProgramTable()
        for (path, user) in [("/mine", 501), ("/root", 0), ("/theirs", 502)] as [(String, UInt32)] { table.note(flow(process(path), user: user)) }
        #expect(programs(table)?.map(\.identity.path) == ["/mine"])
        #expect(programs(table, system: true)?.map(\.identity.path) == ["/mine", "/root"])
    }

    @Test("a full table lets go of what did not connect for longest, and last of what varies")
    func theTableIsBounded() {
        var table = SeenProgramTable()
        for team in ["TEAM123456", nil] { table.note(flow(process("/varies", team: team))) }
        for number in 0..<SeenProgramTable.maximumPerUser - 1 { table.note(flow(process("/tool-\(number)"))) }
        #expect(programs(table)?.count == SeenProgramTable.maximumPerUser)
        table.note(flow(process("/tool-0")))
        table.note(flow(process("/one-more")))
        let left = programs(table) ?? []
        #expect(left.count <= SeenProgramTable.maximumPerUser)
        #expect(left.first { $0.identity.path == "/varies" }?.varies == true)
        #expect(Set(["/tool-0", "/one-more"]).isSubset(of: left.map(\.identity.path)))
        #expect(!left.map(\.identity.path).contains("/tool-1"))
    }

    @Test("one person's programs take no room from another's and change nothing about them")
    func peopleAreKeptApart() {
        var table = SeenProgramTable()
        table.note(flow(process()))
        table.note(flow(process(team: nil), user: 502))
        for number in 0...SeenProgramTable.maximumPerUser { table.note(flow(process("/tool-\(number)"), user: 502)) }
        #expect(programs(table) == [SeenProgram(identity: process())])
    }

    @Test("what an administrator and a system account saw in two ways varies for the administrator")
    func aSharedProgramVariesForBoth() {
        var table = SeenProgramTable()
        table.note(flow(process()))
        table.note(flow(process(team: nil), user: 0))
        #expect(programs(table) == [SeenProgram(identity: process())])
        #expect(programs(table, system: true) == [SeenProgram(identity: process(), varies: true)])
    }

    /// The signature in the file claims the same developer every time. Only the first program is one the service could check.
    @Test("a rule by signature is offered only for what the filter itself checked")
    func onlyWhatTheFilterCheckedHasADeveloper() async throws {
        let signing = FakeCodeSigning()
        let app = FakeCode.developer(identifier: "org.example.app", team: "TEAM123456")
        var selfMade = FakeCode.otherAnchor(identifier: "org.example.app")
        selfMade.teamIdentifier = "TEAM123456"
        var unreadable = app
        unreadable.metadataStatus = errSecCSUnsigned
        let service = try PolicyCoordinator(policy: Policy(rules: []), clock: ManualClock())
        let resolver = TrustedFlowResolver(identity: ProcessIdentityResolver(inspector: signing, clock: ManualClock()), responsible: .disabled)
        for (number, code) in [app, selfMade, unreadable].enumerated() {
            var code = code
            code.executablePath = "/program-\(number)"
            let token = AuditTokenFixtures.synthetic(pid: Int32(700 + number))
            signing.register(code, auditToken: token)
            let resolved = try resolver.resolve(
                AuditFlowInput(
                    id: "flow-\(number)", sourceAppAuditToken: token, direction: .outgoing, transport: .tcp, remoteAddress: "192.0.2.1", remotePort: 443,
                    timestamp: Date(timeIntervalSince1970: 1_800_000_000)))
            _ = try await service.evaluate(resolved.flow, principal: resolved.principal)
        }
        let user = try AuditProcessIdentity.inspectToken(AuditTokenFixtures.synthetic(pid: 700)).effectiveUserID
        let reply = await service.seenPrograms(SeenProgramsQuery(), for: user, systemAccounts: true)
        #expect(reply.programs?.map(\.hasDeveloper) == [true, false, false])
        await service.forgetWhatWasSeen()
        #expect(await service.seenPrograms(SeenProgramsQuery(known: reply.revision), for: user, systemAccounts: true).programs == [], "erased")
    }
}
