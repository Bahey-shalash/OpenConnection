import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import Testing

@testable import PolicyService

extension ServiceSettings {
    fileprivate static func with(_ change: (inout ServiceSettings) -> Void) -> ServiceSettings {
        var settings = ServiceSettings()
        change(&settings)
        return settings
    }
}

struct RequestAuthorizerTests {
    let me: UInt32 = 501
    var writer: ConfigurationActor { ConfigurationActor(userID: me, isAdministrator: true) }
    var user: ConfigurationActor { ConfigurationActor(userID: me, isAdministrator: false) }

    private func permits(_ operation: AgentOperation, _ actor: ConfigurationActor, _ settings: ServiceSettings) -> Bool {
        (try? RequestAuthorizer(settings: settings).authorize(operation, as: actor)) != nil
    }

    /// The authorizer's answer for every agent call: a writer, a user, a user with each opening setting, and the service itself.
    @Test("every agent call is answered for a writer, a user and the service")
    func everyAgentCallForAWriterAUserAndTheService() throws {
        let global = ServiceSettings.with { $0.allowGlobalRuleEditing = true }
        let noSwitching = ServiceSettings.with { $0.allowProfileSwitching = false }
        let writerOnly: Set<AgentOperation> = [
            .updateSettings, .recryptConfiguration, .logCategories, .setLogCategory, .eraseHistory, .acceptStatisticsRollback
        ]
        let globalEditing: Set<AgentOperation> = [
            .addSubscription, .removeSubscription, .setSubscriptionActive, .updateSubscription, .setSubscriptionSchedule, .removeCodeRequirement
        ]
        for operation in AgentOperation.allCases {
            let name = operation.rawValue
            #expect(permits(operation, writer, ServiceSettings()), "\(name) for a writer")
            #expect(permits(operation, .internal, noSwitching), "\(name) for the service")
            let byUser = permits(operation, user, ServiceSettings())
            #expect(byUser == (!writerOnly.contains(operation) && !globalEditing.contains(operation)), "\(name) for a user")
            #expect(permits(operation, user, global) == !writerOnly.contains(operation), "\(name) for a user with global editing")
            if operation == .setActiveProfile { #expect(!(permits(operation, user, noSwitching)), "switching off") }
        }
    }

    /// Pins invariants.md F32, X25 and X26 in the table: reads and bare answers take any origin; every write, a reply with a rule and the
    /// identity-change panel need "Allow access via Terminal" or "Allow GUI scripting", writers included. The service itself has no origin.
    @Test("the origin gate refuses writes from a terminal or a scripting host without their setting")
    func theOriginGate() {
        let terminal = ConfigurationActor(userID: me, isAdministrator: true, origin: .terminal)
        let scripting = ConfigurationActor(userID: me, isAdministrator: true, origin: .guiScripting)
        for operation in AgentOperation.allCases {
            let gated = operation.authority.originCheck == .always
            #expect(permits(operation, terminal, ServiceSettings()) == !gated, "\(operation.rawValue)")
            #expect(permits(operation, scripting, ServiceSettings()) == !gated, "\(operation.rawValue)")
            #expect(permits(operation, terminal, ServiceSettings.with { $0.allowTerminalAccess = true }), "\(operation.rawValue)")
            #expect(permits(operation, scripting, ServiceSettings.with { $0.allowGUIScripting = true }), "\(operation.rawValue)")
        }
        let authorizer = RequestAuthorizer(settings: ServiceSettings())
        var once = Rule(id: "", action: .allow)
        once.lifetime = Lifetime(.once)
        #expect(throws: Never.self) { try authorizer.authorizeReply(rule: nil, as: terminal) }
        #expect(throws: (any Error).self, "a once rule from a terminal") { try authorizer.authorizeReply(rule: once, as: terminal) }
        #expect(throws: Never.self) { try authorizer.authorizeReply(rule: once, as: user) }
        #expect(throws: (any Error).self, "a lasting rule for everyone") { try authorizer.authorizeReply(rule: Rule(id: "", action: .allow), as: user) }
    }

    /// Pins invariants.md F31 and X23 through the table: what each rule and each configuration operation needs.
    @Test("a rule and a configuration operation need the rights their owner and kind ask for")
    func ruleOwnershipAndConfigurationOperations() throws {
        let authorizer = RequestAuthorizer(settings: ServiceSettings())
        var own = Rule(id: "own", action: .deny)
        own.userID = me
        var grouped = own
        grouped.groupID = "g"
        var other = own
        other.userID = me &+ 1
        #expect(authorizer.mayEdit(own, user))
        #expect(!(authorizer.mayEdit(grouped, user)))
        #expect(!(authorizer.mayEdit(other, user)))
        #expect(authorizer.mayEdit(other, .internal))
        let saved = ["taken": other]
        var takeover = own
        takeover.id = "taken"
        #expect(throws: Never.self) { try authorizer.authorize([.upsertRule(own)], existing: { saved[$0] }, as: user) }
        #expect(throws: (any Error).self, "another user's rule, sent as own") {
            try authorizer.authorize([.upsertRule(takeover)], existing: { saved[$0] }, as: user)
        }
        #expect(throws: (any Error).self) { try authorizer.authorize([.deleteRule(id: "taken")], existing: { saved[$0] }, as: user) }
        #expect(throws: Never.self) { try authorizer.authorize([.deleteRule(id: "taken")], existing: { saved[$0] }, as: writer) }
        #expect(throws: (any Error).self) { try authorizer.authorize([.setOperationMode(.silentDeny)], existing: { saved[$0] }, as: user) }
        #expect(throws: (any Error).self) { try authorizer.authorizeIdentityChange(.disableIdentityCheck, as: user) }
        #expect(throws: Never.self) { try authorizer.authorizeIdentityChange(.denyAnyConnection, as: user) }
    }

    /// Pins invariants.md X27: other users' rows for a writer only, and only while "Hide my connections from other users" is off.
    @Test("other users' rows are shown to a writer only while the hide setting is off")
    func otherUsersRows() {
        let shown = ServiceSettings.with { $0.hideConnectionsFromOtherUsers = false }
        #expect(!(RequestAuthorizer(settings: ServiceSettings()).mayShowOtherUsers(writer)), "hidden by default")
        #expect(RequestAuthorizer(settings: shown).mayShowOtherUsers(writer))
        #expect(RequestAuthorizer(settings: shown).mayShowOtherUsers(.internal))
        #expect(!(RequestAuthorizer(settings: shown).mayShowOtherUsers(user)))
    }

    /// Pins invariants.md X24 (owner decision 2): a list names the writers; without one the members of `admin` are the writers, and a
    /// user the directory cannot resolve is not one.
    @Test("the writers are the listed users, or the members of admin when no list is given")
    func whoTheWritersAre() {
        let admins = FixedGroupMembership.admins([me])
        #expect(ConfigurationWriters(listed: nil, membership: admins).includes(me), "an admin member, no list")
        #expect(!(ConfigurationWriters(listed: nil, membership: admins).includes(me &+ 1)), "not an admin member, no list")
        #expect(ConfigurationWriters(listed: [me &+ 1], membership: admins).includes(me &+ 1), "listed, not an admin member")
        #expect(!(ConfigurationWriters(listed: [me &+ 1], membership: admins).includes(me)), "an admin member the list leaves out")
        #expect(!(ConfigurationWriters(listed: [], membership: admins).includes(me)), "an empty list makes nobody a writer")
        #expect(!(ConfigurationWriters(listed: nil, membership: FixedGroupMembership([:])).includes(me)), "no admin group answers")
        #expect(ServiceAuthorization.administratorGroup == "admin")
    }
}
