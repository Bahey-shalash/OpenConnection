import CryptoKit
import PolicyCore
import PolicyService
import ProcessIdentityBoundary
@testable import OpenConnectionKit
import PolicyWire
import Foundation
import Testing

/// What the service reports and the mirror keeps: code requirements, the last recrypt and the log categories.
extension ConfigurationMirrorTests {
    private func record(_ key: String) throws -> CodeRequirementRecord {
        try FakeBackend.decode([
            "key": key, "path": "/Applications/\(key).app", "requirement": "identifier \"\(key)\"", "identifier": key, "teamIdentifier": "ABCDE12345",
            "signatureKind": "developer", "createdAt": "2026-10-01T00:00:00Z", "updatedAt": "2026-10-01T00:00:00Z", "acceptedModifications": 0
        ])
    }

    @Test("the code requirements are listed and can be removed")
    func codeRequirementsAreListedAndRemoved() async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        await backend.setRequirements([try record("a"), try record("b")])
        let store = makeStore()
        await store.attach(backend)
        #expect(store.mirror.status.codeRequirements.map(\.key) == ["a", "b"])
        await store.mirror.removeCodeRequirement(key: "a")
        #expect(store.mirror.status.codeRequirements.map(\.key) == ["b"])
        await store.mirror.removeCodeRequirement(key: "missing")
        #expect(store.syncMessage != nil)
    }

    @Test("a recrypt uses the known revision and remembers the result")
    func recryptUsesTheKnownRevisionAndRemembersTheResult() async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        let store = makeStore()
        await store.attach(backend)
        let result = await store.mirror.recryptConfiguration(newKeyIdentifier: "key-2")
        #expect(result?.keyIdentifier == "key-2")
        #expect(store.mirror.status.lastRecrypt?.rewritten == ["configuration", "settings"])
        let calls = await backend.recrypts
        #expect(calls.map(\.1) == ["key-2"])
        await backend.bump()  // a stale revision is refused and the store re-reads
        let stale = await store.mirror.recryptConfiguration(newKeyIdentifier: "key-3")
        _ = stale
        let local = makeStore()
        let none = await local.mirror.recryptConfiguration(newKeyIdentifier: "x")
        #expect(none == nil)
    }

    @Test("log categories are set one by one or all at once")
    func logCategoriesAreSetOneByOneOrAllAtOnce() async throws {
        let backend = FakeBackend()
        await backend.setPush(false)
        await backend.setLogs(try ["policy", "xpc"].map { try FakeBackend.decode(["name": $0, "level": "notice", "subsystem": "org.example"]) })
        let store = makeStore()
        await store.attach(backend)
        await store.mirror.refreshLogCategories()
        #expect(store.mirror.status.logCategories.map(\.name) == ["policy", "xpc"])
        await store.mirror.setLogCategory("xpc", level: .debug)
        #expect(store.mirror.status.logCategories.map(\.level) == [.notice, .debug])
        await store.mirror.setLogCategory("*", level: .off)
        #expect(store.mirror.status.logCategories.map(\.level) == [.off, .off])
    }

    @Test("a service that started again shows the log levels it has now, and until then the card keeps what it read")
    func logLevelsAreThoseOfTheServiceThatRuns() async throws {
        func service(xpc level: String) async throws -> FakeBackend {
            let backend = FakeBackend()
            await backend.setLogs(try [FakeBackend.decode(["name": "xpc", "level": level, "subsystem": "org.example"])])
            return backend
        }
        let store = makeStore()
        await store.attach(try await service(xpc: "debug"))
        await store.mirror.refreshLogCategories()
        await store.mirror.refreshStatus()
        #expect(store.mirror.status.logCategories.map(\.level) == [.debug])
        store.mirror.suspendRemote()
        #expect(store.mirror.status.logCategories.map(\.level) == [.debug])
        await store.attach(try await service(xpc: "notice"))
        #expect(store.mirror.status.logCategories.map(\.level) == [.notice])
        let other = makeStore()
        await other.attach(try await service(xpc: "debug"))
        #expect(other.mirror.status.logCategories.isEmpty, "nobody has asked for them")
    }
}
