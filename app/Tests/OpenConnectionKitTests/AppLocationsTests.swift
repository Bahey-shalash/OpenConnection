import FileSystemPort
import Foundation
import SharedTestSupport
import Testing
@testable import OpenConnectionKit

/// Where the app keeps its state: the folder comes from `OPENCONNECTION_STATE_DIR` when the environment has it.
struct AppLocationsTests {
    private let scratch = ScratchFolder("app-locations")

    /// Pins invariants.md D19: the state directory comes from `OPENCONNECTION_STATE_DIR` and the file is `configuration.json`.
    @Test("the state directory and file name follow the environment")
    func stateDirectoryAndFileNameFollowTheEnvironment() throws {
        let folder = try scratch.directory()
        let switches = DevelopmentSwitches(["OPENCONNECTION_STATE_DIR": folder.path])
        let persistence = try #require(AppLocations.persistence(fileSystem: LiveFileSystem(), switches: switches) as? JSONFilePersistence)
        #expect(persistence.url.standardizedFileURL.path == folder.appendingPathComponent("configuration.json").standardizedFileURL.path)
        let backups = AppLocations.backupDirectory(switches: switches)
        #expect(backups.standardizedFileURL.path == folder.appendingPathComponent("Backups").standardizedFileURL.path)
    }
}
