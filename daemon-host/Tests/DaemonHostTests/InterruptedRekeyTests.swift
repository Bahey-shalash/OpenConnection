import CryptoKit
import FileSystemPort
import Foundation
import PolicyCore
import PolicyService
import SharedTestSupport
import Testing

@testable import DaemonHost

/// A re-encryption rewrites up to four files and then the settings file. A power cut in between used to leave files the service could not
/// open again at any later start, and with the service went every rule.
struct InterruptedRekeyTests {
    private let scratch = ScratchFolder("interrupted-rekey")

    private struct Keys: ConfigurationKeyProvider {
        func key(for identifier: String) throws -> SymmetricKey { SymmetricKey(data: SHA256.hash(data: Data(identifier.utf8))) }
    }
    private static let old = "configuration-v1"
    private static let new = "configuration-v2"

    /// Which of the files a stop left under the new key, and which key the settings file names.
    struct Stop: CustomTestStringConvertible, Sendable {
        var testDescription: String
        var moved: Set<String>
        var recorded = InterruptedRekeyTests.old
        var expected = InterruptedRekeyTests.new
    }
    static let stops = [
        Stop(testDescription: "after the configuration", moved: ["configuration"]),
        Stop(testDescription: "after the settings", moved: ["configuration", "settings"]),
        Stop(testDescription: "after the state", moved: ["configuration", "settings", "state"]),
        Stop(testDescription: "before the key was recorded", moved: ["configuration", "settings", "state", "requirements"]),
        Stop(testDescription: "while going back, the configuration still to do", moved: ["configuration", "settings"]),
        Stop(testDescription: "a rollback that failed for the settings", moved: ["settings"], expected: InterruptedRekeyTests.old),
        Stop(
            testDescription: "going back to the first key", moved: ["settings", "state", "requirements"], recorded: InterruptedRekeyTests.new,
            expected: InterruptedRekeyTests.old)
    ]

    @Test("a start after an interrupted re-encryption completes it", arguments: stops)
    func aStartCompletesIt(stop: Stop) async throws {
        let folder = try scratch.privateDirectory()
        let file = folder.appendingPathComponent("settings.json")
        let first = FirstRunSetup.settings(team: "A1B2C3D4E5", folder: folder, programFolder: folder)
        try LiveFileSystem().replace(file, with: try FirstRunSetup.encoded(first), mode: 0o600, durable: false)
        if stop.recorded != Self.old { try DaemonSettings.recordConfigurationKey(stop.recorded, in: file, fileSystem: LiveFileSystem()) }
        func key(_ name: String) -> String { stop.moved.contains(name) ? Self.new : Self.old }

        let configuration = Configuration(policy: Policy(rules: [Rule(id: "mine", action: .deny)]))
        _ = try await EncryptedConfigurationStore(url: URL(fileURLWithPath: first.configurationPath), keys: Keys())
            .save(configuration, keyIdentifier: key("configuration"), expectedRevision: nil)
        let settings = first.withConfigurationKey(Self.new).settingsStore(keys: Keys())
        let state = first.withConfigurationKey(Self.new).stateStore(keys: Keys())
        let requirements = first.withConfigurationKey(Self.new).codeRequirementStore(keys: Keys())
        let contents = [
            ("settings", settings, #"{"schema":1,"settings":{"mark":7}}"#), ("state", state, #"{"schema":1,"source":"startup"}"#),
            ("requirements", requirements, #"{"schema":1,"records":[]}"#)
        ]
        for (name, store, text) in contents {
            await store.adoptKeyIdentifier(key(name))
            _ = try await store.save(Data(text.utf8), expectedRevision: nil)
        }

        for start in 1...2 {
            let read = try DaemonSettings.load(from: file, fileSystem: LiveFileSystem())
            var environment = HostEnvironment.quiet()
            environment.persistConfigurationKey = { try DaemonSettings.recordConfigurationKey($0, in: file, fileSystem: LiveFileSystem()) }
            let runtime = try await DaemonRuntime.prepare(settings: read, keys: Keys(), environment: environment)
            #expect(await runtime.configuration.currentPolicy().rules.map(\.id) == ["mine"], "start \(start)")
            #expect(await runtime.configuration.currentKeyIdentifier() == stop.expected, "start \(start)")
            #expect(String(decoding: await runtime.configuration.settings().data, as: UTF8.self).contains("mark"), "start \(start)")
        }
        let recorded = try DaemonSettings.load(from: file, fileSystem: LiveFileSystem())
        #expect(recorded.resolvedConfigurationKeyIdentifier == stop.expected)
        #expect(recorded.resolvedConfigurationKeychainAccount == (stop.expected == Self.old ? "master-v1" : Self.new), "the first key keeps its account")
        for url in [first.resolvedSettingsPath, first.resolvedStatePath, first.resolvedCodeRequirementsPath] {
            let envelope = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: url))) as? [String: Any]
            #expect(envelope?["keyIdentifier"] as? String == stop.expected, "\(url)")
        }
    }

    @Test("a key that cannot be recorded does not stop the service")
    func aKeyThatCannotBeRecordedDoesNotStopTheService() async throws {
        struct Refused: Error {}
        let settings = FirstRunSetup.settings(team: "A1B2C3D4E5", folder: try scratch.privateDirectory(), programFolder: URL(fileURLWithPath: "/tmp"))
        _ = try await EncryptedConfigurationStore(url: URL(fileURLWithPath: settings.configurationPath), keys: Keys())
            .save(Configuration(policy: Policy(rules: [Rule(id: "mine", action: .deny)])), keyIdentifier: Self.new, expectedRevision: nil)
        var environment = HostEnvironment.quiet()
        environment.persistConfigurationKey = { _ in throw Refused() }
        let runtime = try await DaemonRuntime.prepare(settings: settings, keys: Keys(), environment: environment)
        #expect(await runtime.configuration.currentPolicy().rules.map(\.id) == ["mine"])
    }
}
