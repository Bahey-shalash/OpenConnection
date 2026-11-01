import XCTest
import CryptoKit
import PolicyCore
import PolicyService
import ProcessIdentityBoundary
@testable import OpenConnectionKit
import PolicyWire

// MARK: change protection

@MainActor final class ChangeProtectionTests: XCTestCase {
    private func record(_ key: String) throws -> CodeRequirementRecord {
        try FakeBackend.decode([
            "key": key, "path": "/Applications/\(key).app", "requirement": "identifier \"\(key)\"", "identifier": key, "teamIdentifier": "ABCDE12345",
            "signatureKind": "developer", "createdAt": "2026-10-01T00:00:00Z", "updatedAt": "2026-10-01T00:00:00Z", "acceptedModifications": 0
        ])
    }
    func testCodeRequirementsListAndRemoval() async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        await backend.setRequirements([try record("a"), try record("b")])
        let store = makeStore()
        await store.attach(backend)
        XCTAssertEqual(store.mirror.status.codeRequirements.map(\.key), ["a", "b"])
        await store.mirror.removeCodeRequirement(key: "a")
        XCTAssertEqual(store.mirror.status.codeRequirements.map(\.key), ["b"])
        await store.mirror.removeCodeRequirement(key: "missing")
        XCTAssertNotNil(store.syncMessage)
    }
    func testRecryptUsesTheKnownRevisionAndRemembersTheResult() async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        let store = makeStore()
        await store.attach(backend)
        let result = await store.mirror.recryptConfiguration(newKeyIdentifier: "key-2")
        XCTAssertEqual(result?.keyIdentifier, "key-2")
        XCTAssertEqual(store.mirror.status.lastRecrypt?.rewritten, ["configuration", "settings"])
        let calls = await backend.recrypts
        XCTAssertEqual(calls.map(\.1), ["key-2"])
        await backend.bump()  // a stale revision is refused and the store re-reads
        let stale = await store.mirror.recryptConfiguration(newKeyIdentifier: "key-3")
        _ = stale
        let local = makeStore()
        let none = await local.mirror.recryptConfiguration(newKeyIdentifier: "x")
        XCTAssertNil(none)
    }
    func testLogCategoriesCanBeSetOneByOneOrAllAtOnce() async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        await backend.setLogs(try ["policy", "xpc"].map { try FakeBackend.decode(["name": $0, "level": "notice", "subsystem": "org.example"]) })
        let store = makeStore()
        await store.attach(backend)
        await store.mirror.refreshLogCategories()
        XCTAssertEqual(store.mirror.status.logCategories.map(\.name), ["policy", "xpc"])
        await store.mirror.setLogCategory("xpc", level: .debug)
        XCTAssertEqual(store.mirror.status.logCategories.map(\.level), [.notice, .debug])
        await store.mirror.setLogCategory("*", level: .off)
        XCTAssertEqual(store.mirror.status.logCategories.map(\.level), [.off, .off])
    }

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
    final class IdentitySource: PromptSource, @unchecked Sendable {
        var requests: [AlertRequest]
        private(set) var actions: [IdentityChangeAction] = []
        var next: AlertRequest?
        init(_ r: [AlertRequest]) { requests = r }
        func fetchRequests() async throws -> [AlertRequest] { requests }
        func respond(to request: AlertRequest, action: Action) async throws { requests.removeAll { $0.id == request.id } }
        func resolvesIdentityChange(_ request: AlertRequest) async -> Bool { request.identityChange != nil }
        func resolveIdentityChange(_ request: AlertRequest, action: IdentityChangeAction) async throws -> IdentityResolution {
            actions.append(action)
            if action == .denyAnyConnection {
                requests.removeAll { $0.id == request.id }
                return IdentityResolution(
                    action: action, answered: true, answeredAs: .deny, next: nil, updatedKeys: [], removedKeys: [], ruleID: "deny-1", ruleError: nil)
            }
            return IdentityResolution(
                action: action, answered: false, answeredAs: nil, next: next, updatedKeys: ["k"], removedKeys: [], ruleID: nil, ruleError: nil)
        }
    }
    func testServiceIdentityPanelDenyAnswersTheFlowAndLeavesTheQueue() async throws {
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
        XCTAssertTrue(c.identity.identityViaService(req))
        await c.resolveIdentity(.denyAnyConnection)
        XCTAssertEqual(source.actions, [.denyAnyConnection])
        XCTAssertTrue(c.queue.pending.isEmpty)
        XCTAssertTrue(c.status.contains("A deny rule for every connection"))
    }
    func testAcceptingTheModificationKeepsAskingWhenPolicyStillAsks() async throws {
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
        await c.resolveIdentity(.acceptModification)
        XCTAssertEqual(c.queue.pending.count, 1)
        XCTAssertNil(c.queue.current?.identityChange, "the same prompt returns with its usual buttons")
        XCTAssertTrue(c.status.contains("still needs your answer"))
    }
}
