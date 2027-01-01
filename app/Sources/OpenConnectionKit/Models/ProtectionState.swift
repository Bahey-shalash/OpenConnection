import Foundation
import PolicyWire

/// What really stands between the network and this Mac. The switch alone does not make it `protected`: the service has to answer and has to
/// have the filter connected to it.
public enum ProtectionState: Equatable, Sendable, CaseIterable {
    /// The user switched the filter off.
    case off
    /// The app or the service has only just started: what is missing may still be on its way.
    case starting
    /// The parts are not on this Mac, or macOS waits for the person to allow them: a new copy that is not set up yet, or one that was just
    /// uninstalled. Nothing is wrong with it.
    case notSetUp
    /// The background service is not there, so no rule is applied.
    case noService
    /// The service runs, but no filter asks it.
    case filterMissing
    /// Connections are checked. Blocklists or encrypted DNS also need the DNS proxy, which is not connected.
    case namesUnchecked
    case protected

    /// - Parameter connected: the app talks to the service now. The last status is worth nothing without it.
    /// - Parameter needsDNSProxy: something the user has switched on works only through the DNS proxy.
    /// - Parameter isSetUp: the parts were installed and allowed, or it is not known yet that they were not.
    /// - Parameter isStarting: the app or the service started a moment ago, so a missing part is no fault yet.
    init(filterEnabled: Bool, connected: Bool, status: FilterVerificationStatus?, needsDNSProxy: Bool, isSetUp: Bool = true, isStarting: Bool = false) {
        if !filterEnabled {
            self = .off
        } else if !isSetUp, !connected || status?.filterConnected != true {
            self = .notSetUp
        } else if !connected {
            self = isStarting ? .starting : .noService
        } else if status?.filterConnected != true {
            self = isStarting ? .starting : .filterMissing
        } else {
            self = needsDNSProxy && status?.dnsProxyConnected != true ? .namesUnchecked : .protected
        }
    }

    /// Connections pass although the filter is switched on. The app must say so wherever it would say "Protected".
    public var isBroken: Bool { isAlarm || self == .notSetUp }
    /// Something that was set up does not work. That is said in red.
    public var isAlarm: Bool { self == .noService || self == .filterMissing }
    /// A part is missing, so there is something to put right. Said together with the button that leads there.
    var needsRepair: Bool { isBroken || self == .namesUnchecked }
    /// The button that leads to the parts, where they are turned on or started again.
    var repairTitle: String { self == .notSetUp ? tr("Set Up…") : tr("Fix It…") }

    /// The part that should run and does not answer: the one to start again.
    var silentPart: ActivationComponent? {
        switch self {
        case .noService: .policyDaemon
        case .filterMissing: .filterExtension
        case .namesUnchecked: .dnsProxy
        case .off, .starting, .notSetUp, .protected: nil
        }
    }

    /// The filter asks the service about every connection, so a rule or a block holds.
    public var isFiltering: Bool { self == .namesUnchecked || self == .protected }

    var title: String {
        switch self {
        case .off: tr("Protection is off")
        case .starting: tr("Starting Up…")
        case .notSetUp: tr("Not Set Up")
        case .noService: tr("Service Not Running")
        case .filterMissing: tr("Filter Not Connected")
        case .namesUnchecked: tr("Partly Protected")
        case .protected: tr("Protected")
        }
    }
    var detail: String {
        switch self {
        case .off: tr("Nothing is filtered. Switch on to check every connection.")
        case .starting: tr("The background service and the filter are starting. That takes less than a minute.")
        case .notSetUp: tr("OpenConnection is not set up on this Mac, so nothing is checked.")
        case .noService: tr("The background service is not answering, so your rules are not applied.")
        case .filterMissing: tr("The network filter is not connected to the service, so your rules are not applied.")
        case .namesUnchecked:
            tr(
                "Connections are checked. The DNS proxy is not connected, so blocked names still resolve, sites allowed by name can stay blocked and encrypted DNS is off."
            )
        case .protected: tr("Every connection is checked. Switch off to let everything through.")
        }
    }
    var symbol: String {
        switch self {
        case .off: "shield.slash"
        case .starting: "hourglass"
        case .notSetUp: "shield"
        case .noService, .filterMissing: "exclamationmark.shield.fill"
        case .namesUnchecked: "shield.lefthalf.filled"
        case .protected: "checkmark.shield.fill"
        }
    }
}
