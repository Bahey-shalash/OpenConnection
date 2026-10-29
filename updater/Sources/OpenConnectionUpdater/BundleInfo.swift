import Foundation

/// The identity and version a bundle declares in its Info.plist.
public struct BundleInfo: Equatable, Sendable {
    public var identifier: String
    public var version: String
    public var build: Int
    public init(identifier: String, version: String, build: Int) {
        self.identifier = identifier
        self.version = version
        self.build = build
    }
    /// `CFBundleVersion` must be one integer (deployment/generate.py writes exactly that). A dotted or oversized value cannot be compared
    /// as a build number, so it is refused with the value named, not folded into a number.
    public static func read(from bundle: URL) throws -> BundleInfo {
        let plist = bundle.appendingPathComponent("Contents/Info.plist")
        guard let d = try? Data(contentsOf: plist),
            let dict = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
            let id = dict["CFBundleIdentifier"] as? String,
            let v = dict["CFBundleShortVersionString"] as? String
        else { throw UpdateError.bundleMismatch("unreadable Info.plist in \(bundle.lastPathComponent)") }
        guard let b = (dict["CFBundleVersion"] as? String).flatMap(Int.init) ?? (dict["CFBundleVersion"] as? Int) else {
            let found = dict["CFBundleVersion"].map { "\($0)" } ?? "missing"
            throw UpdateError.bundleMismatch("CFBundleVersion \(found) in \(bundle.lastPathComponent) is not one integer")
        }
        return BundleInfo(identifier: id, version: v, build: b)
    }
}
