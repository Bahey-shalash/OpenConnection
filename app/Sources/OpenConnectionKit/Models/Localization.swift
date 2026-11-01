import Foundation
import os

/// Where user text is looked up. The app reads the string catalogue of its main bundle (German is translated; other languages show the
/// English key). A test has no catalogue in its bundle, so it installs a reader of the shipped file instead.
public enum Catalogue {
    /// One way of looking text up: a plain key, and a key whose entry has plural variants for a count (and names after it).
    public struct Lookup: Sendable {
        public var text: @Sendable (String) -> String
        public var counted: @Sendable (String, Int, [String]) -> String
        public init(text: @escaping @Sendable (String) -> String, counted: @escaping @Sendable (String, Int, [String]) -> String) {
            self.text = text
            self.counted = counted
        }
        /// The main bundle. A plural entry comes back as a format that `String(format:)` resolves for the count.
        public static let bundle = Lookup(
            text: { Bundle.main.localizedString(forKey: $0, value: $0, table: nil) },
            counted: { key, count, names in
                let arguments: [CVarArg] = [count] + names
                return String(format: Bundle.main.localizedString(forKey: key, value: key, table: nil), arguments: arguments)
            })
    }
    private static let current = OSAllocatedUnfairLock(initialState: Lookup.bundle)
    /// A lookup a test installs for its own scope only (`Catalogue.$scoped.withValue(...)`). It follows the task that set it and the tasks that task
    /// starts, so tests running side by side each read their own catalogue. The app never sets it, and without it `lookup` is the process's.
    @TaskLocal static var scoped: Lookup?
    public static var lookup: Lookup {
        get { scoped ?? current.withLock { $0 } }
        set { current.withLock { $0 = newValue } }
    }
}

/// Looks a user-visible string up in the app's string catalogue.
/// SwiftUI looks literals up in the main bundle by itself. Strings that are built in model code or passed around as
/// `String` go through here so they follow the same catalogue.
public func tr(_ key: String) -> String { Catalogue.lookup.text(key) }

/// A catalogue string with placeholders (`%@`, `%lld`), filled in order. Without an entry the key itself is filled in.
public func tr(_ key: String, _ arguments: CVarArg...) -> String { String(format: tr(key), arguments: arguments) }

/// A catalogue string whose entry has plural variants for `count` (`%lld connections`: one and other). `count` is the first placeholder,
/// the names fill the `%@` after it.
public func tr(_ key: String, count: Int, _ names: String...) -> String { Catalogue.lookup.counted(key, count, names) }

/// A counted noun with the count shown the way the locale groups it ("12,345 entries"). A catalogue plural would print the count without
/// grouping, so the singular is its own entry and the other form takes the grouped count as `%@`.
public func tr(count: Int, one: String, other: String) -> String { count == 1 ? tr(one) : tr(other, count.formatted()) }
