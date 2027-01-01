import Foundation

/// Explicit public identifying-property syntax. It does not manufacture code-signature trust.
///
/// Parity spec row 13 (High for the key set, Medium for where any-process rules live): a process offers a
/// set of keys. The path-like executable property has pattern rank 1, `"identifier." + combined identifier`
/// has rank 2 and the application-group key (`appGroup.macOS`, `appGroup.simulator`) has rank 3.
/// An executable of type 2 gets no group key (the adapter leaves `ProcessIdentity.appGroup` nil).
enum ExecutableIdentifyingProperty {
    static let macOSGroupKey = "appGroup.macOS"
    static let simulatorGroupKey = "appGroup.simulator"

    static func valid(_ value: String) -> Bool {
        guard !value.isEmpty, !value.utf8.contains(where: { $0 < 32 || $0 == 127 }) else { return false }
        if value.hasPrefix("/") { return !value.hasSuffix("/") }
        if value.hasPrefix(StablePathKey.prefix) { return value.count > StablePathKey.prefix.count && !value.hasSuffix("/") }
        if value.hasPrefix("appGroup.") { return value == macOSGroupKey || value == simulatorGroupKey }
        guard value.hasPrefix("identifier.") else { return false }
        let parts = value.dropFirst("identifier.".count).split(separator: "/", omittingEmptySubsequences: false)
        return (2...3).contains(parts.count) && parts.allSatisfy { !$0.isEmpty && !$0.contains(where: \.isWhitespace) }
            && (parts.count == 2 || parts[2] == "simulator")
    }
    static func rank(_ pattern: IdentityPattern?) -> UInt8? {
        guard let pattern else { return 0 }
        guard let value = pattern.identifyingProperty, valid(value) else { return nil }
        if value.hasPrefix("identifier.") { return 2 }
        return value.hasPrefix("appGroup.") ? 3 : 1
    }
    /// The identifying-property keys a running process offers to rules.
    static func keys(_ actual: ProcessIdentity) -> [String] {
        var keys = [StablePathKey.key(forPath: actual.path)]
        if let combined = actual.combinedIdentifier {
            keys.append("identifier." + combined)
        } else if let team = actual.teamIdentifier, let identifier = actual.codeIdentifier {
            keys.append("identifier.\(team)/\(identifier)")
        }
        switch actual.appGroup {
        case .macOS?: keys.append(macOSGroupKey)
        case .simulator?: keys.append(simulatorGroupKey)
        case nil: break
        }
        return keys
    }
    static func matches(_ pattern: IdentityPattern, _ actual: ProcessIdentity) -> Bool {
        guard let value = pattern.identifyingProperty else { return true }
        // A rule given as a raw absolute path is compared in the same canonical form as the process key,
        // so `/private/tmp/AppTranslocation/<id>/d/Foo.app/...` still matches after translocation moves (design choice).
        let wanted = value.hasPrefix("/") ? StablePathKey.key(forPath: value) : value
        return keys(actual).contains(wanted)
    }
}

extension IdentityPattern {
    /// Whether it is about every program with a trusted signature and names none.
    var isAnyTrustedProgram: Bool {
        requireTrustedSignature == true && path == nil && codeIdentifier == nil && teamIdentifier == nil && identifyingProperty == nil
    }
    /// The class of a pattern without an identifying property, as the app writes it: 1 for a path alone, 2 for a developer and an identifier whose
    /// signature has to be trusted. nil for everything between, such as an identifier anyone can sign with.
    var ownClass: UInt8? {
        guard identifyingProperty == nil else { return nil }
        if codeIdentifier != nil, teamIdentifier != nil, requireTrustedSignature == true { return 2 }
        return path != nil && codeIdentifier == nil && teamIdentifier == nil && requireTrustedSignature != true ? 1 : nil
    }
}
