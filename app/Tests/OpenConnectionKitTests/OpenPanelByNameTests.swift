@testable import OpenConnectionKit
import Foundation
import Testing

/// A file saved a moment ago has to be offered: the panel goes by its name, not by the type macOS remembers for it.
struct OpenPanelByNameTests {
    private let names = OpenPanelByName(endings: ["json", "lsbackup"])

    @Test("files with a wanted ending are offered", arguments: ["Rules.json", "Rules.JSON", "OpenConnection.lsbackup"])
    func offersWantedEndings(name: String) { #expect(names.offers(URL(fileURLWithPath: "/tmp/\(name)", isDirectory: false))) }

    @Test("other files are not offered", arguments: ["hosts.txt", "json", "Rules.json.zip"])
    func leavesOutOthers(name: String) { #expect(!names.offers(URL(fileURLWithPath: "/tmp/\(name)", isDirectory: false))) }

    @Test("folders can be looked into") func offersFolders() { #expect(names.offers(URL(fileURLWithPath: "/tmp/Backups", isDirectory: true))) }
}
