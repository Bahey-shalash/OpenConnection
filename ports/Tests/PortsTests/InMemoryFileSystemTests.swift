import FileSystemPort
import Foundation
import PortsTestSupport
import Testing

struct InMemoryFileSystemTests {
    @Test("an injected fault fires once, on the named path")
    func injectedFaultFiresOnceOnTheNamedPath() throws {
        let fs = InMemoryFileSystem()
        let file = URL(fileURLWithPath: "/d/f")
        try fs.createDirectory(URL(fileURLWithPath: "/d"), mode: 0o700)
        fs.failNext(.replace, at: file, with: .permissionDenied("/d/f"))
        #expect(throws: FileSystemError.permissionDenied("/d/f")) { try fs.replace(file, with: Data([1]), mode: 0o600, durable: true) }
        try fs.replace(file, with: Data([1]), mode: 0o600, durable: true)
        #expect(try fs.read(file) == Data([1]))
    }

    @Test("a torn replace leaves the old bytes")
    func tornReplaceLeavesTheOldBytes() throws {
        let fs = InMemoryFileSystem()
        let file = URL(fileURLWithPath: "/f")
        try fs.replace(file, with: Data([1]), mode: 0o600, durable: true)
        fs.tearNextReplace()
        #expect(throws: (any Error).self) { try fs.replace(file, with: Data([2]), mode: 0o600, durable: true) }
        #expect(try fs.read(file) == Data([1]))
    }

    @Test("seeded attributes are reported")
    func seededAttributesAreReported() throws {
        let fs = InMemoryFileSystem()
        fs.seed(URL(fileURLWithPath: "/etc/x"), Data(), mode: 0o666, ownerID: 0)
        let attributes = try fs.attributes(URL(fileURLWithPath: "/etc/x"))
        #expect(attributes.mode == 0o666)
        #expect(attributes.ownerID == 0)
    }

    @Test("it meets the file system contract")
    func meetsTheFileSystemContract() throws {
        let fs = InMemoryFileSystem()
        let root = URL(fileURLWithPath: "/store")
        try fs.createDirectory(root, mode: 0o700)
        #expect(throws: Never.self) { try FileSystemContract.verify(fs, root: root) }
    }

    @Test("it meets the file system contract without atomic swap")
    func meetsTheFileSystemContractWithoutSwap() throws {
        let fs = InMemoryFileSystem()
        fs.swapSupported = false
        try fs.createDirectory(URL(fileURLWithPath: "/store"), mode: 0o700)
        #expect(throws: Never.self) { try FileSystemContract.verify(fs, root: URL(fileURLWithPath: "/store")) }
    }
}
