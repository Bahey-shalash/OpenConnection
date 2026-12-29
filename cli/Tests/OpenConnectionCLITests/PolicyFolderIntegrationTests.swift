import Darwin
import Foundation
import SharedTestSupport
import Testing

@testable import OpenConnectionCLI

/// Real files: the folder is the limit of what a policy file can make the tool read.
@Suite(.tags(.integration))
struct PolicyFolderIntegrationTests {
    @Test("a list is read below its folder and never through a link")
    func aListIsReadBelowItsFolder() throws {
        let scratch = ScratchFolder("policy-folder")
        let root = try scratch.directory()
        let folder = root.appendingPathComponent("policy").path
        try PolicyFolder.write(Data("a.example\n".utf8), as: "lists/a.txt", in: folder, replacing: false)
        #expect(try PolicyFolder.read("lists/a.txt", below: folder) == Data("a.example\n".utf8))
        try PolicyFolder.write(Data("b.example\n".utf8), as: "lists/a.txt", in: folder, replacing: true)
        #expect(try PolicyFolder.read("lists/a.txt", below: folder) == Data("b.example\n".utf8))
        let files = FileManager.default
        try Data("secret".utf8).write(to: root.appendingPathComponent("secret.txt"))
        try files.createSymbolicLink(atPath: folder + "/file.txt", withDestinationPath: "../secret.txt")
        try files.createSymbolicLink(atPath: folder + "/up", withDestinationPath: "..")
        try files.createDirectory(atPath: folder + "/folder.txt", withIntermediateDirectories: false)
        #expect(mkfifo(folder + "/pipe.txt", 0o600) == 0)
        for path in ["file.txt", "up/secret.txt", "folder.txt", "pipe.txt", "missing.txt"] {
            #expect(throws: CLIError.self, "\(path)") { try PolicyFolder.read(path, below: folder) }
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
            #expect(try PolicyFolder.exists(name, in: folder), "\(name)")
            #expect(throws: CLIError.self, "\(name)") { try PolicyFolder.write(Data("x".utf8), as: name, in: folder, replacing: false) }
        }
        #expect(try !PolicyFolder.exists("free.txt", in: folder) && !PolicyFolder.exists("free.txt", in: folder + "/missing"))
        for name in ["link.txt", "nowhere.txt", "previous/policy.json", "folder.txt"] {
            #expect(throws: CLIError.self, "\(name)") { try PolicyFolder.write(Data("x".utf8), as: name, in: folder, replacing: true) }
        }
        #expect(try Data(contentsOf: precious) == Data("precious".utf8))
    }
}
