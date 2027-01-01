import FileSystemPort
import Foundation
import SharedTestSupport
import Testing

@testable import DaemonHost

/// The service's own settings file when it is damaged. It stopped every start for ever.
struct DaemonSettingsLastGoodTests {
    private let scratch = ScratchFolder("last-good-settings")
    private let files = LiveFileSystem()

    private func contents(account: String = "master-v1") throws -> Data {
        let folder = URL(fileURLWithPath: "/Library/Application Support/OpenConnection")
        let text = String(decoding: try FirstRunSetup.encoded(FirstRunSetup.settings(team: "A1B2C3D4E5", folder: folder, programFolder: folder)), as: UTF8.self)
        return Data(text.replacingOccurrences(of: "master-v1", with: account).utf8)
    }
    /// A folder with the file the service ran well with, and its copy.
    private func fileWithACopy() throws -> URL {
        let url = try scratch.privateDirectory().appendingPathComponent("settings.json")
        try files.replace(url, with: contents(), mode: 0o600, durable: false)
        let loaded = try DaemonSettings.loadOrRestore(from: url, fileSystem: files)
        #expect(!loaded.restored)
        DaemonSettings.keepLastGood(loaded, of: url, fileSystem: files)
        return url
    }
    private func inode(_ url: URL) throws -> Int { try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int) }

    @Test(
        "a file that cannot be read or says what is not allowed gives way to the last good one, and is kept",
        arguments: ["", "{", #"{"providerTeam":"A1B2C3D4E5"}"#, "expiry", "team", "key name"])
    func aBadFileGivesWay(damage: String) throws {
        let url = try fileWithACopy()
        let text = try String(decoding: contents(), as: UTF8.self)
        let bad =
            switch damage {
            case "expiry": Data(text.replacingOccurrences(of: "{\n", with: "{\n\"expiryIntervalSeconds\": 900,\n").utf8)
            // Refused by the peer pins and by the key provider, which have errors of their own.
            case "team": Data(text.replacingOccurrences(of: "A1B2C3D4E5", with: "A1B2C3D4E").utf8)
            case "key name": try contents(account: "master v1")
            default: Data(damage.utf8)
            }
        try files.replace(url, with: bad, mode: 0o600, durable: false)
        #expect(throws: (any Error).self) { _ = try DaemonSettings.load(from: url, fileSystem: files) }
        let loaded = try DaemonSettings.loadOrRestore(from: url, fileSystem: files)
        #expect(loaded.restored && loaded.settings.keychainAccount == "master-v1")
        #expect(try files.read(url.appendingPathExtension("damaged")) == bad)
        #expect(try files.read(url) == contents())
        #expect(try inode(url) != inode(url.appendingPathExtension("previous")), "an editor that writes into the file leaves the copy alone")
        #expect(try files.attributes(url).mode == 0o600)
        #expect(try !DaemonSettings.loadOrRestore(from: url, fileSystem: files).restored)
    }

    @Test("without a copy, or at an unsafe place, the start is refused and the file stays")
    func withoutACopyTheStartIsRefused() throws {
        let url = try scratch.privateDirectory().appendingPathComponent("settings.json")
        #expect(throws: DaemonHostError.configurationMissing) { _ = try DaemonSettings.loadOrRestore(from: url, fileSystem: files) }
        try files.replace(url, with: Data("{".utf8), mode: 0o600, durable: false)
        #expect(throws: DecodingError.self) { _ = try DaemonSettings.loadOrRestore(from: url, fileSystem: files) }
        #expect(try files.read(url) == Data("{".utf8))
        let copied = try fileWithACopy()
        try files.setMode(copied, mode: 0o666)
        #expect(throws: DaemonHostError.self) { _ = try DaemonSettings.loadOrRestore(from: copied, fileSystem: files) }
        #expect(!files.exists(copied.appendingPathExtension("damaged")))
    }

    @Test("a valid file the service cannot start with goes back to the last good one, once")
    func aValidFileGoesBack() throws {
        let url = try fileWithACopy()
        #expect(try !DaemonSettings.goBack(at: url, fileSystem: files), "it is the last good one")
        try files.replace(url, with: contents(account: "typo"), mode: 0o600, durable: false)
        #expect(try DaemonSettings.goBack(at: url, fileSystem: files))
        #expect(try files.read(url) == contents())
        #expect(try files.read(url.appendingPathExtension("damaged")) == contents(account: "typo"))
    }

    @Test("the copy follows a file the service ran well with, and is not written again without a reason")
    func theCopyFollows() throws {
        let url = try fileWithACopy()
        let copy = url.appendingPathExtension("previous")
        let first = try inode(copy)
        DaemonSettings.keepLastGood(try DaemonSettings.loadOrRestore(from: url, fileSystem: files), of: url, fileSystem: files)
        #expect(try inode(copy) == first)
        try files.replace(url, with: contents(account: "other"), mode: 0o600, durable: false)
        DaemonSettings.keepLastGood(try DaemonSettings.loadOrRestore(from: url, fileSystem: files), of: url, fileSystem: files)
        #expect(try files.read(copy) == contents(account: "other") && files.attributes(copy).mode == 0o600)
    }
}
