import Foundation
import Security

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

/// Decides whether a downloaded bundle may replace the running one.
public protocol BundleVerifier {
    /// Throws `codeSignatureInvalid` or `teamIDMismatch` to refuse.
    func verify(candidate: URL, runningApp: URL) throws
}

/// Real check: strict static code validation of the candidate, then its Team ID must equal the running app's.
public struct SecurityBundleVerifier: BundleVerifier {
    public init() {}

    public static func teamID(of url: URL, validate: Bool) throws -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else {
            throw UpdateError.codeSignatureInvalid("cannot open \(url.lastPathComponent)")
        }
        if validate {
            var err: Unmanaged<CFError>?
            let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
            let status = SecStaticCodeCheckValidityWithErrors(code, flags, nil, &err)
            guard status == errSecSuccess else {
                let msg = (err?.takeRetainedValue()).map { CFErrorCopyDescription($0) as String } ?? "OSStatus \(status)"
                throw UpdateError.codeSignatureInvalid(msg)
            }
        }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
            let dict = info as? [String: Any]
        else { throw UpdateError.codeSignatureInvalid("no signing information") }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    public func verify(candidate: URL, runningApp: URL) throws {
        let expected = try Self.teamID(of: runningApp, validate: false)
        let actual = try Self.teamID(of: candidate, validate: true)
        // An unsigned running app (development build) has no Team ID: refuse rather than accept anything.
        guard let expected, let actual, expected == actual else {
            throw UpdateError.teamIDMismatch(expected: expected, actual: actual)
        }
    }
}
