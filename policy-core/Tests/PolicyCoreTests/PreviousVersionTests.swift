import CryptoKit
import Foundation
import SharedTestSupport
import Testing
@testable import PolicyCore

/// The step back from a damaged file. It may only be taken for damage: going back for any other reason would drop the user's changes.
struct PreviousVersionTests {
    let scratch = ScratchFolder("previous-version")
    func read(_ url: URL) throws -> String? {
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
        #expect(PreviousVersion.isDamage(POSIXError(.EIO)))
        #expect(PreviousVersion.isDamage(CocoaError(.fileReadUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.EIO)])), "a bad place on the disk")
        #expect(!PreviousVersion.isDamage(CocoaError(.fileReadUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.ESTALE)])))
        #expect(!PreviousVersion.isDamage(POSIXError(.EPERM)))
        #expect(!PreviousVersion.isDamage(CocoaError(.fileReadNoPermission)))
    }
}

/// Taking back the last change to a good file, for a service that keeps crashing with it.
extension PreviousVersionTests {
    @Test("going back puts the earlier version in force and keeps the current one, once")
    func goingBackKeepsTheCurrentOne() throws {
        let url = try file(["one", "two"])
        #expect(try PreviousVersion.goBack(url, read, unless: { _, _ in false }))
        #expect(try read(url) == "one")
        #expect(try Data(contentsOf: PreviousVersion.damaged(url)) == Data("two".utf8))
        #expect(try !PreviousVersion.goBack(url, read, unless: { _, _ in false }), "there is no version before that one")
        #expect(try Data(contentsOf: PreviousVersion.damaged(url)) == Data("two".utf8), "so the file kept aside is not overwritten")
    }

    @Test("nothing changes when the earlier version is refused, missing or no use, or the current one is damaged")
    func nothingChangesWithoutAnEarlierVersionToUse() throws {
        for (versions, refuses) in [(["one", "two"], true), (["two"], false), (["bad", "two"], false), (["one", "bad"], false)] {
            let url = try file(versions)
            #expect(try !PreviousVersion.goBack(url, read, unless: { _, _ in refuses }), "\(versions)")
            #expect(try Data(contentsOf: url) == Data(#require(versions.last).utf8))
            #expect(!FileManager.default.fileExists(atPath: PreviousVersion.damaged(url).path))
        }
    }

    /// Found in the test VM: the version before the last change had protection off, so damage to one file switched it off.
    @Test("a damaged or missing file gives way to its copy, and no change is lost", arguments: [true, false])
    func theCopyLosesNothing(isDamaged: Bool) throws {
        let url = try file(["one", "two"])
        PreviousVersion.double(url)
        for _ in 0..<2 {
            if isDamaged { try spoil(url) } else { try FileManager.default.removeItem(at: url) }
            let found = try #require(try PreviousVersion.read(url) { try PrivateFile.exists($0) ? read($0) : nil })
            #expect(found.value == "two" && !found.restored)
            #expect(try read(url) == "two" && read(PreviousVersion.previous(url)) == "one", "and the copy is there for the next time")
        }
        #expect(FileManager.default.fileExists(atPath: PreviousVersion.damaged(url).path) == isDamaged)
    }

    /// A power cut right after the save, before its copy was written.
    @Test("a copy that missed the last change does not take it back without a word")
    func aCopyThatMissedAChangeSaysSo() throws {
        let url = try file(["one"])
        PreviousVersion.double(url)
        try PreviousVersion.keep(url)
        try Data("bad".utf8).write(to: url, options: .atomic)
        let found = try #require(try PreviousVersion.read(url, read))
        #expect(found.value == "one" && found.restored)
    }

    @Test("a copy that cannot be brought up to date goes, because it is of an earlier version")
    func aCopyThatCannotFollowGoes() throws {
        let url = try file(["one"])
        PreviousVersion.double(url)
        try Data("two".utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        PreviousVersion.double(url)
        #expect(!FileManager.default.fileExists(atPath: PreviousVersion.copy(url).path))
    }

    @Test("what a save left behind when it was cut short is removed at the next start, and nothing else")
    func leftoversOfACutSaveGo() throws {
        let url = try file(["one"])
        let folder = url.deletingLastPathComponent()
        let ours = [".file.\(UUID().uuidString).tmp", ".file.copy.\(UUID().uuidString).tmp"]
        let others = [".file.settings.\(UUID().uuidString).tmp", ".other.\(UUID().uuidString).tmp"]
        for name in ours + others { try Data("half".utf8).write(to: folder.appendingPathComponent(name)) }
        #expect(try PreviousVersion.read(url, read)?.value == "one")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == (others + ["file"]).sorted())
    }

    @Test("after a step back the copy is of the version in force, also when one bad place takes the file and the version before it")
    func theCopyFollowsAStepBack() throws {
        let url = try file(["one", "two"])
        PreviousVersion.double(url)
        #expect(try PreviousVersion.goBack(url, read, unless: { _, _ in false }))
        try spoil(url)
        #expect(throws: ConfigurationStoreError.malformedEnvelope) { try read(PreviousVersion.previous(url)) }
        #expect(try PreviousVersion.read(url, read)?.value == "one")
    }

    @Test("without any other, the one set aside after a step back is better than none, until a new key")
    func theOneSetAsideIsTheLastResort() throws {
        let url = try file(["one", "two"])
        #expect(try PreviousVersion.goBack(url, read, unless: { _, _ in false }))
        #expect(!FileManager.default.fileExists(atPath: PreviousVersion.copy(url).path), "a file without a copy gets none")
        try spoil(url)
        let found = try #require(try PreviousVersion.read(url, read))
        #expect(found.value == "two" && found.restored)
        #expect(try read(url) == "two")
        PreviousVersion.drop(url)
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["file"])
    }

    /// A bad place on the disk: the bytes change in the file, under every name it has.
    private func spoil(_ url: URL) throws {
        let disk = try FileHandle(forWritingTo: url)
        try disk.write(contentsOf: Data("bad".utf8))
        try disk.close()
    }

    /// A file saved once for each of `versions`.
    private func file(_ versions: [String]) throws -> URL {
        let url = try scratch.directory().appendingPathComponent("file")
        for (index, version) in versions.enumerated() {
            if index > 0 { try PreviousVersion.keep(url) }
            try Data(version.utf8).write(to: url, options: .atomic)
        }
        return url
    }
}
