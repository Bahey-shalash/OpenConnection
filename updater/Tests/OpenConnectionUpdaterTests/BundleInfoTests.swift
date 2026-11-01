import Foundation
import SharedTestSupport
import Testing

@testable import OpenConnectionUpdater

/// BUG-UPD-04: `CFBundleVersion` is one integer the updater can compare; anything else is refused with a clear reason.
struct BundleInfoTests {
    private let scratch = ScratchFolder("updater-bundle")

    private func bundle(buildValue: String) throws -> URL {
        let app = try scratch.directory().appendingPathComponent("Example.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": "org.example.app", "CFBundleShortVersionString": "1.0", "CFBundleVersion": buildValue]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }

    /// Pins invariants.md K39 (the integer case). A plain integer `CFBundleVersion` is read as the build number.
    @Test("an integer build is read")
    func integerBuildIsRead() throws {
        #expect(try BundleInfo.read(from: try bundle(buildValue: "42")) == BundleInfo(identifier: "org.example.app", version: "1.0", build: 42))
    }

    /// Pins invariants.md K39 (BUG-UPD-04): the build number deployment/generate.py writes (one integer, at most 2147483647, today about 29.9
    /// million) is read as it is. The generator's own test pins the other side: it refuses everything this reader cannot compare.
    @Test("the build numbers the generator writes are read", arguments: ["1", "29886835", "2147483647"])
    func buildNumbersTheGeneratorWritesAreRead(text: String) throws {
        #expect(try BundleInfo.read(from: try bundle(buildValue: text)).build == Int(text), "\(text)")
    }

    /// Pins invariants.md K39 (BUG-UPD-04, the "never produced" half): a dotted `CFBundleVersion` is not one number the updater can compare, so it
    /// is refused with a reason that names the value, and never read as some other number. The generator no longer writes one.
    @Test("a dotted build is refused with the value named", arguments: ["1.2.3", "20261028.1855"])
    func dottedBuildIsRefusedWithTheValueNamed(text: String) throws {
        let app = try bundle(buildValue: text)
        let error = #expect(throws: UpdateError.self, "\(text)") { try BundleInfo.read(from: app) }
        guard case .bundleMismatch(let reason) = try #require(error) else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(reason.contains(text), "\(reason)")
        #expect(reason.contains("not one integer"), "\(reason)")
    }

    /// Pins invariants.md K39 (BUG-UPD-04): a `CFBundleVersion` too large for Int is refused the same way instead of wrapping around.
    @Test("an oversized build is refused with the value named")
    func oversizedBuildIsRefusedWithTheValueNamed() throws {
        let app = try bundle(buildValue: "99999999999999999999")
        let error = #expect(throws: UpdateError.self) { try BundleInfo.read(from: app) }
        guard case .bundleMismatch(let reason) = try #require(error) else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(reason.contains("99999999999999999999"), "\(reason)")
    }

    /// A bundle with no `CFBundleVersion` at all is refused and says so.
    @Test("a missing build is refused")
    func missingBuildIsRefused() throws {
        let app = try scratch.directory().appendingPathComponent("Example.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": "org.example.app", "CFBundleShortVersionString": "1.0"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        let error = #expect(throws: UpdateError.self) { try BundleInfo.read(from: app) }
        guard case .bundleMismatch(let reason) = try #require(error) else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(reason.contains("missing"), "\(reason)")
    }
}
