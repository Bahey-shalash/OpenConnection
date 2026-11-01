import Clocks
import Foundation
import PolicyCore
import PolicyWire
import PortsTestSupport
import ProcessIdentityBoundary
import Testing

@testable import PolicyService

/// The ancestor walk of `KernelProcessAncestry` over a scripted process table.
struct KernelProcessAncestryTests {
    @Test("the ancestor walk lists the parents up to launchd")
    func kernelAncestryWalk() {
        func entry(_ path: String, _ parent: Int32) -> ProcessAncestryClassifier.Entry { .init(path: path, parent: parent) }
        let table: [Int32: ProcessAncestryClassifier.Entry] = [
            500: entry("/usr/bin/curl", 400), 400: entry("/bin/zsh", 300), 300: entry("/Applications/Terminal.app/Contents/MacOS/Terminal", 1),
            1: entry("/sbin/launchd", 0)
        ]
        let walker = KernelProcessAncestry(lookup: { table[$0] }, isCurrent: { _ in true })
        #expect(
            walker.ancestors(ofInstanceID: syntheticInstanceID(pid: 500)) == [
                ProcessAncestor(pid: 400, path: "/bin/zsh"), ProcessAncestor(pid: 300, path: "/Applications/Terminal.app/Contents/MacOS/Terminal"),
                ProcessAncestor(pid: 1, path: "/sbin/launchd")
            ])
        // A direct child of launchd: the chain is launchd alone. launchd unreadable (not root): still listed, without a path.
        #expect(walker.ancestors(ofInstanceID: syntheticInstanceID(pid: 300)) == [ProcessAncestor(pid: 1, path: "/sbin/launchd")])
        let unreadable = KernelProcessAncestry(lookup: { $0 == 1 ? nil : table[$0] }, isCurrent: { _ in true })
        #expect(unreadable.ancestors(ofInstanceID: syntheticInstanceID(pid: 300)) == [ProcessAncestor(pid: 1, path: nil)])
        // A parent that vanished ends the chain where it is.
        let broken = KernelProcessAncestry(lookup: { $0 == 300 ? nil : table[$0] }, isCurrent: { _ in true })
        #expect(broken.ancestors(ofInstanceID: syntheticInstanceID(pid: 500))?.map(\.pid) == [400])
        // The starting process itself unknown, ended or not a token: nil.
        #expect(walker.ancestors(ofInstanceID: syntheticInstanceID(pid: 999)) == nil)
        #expect(KernelProcessAncestry(lookup: { table[$0] }, isCurrent: { _ in false }).ancestors(ofInstanceID: syntheticInstanceID(pid: 500)) == nil)
        #expect(walker.ancestors(ofInstanceID: "instance-A") == nil)
        #expect(walker.ancestors(ofInstanceID: "") == nil)
    }

    @Test("the ancestor walk stops at eight levels and at loops")
    func kernelAncestryStopsAtEightLevelsAndAtLoops() {
        let deep: [Int32: ProcessAncestryClassifier.Entry] = Dictionary(
            uniqueKeysWithValues: (Int32(100)...Int32(130)).map { ($0, .init(path: "/p\($0)", parent: $0 + 1)) })
        let walker = KernelProcessAncestry(lookup: { deep[$0] }, isCurrent: { _ in true })
        let chain = walker.ancestors(ofInstanceID: syntheticInstanceID(pid: 100))
        #expect(chain?.count == 8)
        #expect(chain?.first?.pid == 101)
        #expect(chain?.last?.pid == 108)
        let loop: [Int32: ProcessAncestryClassifier.Entry] = [
            10: .init(path: "/a", parent: 11), 11: .init(path: "/b", parent: 12), 12: .init(path: "/c", parent: 11)
        ]
        #expect(
            KernelProcessAncestry(lookup: { loop[$0] }, isCurrent: { _ in true }).ancestors(ofInstanceID: syntheticInstanceID(pid: 10))?.map(\.pid) == [11, 12])
        // Exactly eight with launchd as the eighth is kept.
        let eight: [Int32: ProcessAncestryClassifier.Entry] = Dictionary(
            uniqueKeysWithValues: [(Int32(1), .init(path: "/sbin/launchd", parent: 0))]
                + (Int32(2)...Int32(9)).map { ($0, .init(path: "/p\($0)", parent: $0 == 2 ? 1 : $0 - 1)) })
        #expect(
            KernelProcessAncestry(lookup: { eight[$0] }, isCurrent: { _ in true }).ancestors(ofInstanceID: syntheticInstanceID(pid: 9))?.map(\.pid) == [
                8, 7, 6, 5, 4, 3, 2, 1
            ])
    }
}
