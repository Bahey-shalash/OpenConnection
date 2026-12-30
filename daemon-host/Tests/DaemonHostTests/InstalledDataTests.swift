import FileSystemPort
import Foundation
import PortsTestSupport
import Synchronization
import Testing

@testable import DaemonHost

private final class KeyRing: KeychainItemRemoving {
    private let gone = Mutex<Set<String>>([])
    var removed: Set<String> { gone.withLock { $0 } }
    func remove(service: String, account: String) throws { _ = gone.withLock { $0.insert("\(service)/\(account)") } }
}

struct InstalledDataTests {
    private let folder = URL(fileURLWithPath: "/oc-test/OpenConnection", isDirectory: true)
    private let files = InMemoryFileSystem()
    private let keys = KeyRing()
    private var data: InstalledData { InstalledData(folder: folder, fileSystem: files, keychain: keys) }
    private var settings: DaemonSettings {
        FirstRunSetup.settings(team: "A1B2C3D4E5", folder: folder, programFolder: URL(fileURLWithPath: "/oc-test/app"))
    }

    @Test("the folder with everything in it and both keys go, and nothing beside them")
    func theFolderAndTheKeysGo() throws {
        let beside = URL(fileURLWithPath: "/oc-test/OpenConnection2/keep")
        for file in [folder.appendingPathComponent("settings.json"), folder.appendingPathComponent("geo/current.ocgeo"), beside] {
            try files.createDirectory(file.deletingLastPathComponent(), mode: 0o700)
            files.seed(file, Data([1]))
        }
        try data.remove(settings: settings)
        #expect(!files.paths.contains { $0 == folder.path || $0.hasPrefix(folder.path + "/") })
        #expect(files.exists(beside))
        #expect(keys.removed == ["local.openconnection.daemon.configuration/master-v1", "local.openconnection.filter.dns-saved-settings/key"])
    }

    @Test("a folder that is already gone still lets the keys go")
    func aMissingFolderIsNoError() throws {
        try data.remove(settings: settings)
        #expect(keys.removed.count == 2)
    }

    @Test("files that cannot be deleted keep their key, or a later installation could not start")
    func filesThatStayKeepTheirKey() throws {
        try files.createDirectory(folder, mode: 0o700)
        files.failNext(.remove, at: folder)
        #expect(throws: FileSystemError.self) { try data.remove(settings: settings) }
        #expect(keys.removed.isEmpty)
    }

    @Test("a link in the folder's place is not followed")
    func aLinkIsNotFollowed() throws {
        files.seed(folder, Data(), kind: .symbolicLink)
        #expect(throws: InstalledData.RemovalError.notAFolder(folder.path)) { try data.remove(settings: settings) }
        #expect(files.exists(folder))
        #expect(keys.removed.isEmpty)
    }
}
