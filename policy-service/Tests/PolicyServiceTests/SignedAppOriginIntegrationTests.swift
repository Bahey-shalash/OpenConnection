import Foundation
import PolicyWire
import PolicyWireTestSupport
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import PolicyService

/// Which processes the service takes for the app, checked on this test process and on real other ones.
@Suite(.tags(.integration))
struct SignedAppOriginIntegrationTests {
    /// This test process stands in for the app: it is pinned by its own code hash.
    private func thisProcess() throws -> PeerCodePin {
        let identity = try AuditProcessIdentity.resolveTrustedAuditToken(AuditProcessIdentity.currentProcessAuditToken())
        return try .codeDirectoryHash(#require(identity.codeDirectoryHash))
    }

    @Test("the app itself is a direct client")
    func theAppIsDirect() throws {
        #expect(SignedAppOriginClassifier(app: try thisProcess(), ancestry: FixedClientOrigin(.direct)).origin(ofProcess: getpid()) == .direct)
    }

    @Test("a client that is not the app needs the Terminal setting, whoever started it")
    func anyOtherClientIsATerminalClient() throws {
        let app = try thisProcess()
        let direct = FixedClientOrigin(.direct)
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/bin/sleep")
        tool.arguments = ["30"]
        try tool.run()
        defer { tool.terminate() }
        #expect(SignedAppOriginClassifier(app: app, ancestry: direct).origin(ofProcess: tool.processIdentifier) == .terminal)
        #expect(SignedAppOriginClassifier(app: app, ancestry: direct).origin(ofProcess: 0x7FFF_FFF0) == .terminal, "a process that is gone")
        let otherApp = try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifier: "local.openconnection.app")
        #expect(SignedAppOriginClassifier(app: otherApp, ancestry: direct).origin(ofProcess: getpid()) == .terminal, "another signature")
    }

    @Test("a terminal or a scripting host above the app still counts", arguments: [ClientOrigin.terminal, .guiScripting])
    func theAncestryStillCounts(origin: ClientOrigin) throws {
        #expect(SignedAppOriginClassifier(app: try thisProcess(), ancestry: FixedClientOrigin(origin)).origin(ofProcess: getpid()) == origin)
    }
}
