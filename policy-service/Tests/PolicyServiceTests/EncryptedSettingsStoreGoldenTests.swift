import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import PolicyWireTestSupport
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import PolicyService

/// Committed envelopes of the three stores built on `EncryptedSettingsStore`: the app settings copy, the service state and the stored
/// code requirements. Each was sealed once under the package's fixed test key (`StaticKeys()`, 32 bytes of 0x03) with the template's
/// key identifier. AES-GCM picks a fresh nonce per seal, so only the plaintext is compared byte for byte; the envelope is opened.
struct EncryptedSettingsStoreGoldenTests {
    private let scratch = ScratchFolder("service")
    private typealias F = WireGoldenFixtures

    private let topic = "Stores"
    private let keyID = "configuration-v1"
    private let keys = StaticKeys()

    /// Seals `plaintext` with the production store and returns the file it wrote (record mode only).
    private func seal(_ plaintext: Data, format: String, maximumBytes: Int = ConfigurationWire.maximumSettingsBytes) async throws -> Data {
        let url = try scratch.privateDirectory().appendingPathComponent("store.enc")
        let store = EncryptedSettingsStore(url: url, keys: keys, keyIdentifier: keyID, format: format, maximumBytes: maximumBytes)
        _ = try await store.save(plaintext, expectedRevision: nil)
        return try Data(contentsOf: url)
    }

    /// A copy of a committed envelope to open: a store that starts writes its own second copy beside the file it reads.
    private func copy(of committed: Data) throws -> URL {
        let url = try scratch.privateDirectory().appendingPathComponent("committed.enc")
        try PrivateFile.write(committed, to: url)
        return url
    }

    /// Records the envelope when asked to, then checks its unencrypted fields. Returns a copy to open.
    private func envelope(_ name: String, plaintext: Data, format: String, maximumBytes: Int = ConfigurationWire.maximumSettingsBytes) async throws -> URL {
        var sealed = Data()
        if GoldenFile.isRecording { sealed = try await seal(plaintext, format: format, maximumBytes: maximumBytes) }
        let committed = try GoldenFile.data(topic, name, record: { sealed })
        let fields = try #require(try JSONSerialization.jsonObject(with: committed) as? [String: Any])
        #expect(Set(fields.keys) == ["format", "keyIdentifier", "revision", "sealedData", "version"])
        #expect((fields["format"] as? String) == format)
        #expect((fields["version"] as? Int) == 1)
        #expect((fields["keyIdentifier"] as? String) == keyID)
        #expect((fields["revision"] as? Int) == 1)
        return try copy(of: committed)
    }

    private func open(_ url: URL, format: String, maximumBytes: Int = ConfigurationWire.maximumSettingsBytes) async throws -> (data: Data, revision: UInt64)? {
        try await EncryptedSettingsStore(url: url, keys: keys, keyIdentifier: keyID, format: format, maximumBytes: maximumBytes).load()
    }

    static let settingsPlaintext = Data(
        (#"{"schema":1,"settings":{"dns":{"dnsBlocking":false},"dnsProxy":"{\"enabled\":true}","general":{"allowApplePrograms":false,"#
            + #""blockAllTraffic":true},"monitor":{"additionalLocalRanges":["100.64.0.0/10"]},"profiles":{"automaticSwitching":true,"#
            + #""unknownNetwork":"activate","unknownNetworkProfileID":"work"},"security":{"allowGUIScripting":true,"allowGlobalRuleEditing":true,"#
            + #""allowProfileSwitching":false,"allowTerminalAccess":true,"filterVerification":true,"hideConnectionsFromOtherUsers":false}}}"#).utf8)

    private var state: ServiceState {
        ServiceState(schema: 1, activeProfileID: "work", source: .automatic, changedAt: F.date, network: F.networkStatus)
    }

    /// The document layout of the code requirement file, spelled out so a renamed key fails here.
    private struct RequirementDocument: Codable {
        var schema: Int
        var records: [CodeRequirementRecord]
    }

    private var requirements: [CodeRequirementRecord] {
        var translocated = F.codeRequirement
        translocated.path = "/private/var/folders/ab/cd/T/AppTranslocation/0A1B2C3D-0000-4000-8000-00000000AA01/d/Example.app/Contents/MacOS/Example"
        translocated.key = ExecutableKey.key(forPath: translocated.path)
        return [F.codeRequirement, translocated].sorted { $0.key < $1.key }
    }

    /// Pins invariants.md D06 and D24: the settings envelope opens, its plaintext is the app's object, and every enforced key path is read.
    @Test("the settings envelope opens and every enforced key path is read")
    func settingsEnvelope() async throws {
        let url = try await envelope("settings.enc", plaintext: Self.settingsPlaintext, format: EncryptedSettingsStore.settingsFormat)
        let opened = try await open(url, format: EncryptedSettingsStore.settingsFormat)
        #expect(opened?.revision == 1)
        #expect(opened?.data == Self.settingsPlaintext)
        let parsed = ServiceSettings(json: try #require(opened?.data))
        var expected = ServiceSettings()
        expected.allowTerminalAccess = true
        expected.allowGUIScripting = true
        expected.allowGlobalRuleEditing = true
        expected.allowProfileSwitching = false
        expected.hideConnectionsFromOtherUsers = false
        expected.filterVerification = true
        expected.automaticProfileSwitching = true
        expected.unknownNetwork = .activate
        expected.unknownNetworkProfileID = "work"
        expected.additionalLocalRanges = ["100.64.0.0/10"]
        expected.dnsProxy = Data(#"{"enabled":true}"#.utf8)
        expected.dnsBlocking = false
        expected.allowApplePrograms = false
        expected.blockAllTraffic = true
        #expect(parsed == expected, "every value differs from its default, so each key path is proven to be read")
    }

    /// Pins invariants.md D06: authenticated data includes the format name, so an envelope never opens as another store.
    @Test("stores are not interchangeable")
    func storesAreNotInterchangeable() async throws {
        let url = try copy(of: Data(contentsOf: GoldenFile.url(topic, "settings.enc")))
        for other in [EncryptedSettingsStore.stateFormat, CodeRequirementStore.format, "OpenConnection.Configuration"] {
            await #expect(throws: ConfigurationStoreError.malformedEnvelope, "opened as \(other)") {
                _ = try await open(url, format: other)
            }
        }
        // A copy whose format field is rewritten to the state store's name fails authentication instead.
        var fields = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        fields["format"] = EncryptedSettingsStore.stateFormat
        let forged = try scratch.privateDirectory().appendingPathComponent("forged.enc")
        try JSONSerialization.data(withJSONObject: fields).write(to: forged)
        do {
            _ = try await open(forged, format: EncryptedSettingsStore.stateFormat)
            Issue.record("a forged format name must not authenticate")
        } catch { #expect((error as? CryptoKitError) != nil, "\(error)") }
        do {
            _ = try await EncryptedSettingsStore(url: url, keys: StaticKeys(9), keyIdentifier: keyID).load()
            Issue.record("another key must not open it")
        } catch { #expect((error as? CryptoKitError) != nil, "\(error)") }
    }

    /// Pins invariants.md D07: the state envelope, its `ConfigurationWire` plaintext (schema 1, raw strings, ISO 8601), and the restore.
    @Test("service state envelope is restored at start")
    func serviceStateEnvelopeIsRestoredAtStart() async throws {
        let plaintext = try WireCoding.encoder.encode(state)
        try GoldenFile.expectBytes(plaintext, topic, "state.plaintext.json")
        let url = try await envelope("state.enc", plaintext: plaintext, format: EncryptedSettingsStore.stateFormat)
        let openedState = try await open(url, format: EncryptedSettingsStore.stateFormat)
        let opened = try #require(openedState)
        #expect(try opened.data == GoldenFile.data(topic, "state.plaintext.json", record: { plaintext }))
        #expect(try WireCoding.decoder.decode(ServiceState.self, from: opened.data) == state)
        let text = String(decoding: opened.data, as: UTF8.self)
        #expect(text.contains(#""schema":1"#) && text.contains(#""source":"automatic""#) && text.contains(#""outcome":"switched""#), "\(text)")
        // A service started on this file restores the profile it names.
        let directory = try scratch.privateDirectory()
        let store = EncryptedConfigurationStore(url: directory.appendingPathComponent("configuration.enc"), keys: keys)
        _ = try await store.save(F.configuration, keyIdentifier: keyID, expectedRevision: nil)
        let stored = try await store.load()
        let loaded = try #require(stored)
        let coordinator = try PolicyCoordinator(policy: try ConfigurationProjection.effectivePolicy(configuration: loaded.configuration, activeProfileID: nil))
        let service = try await ConfigurationService(
            store: store, keyIdentifier: keyID, loaded: loaded, activeProfileID: nil, coordinator: coordinator,
            stateStore: EncryptedSettingsStore(url: url, keys: keys, keyIdentifier: keyID, format: EncryptedSettingsStore.stateFormat))
        let restored = await service.activeProfileState()
        #expect(restored.profileID == "work")
        #expect(restored.source == .restored)
        #expect(restored.changedAt == F.date)
        let network = await service.networkStatus()
        #expect(network == F.networkStatus)
    }

    /// Pins invariants.md D08: the requirement envelope, `{schema 1, records[]}` in `ConfigurationWire`, the key scheme, and the load.
    @Test("code requirement envelope loads")
    func codeRequirementEnvelopeLoads() async throws {
        #expect(requirements.map(\.key) == ["/Applications/Example.app/Contents/MacOS/Example", "translocated/Example.app/Contents/MacOS/Example"])
        let plaintext = try WireCoding.encoder.encode(RequirementDocument(schema: 1, records: requirements))
        try GoldenFile.expectBytes(plaintext, topic, "coderequirements.plaintext.json")
        // The production store writes exactly this plaintext.
        let scratch = try scratch.privateDirectory().appendingPathComponent("coderequirements.enc")
        let scratchFile = EncryptedSettingsStore(
            url: scratch, keys: keys, keyIdentifier: keyID, format: CodeRequirementStore.format, maximumBytes: CodeRequirementStore.maximumFileBytes)
        let writer = try await CodeRequirementStore(file: scratchFile)
        for record in requirements { try await writer.insertIfAbsent(record) }
        let written = try await scratchFile.load()
        #expect(written?.data == plaintext)
        let committed = try await envelope("coderequirements.enc", plaintext: plaintext, format: CodeRequirementStore.format)
        let file = EncryptedSettingsStore(
            url: committed, keys: keys, keyIdentifier: keyID, format: CodeRequirementStore.format, maximumBytes: CodeRequirementStore.maximumFileBytes)
        let committedPlaintext = try await file.load()
        #expect(committedPlaintext?.data == plaintext)
        let store = try await CodeRequirementStore(file: file)
        let loaded = await store.all()
        #expect(loaded == requirements)
        #expect(CodeRequirementStore.maximumRecords == 5_000)
        #expect(CodeRequirementStore.maximumFileBytes == (8 * 1024 * 1024))
    }
}
