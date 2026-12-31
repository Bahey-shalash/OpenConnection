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
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var terminal: ConfigurationActor { ConfigurationActor(userID: me, isAdministrator: true, origin: .terminal) }
    var scripting: ConfigurationActor { ConfigurationActor(userID: me, isAdministrator: true, origin: .guiScripting) }
    var writer: ConfigurationActor { ConfigurationActor(userID: me, isAdministrator: true) }
    var user: ConfigurationActor { ConfigurationActor(userID: me, isAdministrator: false) }

    private func permits(_ operation: AgentOperation, _ actor: ConfigurationActor, _ settings: ServiceSettings) -> Bool {
        (try? RequestAuthorizer(settings: settings, now: now).authorize(operation, as: actor)) != nil
    }

    /// The authorizer's answer for every agent call: a writer, a user, a user with each opening setting, and the service itself.
    @Test("every agent call is answered for a writer, a user and the service")
    func everyAgentCallForAWriterAUserAndTheService() throws {
        let global = ServiceSettings.with { $0.allowGlobalRuleEditing = true }
        let noSwitching = ServiceSettings.with { $0.allowProfileSwitching = false }
        let writerOnly: Set<AgentOperation> = [
            .updateSettings, .recryptConfiguration, .logCategories, .setLogCategory, .eraseHistory, .acceptStatisticsRollback, .programAccessLog,
            .setErasesOnRemoval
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

    /// Settings under which programs of this kind hold `access` for one more hour.
    private func permitting(_ access: Set<ProgramAccess>, _ origin: ClientOrigin = .terminal) -> ServiceSettings {
        .with {
            $0.allowTerminalAccess = origin == .terminal
            $0.allowGUIScripting = origin == .guiScripting
            $0.programAccess = access
            $0.programAccessUntil = Int64(now.timeIntervalSince1970) + 3_600
        }
    }

    /// Pins invariants.md F32, X25 and X26 in the table: another program reads the state of the service and no more, writers included. Each
    /// permission opens its own calls, and none opens what is the app's alone, such as an answer to a prompt.
    @Test("another program holds only what it was permitted, and never the app's own calls")
    func theOriginGate() {
        let all = Set(ProgramAccess.allCases)
        for operation in AgentOperation.allCases {
            let name = operation.rawValue
            let check = operation.authority.originCheck
            let open = [.none, .recorded, .eachOperation].contains(check)
            for actor in [terminal, scripting] {
                #expect(permits(operation, actor, ServiceSettings()) == open, "\(name)")
                #expect(permits(operation, actor, permitting(all, actor.origin)) == (check != .app), "\(name)")
                let others: ClientOrigin = actor.origin == .terminal ? .guiScripting : .terminal
                #expect(permits(operation, actor, permitting(all, others)) == open, "\(name): the other switch does not help")
            }
            for access in ProgramAccess.allCases {
                #expect(permits(operation, terminal, permitting([access])) == (open || check == .access(access)), "\(name) with \(access.rawValue)")
            }
        }
        for operation in [AgentOperation.respond, .respondWithRule, .cancelPrompt, .cancelTerminatedPrompts, .prompts, .resolveIdentityChange] {
            #expect(operation.authority.originCheck == .app, "\(operation.rawValue)")
        }
    }

    /// A switch an earlier version left on names no permission and no end, so it opens nothing.
    @Test("a permission needs an end that lies ahead")
    func aPermissionNeedsAnEndThatLiesAhead() {
        var settings = permitting([.readHistory])
        #expect(permits(.history, terminal, settings))
        settings.programAccessUntil = Int64(now.timeIntervalSince1970)
        #expect(!permits(.history, terminal, settings), "the moment it ends")
        settings.programAccessUntil = nil
        #expect(!permits(.history, terminal, settings))
        #expect(!permits(.history, terminal, .with { $0.allowTerminalAccess = true }))
    }

    @Test("each operation of a change asks for its own permission")
    func eachOperationOfAChangeAsksForItsOwnPermission() {
        func allows(_ operation: ConfigurationOperation, _ access: Set<ProgramAccess>) -> Bool {
            (try? RequestAuthorizer(settings: permitting(access), now: now).authorize([operation], existing: { _ in nil }, as: terminal)) != nil
        }
        let rule = ConfigurationOperation.upsertRule(Rule(id: "r", action: .allow))
        let open = ConfigurationOperation.upsertProfile(Profile(id: "p", name: "P", mode: .silentAllow))
        let everything = ConfigurationOperation.replaceConfiguration(Configuration(policy: Policy(rules: [])))
        #expect(!allows(rule, []))
        #expect(!allows(rule, [.changeSettings, .reduceProtection, .readHistory]))
        #expect(allows(rule, [.changeRules]))
        #expect(!allows(.setOperationMode(.silentDeny), [.changeRules]))
        #expect(allows(.setOperationMode(.silentDeny), [.changeSettings]))
        #expect(!allows(.setOperationMode(.silentAllow), [.changeSettings]))
        #expect(allows(.setOperationMode(.silentAllow), [.changeSettings, .reduceProtection]))
        #expect(!allows(open, [.changeSettings]))
        #expect(!allows(everything, [.changeRules, .changeSettings]))
        #expect(allows(everything, [.changeRules, .changeSettings, .reduceProtection]))
    }

    /// Reading the history is for what the caller's own programs connected to.
    @Test("no program shows other people's connections")
    func noProgramShowsOtherPeoplesConnections() {
        let hiding = permitting(Set(ProgramAccess.allCases))
        var showing = hiding
        showing.hideConnectionsFromOtherUsers = false
        func saves(_ proposed: ServiceSettings, over current: ServiceSettings, as actor: ConfigurationActor) -> Bool {
            (try? RequestAuthorizer(settings: current, now: now).authorizeSettings(proposed, as: actor)) != nil
        }
        #expect(!saves(showing, over: hiding, as: terminal))
        #expect(saves(hiding, over: showing, as: terminal), "hiding them is fine")
        #expect(saves(showing, over: hiding, as: writer), "the app")
    }

    /// The invariant of the automation mode: no program extends its own reach, whatever it was permitted.
    @Test("no program can permit programs more")
    func noProgramCanPermitProgramsMore() {
        let current = permitting([.changeSettings, .reduceProtection])
        func saves(_ actor: ConfigurationActor, from settings: ServiceSettings? = nil, _ change: (inout ServiceSettings) -> Void) -> Bool {
            var proposed = settings ?? current
            change(&proposed)
            return (try? RequestAuthorizer(settings: settings ?? current, now: now).authorizeSettings(proposed, as: actor)) != nil
        }
        #expect(saves(terminal) { $0.filterVerification = true })
        #expect(!saves(terminal) { $0.allowGUIScripting = true }, "the other switch")
        #expect(!saves(terminal) { $0.programAccess.insert(.changeRules) })
        #expect(!saves(terminal) { $0.programAccessUntil = 1_800_003_601 }, "a later end")
        #expect(saves(terminal) { $0.programAccess = [] }, "less is fine")
        #expect(saves(terminal) { $0.allowTerminalAccess = false })
        #expect(
            saves(writer) {
                $0.allowGUIScripting = true
                $0.programAccess = Set(ProgramAccess.allCases)
                $0.programAccessUntil = 1_900_000_000
            }, "the app")
        // A change that lets more through needs its own permission.
        let changes: [(inout ServiceSettings) -> Void] = [
            { $0.filterEnabled = false }, { $0.dnsBlocking = false }, { $0.blockAllTraffic = false }, { $0.filterFailMode = .denyOnOverload },
            { $0.allowApplePrograms = true }, { $0.additionalLocalRanges.append("0.0.0.0/1") }, { $0.dnsProxy = Data("other".utf8) },
            { $0.dnsProxy = nil }, { $0.allowGlobalRuleEditing = true }, { $0.allowProfileSwitching = true }
        ]
        var strict = permitting([.changeSettings])
        strict.blockAllTraffic = true
        strict.filterFailMode = .denyAll
        strict.allowApplePrograms = false
        strict.additionalLocalRanges = ["10.0.0.0/8"]
        strict.dnsProxy = Data("mine".utf8)
        strict.allowProfileSwitching = false
        for (index, change) in changes.enumerated() {
            #expect(!saves(terminal, from: strict, change), "change \(index)")
            var permitted = strict
            permitted.programAccess.insert(.reduceProtection)
            #expect(saves(terminal, from: permitted, change), "change \(index)")
        }
        #expect(saves(terminal, from: strict) { $0.additionalLocalRanges = [] }, "fewer local addresses are stricter")
        #expect(!saves(ConfigurationActor(userID: me, isAdministrator: false, origin: .terminal)) { $0.filterVerification = true }, "not a writer")
    }

    @Test("a prompt reply with a rule needs the app, and a lasting one the rule's rights")
    func promptReplies() {
        let authorizer = RequestAuthorizer(settings: permitting(Set(ProgramAccess.allCases)), now: now)
        var once = Rule(id: "", action: .allow)
        once.lifetime = Lifetime(.once)
        #expect(throws: (any Error).self) { try authorizer.authorizeReply(rule: nil, as: terminal) }
        #expect(throws: (any Error).self) { try authorizer.authorizeReply(rule: once, as: terminal) }
        #expect(throws: Never.self) { try authorizer.authorizeReply(rule: once, as: user) }
        #expect(throws: (any Error).self, "a lasting rule for everyone") { try authorizer.authorizeReply(rule: Rule(id: "", action: .allow), as: user) }
    }

    /// Pins invariants.md F31 and X23 through the table: what each rule and each configuration operation needs.
    @Test("a rule and a configuration operation need the rights their owner and kind ask for")
    func ruleOwnershipAndConfigurationOperations() throws {
        let authorizer = RequestAuthorizer(settings: ServiceSettings(), now: now)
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
        #expect(!(RequestAuthorizer(settings: ServiceSettings(), now: now).mayShowOtherUsers(writer)), "hidden by default")
        #expect(RequestAuthorizer(settings: shown, now: now).mayShowOtherUsers(writer))
        #expect(RequestAuthorizer(settings: shown, now: now).mayShowOtherUsers(.internal))
        #expect(!(RequestAuthorizer(settings: shown, now: now).mayShowOtherUsers(user)))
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
