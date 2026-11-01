import Foundation
import Observation

/// The app's settings and the rule editing lock that follows them. Whoever keeps them on disk or at the service hears every change.
@MainActor @Observable public final class SettingsStore {
    public var settings: AppSettings {
        didSet {
            editingLocked = !settings.security.allowRuleEditing
            onChange?()
        }
    }
    /// Set by settings (Security > Allow rule editing). Rule edits throw while this is true.
    public var editingLocked: Bool
    @ObservationIgnored var onChange: (() -> Void)?

    public init(_ settings: AppSettings) {
        self.settings = settings
        editingLocked = !settings.security.allowRuleEditing
    }
}
