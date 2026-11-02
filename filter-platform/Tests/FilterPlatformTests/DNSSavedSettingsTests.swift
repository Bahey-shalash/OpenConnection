import CryptoKit
import Foundation
import PortsTestSupport
import Testing

@testable import FilterPlatform

/// The proxy's encrypted copy of its settings, on the in-memory file system.
struct DNSSavedSettingsTests {
    private let file = URL(fileURLWithPath: "/data/dns-proxy-settings.enc")
    private let fileSystem = InMemoryFileSystem()

    private final class Keys: DNSSavedSettingsKeySource, @unchecked Sendable {
        var key: SymmetricKey?
        var canKeep = true
        func existingKey() -> SymmetricKey? { key }
        func newKey() -> SymmetricKey? {
            guard canKeep else { return nil }
            key = SymmetricKey(size: .bits256)
            return key
        }
    }
    private func store(_ keys: Keys = Keys()) -> EncryptedDNSSavedSettings {
        EncryptedDNSSavedSettings(url: file, fileSystem: fileSystem, keys: keys)
    }
    private let settings: [String: Any] = ["schema": 1, "source": "explicit", "exceptions": [["domain": "private.example"]]]

    @Test("saved settings come back")
    func savedSettingsComeBack() throws {
        let store = store()
        store.save(settings)
        let loaded = try #require(store.load())
        #expect(loaded["source"] as? String == "explicit")
        #expect((loaded["exceptions"] as? [[String: String]])?.first?["domain"] == "private.example")
    }

    @Test("nothing on disk can be read without the key, and the file is the owner's alone")
    func theFileHoldsNoPlainText() throws {
        store().save(settings)
        let bytes = try fileSystem.read(file)
        #expect(bytes.range(of: Data("private.example".utf8)) == nil)
        #expect(bytes.range(of: Data("explicit".utf8)) == nil)
        #expect(try fileSystem.attributes(file).mode == 0o600)
    }

    @Test("without a key that can be kept, nothing is written")
    func withoutAKeyNothingIsWritten() {
        let keys = Keys()
        keys.canKeep = false
        store(keys).save(settings)
        #expect(!fileSystem.exists(file))
    }

    @Test("no file, a lost key and a damaged file all read as no copy", arguments: ["no file", "lost key", "damaged"])
    func whatCannotBeReadIsNoCopy(problem: String) {
        let keys = Keys()
        let store = store(keys)
        if problem != "no file" { store.save(settings) }
        if problem == "lost key" { keys.key = nil }
        if problem == "damaged" { fileSystem.seed(file, Data("not sealed".utf8)) }
        #expect(store.load() == nil)
    }

    @Test("a save after a lost key replaces the old file")
    func aSaveAfterALostKeyReplacesTheOldFile() throws {
        let keys = Keys()
        let store = store(keys)
        store.save(settings)
        keys.key = nil
        store.save(["schema": 1, "source": "system"])
        #expect(try #require(store.load())["source"] as? String == "system")
    }
}
