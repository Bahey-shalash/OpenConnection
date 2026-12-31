import Darwin
import FileSystemPort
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

    @Test("a copy made in pieces has the same bytes and is private", arguments: [0, 1, GeoSeedFile.pieceBytes, GeoSeedFile.pieceBytes * 2 + 3])
    func aCopyInPiecesHasTheSameBytes(size: Int) throws {
        let folder = try scratch.directory()
        let file = folder.appendingPathComponent("seed")
        let copy = folder.appendingPathComponent("copy")
        #expect(try !GeoSeedFile.copy(file, to: copy, using: LiveFileSystem()))
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        // A period that no piece length is a multiple of, so a piece out of place shows.
        let bytes = Data((0..<size).map { UInt8($0 % 251) })
        try bytes.write(to: file)
        #expect(try GeoSeedFile.copy(file, to: copy, using: LiveFileSystem()))
        #expect(try Data(contentsOf: copy) == bytes)
        #expect(try LiveFileSystem().attributes(copy).mode == 0o600)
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
        #expect(throws: GeoError.self) { try GeoSeedFile.copy(file, to: folder.appendingPathComponent("copy"), using: LiveFileSystem()) }
    }
}
