import CryptoKit
import PolicyCore
import PolicyService
import ProcessIdentityBoundary
@testable import OpenConnectionKit
import PolicyWire
import Foundation
import Testing

/// The identity-change panel of an alert: the answers resolve through the service.
extension AlertCoordinatorTests {
    // identity change panel
    private func change() throws -> IdentityChange {
        let stored: [String: Any] = [
            "identifier": "com.example.tool", "teamIdentifier": "ABCDE12345", "cdHash": Data([1, 2, 3]).base64EncodedString(), "signatureKind": "developer",
            "requirement": "identifier \"com.example.tool\"", "storedAt": "2026-10-01T00:00:00Z"
        ]
        let current: [String: Any] = [
            "identifier": "com.example.tool", "teamIdentifier": "ZZZZZ99999", "cdHash": Data([9, 9]).base64EncodedString(), "signatureKind": "developer",
            "designatedRequirement": "identifier \"com.example.tool\"", "validity": "valid"
        ]
        return try FakeBackend.decode([
            "severity": "modified",
            "subjects": [
                [
                    "role": "process", "path": "/usr/local/bin/tool", "stored": stored, "current": current, "issues": ["teamChanged", "codeHashChanged"],
                    "acceptable": true
                ]
            ]
        ])
    }

    private final class IdentitySource: PromptSource, @unchecked Sendable {
        var requests: [AlertRequest]
        private(set) var actions: [IdentityChangeAction] = []
        var next: AlertRequest?
        /// Set to have Deny answer the connection while its rule is not saved.
        var ruleError: String?
        init(_ r: [AlertRequest]) { requests = r }
        func fetchRequests() async throws -> [AlertRequest] { requests }
        func respond(to request: AlertRequest, action: Action) async throws { requests.removeAll { $0.id == request.id } }
        func resolvesIdentityChange(_ request: AlertRequest) async -> Bool { request.identityChange != nil }
        func resolveIdentityChange(_ request: AlertRequest, action: IdentityChangeAction) async throws -> IdentityResolution {
            actions.append(action)
            if action == .denyAnyConnection {
                requests.removeAll { $0.id == request.id }
                return IdentityResolution(
                    action: action, answered: true, answeredAs: .deny, next: nil, updatedKeys: [], removedKeys: [],
                    ruleID: ruleError == nil ? "deny-1" : nil, ruleError: ruleError)
            }
            return IdentityResolution(
                action: action, answered: false, answeredAs: nil, next: next, updatedKeys: ["k"], removedKeys: [], ruleID: nil, ruleError: nil)
        }
    }

    @Test("Deny in the identity panel answers the flow and leaves the queue")
    func denyInTheIdentityPanelAnswersTheFlowAndLeavesTheQueue() async throws {
        let req = AlertRequest(
            flowID: UUID().uuidString, processPath: "/usr/local/bin/tool", processCodeID: "com.example.tool", processTeam: "ZZZZZ99999",
            remoteAddress: "203.0.113.7", remotePort: 443, identityChange: try change())
        let source = IdentitySource([req])
        let store = makeStore()
        let c = AlertCoordinator()
        c.context.source = source
        c.context.authoring = store.repository
        c.context.settings = { store.settings.alert }
        await c.refresh()
        #expect(c.identity.identityViaService(req))
        await c.resolveIdentity(.denyAnyConnection, by: .person)
        #expect(source.actions == [.denyAnyConnection])
        #expect(c.queue.pending.isEmpty)
        #expect(c.status.contains("Every connection of this app is now blocked"))
    }

    @Test("Block This App whose rule is not saved says so where it stays readable")
    func denyWhoseRuleIsNotSavedSaysSo() async throws {
        let req = AlertRequest(
            flowID: UUID().uuidString, processPath: "/usr/local/bin/tool", processCodeID: "com.example.tool", processTeam: "ZZZZZ99999",
            remoteAddress: "203.0.113.7", remotePort: 443, identityChange: try change())
        let source = IdentitySource([req])
        source.ruleError = "storage-failure"
        let c = AlertCoordinator()
        c.context.source = source
        c.context.authoring = makeStore().repository
        await c.refresh()
        await c.resolveIdentity(.denyAnyConnection, by: .person)
        #expect(c.queue.pending.isEmpty)
        #expect(!c.status.contains("Every connection of this app is now blocked"), "\(c.status)")
        #expect(c.status.contains("storage-failure"), "\(c.status)")
        // The question is gone, so the failure needs a card of its own.
        #expect(c.queue.currentGeneral?.message.contains("storage-failure") == true)
        #expect(c.queue.nextKind == .general)
    }

    @Test("accepting the modification keeps asking when the policy still asks")
    func acceptingTheModificationKeepsAskingWhenPolicyStillAsks() async throws {
        var req = AlertRequest(
            flowID: UUID().uuidString, processPath: "/usr/local/bin/tool", processCodeID: "com.example.tool", processTeam: "ZZZZZ99999",
            remoteAddress: "203.0.113.7", remotePort: 443, identityChange: try change())
        let source = IdentitySource([req])
        var follow = req
        follow = AlertRequest(
            id: req.id, flowID: req.flowID, processPath: req.processPath, processCodeID: req.processCodeID, processTeam: req.processTeam,
            remoteAddress: req.remoteAddress, remotePort: 443)
        source.next = follow
        req = follow
        let store = makeStore()
        let c = AlertCoordinator()
        c.context.source = source
        c.context.authoring = store.repository
        c.context.settings = { store.settings.alert }
        await c.refresh()
        await c.resolveIdentity(.acceptModification, by: .withoutInput())
        #expect(source.actions.isEmpty, "a program cannot vouch for the changed app")
        await c.resolveIdentity(.acceptModification, by: .person)
        #expect(c.queue.pending.count == 1)
        #expect(c.queue.current?.identityChange == nil, "the same prompt returns with its usual buttons")
        #expect(c.status.contains("still needs your answer"))
    }
}
