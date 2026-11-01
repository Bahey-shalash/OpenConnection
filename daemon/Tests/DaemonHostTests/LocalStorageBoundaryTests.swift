import FileSystemPort
import Foundation
import PortsTestSupport
import Testing

@testable import DaemonHost

/// The storage boundary's rule (invariants.md D02) without a disk: every attribute it reads, one row each, and what the file and the
/// directory checks do with a missing, required or untrusted path. The live file system is pinned by `LocalStorageBoundaryIntegrationTests`.
struct LocalStorageBoundaryTests {
    private static let me: UInt32 = 501

    private struct PermitsRow: Sendable, CustomTestStringConvertible {
        var name: String
        var attributes: FileAttributes
        var directory: Bool
        var permitted: Bool
        var testDescription: String { name }
    }

    private static func attributes(_ kind: FileKind = .regular, mode: UInt16 = 0o600, owner: UInt32 = 501) -> FileAttributes {
        FileAttributes(kind: kind, size: 0, mode: mode, ownerID: owner, groupID: 20, modified: Date(timeIntervalSince1970: 0))
    }

    private static let permitsRows: [PermitsRow] = [
        PermitsRow(name: "own file 0600", attributes: attributes(), directory: false, permitted: true),
        PermitsRow(name: "own file 0644", attributes: attributes(mode: 0o644), directory: false, permitted: true),
        PermitsRow(name: "own file 0400", attributes: attributes(mode: 0o400), directory: false, permitted: true),
        PermitsRow(name: "root's file", attributes: attributes(owner: 0), directory: false, permitted: true),
        PermitsRow(name: "another user's file", attributes: attributes(owner: 502), directory: false, permitted: false),
        PermitsRow(name: "group writable", attributes: attributes(mode: 0o620), directory: false, permitted: false),
        PermitsRow(name: "world writable", attributes: attributes(mode: 0o602), directory: false, permitted: false),
        PermitsRow(name: "0666", attributes: attributes(mode: 0o666), directory: false, permitted: false),
        PermitsRow(name: "symbolic link", attributes: attributes(.symbolicLink, mode: 0o755), directory: false, permitted: false),
        PermitsRow(
            name: "directory where a file is expected", attributes: attributes(.directory, mode: 0o700), directory: false, permitted: false),
        PermitsRow(name: "other kind", attributes: attributes(.other), directory: false, permitted: false),
        PermitsRow(name: "own directory 0700", attributes: attributes(.directory, mode: 0o700), directory: true, permitted: true),
        PermitsRow(
            name: "root's directory 0755", attributes: attributes(.directory, mode: 0o755, owner: 0), directory: true, permitted: true),
        PermitsRow(
            name: "world-writable directory 0777", attributes: attributes(.directory, mode: 0o777), directory: true, permitted: false),
        PermitsRow(name: "group-writable directory", attributes: attributes(.directory, mode: 0o770), directory: true, permitted: false),
        PermitsRow(
            name: "another user's directory", attributes: attributes(.directory, mode: 0o700, owner: 502), directory: true, permitted: false),
        PermitsRow(name: "file where a directory is expected", attributes: attributes(), directory: true, permitted: false),
        PermitsRow(
            name: "link where a directory is expected", attributes: attributes(.symbolicLink, mode: 0o755), directory: true, permitted: false)
    ]

    /// Pins invariants.md D02: regular (or a directory where one is expected), owned by root or this user, writable by nobody else.
    @Test("a path is permitted when it is the expected kind, owned by root or this user and writable by nobody else", arguments: permitsRows)
    private func pathIsPermittedOnlyWhenItIsTheExpectedKindOwnedByRootOrThisUserAndWritableByNobodyElse(row: PermitsRow) {
        #expect(LocalStorageBoundary.permits(row.attributes, directory: row.directory, effectiveUserID: Self.me) == row.permitted, "\(row.name)")
    }

    @Test("the file and directory checks read the parent and the path")
    func fileAndDirectoryChecksReadTheParentAndThePath() throws {
        let disk = InMemoryFileSystem(ownerID: Self.me)
        let folder = URL(fileURLWithPath: "/var/oc")
        try disk.createDirectory(folder, mode: 0o700)
        let boundary = LocalStorageBoundary(fileSystem: disk, effectiveUserID: Self.me)
        let file = folder.appendingPathComponent("configuration.enc")
        #expect(throws: Never.self, "a missing optional file is fine") { try boundary.validateFile(file, required: false) }
        #expect(throws: DaemonHostError.configurationMissing) { try boundary.validateFile(file, required: true) }
        disk.seed(file, Data("x".utf8), mode: 0o600)
        #expect(throws: Never.self) { try boundary.validateFile(file, required: true) }
        disk.seed(file, Data("x".utf8), mode: 0o666)
        let refusal = #expect(throws: DaemonHostError.self) { try boundary.validateFile(file, required: true) }
        guard case .unsafePath? = refusal else {
            Issue.record("\(String(describing: refusal))")
            return
        }
        #expect(throws: Never.self) { try boundary.validateDirectory(folder.appendingPathComponent("not-created-yet")) }
        try disk.setMode(folder, mode: 0o777)
        #expect(throws: (any Error).self, "an untrusted parent refuses even a missing file") { try boundary.validateFile(file, required: false) }
        #expect(throws: (any Error).self, "a world-writable parent is not acceptable") {
            try boundary.validateDirectory(folder.appendingPathComponent("traffic"))
        }
        #expect(throws: (any Error).self, "a world-writable directory is not acceptable storage") { try boundary.validateDirectory(folder) }
        #expect(throws: (any Error).self, "only local files") { try boundary.validateFile(URL(string: "https://example.com/x")!, required: false) }
    }

    /// A read the boundary cannot make is no pass: the error goes to the caller.
    @Test("an unreadable parent fails the check")
    func unreadableParentFailsTheCheck() throws {
        let disk = InMemoryFileSystem(ownerID: Self.me)
        let folder = URL(fileURLWithPath: "/var/oc")
        try disk.createDirectory(folder, mode: 0o700)
        disk.failNext(.attributes, at: folder, with: .permissionDenied(folder.path))
        #expect(throws: (any Error).self) {
            try LocalStorageBoundary(fileSystem: disk, effectiveUserID: Self.me).validateFile(folder.appendingPathComponent("x"), required: false)
        }
    }
}
