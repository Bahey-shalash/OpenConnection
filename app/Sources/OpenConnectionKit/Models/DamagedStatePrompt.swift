import Foundation
import PolicyWire

/// The one question OpenConnection asks at launch when the filter's saved state is damaged and the owner has not answered it (F-02). Until
/// the owner answers, the filter allows, so the Mac is not cut off while the owner works. The answer is then kept as the setting.
enum DamagedStatePrompt {
    /// True when the filter reports the question pending and the setting has no answer yet.
    static func isPending(settings: AppSettings, filter: FilterVerificationStatus?) -> Bool {
        settings.general.filterDamagedStateDefault == nil && filter?.availability?.savedStatePending == true
    }
}
