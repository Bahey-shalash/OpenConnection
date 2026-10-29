import Foundation

// Rule lifetimes as the vendor stores and offers them.
//
// Evidence: `private research notes` (stored `LSRuleLifetime` values, from the CFString table behind the
// rule description: Permanent 0, UntilQuit 1, UntilExpiryDate 2, UntilLogin 3, UntilLogout 4, UntilRestart 5) and
// `private research notes` (the menus the Agent and Settings show, and the option-to-stored-value mapping).
// Original code; no vendor code is used.
//
// Verdict on `.untilLogin` (27 October 2026): it is **not** the vendor's "Until Logout" and not a modelling mistake.
// The vendor has two separate stored values, UntilLogin = 3 and UntilLogout = 4. The menus only ever create 4: the
// alert and Settings option called "Until Logout" is stored as 4 and "Until Restart" as 5. Value 3 is never offered
// by any menu, but a data model (and so a `.lsbackup` file) can contain it, the daemon's start-up sweep removes it
// like the others, and the client-connection routine collects it. The clone keeps `.untilLogin` as that distinct,
// non-offered stored value. A user interface must not list it; use `LifetimeOption.alertOptions` / `settingsOptions`.

extension LifetimeKind {
    /// The vendor's stored `LSRuleLifetime` raw value, or nil for `once`, which the vendor never stores
    /// (its "Once" menu entry answers the connection without creating a rule).
    public var vendorStoredValue: Int? {
        switch self {
        case .forever: 0
        case .untilProcessExit: 1
        case .untilDate: 2
        case .untilLogin: 3
        case .untilLogout: 4
        case .untilRestart: 5
        case .once: nil
        }
    }

    /// The kind stored under a vendor raw value. nil for a value outside 0...5.
    public init?(vendorStoredValue value: Int) {
        switch value {
        case 0: self = .forever
        case 1: self = .untilProcessExit
        case 2: self = .untilDate
        case 3: self = .untilLogin
        case 4: self = .untilLogout
        case 5: self = .untilRestart
        default: return nil
        }
    }

    /// True if one of the vendor's alert or Settings menus can create this lifetime. False for `untilLogin` (stored
    /// value 3, never offered) and for `once` (offered by the alert, but it creates no stored rule).
    public var isOfferedByVendorMenus: Bool { self != .untilLogin && self != .once }

    /// The lifetimes a rule editor may offer for a new rule: every vendor menu lifetime plus an absolute date.
    /// `untilLogin` and `once` are left out (see the file comment).
    public static let selectableKinds: [LifetimeKind] = [.forever, .untilProcessExit, .untilLogout, .untilRestart, .untilDate]

    /// What a token-bound lifetime is tied to, or nil for a lifetime with no token. The one table of which lifetimes carry a token:
    /// the engine, the daemon sweep, the validator and the editors read it (OCP-CORE-03).
    public var tokenBinding: LifetimeTokenBinding? {
        switch self {
        case .untilProcessExit: .processInstance
        case .untilLogout, .untilLogin: .loginSession
        case .untilRestart: .boot
        case .forever, .once, .untilDate: nil
        }
    }

    /// True for lifetimes that tie a rule to a running process, login session or boot and therefore need a token
    /// (the engine rejects such a rule without one).
    public var requiresToken: Bool { tokenBinding != nil }
}

/// The running thing a token-bound lifetime names. A flow carries the matching fact, and the lifetime is live while the two are equal.
public enum LifetimeTokenBinding: Sendable { case processInstance, loginSession, boot }

extension Lifetime {
    /// Whether the deadline of a date lifetime has passed at `now`. A rule is live until its deadline is earlier than `now`, so it is
    /// still live when they are equal (High confidence, row 19). False for every other lifetime and for a date lifetime without a date.
    /// The engine, the daemon sweep and the app's expiry texts and removal all decide expiry here.
    public func hasExpired(at now: Date) -> Bool { kind == .untilDate && (deadline.map { $0 < now } ?? false) }

    /// Whether the rule ends by itself: any lifetime other than Forever.
    public var isTemporary: Bool { kind != .forever }
}

/// The vendor's six preset durations in seconds (Agent static dictionary at `n/a`, main `n/a`).
public enum LifetimeDuration {
    public static let oneMinute: TimeInterval = 60
    public static let tenMinutes: TimeInterval = 600
    public static let twoHours: TimeInterval = 7_200
    public static let oneDay: TimeInterval = 86_400
    public static let sevenDays: TimeInterval = 604_800
    public static let thirtyDays: TimeInterval = 2_592_000
    /// Ascending, as the vendor sorts them.
    public static let presets: [TimeInterval] = [oneMinute, tenMinutes, twoHours, oneDay, sevenDays, thirtyDays]
}

/// One entry of the vendor's lifetime menu (the alert pop-up and the Settings default pop-up).
public enum LifetimeOption: Hashable, Sendable {
    case forever, untilQuit, untilLogout, untilRestart
    /// One of `LifetimeDuration.presets`. Other values are not offered by the vendor.
    case duration(TimeInterval)
    /// Answers this one connection and creates no rule (clone: a `LifetimeKind.once` rule, consumed per flow).
    case once

    /// Alert pop-up, top to bottom: Forever | Until Quit, Until Logout, Until Restart | 1 min ... 30 days | Once.
    public static let alertOptions: [LifetimeOption] = settingsOptions + [.once]
    /// Settings "Rule Lifetime" pop-up: the alert list without Once.
    public static let settingsOptions: [LifetimeOption] = [.forever, .untilQuit, .untilLogout, .untilRestart] + LifetimeDuration.presets.map { .duration($0) }
    /// The alert list grouped as the pop-up draws it, with a separator between groups.
    public static let alertGroups: [[LifetimeOption]] = [
        [.forever], [.untilQuit, .untilLogout, .untilRestart], LifetimeDuration.presets.map { .duration($0) }, [.once]
    ]
    public static let settingsGroups: [[LifetimeOption]] = Array(alertGroups.dropLast())

    /// English menu title ("For 10 Minutes"). A localising UI should key its strings on the case instead.
    public var title: String {
        switch self {
        case .forever: "Forever"
        case .untilQuit: "Until Quit"
        case .untilLogout: "Until Logout"
        case .untilRestart: "Until Restart"
        case .once: "Once"
        case .duration(let seconds):
            switch seconds {
            case LifetimeDuration.oneMinute: "For 1 Minute"
            case LifetimeDuration.tenMinutes: "For 10 Minutes"
            case LifetimeDuration.twoHours: "For 2 Hours"
            case LifetimeDuration.oneDay: "For 1 Day"
            case LifetimeDuration.sevenDays: "For 7 Days"
            case LifetimeDuration.thirtyDays: "For 30 Days"
            default: "For \(Int(seconds)) Seconds"
            }
        }
    }

    /// The menu-item tag, which the vendor also stores in the user default `defaultRuleLifetimeForCreatingRulesInAlert`:
    /// Forever 0, Until Quit 1, Until Logout 2, Until Restart 3, Once 100, a duration -(seconds / 60).
    public var menuTag: Int {
        switch self {
        case .forever: 0
        case .untilQuit: 1
        case .untilLogout: 2
        case .untilRestart: 3
        case .once: 100
        case .duration(let seconds): -Int(seconds / 60)
        }
    }

    /// The option for a stored menu tag; nil for a tag the vendor does not decode (including a negative tag whose
    /// duration is not one of the six presets).
    public init?(menuTag tag: Int) {
        switch tag {
        case 0: self = .forever
        case 1: self = .untilQuit
        case 2: self = .untilLogout
        case 3: self = .untilRestart
        case 100: self = .once
        case ..<0:
            let (product, overflow) = tag.multipliedReportingOverflow(by: -60)
            let seconds = TimeInterval(product)
            guard !overflow, LifetimeDuration.presets.contains(seconds) else { return nil }
            self = .duration(seconds)
        default: return nil
        }
    }

    /// The stored lifetime kind: Until Logout is `untilLogout` (stored 4), Until Restart `untilRestart` (5), a
    /// duration `untilDate` (2). `once` maps to the clone-only kind (the vendor stores nothing).
    public var kind: LifetimeKind {
        switch self {
        case .forever: .forever
        case .untilQuit: .untilProcessExit
        case .untilLogout: .untilLogout
        case .untilRestart: .untilRestart
        case .duration: .untilDate
        case .once: .once
        }
    }

    /// The `LSRuleLifetime` raw value the vendor would store; nil for Once.
    public var vendorStoredValue: Int? { kind.vendorStoredValue }

    /// False for Once: the vendor answers the connection without creating a rule.
    public var createsStoredRule: Bool { self != .once }

    /// Builds the lifetime of a new rule. A duration becomes an absolute deadline `seconds` after `now`. Until Quit,
    /// Until Logout and Until Restart need the token the trusted service supplies for the process instance, login
    /// session or boot; pass nil to let the service fill it.
    public func lifetime(now: Date, token: String? = nil) -> Lifetime {
        switch self {
        case .duration(let seconds): Lifetime(.untilDate, deadline: now.addingTimeInterval(seconds))
        case .forever, .once: Lifetime(kind)
        case .untilQuit, .untilLogout, .untilRestart: Lifetime(kind, token: token)
        }
    }

    /// The menu option a stored lifetime corresponds to. nil for `untilLogin` (never offered) and for `untilDate`
    /// (an absolute date does not say which preset created it).
    public init?(_ lifetime: Lifetime) {
        switch lifetime.kind {
        case .forever: self = .forever
        case .untilProcessExit: self = .untilQuit
        case .untilLogout: self = .untilLogout
        case .untilRestart: self = .untilRestart
        case .once: self = .once
        case .untilDate, .untilLogin: return nil
        }
    }
}
