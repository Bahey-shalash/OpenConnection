import Darwin
import Foundation
import SharedTestSupport
import Testing

import FileSystemPort

/// Real files: the folder is the limit of what a file in it can make a program read.
@Suite(.tags(.integration))
struct FolderFilesIntegrationTests {
    @Test("a list is read below its folder and never through a link")
    func aListIsReadBelowItsFolder() throws {
        let scratch = ScratchFolder("policy-folder")
        let root = try scratch.directory()
        let folder = root.appendingPathComponent("policy").path
        try FolderFiles.write(Data("a.example\n".utf8), as: "lists/a.txt", in: folder, replacing: false)
        #expect(try FolderFiles.read("lists/a.txt", below: folder) == Data("a.example\n".utf8))
        try FolderFiles.write(Data("b.example\n".utf8), as: "lists/a.txt", in: folder, replacing: true)
        #expect(try FolderFiles.read("lists/a.txt", below: folder) == Data("b.example\n".utf8))
        let files = FileManager.default
        try Data("secret".utf8).write(to: root.appendingPathComponent("secret.txt"))
        try files.createSymbolicLink(atPath: folder + "/file.txt", withDestinationPath: "../secret.txt")
        try files.createSymbolicLink(atPath: folder + "/up", withDestinationPath: "..")
        try files.createDirectory(atPath: folder + "/folder.txt", withIntermediateDirectories: false)
        #expect(mkfifo(folder + "/pipe.txt", 0o600) == 0)
        for path in ["file.txt", "up/secret.txt", "folder.txt", "pipe.txt", "missing.txt"] {
            #expect(throws: FolderFileError.self, "\(path)") { try FolderFiles.read(path, below: folder) }
        }
    }

    @Test("whatever has the name already is seen and kept, and a link is never written through")
    func whatIsThereIsKept() throws {
        let scratch = ScratchFolder("policy-folder-write")
        let root = try scratch.directory()
        let folder = root.appendingPathComponent("policy").path
        let files = FileManager.default
        try files.createDirectory(atPath: folder + "/folder.txt", withIntermediateDirectories: true)
        let outside = root.appendingPathComponent("outside")
        try files.createDirectory(at: outside, withIntermediateDirectories: false)
        let precious = outside.appendingPathComponent("policy.json")
        try Data("precious".utf8).write(to: precious)
        try files.createSymbolicLink(atPath: folder + "/link.txt", withDestinationPath: precious.path)
        try files.createSymbolicLink(atPath: folder + "/nowhere.txt", withDestinationPath: "missing")
        try files.createSymbolicLink(atPath: folder + "/previous", withDestinationPath: outside.path)
        try Data("closed".utf8).write(to: URL(fileURLWithPath: folder + "/closed.txt"))
        #expect(chmod(folder + "/closed.txt", 0) == 0)
        for name in ["folder.txt", "link.txt", "nowhere.txt", "closed.txt"] {
            #expect(try FolderFiles.exists(name, in: folder), "\(name)")
            #expect(throws: FolderFileError.self, "\(name)") { try FolderFiles.write(Data("x".utf8), as: name, in: folder, replacing: false) }
        }
        #expect(try !FolderFiles.exists("free.txt", in: folder) && !FolderFiles.exists("free.txt", in: folder + "/missing"))
        for name in ["link.txt", "nowhere.txt", "previous/policy.json", "folder.txt"] {
            #expect(throws: FolderFileError.self, "\(name)") { try FolderFiles.write(Data("x".utf8), as: name, in: folder, replacing: true) }
        }
        #expect(try Data(contentsOf: precious) == Data("precious".utf8))
    }
}
