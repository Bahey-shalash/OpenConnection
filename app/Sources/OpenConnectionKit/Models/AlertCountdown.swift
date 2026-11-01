import Foundation
import Observation
import PolicyCore

/// The seconds left on the alert in front before the timer answers it. It counts calls of `advance`, once a second from the ticker.
@MainActor @Observable public final class AlertCountdown {
    public private(set) var remainingSeconds: Int?
    public private(set) var totalSeconds: Int?
    /// Failed automatic answers in a row for the current alert. From the second try the answer is sent without a rule.
    private(set) var failures = 0

    func restart(for request: AlertRequest, settings: AppSettings.Alert) {
        failures = 0
        if settings.timeoutEnabled || request.signatureIssue != nil {
            // An identity problem is always answered by the timer with a denial, whatever the setting says.
            totalSeconds = max(1, settings.timeoutSeconds)
            remainingSeconds = totalSeconds
        } else {
            remainingSeconds = nil
            totalSeconds = nil
        }
    }
    func stop() {
        failures = 0
        remainingSeconds = nil
        totalSeconds = nil
    }
    /// One second passed. True when the time ran out, which ends the count until `retryNextTick`.
    func advance() -> Bool {
        guard let remaining = remainingSeconds else { return false }
        if remaining > 1 {
            remainingSeconds = remaining - 1
            return false
        }
        remainingSeconds = nil
        return true
    }
    /// The automatic answer did not go through: keep the deadline and try again at the next tick.
    func retryNextTick() {
        failures += 1
        remainingSeconds = 1
    }
    public func cancel() { remainingSeconds = nil }
}
