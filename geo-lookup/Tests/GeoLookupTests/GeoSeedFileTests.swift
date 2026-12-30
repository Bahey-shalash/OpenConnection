import Darwin
import Foundation
import SharedTestSupport
import Testing

@testable import GeoLookup

struct GeoSeedFileTests {
    private let scratch = ScratchFolder("geo-seed")

    @Test("a plain file is read whole, and a missing one is no error")
    func aPlainFileIsReadWhole() throws {
        let file = try scratch.directory().appendingPathComponent("seed")
        #expect(try GeoSeedFile.read(file) == nil)
        try Data("bytes".utf8).write(to: file)
        #expect(try GeoSeedFile.read(file) == Data("bytes".utf8))
        try Data().write(to: file)
        #expect(try GeoSeedFile.read(file) == Data())
    }

    @Test("a link, a folder and a pipe are refused", arguments: ["link", "folder", "pipe"])
    func anythingButAPlainFileIsRefused(kind: String) throws {
        let folder = try scratch.directory()
        let file = folder.appendingPathComponent("seed")
        switch kind {
        case "link":
            let target = folder.appendingPathComponent("target")
            try Data("bytes".utf8).write(to: target)
            try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        case "folder": try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        default: try #require(mkfifo(file.path, 0o600) == 0)
        }
        #expect(throws: GeoError.self) { try GeoSeedFile.read(file) }
    }
}
