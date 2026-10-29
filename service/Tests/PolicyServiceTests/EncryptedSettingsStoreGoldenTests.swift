import XCTest
import Foundation
import CryptoKit
import PolicyCore
import ProcessIdentityBoundary
@testable import PolicyService
import PolicyWire
import PolicyWireTestSupport

/// Committed envelopes of the three stores built on `EncryptedSettingsStore`: the app settings copy, the service state and the stored
/// code requirements. Each was sealed once under the package's fixed test key (`StaticKeys()`, 32 bytes of 0x03) with the template's
/// key identifier. AES-GCM picks a fresh nonce per seal, so only the plaintext is compared byte for byte; the envelope is opened.
final class EncryptedSettingsStoreGoldenTests: XCTestCase {
    private typealias F = WireGoldenFixtures
    private let topic = "Stores"
    private let keyID = "configuration-v1"
    private let keys = StaticKeys()

    /// Seals `plaintext` with the production store and returns the file it wrote (record mode only).
    private func seal(_ plaintext: Data, format: String, maximumBytes: Int = ConfigurationWire.maximumSettingsBytes) async throws -> Data {
        let url = try makeTestDirectory().appendingPathComponent("store.enc")
        let store = EncryptedSettingsStore(url: url, keys: keys, keyIdentifier: keyID, format: format, maximumBytes: maximumBytes)
        _ = try await store.save(plaintext, expectedRevision: nil)
        return try Data(contentsOf: url)
    }
    /// Records the envelope when asked to, then checks its unencrypted fields. Returns where it lives.
    private func envelope(_ name: String, plaintext: Data, format: String, maximumBytes: Int = ConfigurationWire.maximumSettingsBytes) async throws -> URL {
        var sealed = Data()
        if GoldenFile.isRecording { sealed = try await seal(plaintext, format: format, maximumBytes: maximumBytes) }
        let committed = try GoldenFile.data(topic, name, record: { sealed })
        let fields = try XCTUnwrap(try JSONSerialization.jsonObject(with: committed) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["format", "keyIdentifier", "revision", "sealedData", "version"])
        XCTAssertEqual(fields["format"] as? String, format)
        XCTAssertEqual(fields["version"] as? Int, 1)
        XCTAssertEqual(fields["keyIdentifier"] as? String, keyID)
        XCTAssertEqual(fields["revision"] as? Int, 1)
        return GoldenFile.url(topic, name)
    }
    private func open(_ url: URL, format: String, maximumBytes: Int = ConfigurationWire.maximumSettingsBytes) async throws -> (data: Data, revision: UInt64)? {
        try await EncryptedSettingsStore(url: url, keys: keys, keyIdentifier: keyID, format: format, maximumBytes: maximumBytes).load()
    }

    static let settingsPlaintext = Data(
        (#"{"schema":1,"settings":{"dns":{"dnsBlocking":false},"dnsProxy":"{\"enabled\":true}","general":{"allowApplePrograms":false,"#
            + #""blockAllTraffic":true},"monitor":{"additionalLocalRanges":["100.64.0.0/10"]},"profiles":{"automaticSwitching":true,"#
            + #""unknownNetwork":"activate","unknownNetworkProfileID":"work"},"security":{"allowGUIScripting":true,"allowGlobalRuleEditing":true,"#
            + #""allowProfileSwitching":false,"allowTerminalAccess":true,"filterVerification":true,"hideConnectionsFromOtherUsers":false}}}"#).utf8)

    /// Pins invariants.md D06 and D24: the settings envelope opens, its plaintext is the app's object, and every enforced key path is read.
    func testSettingsEnvelope() async throws {
        let url = try await envelope("settings.enc", plaintext: Self.settingsPlaintext, format: EncryptedSettingsStore.settingsFormat)
        let opened = try await open(url, format: EncryptedSettingsStore.settingsFormat)
        XCTAssertEqual(opened?.revision, 1)
        XCTAssertEqual(opened?.data, Self.settingsPlaintext)
        let parsed = ServiceSettings(json: try XCTUnwrap(opened?.data))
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
        XCTAssertEqual(parsed, expected, "every value differs from its default, so each key path is proven to be read")
    }

    /// Pins invariants.md D06: authenticated data includes the format name, so an envelope never opens as another store.
    func testStoresAreNotInterchangeable() async throws {
        let url = GoldenFile.url(topic, "settings.enc")
        for other in [EncryptedSettingsStore.stateFormat, CodeRequirementStore.format, "OpenConnection.Configuration"] {
            do {
                _ = try await open(url, format: other)
                XCTFail("opened as \(other)")
            } catch { XCTAssertEqual(error as? ConfigurationStoreError, .malformedEnvelope, other) }
        }
        // A copy whose format field is rewritten to the state store's name fails authentication instead.
        var fields = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        fields["format"] = EncryptedSettingsStore.stateFormat
        let forged = try makeTestDirectory().appendingPathComponent("forged.enc")
        try JSONSerialization.data(withJSONObject: fields).write(to: forged)
        do {
            _ = try await open(forged, format: EncryptedSettingsStore.stateFormat)
            XCTFail("a forged format name must not authenticate")
        } catch { XCTAssertNotNil(error as? CryptoKitError, "\(error)") }
        do {
            _ = try await EncryptedSettingsStore(url: url, keys: StaticKeys(9), keyIdentifier: keyID).load()
            XCTFail("another key must not open it")
        } catch { XCTAssertNotNil(error as? CryptoKitError, "\(error)") }
    }

    private var state: ServiceState {
        ServiceState(schema: 1, activeProfileID: "work", source: .automatic, changedAt: F.date, network: F.networkStatus)
    }

    /// Pins invariants.md D07: the state envelope, its `ConfigurationWire` plaintext (schema 1, raw strings, ISO 8601), and the restore.
    func testServiceStateEnvelopeIsRestoredAtStart() async throws {
        let plaintext = try WireCoding.encoder.encode(state)
        try GoldenFile.assertBytes(plaintext, topic, "state.plaintext.json")
        let url = try await envelope("state.enc", plaintext: plaintext, format: EncryptedSettingsStore.stateFormat)
        let openedState = try await open(url, format: EncryptedSettingsStore.stateFormat)
        let opened = try XCTUnwrap(openedState)
        XCTAssertEqual(opened.data, try GoldenFile.data(topic, "state.plaintext.json", record: { plaintext }))
        XCTAssertEqual(try WireCoding.decoder.decode(ServiceState.self, from: opened.data), state)
        let text = String(decoding: opened.data, as: UTF8.self)
        XCTAssertTrue(text.contains(#""schema":1"#) && text.contains(#""source":"automatic""#) && text.contains(#""outcome":"switched""#), text)
        // A service started on this file restores the profile it names.
        let directory = try makeTestDirectory()
        let store = EncryptedConfigurationStore(url: directory.appendingPathComponent("configuration.enc"), keys: keys)
        _ = try await store.save(F.configuration, keyIdentifier: keyID, expectedRevision: nil)
        let stored = try await store.load()
        let loaded = try XCTUnwrap(stored)
        let coordinator = try PolicyCoordinator(policy: try ConfigurationProjection.effectivePolicy(configuration: loaded.configuration, activeProfileID: nil))
        let service = try await ConfigurationService(
            store: store, keyIdentifier: keyID, loaded: loaded, activeProfileID: nil, coordinator: coordinator,
            stateStore: EncryptedSettingsStore(url: url, keys: keys, keyIdentifier: keyID, format: EncryptedSettingsStore.stateFormat))
        let restored = await service.activeProfileState()
        XCTAssertEqual(restored.profileID, "work")
        XCTAssertEqual(restored.source, .restored)
        XCTAssertEqual(restored.changedAt, F.date)
        let network = await service.networkStatus()
        XCTAssertEqual(network, F.networkStatus)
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

    /// Pins invariants.md D08: the requirement envelope, `{schema 1, records[]}` in `ConfigurationWire`, the key scheme, and the load.
    func testCodeRequirementEnvelopeLoads() async throws {
        XCTAssertEqual(requirements.map(\.key), ["/Applications/Example.app/Contents/MacOS/Example", "translocated/Example.app/Contents/MacOS/Example"])
        let plaintext = try WireCoding.encoder.encode(RequirementDocument(schema: 1, records: requirements))
        try GoldenFile.assertBytes(plaintext, topic, "coderequirements.plaintext.json")
        // The production store writes exactly this plaintext.
        let scratch = try makeTestDirectory().appendingPathComponent("coderequirements.enc")
        let scratchFile = EncryptedSettingsStore(
            url: scratch, keys: keys, keyIdentifier: keyID, format: CodeRequirementStore.format, maximumBytes: CodeRequirementStore.maximumFileBytes)
        let writer = try await CodeRequirementStore(file: scratchFile)
        for record in requirements { try await writer.insertIfAbsent(record) }
        let written = try await scratchFile.load()
        XCTAssertEqual(written?.data, plaintext)
        let committed = try await envelope("coderequirements.enc", plaintext: plaintext, format: CodeRequirementStore.format)
        let file = EncryptedSettingsStore(
            url: committed, keys: keys, keyIdentifier: keyID, format: CodeRequirementStore.format, maximumBytes: CodeRequirementStore.maximumFileBytes)
        let committedPlaintext = try await file.load()
        XCTAssertEqual(committedPlaintext?.data, plaintext)
        let store = try await CodeRequirementStore(file: file)
        let loaded = await store.all()
        XCTAssertEqual(loaded, requirements)
        XCTAssertEqual(CodeRequirementStore.maximumRecords, 5_000)
        XCTAssertEqual(CodeRequirementStore.maximumFileBytes, 8 * 1024 * 1024)
    }
}
