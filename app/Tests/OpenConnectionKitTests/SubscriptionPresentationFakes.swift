import Foundation
import PolicyWire
@testable import OpenConnectionKit

/// Online lists in the states the subscription suites read: a descriptor and an info with the phase, counts and dates a test names.
enum SubscriptionPresentationFakes {
    static func descriptor(active: Bool = true) -> SubscriptionDescriptor {
        SubscriptionDescriptor(
            id: "s1", url: "https://example.com/l.txt", kind: .blocklist, groupID: "g1", updateIntervalSeconds: 0, disableNewAllowRules: true, active: active)
    }

    static func info(
        _ phase: SubscriptionPhaseWire, active: Bool = true, rules: Int = 10, rejected: Int = 0, success: Date? = nil, next: Date? = nil, failures: Int = 0
    ) -> SubscriptionInfo {
        SubscriptionInfo(
            descriptor: descriptor(active: active), phase: phase, lastSuccess: success, ruleCount: rules, rejectedLineCount: rejected, nextDue: next,
            consecutiveFailures: failures)
    }
}
