import XCTest

@testable import OpenConnectionUpdater

/// BUG-UPD-04: `CFBundleVersion` is one integer the updater can compare; anything else is refused with a clear reason.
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

    /// Pins invariants.md K39 (BUG-UPD-04): the build number deployment/generate.py writes (one integer, at most 2147483647, today about 29.9
    /// million) is read as it is. The generator's own test pins the other side: it refuses everything this reader cannot compare.
    func testBuildNumbersTheGeneratorWritesAreRead() throws {
        for text in ["1", "29886835", "2147483647"] {
            XCTAssertEqual(try BundleInfo.read(from: try bundle(buildValue: text)).build, Int(text), text)
        }
    }

    /// Pins invariants.md K39 (BUG-UPD-04, the "never produced" half): a dotted `CFBundleVersion` is not one number the updater can compare, so it
    /// is refused with a reason that names the value, and never read as some other number. The generator no longer writes one.
    func testDottedBuildIsRefusedWithTheValueNamed() throws {
        for text in ["1.2.3", "20261028.1855"] {
            let app = try bundle(buildValue: text)
            XCTAssertThrowsError(try BundleInfo.read(from: app), text) { error in
                guard case UpdateError.bundleMismatch(let reason) = error else { return XCTFail("\(error)") }
                XCTAssertTrue(reason.contains(text), reason)
                XCTAssertTrue(reason.contains("not one integer"), reason)
            }
        }
    }

    /// Pins invariants.md K39 (BUG-UPD-04): a `CFBundleVersion` too large for Int is refused the same way instead of wrapping around.
    func testOversizedBuildIsRefusedWithTheValueNamed() throws {
        let app = try bundle(buildValue: "99999999999999999999")
        XCTAssertThrowsError(try BundleInfo.read(from: app)) { error in
            guard case UpdateError.bundleMismatch(let reason) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("99999999999999999999"), reason)
        }
    }

    /// A bundle with no `CFBundleVersion` at all is refused and says so.
    func testMissingBuildIsRefused() throws {
        let root = Fixture.tempDir()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Example.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": "org.example.app", "CFBundleShortVersionString": "1.0"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        XCTAssertThrowsError(try BundleInfo.read(from: app)) { error in
            guard case UpdateError.bundleMismatch(let reason) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("missing"), reason)
        }
    }
}
