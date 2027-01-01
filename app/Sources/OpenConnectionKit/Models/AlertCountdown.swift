import Foundation
import Observation
import PolicyCore

/// The seconds left on the alert in front before the timer answers it. It counts calls of `advance`, once a second while it counts (`AppLifecycle`).
@MainActor @Observable public final class AlertCountdown {
    public private(set) var remainingSeconds: Int?
    public private(set) var totalSeconds: Int?
    /// Failed automatic answers in a row for the current alert. From the second try the answer is sent without a rule.
    private(set) var failures = 0
    /// Called when seconds start to count, so that something calls `advance` only while there is something to count.
    @ObservationIgnored var onStart: (() -> Void)?
    var isCounting: Bool { remainingSeconds != nil }

    /// The most seconds a question can be counted down. macOS holds a connection back for so long only: the filter ends an unanswered question after 29
    /// seconds, and after 7 for anything but TCP (invariants.md F13). The answer has to be there before that.
    nonisolated static func longest(for transport: Transport) -> Int { transport == .tcp ? 25 : 5 }
    /// What the settings offer.
    nonisolated static let choices = 5...longest(for: .tcp)

    /// An identity problem is always answered by the timer with a denial, whatever the setting says.
    static func isWanted(for request: AlertRequest, settings: AppSettings.Alert) -> Bool {
        !request.isLate && (settings.timeoutEnabled || request.signatureIssue != nil)
    }
    /// Starts to count for `request`, which may have waited behind others already.
    func restart(for request: AlertRequest, settings: AppSettings.Alert, now: Date) {
        failures = 0
        if Self.isWanted(for: request, settings: settings) {
            let waited = request.createdAt == .distantPast ? 0 : max(0, now.timeIntervalSince(request.createdAt))
            let left = Double(Self.longest(for: request.transport)) - waited
            totalSeconds = max(1, min(settings.timeoutSeconds, Int(max(left, 1))))
            remainingSeconds = totalSeconds
            onStart?()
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
