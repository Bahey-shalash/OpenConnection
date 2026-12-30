import Clocks
import FileSystemPort
import Foundation
import SharedTestSupport
import Testing

@testable import OpenConnectionUpdater

/// What an archive can try beyond being damaged: files outside the folder it is unpacked into, and an app that is only a link to another one.
/// The first is refused by the real `ditto`, which these tests hold it to on every macOS they run on.
@Suite(.tags(.integration))
struct HostileArchiveIntegrationTests {
    private let scratch = ScratchFolder("updater-archive")
    private let root: URL
    private let out: URL

    init() throws {
        root = try scratch.directory()
        out = root.appendingPathComponent("a/out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    }

    private struct Entry {
        var name: String
        var data: Data
        var isLink = false
    }

    private static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { crc, byte in
            (0..<8).reduce(crc ^ UInt32(byte)) { value, _ in value & 1 == 1 ? value >> 1 ^ 0xedb8_8320 : value >> 1 }
        }
    }
    /// An uncompressed zip whose names are exactly as given. No tool writes these, so it is put together here.
    private static func zip(_ entries: [Entry]) -> Data {
        func bytes(_ values: [(UInt32, Int)]) -> Data {
            Data(values.flatMap { value, count in (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } })
        }
        var (files, directory) = (Data(), Data())
        for entry in entries {
            let (name, size) = (Data(entry.name.utf8), UInt32(entry.data.count))
            let common: [(UInt32, Int)] = [
                (20, 2), (0, 2), (0, 2), (0, 2), (0x21, 2), (crc32(entry.data), 4), (size, 4), (size, 4), (UInt32(name.count), 2), (0, 2)
            ]
            let mode: UInt32 = entry.isLink ? 0o120755 : 0o100644
            directory +=
                bytes([(0x0201_4b50, 4), (0x0314, 2)] + common + [(0, 2), (0, 2), (0, 2), (mode << 16, 4), (UInt32(files.count), 4)]) + name
            files += bytes([(0x0403_4b50, 4)] + common) + name + entry.data
        }
        let count = UInt32(entries.count)
        return files + directory
            + bytes([(0x0605_4b50, 4), (0, 2), (0, 2), (count, 2), (count, 2), (UInt32(directory.count), 4), (UInt32(files.count), 4), (0, 2)])
    }
    private func unpack(_ entries: [Entry]) throws {
        let archive = root.appendingPathComponent("a.zip")
        try Self.zip(entries).write(to: archive)
        try DittoUnarchiver(fileSystem: LiveFileSystem(), clock: SystemClock()).unpack(archive: archive, into: out)
    }

    @Test("an ordinary archive made the same way unpacks")
    func ordinaryArchive() throws {
        try unpack([Entry(name: "folder/file.txt", data: Data("x".utf8))])
        #expect(try Data(contentsOf: out.appendingPathComponent("folder/file.txt")) == Data("x".utf8))
    }

    @Test("no name in an archive writes outside the folder", arguments: ["../escaped", "folder/../../escaped", "../../escaped", "/absolute", "link/escaped"])
    func namesStayInside(name: String) throws {
        let target = name == "/absolute" ? root.appendingPathComponent("escaped").path : name
        let link = name.hasPrefix("link/") ? [Entry(name: "link", data: Data(root.path.utf8), isLink: true)] : []
        try? unpack(link + [Entry(name: target, data: Data("x".utf8))])
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("escaped").path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("a/escaped").path))
    }

    /// The checks would read the app behind the link, and the link is what would be installed.
    @Test("an app that is a link to another one is refused")
    func linkedAppIsRefused() throws {
        let installed = Fixture.makeApp(in: root, version: "2.0", build: 20)
        try unpack([Entry(name: "OpenConnection.app", data: Data(installed.path.utf8), isLink: true)])
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: out.appendingPathComponent("OpenConnection.app").path) == installed.path)
        #expect(throws: UpdateError.noAppBundle) { try BundleFinder.findApp(in: out, fileSystem: LiveFileSystem()) }
    }

    @Test("damaged archives are refused or unpacked, and never leave the folder")
    func damagedArchives() throws {
        let good = Self.zip([Entry(name: "folder/file.txt", data: Data("x".utf8)), Entry(name: "OpenConnection.app/Contents/Info.plist", data: Data("y".utf8))])
        let archive = root.appendingPathComponent("a.zip")
        let before = try Set(FileManager.default.contentsOfDirectory(atPath: root.path)).union(["a.zip"])
        // Each round starts a program, so there are few of them.
        try DamagedInput.forEach([good], rounds: 60) { data, _ in
            try data.write(to: archive)
            try? DittoUnarchiver(timeout: 20, fileSystem: LiveFileSystem(), clock: SystemClock()).unpack(archive: archive, into: out)
        }
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: root.path)) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("a").path) == ["out"])
    }
}
