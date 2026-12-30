import AppKit
import Testing
import UniformTypeIdentifiers

@testable import OpenConnectionKit

/// A place that takes drops can tell what hovers over it before it is dropped, so that it lights up only for what it takes.
@MainActor struct CarriedKindTests {
    private func pasteboard(_ fill: (NSPasteboard) -> Void) -> NSPasteboard {
        let board = NSPasteboard.withUniqueName()
        board.clearContents()
        fill(board)
        return board
    }

    @Test("the app's own items carry a mark of their kind, and only that one")
    func ownItemsCarryAMark() {
        let marks: [(Carried, UTType)] = [
            (.site("a.example"), .openConnectionSite), (.app("/usr/bin/curl"), .openConnectionApp), (.rules(["r"], text: "r"), .openConnectionRules)
        ]
        for (item, mark) in marks {
            let provider = NSItemProvider()
            provider.register(item)
            let own = provider.registeredTypeIdentifiers.filter { $0.hasPrefix("local.openconnection.item.") }
            #expect(own == [mark.identifier])
            let board = pasteboard { $0.setData(Data(), forType: NSPasteboard.PasteboardType(mark.identifier)) }
            defer { board.releaseGlobally() }
            #expect(Carried.kinds(on: board) == [item.kind])
        }
    }

    @Test("files, apps, links and text from other apps are told apart, and what cannot be read may be anything")
    func thingsFromOtherAppsAreToldApart() {
        let cases: [(NSPasteboardWriting?, Set<Carried.Kind>)] = [
            (URL(fileURLWithPath: "/Applications/Example.app") as NSURL, [.app]), (URL(fileURLWithPath: "/tmp/list.txt") as NSURL, [.file]),
            (URL(string: "https://ads.example.com/x") as NSURL?, [.site]), ("ads.example.com" as NSString, [.site]), ("two words" as NSString, []),
            (nil, Set(Carried.Kind.allCases))
        ]
        for (thing, kinds) in cases {
            let board = pasteboard { board in if let thing { board.writeObjects([thing]) } }
            defer { board.releaseGlobally() }
            #expect(Carried.kinds(on: board) == kinds)
        }
    }

    @Test("a list from the Finder arrives as that file, not as the sites in it or its name")
    func aFileArrivesAsTheFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("list-\(UUID().uuidString).txt")
        try Data("one.example\ntwo.example\n".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let board = pasteboard { board in
            let item = NSPasteboardItem()
            item.setString("one.example\ntwo.example", forType: .string)
            item.setString(file.absoluteString, forType: .fileURL)
            board.writeObjects([item])
        }
        defer { board.releaseGlobally() }
        #expect(Carried.items(on: board)?.map(\.file?.lastPathComponent) == [file.lastPathComponent])
        let text = pasteboard { $0.setString("one.example\ntwo.example", forType: .string) }
        defer { text.releaseGlobally() }
        #expect(Carried.items(on: text) == [.sites(["one.example", "two.example"])])
        let nothing = pasteboard { _ in }
        defer { nothing.releaseGlobally() }
        #expect(Carried.items(on: nothing) == nil)
    }
}
