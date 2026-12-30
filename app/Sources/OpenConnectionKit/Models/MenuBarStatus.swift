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

/// What the menu bar item shows: which symbol, whether a denial just happened, and what a screen reader says.
/// The symbol says the most urgent thing: the filter is not working, everything is blocked, the filter is off, an alert waits, a silent mode is on, or all
/// is well.
public struct MenuBarStatus: Equatable, Sendable {
    /// A denial flashes the symbol red for this many seconds.
    static let flashSeconds: TimeInterval = 10
    /// The symbols that mean nothing needs attention.
    private static let calmSymbols: Set<String> = ["shield", "shield.lefthalf.filled", "shield.checkered"]

    public let symbol: String
    /// A connection was denied in the last few seconds and the setting "Flash when a connection is blocked" is on.
    public let flashing: Bool
    public let accessibilityDescription: String

    public init(
        protection: ProtectionState, inactivityWarning: Bool, hasPendingAlert: Bool, operationMode: OperationMode, silentModeSymbol: Bool, flashOnBlocked: Bool,
        lastDeniedAt: Date?, now: Date, everythingBlocked: Bool = false
    ) {
        if protection.isBroken {
            symbol = "exclamationmark.shield"
        } else if everythingBlocked {
            symbol = "hand.raised.fill"
        } else if protection == .off {
            symbol = inactivityWarning ? "exclamationmark.shield" : "shield.slash"
        } else if hasPendingAlert {
            symbol = "bell.badge"
        } else if operationMode != .interactive && silentModeSymbol {
            symbol = operationMode == .silentAllow ? "shield.lefthalf.filled" : "shield.checkered"
        } else {
            symbol = "shield"
        }
        flashing = flashOnBlocked && (lastDeniedAt.map { now.timeIntervalSince($0) < Self.flashSeconds } ?? false)
        if protection.isBroken || protection == .starting {
            accessibilityDescription = tr("OpenConnection, %@", protection.title)
        } else if everythingBlocked {
            accessibilityDescription = tr("OpenConnection, %@", tr("Everything Blocked"))
        } else if protection == .off {
            accessibilityDescription = tr("OpenConnection, network filter off")
        } else if hasPendingAlert {
            accessibilityDescription = tr("OpenConnection, a question is waiting")
        } else {
            accessibilityDescription = tr("OpenConnection, %@", operationMode.title)
        }
    }

    /// With the traffic meters beside it, the symbol only shows when something needs attention: the filter is off or not working, an alert waits or a
    /// connection was just denied. Without them it always shows.
    public func showsSymbol(besideRates: Bool) -> Bool { !besideRates || !Self.calmSymbols.contains(symbol) || flashing }
}
