import Foundation
import Testing
@testable import OpenConnectionKit

extension ConfigurationMirrorTests {
    /// Pins invariants.md D19: a store attached to the service does not write the local file.
    @Test("a store attached to the service does not write the local file")
    func storeAttachedToTheServiceDoesNotWriteTheLocalFile() async throws {
        let url = try scratch.directory().appendingPathComponent("configuration.json")
        let store = makeStore(persistence: JSONFilePersistence(url: url))
        await store.attach(FakeBackend())
        try store.add(domainRule(id: "remote"))
        store.settings.alert.timeoutSeconds = 12
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
