import Clocks
import Foundation
import SharedTestSupport
import Testing

@testable import ProcessIdentityBoundary

/// `ResponsibleProcess` against the live kernel lookups, from this test process.
@Suite(.tags(.integration))
struct ResponsibleProcessIntegrationTests {
    /// Whatever the responsible process of the test runner is (Xcode, a terminal, launchd), the answer is a coherent identity or nil.
    @Test("the live responsible lookup of this process is valid or nil")
    func liveResponsibleLookupOfThisProcessIsValidOrNil() throws {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let me = try AuditProcessIdentity.inspectToken(token)
        let rawPID = ResponsibleProcess.Environment.live.responsiblePID(me.pid)
        if let found = ResponsibleProcess.identity(forAuditToken: token) {
            #expect(found.subject.pid > 1)
            #expect(found.subject.pid != me.pid)
            #expect(found.subject.pid == rawPID)
            #expect(found.executablePath != nil)
        }
        // Own audit token through the task-name-port route equals the task_info route.
        let viaPID = try #require(ResponsibleProcess.Environment.live.auditToken(me.pid))
        #expect(viaPID == token)
        #expect(ResponsibleProcess.Environment.live.startMicros(me.pid) != nil)
        #expect(ResponsibleProcess.Environment.live.auditToken(-5) == nil)
        #expect(ResponsibleProcess.identity(forAuditToken: Data([1, 2, 3])) == nil)
    }

    /// A program can delete its own file and then have Apple's curl speak for it. The connection is still its doing.
    @Test("a responsible process that deleted its own file is still named, by the path it had")
    func aResponsibleProcessThatDeletedItsFileIsStillNamed() throws {
        let fixtures = CodeSignatureFixtures()
        let directory = try fixtures.directory()
        let executable = try fixtures.build("parent", in: directory)
        let parent = try fixtures.launch(executable)
        let child = try fixtures.startSleeper()
        let resolver = RememberingIdentityResolver(checking: ProcessIdentityResolver.live, kernel: SecurityCodeSigning.shared, clock: SystemClock())
        let path = try #require(try resolver.resolve(auditToken: parent.token).executablePath, "it was seen before its file went")
        var environment = ResponsibleProcess.Environment.kernel(resolver: resolver)
        let parentPID = parent.process.processIdentifier
        environment.responsiblePID = { _ in parentPID }

        try FileManager.default.removeItem(at: executable)

        #expect(environment.isAlive(parent.token))
        let found = try ResponsibleProcess.lookup(forAuditToken: child.token, environment: environment).get()
        #expect(found.subject.pid == parentPID)
        #expect(found.executablePath == path)
    }
    /// Nothing noted its path before the file went, so there is none to name it by.
    @Test("a responsible process that deleted its file before it was ever seen is named without a path")
    func aResponsibleProcessNobodySawBeforeIsNamedWithoutAPath() throws {
        let fixtures = CodeSignatureFixtures()
        let directory = try fixtures.directory()
        let executable = try fixtures.build("parent", in: directory)
        let parent = try fixtures.launch(executable)
        let child = try fixtures.startSleeper()
        let resolver = RememberingIdentityResolver(checking: ProcessIdentityResolver.live, kernel: SecurityCodeSigning.shared, clock: SystemClock())
        var environment = ResponsibleProcess.Environment.kernel(resolver: resolver)
        let parentPID = parent.process.processIdentifier
        environment.responsiblePID = { _ in parentPID }

        try FileManager.default.removeItem(at: executable)

        let found = try ResponsibleProcess.lookup(forAuditToken: child.token, environment: environment).get()
        #expect(found.subject.pid == parentPID)
        #expect(found.executablePath == nil)
        #expect(found.signature.validity != .valid)
    }

    /// The app of an ordinary helper may quit while its connection is looked at. That is no unknown program.
    @Test("a responsible process that ended during the lookup is not named as an unknown program")
    func aResponsibleProcessThatEndedIsNotNamed() throws {
        let fixtures = CodeSignatureFixtures()
        let parent = try fixtures.startSleeper()
        let environment = ResponsibleProcess.Environment.kernel(resolver: ProcessIdentityResolver.live)
        #expect(environment.resolve(parent.token)?.executablePath != nil)

        parent.process.terminate()
        parent.process.waitUntilExit()

        #expect(environment.resolve(parent.token) == nil)
    }
}
