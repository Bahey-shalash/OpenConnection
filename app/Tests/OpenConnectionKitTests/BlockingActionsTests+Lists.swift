import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionKit

/// Files that become lists, sites carried together, and lists with and without a name.
extension BlockingActionsTests {
    @Test("a file becomes a list named after it, and a second one of the same name gets a number")
    func fileBecomesAListNamedAfterIt() throws {
        let first = try repository.importList(Data("ads.example.com\n".utf8), fileName: "Ads.txt")
        let second = try repository.importList(Data("other.example.com\n".utf8), fileName: "Ads.txt")
        #expect(repository.groupName(first.groupID) == "Ads")
        #expect(repository.groupName(second.groupID) == "Ads 2")
        #expect(throws: (any Error).self) { try repository.importList(Data("\n".utf8), fileName: "Empty.txt") }
        #expect(repository.blocklists.count == 2)
    }

    @Test("before a file goes into a list the numbers are known, and adding keeps what the list has")
    func addingToAListKeepsItsEntries() throws {
        let id = try repository.importList(Data("a.example.com\nb.example.com\n".utf8), fileName: "Ads").groupID
        let file = Data("b.example.com\nc.example.com\n".utf8)
        #expect(try repository.listImportPlan(file, into: id) == ListImportPlan(now: 2, inFile: 2, new: 1, missing: 1))
        try history.perform("Import List File") { _ = try repository.addEntries(file, to: id) }
        #expect(repository.rules(inGroup: id).count == 3)
        history.undo()
        #expect(repository.rules(inGroup: id).count == 2)
    }

    @Test("text with one site in each line is carried as several, and one drop of them is undone in one step")
    func severalDroppedSitesAreOneStep() throws {
        let carried = try #require(Carried("https://a.example.com/x\nb.example.com\n"))
        #expect(carried.sites == ["a.example.com", "b.example.com"])
        #expect(Carried("a.example.com\na.example.com")?.site == "a.example.com")
        #expect(Carried("a.example.com\nand more") == nil)
        try history.perform("Block Site") { _ = try repository.blockInstead(carried.sites) }
        #expect(blocked == ["a.example.com", "b.example.com"])
        history.undo()
        #expect(blocked.isEmpty)
    }

    @Test("a site allowed for an hour is not made a permanent exception by allowing it again")
    func allowingAgainKeepsTheExceptionAsItIs() throws {
        try repository.blockSites(["other.example"])
        try repository.allowSite("a.example.com", until: repository.now.addingTimeInterval(3_600))
        let before = repository.allowedSites
        #expect(try repository.allowInstead(["a.example.com"]).allowed.isEmpty)
        #expect(repository.allowedSites == before)
    }

    @Test("replacing a very long list says beforehand that it cannot be undone")
    func replacingAVeryLongListWarns() {
        let long = ChangeHistory.largest
        #expect(ListImportPlan(now: 10, inFile: 10, new: 5, missing: 5).undoWarning == nil)
        #expect(ListImportPlan(now: long + 1, inFile: 1, new: 0, missing: long + 1).undoWarning == tr("Replacing cannot be undone."))
        #expect(ListImportPlan(now: 1, inFile: long + 1, new: long + 1, missing: 1).undoWarning == tr("Neither choice can be undone."))
    }

    @Test("a file goes where it was meant to, although the chooser closes before it hands the file over")
    func chosenFileKeepsItsPurpose() {
        var errand = FileErrand<String>()
        errand.changed(to: "ads")
        errand.changed(to: nil)
        #expect(errand.finish() == "ads")
        #expect(errand.finish() == nil, "one file for each wish")
    }

    @Test("a list that came without a name can be given one, and taken back")
    func listWithoutANameCanBeNamed() throws {
        let id = try repository.addGroup(name: "Ads", isBlocklist: true).id
        repository.groupMetadata.removeValue(forKey: id)
        #expect(repository.groupName(id) == tr("Unnamed List"))
        try history.perform("Rename List") { try repository.renameGroup(id, name: "Trackers", details: "") }
        #expect(repository.groupName(id) == "Trackers")
        history.undo()
        #expect(repository.groupName(id) == tr("Unnamed List"))
    }

    @Test("a site can be blocked although a list from a file is called like my own list, which exists once")
    func aForeignListMayHaveTheNameOfMine() throws {
        let foreign = try repository.importBlocklist(Data("ads.example\n".utf8), name: "My Blocklist").group.id
        let entry = try repository.blockSite("x.example")
        #expect(entry.groupID != foreign)
        #expect(try repository.blockSite("y.example").groupID == entry.groupID)
        #expect(repository.rules(inGroup: foreign).count == 1, "the list from the file stays as it was")
        #expect(throws: (any Error).self) { try repository.addGroup(name: "My Blocklist", isBlocklist: true) }
        #expect(throws: (any Error).self) { try repository.addGroup(name: "my blocklist") }
    }
}
