import Testing

@testable import OpenConnectionUpdater

/// How versions compare and which text is a version.
struct VersionTests {
    @Test("versions order numerically, pre-releases first, and trailing zeros do not count")
    func versionOrdering() {
        #expect(Version("1.9")! < Version("1.10")!)
        #expect(Version("2.0-beta.1")! < Version("2.0")!)
        #expect(Version("2.0.0") == Version("2"))
        #expect(Version("1.x") == nil)
    }
}
