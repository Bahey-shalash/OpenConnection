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
    ///
    /// The end is a date, so a clock that is set back would stretch the pause by as much. It is therefore over as well when it has lasted as long
    /// as it was meant to when this service first saw it. The date to look at next takes that into account.
    public func endPauseIfDue() async -> Date? {
        await acquire()
        defer { release() }
        let now = coordinator.currentTime
        guard let end = enforced.settings.filterResumesAt else {
            enforced.pause = nil
            return nil
        }
        let wasOff = !enforced.settings.filterEnabled
        if wasOff {
            let left = pauseLeft(until: end, now: now)
            if left > 0 { return now.addingTimeInterval(left) }
        }
        var resumed = TrafficControls(enforced.settings)
        resumed.filterEnabled = true
        await coordinator.setControls(resumed)
        do {
            let change = SettingsChange(expectedRevision: enforced.revision, data: try Self.withoutPause(enforced.data))
            _ = try await enforced.save(change)
        } catch {
            Log.error(.config, "Protection is on, but the end of its pause could not be saved", detail: "\(error)")
            // The DNS proxy goes by this word.
            if enforced.resumeUnsaved() { changes?.publish(.settings) }
            return now.addingTimeInterval(60)
        }
        enforced.pause = nil
        changes?.publish(.settings)
        if wasOff { Log.notice(.config, "Protection is on again after its pause (settings revision \(enforced.revision))") }
        return nil
    }
    /// The seconds until `end`, or until the pause has lasted its time if that comes first. It is measured anew when the person picks another end.
    private func pauseLeft(until end: Date, now: Date) -> TimeInterval {
        let elapsed = coordinator.currentElapsed
        let left = end.timeIntervalSince(now)
        let pause = enforced.pause.flatMap { $0.end == end ? $0 : nil } ?? EndInForce(end: end, isOverAtElapsed: elapsed + left)
        enforced.pause = pause
        return min(left, pause.isOverAtElapsed - elapsed)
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

/// The end of a pause, or of what programs may do, in a time that nobody can set.
struct EndInForce {
    /// The saved end.
    let end: Date
    /// The elapsed time (`WallClock.elapsed`) at which it is over, whatever the clock says then.
    let isOverAtElapsed: TimeInterval
}
