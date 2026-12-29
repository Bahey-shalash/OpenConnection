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
        try PolicyFolder.write(Data("a.example\n".utf8), as: "a.txt", in: folder + "/lists")
        #expect(try PolicyFolder.read("lists/a.txt", below: folder) == Data("a.example\n".utf8))
        try PolicyFolder.write(Data("b.example\n".utf8), as: "a.txt", in: folder + "/lists")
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
}
