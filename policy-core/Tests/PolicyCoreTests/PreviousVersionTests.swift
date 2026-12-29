import CryptoKit
import Foundation
import SharedTestSupport
import Testing
@testable import PolicyCore

/// The step back from a damaged file. It may only be taken for damage: going back for any other reason would drop the user's changes.
struct PreviousVersionTests {
    private let scratch = ScratchFolder("previous-version")
    private func read(_ url: URL) throws -> String? {
        let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        if text.hasPrefix("bad") { throw ConfigurationStoreError.malformedEnvelope }
        if text.hasPrefix("newer") { throw ConfigurationStoreError.unsupportedVersion(9) }
        return text
    }

    @Test("a damaged file gives way to the version before it and is kept")
    func aDamagedFileGivesWay() throws {
        let directory = try scratch.directory()
        let url = directory.appendingPathComponent("file")
        try Data("one".utf8).write(to: url)
        try PreviousVersion.keep(url)
        try PreviousVersion.keep(url)
        try Data("bad".utf8).write(to: url, options: .atomic)
        let found = try #require(try PreviousVersion.read(url, read))
        #expect(found.value == "one" && found.restored)
        #expect(try read(url) == "one", "the file itself is good again")
        #expect(try Data(contentsOf: PreviousVersion.damaged(url)) == Data("bad".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == ["file", "file.damaged", "file.previous"])
        #expect(try #require(try PreviousVersion.read(url, read)).restored == false)
    }

    @Test("without a good version before it, a damaged file stays as it is and is an error")
    func withoutAGoodVersionTheErrorStays() throws {
        let url = try scratch.directory().appendingPathComponent("file")
        try Data("bad".utf8).write(to: url)
        #expect(throws: ConfigurationStoreError.malformedEnvelope) { try PreviousVersion.read(url, read) }
        try Data("bad too".utf8).write(to: PreviousVersion.previous(url))
        #expect(throws: ConfigurationStoreError.malformedEnvelope) { try PreviousVersion.read(url, read) }
        #expect(try Data(contentsOf: url) == Data("bad".utf8))
    }

    /// A file that is gone while its previous version is there was not deleted by us. Starting afresh would drop every rule.
    @Test("a missing file gives way to the version before it, and without one there is nothing")
    func aMissingFileGivesWay() throws {
        let url = try scratch.directory().appendingPathComponent("file")
        func readIfThere(_ url: URL) throws -> String? { try PrivateFile.exists(url) ? read(url) : nil }
        #expect(try PreviousVersion.read(url, readIfThere) == nil)
        try Data("one".utf8).write(to: url)
        try PreviousVersion.keep(url)
        try FileManager.default.removeItem(at: url)
        let found = try #require(try PreviousVersion.read(url, readIfThere))
        #expect(found.value == "one" && found.restored)
        #expect(try read(url) == "one")
        #expect(!FileManager.default.fileExists(atPath: PreviousVersion.damaged(url).path))
        try FileManager.default.removeItem(at: url)
        try Data("bad".utf8).write(to: PreviousVersion.previous(url))
        #expect(throws: ConfigurationStoreError.malformedEnvelope, "not taken for an empty store") { try PreviousVersion.read(url, readIfThere) }
    }

    @Test("a file of a newer version is not replaced by an older one")
    func aNewerFileIsNotReplaced() throws {
        let url = try scratch.directory().appendingPathComponent("file")
        try Data("one".utf8).write(to: url)
        try PreviousVersion.keep(url)
        try Data("newer".utf8).write(to: url, options: .atomic)
        #expect(throws: ConfigurationStoreError.unsupportedVersion(9)) { try PreviousVersion.read(url, read) }
        #expect(try Data(contentsOf: url) == Data("newer".utf8))
    }

    @Test("only bad bytes count as damage")
    func onlyBadBytesCountAsDamage() {
        #expect(PreviousVersion.isDamage(ConfigurationStoreError.malformedEnvelope))
        #expect(PreviousVersion.isDamage(CryptoKitError.authenticationFailure))
        #expect(!PreviousVersion.isDamage(ConfigurationStoreError.invalidKey))
        #expect(!PreviousVersion.isDamage(ConfigurationStoreError.unsupportedVersion(3)))
        #expect(!PreviousVersion.isDamage(POSIXError(.EPERM)))
        #expect(!PreviousVersion.isDamage(CocoaError(.fileReadNoPermission)))
    }
}
