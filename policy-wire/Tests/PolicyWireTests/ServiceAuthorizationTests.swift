import Foundation
import ObjectiveC
import PolicyCore
import PolicyWire
import Testing

/// The authorization table (SRP-SVC-06): it names every call of the three roles, and its rows for the system extensions, the rules and
/// the configuration operations. The service's `RequestAuthorizerTests` pin how it is answered.
struct ServiceAuthorizationTests {
    /// The Swift base names of a protocol's Objective-C methods (`hideWithFlowID:withReply:` is `hide`).
    private func methodNames(_ proto: Protocol) -> Set<String> {
        var names = Set<String>()
        for required in [true, false] {
            var count: UInt32 = 0
            guard let list = protocol_copyMethodDescriptionList(proto, required, true, &count) else { continue }
            defer { free(list) }
            for index in 0..<Int(count) {
                guard let selector = list[index].name else { continue }
                let first = String(NSStringFromSelector(selector).split(separator: ":")[0])
                names.insert(first.range(of: "With", options: .backwards).map { String(first[..<$0.lowerBound]) } ?? first)
            }
        }
        return names
    }

    @Test("the table names every call of every role")
    func theTableNamesEveryCallOfEveryRole() {
        #expect(Set(AgentOperation.allCases.map(\.rawValue)) == methodNames(AgentRPC.self))
        #expect(Set(ProviderOperation.allCases.map(\.rawValue)) == methodNames(ProviderRPC.self))
        #expect(Set(LifecycleOperation.allCases.map(\.rawValue)) == methodNames(LifecycleRPC.self))
    }

    /// The system extensions' calls need only their own pinned, bound connection; flow calls also need a flow of that connection.
    @Test("provider and lifecycle calls need only their bound connection")
    func providerAndLifecycleCallsNeedOnlyTheirBoundConnection() {
        for operation in ProviderOperation.allCases {
            let expected: AuthorityRequirement = [.report, .poll, .retire].contains(operation) ? .ownFlow : .boundConnection
            #expect(operation.authority == OperationAuthority(expected), "\(operation.rawValue)")
        }
        for operation in LifecycleOperation.allCases { #expect(operation.authority == OperationAuthority(.boundConnection), "\(operation.rawValue)") }
    }

    @Test("rules and operations ask for the authority their ownership implies")
    func whatRulesAndOperationsNeed() {
        var own = Rule(id: "own", action: .deny)
        own.userID = 501
        var grouped = own
        grouped.groupID = "g"
        var other = own
        other.userID = 502
        #expect(ServiceAuthorization.ruleRequirement(own, callerUserID: 501) == .boundConnection)
        #expect(ServiceAuthorization.ruleRequirement(grouped, callerUserID: 501) == .writer)
        #expect(ServiceAuthorization.ruleRequirement(other, callerUserID: 501) == .writer)
        #expect(ServiceAuthorization.ruleRequirement(Rule(id: "all", action: .deny), callerUserID: 501) == .writerOr(.globalRuleEditing))
        #expect(ServiceAuthorization.ruleRequirement(own, callerUserID: nil) == .writer, "the service is never a rule's owner")
        #expect(ConfigurationOperation.setOperationMode(.silentDeny).requirement == .writer)
        #expect(ConfigurationOperation.upsertProfile(Profile(id: "p", name: "P")).requirement == .writer)
        #expect(ConfigurationOperation.setActiveProfile(nil).requirement == .writerOr(.profileSwitching))
        #expect(ConfigurationOperation.replaceConfiguration(Configuration(policy: Policy(rules: []))).requirement == .writerOr(.globalRuleEditing))
        #expect(ConfigurationOperation.deleteRule(id: "x").requirement == .ruleOwnership)
        #expect(IdentityChangeAction.acceptModification.requirement == .writerOr(.globalRuleEditing))
        #expect(IdentityChangeAction.disableIdentityCheck.requirement == .writerOr(.globalRuleEditing))
        #expect(IdentityChangeAction.denyAnyConnection.requirement == .ruleOwnership)
    }

    /// Pins invariants.md F32 and X26: the origin settings and which rows they gate.
    @Test("the origin settings gate terminal and GUI-scripting access")
    func theOriginRule() {
        var settings = ServiceSettings()
        #expect(ServiceAuthorization.originPermitted(.direct, by: settings))
        #expect(!ServiceAuthorization.originPermitted(.terminal, by: settings))
        #expect(!ServiceAuthorization.originPermitted(.guiScripting, by: settings))
        settings.allowTerminalAccess = true
        #expect(ServiceAuthorization.originPermitted(.terminal, by: settings))
        #expect(!ServiceAuthorization.originPermitted(.guiScripting, by: settings))
        #expect(AgentOperation.respond.authority.originCheck == .none, "a bare answer is not a write")
        #expect(AgentOperation.respondWithRule.authority.originCheck == .whenCarryingARule)
        #expect(AgentOperation.updateConfiguration.authority.originCheck == .always)
        #expect(AgentOperation.history.authority.originCheck == .none)
    }
}
