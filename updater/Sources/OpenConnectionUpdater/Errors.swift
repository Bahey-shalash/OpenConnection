import Foundation

/// Every way an update can be refused. Each case maps to one security or integrity rule.
public enum UpdateError: Error, Equatable, CustomStringConvertible {
    case insecureURL(String)
    case disallowedHost(String)
    case httpStatus(Int)
    /// The exchange failed below HTTP (timeout, redirect loop, connection). A cancelled one is a `CancellationError` instead.
    case network(String)
    case feedTooLarge(Int)
    case malformedFeed(String)
    case invalidFeedSignature
    case staleFeed
    case downgradeRefused(current: Int, offered: Int)
    case oversize(limit: Int64)
    case sizeMismatch(expected: Int64, actual: Int64)
    case hashMismatch
    case unarchiveFailed(String)
    case noAppBundle
    case ambiguousAppBundle
    case bundleMismatch(String)
    case codeSignatureInvalid(String)
    case teamIDMismatch(expected: String?, actual: String?)
    case installFailed(String)
    case rolledBack(String)
    case noPreviousVersion
    case preferencesUnreadable(String)
    case preferencesUnwritable(String)

    public var description: String {
        switch self {
        case .insecureURL(let u): return "refused non-HTTPS URL \(u)"
        case .disallowedHost(let h): return "host \(h) is not an allowed update host"
        case .httpStatus(let s): return "server answered HTTP \(s)"
        case .network(let m): return "network error: \(m)"
        case .feedTooLarge(let n): return "feed larger than limit (\(n) bytes)"
        case .malformedFeed(let m): return "malformed feed: \(m)"
        case .invalidFeedSignature: return "feed signature is invalid"
        case .staleFeed: return "feed is older than one already accepted"
        case .downgradeRefused(let c, let o): return "refused downgrade from build \(c) to \(o)"
        case .oversize(let l): return "download exceeds the \(l) byte limit"
        case .sizeMismatch(let e, let a): return "download size \(a) differs from signed size \(e)"
        case .hashMismatch: return "SHA-256 of the download does not match the signed feed"
        case .unarchiveFailed(let m): return "could not unpack download: \(m)"
        case .noAppBundle: return "no app bundle found in the download"
        case .ambiguousAppBundle: return "download contains more than one app bundle"
        case .bundleMismatch(let m): return "downloaded bundle does not match: \(m)"
        case .codeSignatureInvalid(let m): return "code signature invalid: \(m)"
        case .teamIDMismatch(let e, let a): return "Team ID mismatch (running: \(e ?? "none"), download: \(a ?? "none"))"
        case .installFailed(let m): return "install failed: \(m)"
        case .rolledBack(let m): return "install failed and was rolled back: \(m)"
        case .noPreviousVersion: return "no previous version is kept"
        case .preferencesUnreadable(let m): return "update state cannot be read, so older feeds cannot be told apart (\(m))"
        case .preferencesUnwritable(let m): return "update state cannot be saved (\(m))"
        }
    }
}
