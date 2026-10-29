import Foundation
import ObjectiveC
import PolicyCore
import PolicyWire
import XCTest

/// The authorization table (SRP-SVC-06): it names every call of the three roles, and its rows for the system extensions, the rules and
/// the configuration operations. The service's `RequestAuthorizerTests` pin how it is answered.
final class ServiceAuthorizationTests: XCTestCase {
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

    func testTheTableNamesEveryCallOfEveryRole() {
        XCTAssertEqual(Set(AgentOperation.allCases.map(\.rawValue)), methodNames(AgentRPC.self))
        XCTAssertEqual(Set(ProviderOperation.allCases.map(\.rawValue)), methodNames(ProviderRPC.self))
        XCTAssertEqual(Set(LifecycleOperation.allCases.map(\.rawValue)), methodNames(LifecycleRPC.self))
    }

    /// The system extensions' calls need only their own pinned, bound connection; flow calls also need a flow of that connection.
    func testProviderAndLifecycleCallsNeedOnlyTheirBoundConnection() {
        for operation in ProviderOperation.allCases {
            let expected: AuthorityRequirement = [.report, .poll, .retire].contains(operation) ? .ownFlow : .boundConnection
            XCTAssertEqual(operation.authority, OperationAuthority(expected), operation.rawValue)
        }
        for operation in LifecycleOperation.allCases { XCTAssertEqual(operation.authority, OperationAuthority(.boundConnection), operation.rawValue) }
    }

    func testWhatRulesAndOperationsNeed() {
        var own = Rule(id: "own", action: .deny)
        own.userID = 501
        var grouped = own
        grouped.groupID = "g"
        var other = own
        other.userID = 502
        XCTAssertEqual(ServiceAuthorization.ruleRequirement(own, callerUserID: 501), .boundConnection)
        XCTAssertEqual(ServiceAuthorization.ruleRequirement(grouped, callerUserID: 501), .writer)
        XCTAssertEqual(ServiceAuthorization.ruleRequirement(other, callerUserID: 501), .writer)
        XCTAssertEqual(ServiceAuthorization.ruleRequirement(Rule(id: "all", action: .deny), callerUserID: 501), .writerOr(.globalRuleEditing))
        XCTAssertEqual(ServiceAuthorization.ruleRequirement(own, callerUserID: nil), .writer, "the service is never a rule's owner")
        XCTAssertEqual(ConfigurationOperation.setOperationMode(.silentDeny).requirement, .writer)
        XCTAssertEqual(ConfigurationOperation.upsertProfile(Profile(id: "p", name: "P")).requirement, .writer)
        XCTAssertEqual(ConfigurationOperation.setActiveProfile(nil).requirement, .writerOr(.profileSwitching))
        XCTAssertEqual(ConfigurationOperation.replaceConfiguration(Configuration(policy: Policy(rules: []))).requirement, .writerOr(.globalRuleEditing))
        XCTAssertEqual(ConfigurationOperation.deleteRule(id: "x").requirement, .ruleOwnership)
        XCTAssertEqual(IdentityChangeAction.acceptModification.requirement, .writerOr(.globalRuleEditing))
        XCTAssertEqual(IdentityChangeAction.disableIdentityCheck.requirement, .writerOr(.globalRuleEditing))
        XCTAssertEqual(IdentityChangeAction.denyAnyConnection.requirement, .ruleOwnership)
    }

    /// Pins invariants.md F32 and X26: the origin settings and which rows they gate.
    func testTheOriginRule() {
        var settings = ServiceSettings()
        XCTAssertTrue(ServiceAuthorization.originPermitted(.direct, by: settings))
        XCTAssertFalse(ServiceAuthorization.originPermitted(.terminal, by: settings))
        XCTAssertFalse(ServiceAuthorization.originPermitted(.guiScripting, by: settings))
        settings.allowTerminalAccess = true
        XCTAssertTrue(ServiceAuthorization.originPermitted(.terminal, by: settings))
        XCTAssertFalse(ServiceAuthorization.originPermitted(.guiScripting, by: settings))
        XCTAssertEqual(AgentOperation.respond.authority.originCheck, .none, "a bare answer is not a write")
        XCTAssertEqual(AgentOperation.respondWithRule.authority.originCheck, .whenCarryingARule)
        XCTAssertEqual(AgentOperation.updateConfiguration.authority.originCheck, .always)
        XCTAssertEqual(AgentOperation.history.authority.originCheck, .none)
    }
}
