import AppKit
import PolicyCore
import os

/// Where a program that a rule names only by its signature is on this Mac. Such a rule holds an identifier ("com.google.Chrome") and a team,
/// which follow the app through moves and updates but say little to a person. With the program's place the rule can carry its name and icon.
///
/// Only names and icons come from here. What a rule matches is decided by the signature it holds, in the filter.
public final class KnownPrograms: Sendable {
    /// nil inside: looked for, and not on this Mac as an app.
    private let places = OSAllocatedUnfairLock(initialState: [String: String?]())
    private let findApp: @Sendable (String) -> String?

    public static let shared = KnownPrograms { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)?.path }

    /// `findApp` gives the place of the app with a bundle identifier.
    init(findApp: @escaping @Sendable (String) -> String?) { self.findApp = findApp }

    /// The place of the program a rule names: the path it holds, else where the program with its signature was seen, else the installed app
    /// with that identifier.
    public func path(of pattern: IdentityPattern?) -> String? {
        guard let pattern else { return nil }
        if let path = pattern.path { return path }
        guard let identifier = pattern.codeIdentifier else { return nil }
        let key = Self.key(identifier, pattern.teamIdentifier)
        if let known = places.withLock({ $0[key] }) { return known }
        let found = findApp(identifier)
        places.withLock { $0[key] = .some(found) }
        return found
    }

    /// Remembers where a signed program is. Without a team anyone can use the identifier, so such a program is not remembered.
    public func learn(identifier: String?, team: String?, path: String) {
        guard let identifier, let team, !path.isEmpty else { return }
        places.withLock { $0[Self.key(identifier, team)] = .some(path) }
    }

    /// Looks for the programs that `patterns` name and nothing has found yet, among programs that were online. True when it found one.
    @MainActor func find(_ patterns: [IdentityPattern], among paths: [String], read: (String) async -> CodeSignatureInfo?) async -> Bool {
        var missing = Set(patterns.filter { path(of: $0) == nil }.compactMap { p in p.codeIdentifier.map { Self.key($0, p.teamIdentifier) } })
        let wanted = missing.count
        for path in paths where !missing.isEmpty {
            // macOS's own programs have no team, so a rule names them by path.
            guard AppName.kind(path) != .partOfMacOS, let signature = await read(path), let identifier = signature.identifier else { continue }
            learn(identifier: identifier, team: signature.teamIdentifier, path: path)
            missing.remove(Self.key(identifier, signature.teamIdentifier))
        }
        return missing.count < wanted
    }

    func forgetAll() { places.withLock { $0 = [:] } }

    private static func key(_ identifier: String, _ team: String?) -> String { (team ?? "") + "/" + identifier }
}
