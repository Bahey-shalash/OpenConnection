import XCTest

@testable import OpenConnectionUpdater

/// BUG-UPD-04: a dotted or large `CFBundleVersion` makes the running app unreadable for the updater.
final class BundleInfoVersionTests: XCTestCase {
    private func bundle(buildValue: String) throws -> URL {
        let root = Fixture.tempDir()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Example.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": "org.example.app", "CFBundleShortVersionString": "1.0", "CFBundleVersion": buildValue]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }

    /// Pins invariants.md K39 (the integer case). A plain integer `CFBundleVersion` is read as the build number.
    func testIntegerBuildIsRead() throws {
        XCTAssertEqual(try BundleInfo.read(from: try bundle(buildValue: "42")), BundleInfo(identifier: "org.example.app", version: "1.0", build: 42))
    }

    /// Pins invariants.md K39. The correct rule: a dotted `CFBundleVersion` is readable by the updater.
    func testDottedBuildIsReadable() throws {
        let app = try bundle(buildValue: "1.2.3")
        var error: Error?
        do { _ = try BundleInfo.read(from: app) } catch let thrown { error = thrown }
        XCTExpectFailure("BUG-UPD-04: BundleInfo.read accepts only an integer CFBundleVersion, so a dotted one reads as unreadable")
        XCTAssertNil(error)
    }

    /// Pins invariants.md K39. The correct rule: a `CFBundleVersion` too large for Int is readable (or never produced).
    func testOversizedBuildIsReadable() throws {
        let app = try bundle(buildValue: "99999999999999999999")
        var error: Error?
        do { _ = try BundleInfo.read(from: app) } catch let thrown { error = thrown }
        XCTExpectFailure("BUG-UPD-04: the build number is parsed as Int, so a value above Int.max reads as unreadable")
        XCTAssertNil(error)
    }
}
