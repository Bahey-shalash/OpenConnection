import Foundation
import PolicyCore
import PolicyWire

/// The end of a pause: protection that was switched off for a while.
extension ConfigurationService {
    /// Switches the filter on again when its pause is over, whether or not the app is open. Returns when to look again: the end of a pause that
    /// goes on, or nil when there is none. A filter that was switched on before the end loses that end, which would cut a later pause short.
    ///
    /// Nobody asks for this but the settings themselves, so there is no caller to authorize. If they cannot be saved the filter is on all the
    /// same, and the next look tries again: a full disk must not leave the Mac without protection.
    public func endPauseIfDue() async -> Date? {
        await acquire()
        defer { release() }
        let now = coordinator.currentTime
        guard let end = enforced.settings.filterResumesAt else { return nil }
        let wasOff = !enforced.settings.filterEnabled
        if wasOff, end > now { return end }
        var resumed = TrafficControls(enforced.settings)
        resumed.filterEnabled = true
        await coordinator.setControls(resumed)
        do {
            let change = SettingsChange(expectedRevision: enforced.revision, data: try Self.withoutPause(enforced.data))
            _ = try await enforced.save(change)
        } catch {
            Log.error(.config, "Protection is on, but the end of its pause could not be saved", detail: "\(error)")
            return now.addingTimeInterval(60)
        }
        changes?.publish(.settings)
        if wasOff { Log.notice(.config, "Protection is on again after its pause (settings revision \(enforced.revision))") }
        return nil
    }
    /// The saved object with the filter on and nothing else changed, also what only a newer app knows.
    private static func withoutPause(_ data: Data) throws -> Data {
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any], var settings = root["settings"] as? [String: Any],
            var general = settings["general"] as? [String: Any]
        else { throw ServiceError.storageFailure }
        general["filterEnabled"] = true
        general["filterResumesAt"] = nil
        settings["general"] = general
        root["settings"] = settings
        return try JSONSerialization.data(withJSONObject: root, options: .sortedKeys)
    }
}
