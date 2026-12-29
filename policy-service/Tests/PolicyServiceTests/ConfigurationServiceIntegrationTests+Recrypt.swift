import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import Testing

@testable import PolicyService

/// Re-encryption of every store under a new key.
extension ConfigurationServiceIntegrationTests {
    func envelopeKey(_ directory: URL, _ name: String) throws -> String? {
        let url = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])?["keyIdentifier"] as? String
    }

    @Test("recrypt rewrites every store under the new key and the service keeps working")
    func recryptRewritesEveryStoreUnderTheNewKeyAndTheServiceKeepsWorking() async throws {
        let h = try await ServiceHarness.make(rules: [Rule(id: "r1", action: .allow)], profiles: [recryptWork], keys: TwoKeys())
        let agent = h.connectAgent()
        _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: 0, data: Data(#"{"schema":1,"settings":{}}"#.utf8)))
        _ = try await h.configuration.setActiveProfile("work")
        let before = await h.configuration.snapshot()
        let payload = try WireCoding.encoder.encode(RecryptRequest(expectedRevision: before.revision, newKeyIdentifier: "k2"))
        let result = try await h.agentDecode(RecryptResult.self, agent) { $0.recryptConfiguration(payload: payload, withReply: $1) }
        #expect(result.keyIdentifier == "k2")
        #expect(result.previousKeyIdentifier == "k1")
        #expect(result.rewritten == ["configuration", "settings", "state"])
        #expect(result.revision == (before.revision + 1))
        for name in ["configuration.enc", "settings.enc", "state.enc"] { #expect(try envelopeKey(h.directory, name) == "k2", "\(name)") }
        let current = await h.configuration.currentKeyIdentifier()
        #expect(current == "k2")
        // Content is unchanged and the service still writes (under the new key).
        let after = await h.configuration.snapshot()
        #expect(after.configuration.policy.rules.map(\.id) == ["r1"])
        #expect(after.activeProfileID == "work")
        let change = try WireCoding.encoder.encode(
            ConfigurationChange(expectedRevision: after.revision, operations: [.upsertRule(Rule(id: "r2", action: .deny))]))
        _ = try await h.agentCall(agent) { $0.updateConfiguration(payload: change, withReply: $1) }
        #expect(try envelopeKey(h.directory, "configuration.enc") == "k2")
        await h.shutdown()
        // A restart that knows only the new key opens everything.
        let again = try await ServiceHarness.make(restarting: h, keys: TwoKeys(), keyID: "k2")
        let reopened = await again.configuration.snapshot()
        #expect(Set(reopened.configuration.policy.rules.map(\.id)) == ["r1", "r2"])
        let settings = await again.configuration.settings()
        #expect(!settings.data.isEmpty)
        await again.shutdown()
    }

    @Test("recrypt refuses unknown key stale revision same key and non administrators")
    func recryptRefusesUnknownKeyStaleRevisionSameKeyAndNonAdministrators() async throws {
        let h = try await ServiceHarness.make(keys: TwoKeys())
        defer { Task { await h.shutdown() } }
        let agent = h.connectAgent()
        let revision = await h.configuration.snapshot().revision
        func send(_ request: RecryptRequest) async throws -> RecryptResult {
            try await h.agentDecode(RecryptResult.self, agent) {
                $0.recryptConfiguration(payload: try! WireCoding.encoder.encode(request), withReply: $1)
            }
        }
        await expectFailure(.invalid("Unknown or unusable key")) { _ = try await send(RecryptRequest(expectedRevision: revision, newKeyIdentifier: "k9")) }
        await expectFailure(.revisionConflict(current: revision)) { _ = try await send(RecryptRequest(expectedRevision: revision + 5, newKeyIdentifier: "k2")) }
        await expectFailure(.invalid("A different, valid key identifier is required")) {
            _ = try await send(RecryptRequest(expectedRevision: revision, newKeyIdentifier: "k1"))
        }
        await expectFailure(.invalid("A different, valid key identifier is required")) {
            _ = try await send(RecryptRequest(expectedRevision: revision, newKeyIdentifier: ""))
        }
        #expect(try envelopeKey(h.directory, "configuration.enc") == "k1", "a refused request writes nothing")
        let standard = try await ServiceHarness.make(writers: [geteuid() &+ 1], keys: TwoKeys())
        defer { Task { await standard.shutdown() } }
        let other = standard.connectAgent()
        let payload = try WireCoding.encoder.encode(RecryptRequest(expectedRevision: 1, newKeyIdentifier: "k2"))
        await expectFailure(.unauthorized) { _ = try await standard.agentCall(other) { $0.recryptConfiguration(payload: payload, withReply: $1) } }
        #expect(try envelopeKey(standard.directory, "configuration.enc") == "k1")
    }

    @Test("a failing key rotation handler rolls everything back under the old key")
    func aFailingKeyRotationHandlerRollsEverythingBackUnderTheOldKey() async throws {
        let h = try await ServiceHarness.make(profiles: [recryptWork], keys: TwoKeys())
        defer { Task { await h.shutdown() } }
        _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: 0, data: Data(#"{"schema":1,"settings":{}}"#.utf8)))
        _ = try await h.configuration.setActiveProfile("work")
        struct Refused: Error {}
        await h.configuration.setKeyRotationHandler { _ in throw Refused() }
        let revision = await h.configuration.snapshot().revision
        await #expect(throws: ServiceError.storageFailure, "must fail") {
            _ = try await h.configuration.recrypt(RecryptRequest(expectedRevision: revision, newKeyIdentifier: "k2"))
        }
        for name in ["configuration.enc", "settings.enc", "state.enc"] { #expect(try envelopeKey(h.directory, name) == "k1", "\(name)") }
        let key = await h.configuration.currentKeyIdentifier()
        #expect(key == "k1")
        // Still fully usable under the old key, and a later successful rotation reports the new identifier to the handler.
        let called = GuardedValue<String?>(nil)
        await h.configuration.setKeyRotationHandler { id in called.set(id) }
        let now = await h.configuration.snapshot().revision
        _ = try await h.configuration.recrypt(RecryptRequest(expectedRevision: now, newKeyIdentifier: "k2"))
        #expect(called.value == "k2")
        let settings = await h.configuration.settings()
        _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: settings.revision, data: Data(#"{"schema":1,"settings":{"a":1}}"#.utf8)))
        #expect(try envelopeKey(h.directory, "settings.enc") == "k2")
    }

    /// The files stay under the new key when the disk refuses the rollback too. The service then has to know their revisions: with the
    /// old number of the configuration, every later change of a rule was refused as a conflict until the next start.
    @Test("a rollback the disk refuses leaves the service able to save")
    func aRollbackTheDiskRefusesLeavesTheServiceAbleToSave() async throws {
        let h = try await ServiceHarness.make(profiles: [recryptWork], keys: TwoKeys())
        defer { Task { await h.shutdown() } }
        _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: 0, data: Data(#"{"schema":1,"settings":{}}"#.utf8)))
        _ = try await h.configuration.setActiveProfile("work")
        let folder = h.directory.path
        struct Refused: Error {}
        await h.configuration.setKeyRotationHandler { _ in
            chmod(folder, 0o500)
            throw Refused()
        }
        let before = await h.configuration.snapshot().revision
        await #expect(throws: ServiceError.storageFailure, "must fail") {
            _ = try await h.configuration.recrypt(RecryptRequest(expectedRevision: before, newKeyIdentifier: "k2"))
        }
        chmod(folder, 0o700)
        for name in ["configuration.enc", "settings.enc", "state.enc"] { #expect(try envelopeKey(h.directory, name) == "k2", "\(name)") }
        let revision = await h.configuration.snapshot().revision
        #expect(revision == before + 1, "the revision of the file on disk")
        _ = try await h.configuration.apply(
            ConfigurationChange(expectedRevision: revision, operations: [.upsertRule(Rule(id: "later", action: .deny))]))
        #expect(await h.configuration.snapshot().configuration.policy.rules.map(\.id) == ["later"])
        #expect(try envelopeKey(h.directory, "configuration.enc") == "k1", "the next save uses the key in use")
        let settings = await h.configuration.settings()
        _ = try await h.configuration.updateSettings(SettingsChange(expectedRevision: settings.revision, data: Data(#"{"schema":1,"settings":{"a":1}}"#.utf8)))
        #expect(try await h.configuration.setActiveProfile(nil).persisted)
    }
}
