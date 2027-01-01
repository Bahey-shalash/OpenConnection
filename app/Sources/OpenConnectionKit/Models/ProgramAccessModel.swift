import Clocks
import Foundation
import LocalAuthentication
import Observation
import PolicyCore
import PolicyWire

/// Asks for the fingerprint, and for an administrator's password where there is no sensor or the person chooses the password. Both sheets are
/// the system's.
public struct TouchIDOrAdminAuthorizer: AdminAuthorizing {
    private let password: any AdminAuthorizing
    public init(password: any AdminAuthorizing = SystemAdminAuthorizer()) { self.password = password }
    public func authorize(reason: String) async -> Bool {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return await withPassword(reason) }
        do { return try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) } catch let error as LAError {
            switch error.code {
            case .userFallback, .biometryLockout, .biometryNotAvailable, .biometryNotEnrolled: return await withPassword(reason)
            default: return false
            }
        } catch { return false }
    }
    /// The fingerprint sheet puts the reason into a sentence of its own, the password sheet shows the text as it is.
    private func withPassword(_ reason: String) async -> Bool { await password.authorize(reason: tr("OpenConnection is trying to %@.", reason)) }
}

/// What the person lets programs other than the app do (Settings > Security > Other Programs), and what those programs did. The service
/// enforces it; this only edits the settings it reads. More access needs the person's fingerprint or an administrator's password, and always
/// ends by itself. Less access needs nothing.
@MainActor @Observable public final class ProgramAccessModel {
    /// How long access lasts when it is switched on or extended.
    public enum Period: Int64, CaseIterable, Identifiable, Sendable {
        case hour = 3_600
        case day = 86_400
        case week = 604_800
        case month = 2_592_000
        public var id: Int64 { rawValue }
    }
    /// One confirmation is good for the changes made right after it.
    static let confirmationLasts: TimeInterval = 60

    public private(set) var entries: [ProgramAccessEntry] = []
    /// A confirmation sheet is open.
    public private(set) var confirming = false
    private let settings: SettingsStore
    private let mirror: ConfigurationMirror
    private let authorizer: any AdminAuthorizing
    private let clock: any WallClock
    private var confirmedUntil: TimeInterval?

    init(settings: SettingsStore, mirror: ConfigurationMirror, authorizer: any AdminAuthorizing, clock: any WallClock) {
        self.settings = settings
        self.mirror = mirror
        self.authorizer = authorizer
        self.clock = clock
    }

    private var security: AppSettings.Security { settings.settings.security }

    /// Without the service there is nobody to enforce this, so nothing can be switched on.
    public var isAvailable: Bool { mirror.isRemote }
    /// When the access ends; nil while no program has any.
    public var until: Date? {
        guard let end = security.programAccessUntil, security.allowTerminalAccess || security.allowGUIScripting else { return nil }
        let date = Date(timeIntervalSince1970: Double(end))
        return date > clock.now() ? date : nil
    }
    /// Whether the command line tool, or scripts, have access now. It is off again once the time is over.
    public var terminalIsOn: Bool { security.allowTerminalAccess && until != nil }
    public var scriptingIsOn: Bool { security.allowGUIScripting && until != nil }
    /// Whether other programs may press Allow in a question.
    public var answersAreOn: Bool { security.allowProgramAnswers }
    public func isPermitted(_ access: ProgramAccess) -> Bool { until != nil && security.programAccess.contains(access) }

    /// `reason` is the text of the system's sheet. Returns false when the person did not confirm, and nothing changed.
    @discardableResult public func setTerminal(_ on: Bool, for period: Period = .hour, reason: String) async -> Bool {
        await change(reason) { Self.switchAccess(on, \.allowTerminalAccess, for: period, in: &$0, at: $1) }
    }
    @discardableResult public func setScripting(_ on: Bool, for period: Period = .hour, reason: String) async -> Bool {
        await change(reason) { Self.switchAccess(on, \.allowGUIScripting, for: period, in: &$0, at: $1) }
    }
    /// On until it is switched off: remote control has no end of its own.
    @discardableResult public func setAnswers(_ on: Bool, reason: String) async -> Bool {
        await change(reason) { security, _ in security.allowProgramAnswers = on }
    }
    @discardableResult public func permit(_ access: ProgramAccess, _ on: Bool, reason: String) async -> Bool {
        guard until != nil else { return false }
        return await change(reason) { security, _ in
            security.programAccess = ProgramAccess.allCases.filter { $0 == access ? on : security.programAccess.contains($0) }
        }
    }
    /// Lets the access end this long from now, sooner or later than before.
    @discardableResult public func setPeriod(_ period: Period, reason: String) async -> Bool {
        guard until != nil else { return false }
        return await change(reason) { security, now in security.programAccessUntil = now + period.rawValue }
    }

    /// Reads the service's record, latest first. It stays as it is when the service does not answer.
    public func refreshEntries() async {
        guard let backend = mirror.backend, let read = try? await backend.programAccessLog() else { return }
        entries = read
    }

    /// Switched on after a pause, access begins with reading alone. The other switch keeps its state only while its time is running.
    private static func switchAccess(
        _ on: Bool, _ path: WritableKeyPath<AppSettings.Security, Bool>, for period: Period, in security: inout AppSettings.Security, at now: Int64
    ) {
        let running = (security.allowTerminalAccess || security.allowGUIScripting) && (security.programAccessUntil ?? 0) > now
        if !running { security.endProgramAccess() }
        security[keyPath: path] = on
        if on, !running {
            security.programAccess = [.readHistory]
            security.programAccessUntil = now + period.rawValue
        }
        if !security.allowTerminalAccess, !security.allowGUIScripting { security.endProgramAccess() }
    }

    private func change(_ reason: String, _ edit: (inout AppSettings.Security, Int64) -> Void) async -> Bool {
        guard isAvailable, !confirming else { return false }
        func edited() -> AppSettings.Security {
            var proposed = security
            edit(&proposed, Int64(clock.now().timeIntervalSince1970))
            return proposed
        }
        let proposed = edited()
        guard proposed != security else { return true }
        if proposed.opensProgramAccess(beyond: security) {
            guard await confirmed(reason), isAvailable else { return false }
        }
        // The settings can have changed while the sheet was open.
        settings.settings.security = edited()
        return true
    }
    private func confirmed(_ reason: String) async -> Bool {
        if let confirmedUntil, clock.elapsed() < confirmedUntil { return true }
        confirming = true
        defer { confirming = false }
        guard await authorizer.authorize(reason: reason) else { return false }
        confirmedUntil = clock.elapsed() + Self.confirmationLasts
        return true
    }
}

extension AppSettings.Security {
    mutating func endProgramAccess() {
        allowTerminalAccess = false
        allowGUIScripting = false
        programAccess = []
        programAccessUntil = nil
    }
    /// The question the service asks too (`ServiceSettings.opensProgramAccess`).
    func opensProgramAccess(beyond current: Self) -> Bool { enforced.opensProgramAccess(beyond: current.enforced) }
    private var enforced: ServiceSettings {
        var result = ServiceSettings()
        result.allowTerminalAccess = allowTerminalAccess
        result.allowGUIScripting = allowGUIScripting
        result.programAccess = Set(programAccess)
        result.programAccessUntil = programAccessUntil
        result.allowProgramAnswers = allowProgramAnswers
        return result
    }
}

extension AppSettings {
    /// These settings with what programs may do taken from `current`. No file brings that along: a backup, or the app's own file before the
    /// service holds settings, could have been written by the program that wants the access.
    func keepingProgramAccess(of current: AppSettings) -> AppSettings {
        var result = self
        result.security.allowTerminalAccess = current.security.allowTerminalAccess
        result.security.allowGUIScripting = current.security.allowGUIScripting
        result.security.programAccess = current.security.programAccess
        result.security.programAccessUntil = current.security.programAccessUntil
        result.security.allowProgramAnswers = current.security.allowProgramAnswers
        return result
    }
}
