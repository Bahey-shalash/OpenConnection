import XCTest
import Foundation
import PolicyCore
import PortsTestSupport
import ProcessIdentityBoundary
@testable import PolicyService
import PolicyWire

/// Who may call what (SRP-SVC-06, SRP-SVC-07, DIP-SVC-04): the authorizer's answer to the table (`ServiceAuthorizationTests` in the
/// wire package pins the table itself) for a writer, a user and the service itself, who the writers are (owner decision 2), and the
/// code pin of each listener role.
final class RequestAuthorizerTests: XCTestCase, @unchecked Sendable {
    let me: UInt32 = 501
    var writer: ConfigurationActor { ConfigurationActor(userID: me, isAdministrator: true) }
    var user: ConfigurationActor { ConfigurationActor(userID: me, isAdministrator: false) }

    /// The authorizer's answer for every agent call: a writer, a user, a user with each opening setting, and the service itself.
    func testEveryAgentCallForAWriterAUserAndTheService() throws {
        let global = ServiceSettings.with { $0.allowGlobalRuleEditing = true }
        let noSwitching = ServiceSettings.with { $0.allowProfileSwitching = false }
        let writerOnly: Set<AgentOperation> = [.updateSettings, .recryptConfiguration, .logCategories, .setLogCategory, .eraseHistory]
        let globalEditing: Set<AgentOperation> = [
            .addSubscription, .removeSubscription, .setSubscriptionActive, .updateSubscription, .setSubscriptionSchedule, .removeCodeRequirement
        ]
        for operation in AgentOperation.allCases {
            let name = operation.rawValue
            XCTAssertTrue(permits(operation, writer, ServiceSettings()), "\(name) for a writer")
            XCTAssertTrue(permits(operation, .internal, noSwitching), "\(name) for the service")
            let byUser = permits(operation, user, ServiceSettings())
            XCTAssertEqual(byUser, !writerOnly.contains(operation) && !globalEditing.contains(operation), "\(name) for a user")
            XCTAssertEqual(permits(operation, user, global), !writerOnly.contains(operation), "\(name) for a user with global editing")
            if operation == .setActiveProfile { XCTAssertFalse(permits(operation, user, noSwitching), "switching off") }
        }
    }

    /// Pins invariants.md F32, X25 and X26 in the table: reads and bare answers take any origin; every write, a reply with a rule and the
    /// identity-change panel need "Allow access via Terminal" or "Allow GUI scripting", writers included. The service itself has no origin.
    func testTheOriginGate() {
        let terminal = ConfigurationActor(userID: me, isAdministrator: true, origin: .terminal)
        let scripting = ConfigurationActor(userID: me, isAdministrator: true, origin: .guiScripting)
        for operation in AgentOperation.allCases {
            let gated = operation.authority.originCheck == .always
            XCTAssertEqual(permits(operation, terminal, ServiceSettings()), !gated, operation.rawValue)
            XCTAssertEqual(permits(operation, scripting, ServiceSettings()), !gated, operation.rawValue)
            XCTAssertTrue(permits(operation, terminal, ServiceSettings.with { $0.allowTerminalAccess = true }), operation.rawValue)
            XCTAssertTrue(permits(operation, scripting, ServiceSettings.with { $0.allowGUIScripting = true }), operation.rawValue)
        }
        let authorizer = RequestAuthorizer(settings: ServiceSettings())
        var once = Rule(id: "", action: .allow)
        once.lifetime = Lifetime(.once)
        XCTAssertNoThrow(try authorizer.authorizeReply(rule: nil, as: terminal), "a bare answer from a terminal")
        XCTAssertThrowsError(try authorizer.authorizeReply(rule: once, as: terminal), "a once rule from a terminal")
        XCTAssertNoThrow(try authorizer.authorizeReply(rule: once, as: user), "a once rule needs no writer")
        XCTAssertThrowsError(try authorizer.authorizeReply(rule: Rule(id: "", action: .allow), as: user), "a lasting rule for everyone")
    }

    /// Pins invariants.md F31 and X23 through the table: what each rule and each configuration operation needs.
    func testRuleOwnershipAndConfigurationOperations() throws {
        let authorizer = RequestAuthorizer(settings: ServiceSettings())
        var own = Rule(id: "own", action: .deny)
        own.userID = me
        var grouped = own
        grouped.groupID = "g"
        var other = own
        other.userID = me &+ 1
        XCTAssertTrue(authorizer.mayEdit(own, user))
        XCTAssertFalse(authorizer.mayEdit(grouped, user))
        XCTAssertFalse(authorizer.mayEdit(other, user))
        XCTAssertTrue(authorizer.mayEdit(other, .internal))
        let saved = ["taken": other]
        var takeover = own
        takeover.id = "taken"
        XCTAssertNoThrow(try authorizer.authorize([.upsertRule(own)], existing: { saved[$0] }, as: user))
        XCTAssertThrowsError(try authorizer.authorize([.upsertRule(takeover)], existing: { saved[$0] }, as: user), "another user's rule, sent as own")
        XCTAssertThrowsError(try authorizer.authorize([.deleteRule(id: "taken")], existing: { saved[$0] }, as: user))
        XCTAssertNoThrow(try authorizer.authorize([.deleteRule(id: "taken")], existing: { saved[$0] }, as: writer))
        XCTAssertThrowsError(try authorizer.authorize([.setOperationMode(.silentDeny)], existing: { saved[$0] }, as: user))
        XCTAssertThrowsError(try authorizer.authorizeIdentityChange(.disableIdentityCheck, as: user))
        XCTAssertNoThrow(try authorizer.authorizeIdentityChange(.denyAnyConnection, as: user))
    }

    /// Pins invariants.md X27: other users' rows for a writer only, and only while "Hide my connections from other users" is off.
    func testOtherUsersRows() {
        let shown = ServiceSettings.with { $0.hideConnectionsFromOtherUsers = false }
        XCTAssertFalse(RequestAuthorizer(settings: ServiceSettings()).mayShowOtherUsers(writer), "hidden by default")
        XCTAssertTrue(RequestAuthorizer(settings: shown).mayShowOtherUsers(writer))
        XCTAssertTrue(RequestAuthorizer(settings: shown).mayShowOtherUsers(.internal))
        XCTAssertFalse(RequestAuthorizer(settings: shown).mayShowOtherUsers(user))
    }

    /// Pins invariants.md X24 (owner decision 2): a list names the writers; without one the members of `admin` are the writers, and a
    /// user the directory cannot resolve is not one.
    func testWhoTheWritersAre() {
        let admins = FixedGroupMembership.admins([me])
        XCTAssertTrue(ConfigurationWriters(listed: nil, membership: admins).includes(me), "an admin member, no list")
        XCTAssertFalse(ConfigurationWriters(listed: nil, membership: admins).includes(me &+ 1), "not an admin member, no list")
        XCTAssertTrue(ConfigurationWriters(listed: [me &+ 1], membership: admins).includes(me &+ 1), "listed, not an admin member")
        XCTAssertFalse(ConfigurationWriters(listed: [me &+ 1], membership: admins).includes(me), "an admin member the list leaves out")
        XCTAssertFalse(ConfigurationWriters(listed: [], membership: admins).includes(me), "an empty list makes nobody a writer")
        XCTAssertFalse(ConfigurationWriters(listed: nil, membership: FixedGroupMembership([:])).includes(me), "no admin group answers")
        XCTAssertEqual(ServiceAuthorization.administratorGroup, "admin")
    }

    /// DIP-SVC-04: the provider and lifecycle listeners refuse a peer that fails their pin, as the agent listener does
    /// (`AgentIPCTests.testWrongCodePinRejectsRealMessage`), and deliver their own calls to a peer that passes it.
    func testEachRoleRefusesAPeerThatFailsItsPin() async throws {
        let wrong = try PeerCodePin.codeDirectoryHash(Data(repeating: 0, count: 20))
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let right = try PeerCodePin.codeDirectoryHash(XCTUnwrap(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        for (pin, expected) in [(wrong, false), (right, true)] {
            let provider = AuthenticatedProviderListener(listener: .anonymous(), pin: pin, coordinator: try PolicyCoordinator(policy: Policy(rules: [])))
            let lifecycle = AuthenticatedLifecycleListener(listener: .anonymous(), pin: pin, tracker: ProcessLifecycleTracker())
            provider.activate()
            lifecycle.activate()
            let providerReady = await ready(provider.listener.endpoint, ProviderRPC.self) { proxy, done in (proxy as? ProviderRPC)?.ready { _ in done() } }
            let lifecycleReady = await ready(lifecycle.listener.endpoint, LifecycleRPC.self) { proxy, done in (proxy as? LifecycleRPC)?.ready { _ in done() } }
            XCTAssertEqual(providerReady, expected, "provider, right pin \(expected)")
            XCTAssertEqual(lifecycleReady, expected, "lifecycle, right pin \(expected)")
            await provider.stop()
            lifecycle.invalidate()
        }
    }

    private func permits(_ operation: AgentOperation, _ actor: ConfigurationActor, _ settings: ServiceSettings) -> Bool {
        (try? RequestAuthorizer(settings: settings).authorize(operation, as: actor)) != nil
    }
    /// Whether one call's reply block ran (true) or the connection failed first (false).
    private func ready(_ endpoint: NSXPCListenerEndpoint, _ proto: Protocol, _ send: (AnyObject, @escaping @Sendable () -> Void) -> Void) async -> Bool {
        let connection = NSXPCConnection(listenerEndpoint: endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: proto)
        connection.resume()
        defer { connection.invalidate() }
        let answered = LockedBox<Bool?>(nil)
        let done = expectation(description: "reply or failure")
        done.assertForOverFulfill = false
        let proxy = connection.remoteObjectProxyWithErrorHandler { _ in
            answered.mutate { if $0 == nil { $0 = false } }
            done.fulfill()
        }
        send(proxy as AnyObject) {
            answered.mutate { if $0 == nil { $0 = true } }
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 5)
        return answered.value ?? false
    }
}

extension ServiceSettings {
    fileprivate static func with(_ change: (inout ServiceSettings) -> Void) -> ServiceSettings {
        var settings = ServiceSettings()
        change(&settings)
        return settings
    }
}
