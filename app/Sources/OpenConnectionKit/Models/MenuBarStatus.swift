import Foundation
import PolicyCore

/// The arrow keys in the panel under the menu bar item: the line below or above the one picked, stopping at the ends. With none picked, or one
/// that has left, Down starts at the top and Up at the bottom.
enum PanelSelection {
    static func moved(_ current: String?, by step: Int, in ids: [String]) -> String? {
        guard !ids.isEmpty else { return nil }
        guard let current, let at = ids.firstIndex(of: current) else { return step > 0 ? ids.first : ids.last }
        return ids[min(max(at + step, 0), ids.count - 1)]
    }
}

/// What the menu bar item says: the face of the octopus, whether it turns red, and what a screen reader says. The face says the most urgent
/// thing: the filter is not working, everything is blocked, the filter is off, a question waits, something was just blocked, new apps are let
/// through or blocked without a question, or all is well.
public struct MenuBarStatus: Equatable, Sendable {
    /// The face after a denial stays for this many seconds.
    static let flashSeconds: TimeInterval = 10

    let face: Octopus.Pose
    /// Nothing is checked, and the person wants to be warned about it.
    public let isWarning: Bool
    public let accessibilityDescription: String

    public init(
        protection: ProtectionState, inactivityWarning: Bool, hasPendingAlert: Bool, operationMode: OperationMode, silentModeSymbol: Bool, flashOnBlocked: Bool,
        lastDeniedAt: Date?, now: Date, everythingBlocked: Bool = false
    ) {
        let isOff = (protection == .off || protection == .notSetUp) && !everythingBlocked
        let justBlocked = flashOnBlocked && (lastDeniedAt.map { now.timeIntervalSince($0) < Self.flashSeconds } ?? false)
        let eyes: Octopus.Eyes =
            if protection.isAlarm {
                .alarmed
            } else if everythingBlocked {
                .flat
            } else if isOff {
                .crossed
            } else if hasPendingAlert {
                .asking
            } else if justBlocked {
                .squinting
            } else if protection == .namesUnchecked {
                .winking
            } else if operationMode != .interactive && silentModeSymbol {
                operationMode == .silentAllow ? .smiling : .frowning
            } else {
                .awake
            }
        face = Octopus.Pose(eyes: eyes, isUnlocked: isOff)
        isWarning = protection.isAlarm || isOff && inactivityWarning
        let isPartial = protection == .namesUnchecked && !hasPendingAlert
        if !protection.isBroken, everythingBlocked {
            accessibilityDescription = tr("OpenConnection, %@", tr("Everything Blocked"))
        } else if protection.isBroken || protection == .starting || isOff || isPartial {
            accessibilityDescription = tr("OpenConnection, %@", protection.title)
        } else if hasPendingAlert {
            accessibilityDescription = tr("OpenConnection, a question is waiting")
        } else {
            accessibilityDescription = tr("OpenConnection, %@", operationMode.title)
        }
    }
}
