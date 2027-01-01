import Clocks
import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import ProcessIdentityTestSupport
import Security
import SharedTestSupport
import Testing

@testable import PolicyService

/// The stored code requirements and the key scheme they are filed under.
struct CodeRequirementStoreTests {
    private let scratch = ScratchFolder("service")
    @Test("stored requirements persist encrypted and survive a restart and re key")
    func storedRequirementsPersistEncryptedAndSurviveARestartAndReKey() async throws {
        let directory = try scratch.privateDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let keys = StaticKeys()
        func open(_ id: String) async throws -> CodeRequirementStore {
            try await CodeRequirementStore(
                file: EncryptedSettingsStore(
                    url: directory.appendingPathComponent("codereq.enc"), keys: keys, keyIdentifier: id, format: CodeRequirementStore.format,
                    maximumBytes: CodeRequirementStore.maximumFileBytes))
        }
        let store = try await open("k1")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let record = CodeRequirementRecord(
            key: "/Applications/X.app/Contents/MacOS/X", path: "/Applications/X.app/Contents/MacOS/X", requirement: "identifier \"x\" and anchor apple",
            identifier: "x", teamIdentifier: nil, cdHash: Data(repeating: 1, count: 20), signatureKind: .apple, createdAt: now, updatedAt: now,
            acceptedModifications: 0)
        let inserted = try await store.insertIfAbsent(record)
        let insertedAgain = try await store.insertIfAbsent(record)
        #expect(inserted)
        #expect(!insertedAgain)
        let raw = String(decoding: try Data(contentsOf: directory.appendingPathComponent("codereq.enc")), as: UTF8.self)
        #expect(!(raw.contains("com.apple") || raw.contains("anchor apple")), "encrypted at rest")
        let reopened = try await open("k1")
        let loaded = await reopened.all()
        #expect(loaded == [record])
        // A malformed requirement is never saved.
        var bad = record
        bad.key = "bad"
        bad.requirement = "identifier ("
        await #expect(throws: CodeRequirementStoreError.invalidRequirement, "accepted a malformed requirement") {
            _ = try await store.insertIfAbsent(bad)
        }
        try await store.rekey(to: "k2")
        let rekeyed = try await open("k2")
        let again = await rekeyed.all()
        #expect(again == [record])
        await #expect(throws: (any Error).self, "the old key identifier must no longer open the file") {
            _ = try await open("k1")
        }
    }

    @Test("requirements stored at the same time are all kept")
    func requirementsStoredAtTheSameTimeAreAllKept() async throws {
        let url = try scratch.privateDirectory().appendingPathComponent("codereq.enc")
        func open() async throws -> CodeRequirementStore {
            try await CodeRequirementStore(
                file: EncryptedSettingsStore(
                    url: url, keys: StaticKeys(), keyIdentifier: "k1", format: CodeRequirementStore.format,
                    maximumBytes: CodeRequirementStore.maximumFileBytes))
        }
        let store = try await open()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let keys = (0..<8).map { "/usr/local/bin/tool\($0)" }
        try await withThrowingTaskGroup(of: Bool.self) { group in
            // Each twice: only one of the two may count as stored.
            for key in keys + keys {
                let record = CodeRequirementRecord(
                    key: key, path: key, requirement: "anchor apple", signatureKind: .apple, createdAt: now, updatedAt: now, acceptedModifications: 0)
                group.addTask { try await store.insertIfAbsent(record) }
            }
            var stored = 0
            for try await isNew in group where isNew { stored += 1 }
            #expect(stored == keys.count)
        }
        #expect(await store.all().map(\.key) == keys)
        #expect(try await open().all().map(\.key) == keys, "after a restart")
    }

    @Test("translocated paths share one key")
    func translocatedPathsShareOneKey() {
        let a = "/private/var/folders/ab/cdef/T/AppTranslocation/11111111-2222-3333-4444-555555555555/d/Foo.app/Contents/MacOS/Foo"
        let b = "/private/var/folders/zz/yyyy/T/AppTranslocation/AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/d/Foo.app/Contents/MacOS/Foo"
        #expect(ExecutableKey.key(forPath: a) == ExecutableKey.key(forPath: b))
        #expect(ExecutableKey.key(forPath: "/Applications/Foo.app/Contents/MacOS/Foo") == "/Applications/Foo.app/Contents/MacOS/Foo")
    }
}
