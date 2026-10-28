import Foundation

/// Looks a user-visible string up in the app's string catalog (German is translated; other languages show the English key).
/// SwiftUI looks literals up in the main bundle by itself. Strings that are built in model code or passed around as
/// `String` go through here so they follow the same catalog.
public func tr(_ key: String) -> String { Bundle.main.localizedString(forKey: key, value: key, table: nil) }
