import Clocks
import Foundation
import PolicyCore
import ProcessIdentityBoundary
import PolicyWire

/// Application change protection for admitted flows (spec row 21, Medium). For the connecting process and its
/// helper the guard looks up the requirement stored for the executable and checks the running code against it
/// with `CodeSignatureChecker`. The result becomes `ProcessIdentity.storedRequirement`, which PolicyCore turns into
/// an alert when `alertOnUnsatisfiedStoredRequirement` is on (the coordinator switches it on when it has a guard).
///
/// What the guard never does: take a requirement text from a caller, or treat a check it could not make as
/// satisfied. A process that cannot be inspected while a requirement is stored counts as unsatisfied; the worst
/// outcome is an extra prompt, never a silent allow.
public actor ApplicationIdentityGuard {
    public struct Assessment: Equatable, Sendable {
        public var process: CodeRequirementState?
        public var helper: CodeRequirementState?
        public var change: IdentityChange?
    }
    private struct Observed {
        var token: Data
        var path: String
        var report: CodeSignatureReport?
        var record: CodeRequirementRecord?
        var unsatisfied = false
    }
    /// What was true of a running process when its check passed: the kernel's code flags, the executable's path and the file there.
    private struct Standing: Equatable {
        let status: UInt32
        let path: String
        let file: [Int]
    }
    private struct PassedKey: Hashable {
        let token: Data
        let requirement: String
    }
    private struct Passed {
        let report: CodeSignatureReport
        let standing: Standing
        let checkedAt: Date
    }
    private struct FlowState {
        var process: Observed
        var helper: Observed?
        var assessment: Assessment
        var serial: UInt64
    }

    public let store: CodeRequirementStore
    private let codeSigning: any CodeSigningInspecting
    private let checker: CodeSignatureChecker
    private let clock: any WallClock
    private var flows: [String: FlowState] = [:]
    private var serial: UInt64 = 0
    private let maximumFlows: Int
    /// Checks that passed, so a program that opens many connections is checked once and not for every one (it was about 5 ms each, several
    /// times the rest of the verdict). One answers only for the same process instance (full audit token) and requirement text, for under
    /// `passedLifetime`, while its `Standing` is unchanged. A check that failed or could not be made is never remembered.
    private var passed: [PassedKey: Passed] = [:]
    private static let passedLifetime: TimeInterval = 60
    private static let passedCapacity = 512

    /// `codeSigning` is the Security boundary the running code is checked through (the daemon's live adapter, or `FakeCodeSigning` in a
    /// test); `clock` dates the stored records and the checker's cache.
    public init(store: CodeRequirementStore, codeSigning: any CodeSigningInspecting, clock: any WallClock, maximumFlows: Int = 10_000) {
        self.store = store
        self.codeSigning = codeSigning
        checker = CodeSignatureChecker(inspector: codeSigning, clock: clock)
        self.maximumFlows = maximumFlows
        self.clock = clock
    }

    // MARK: admission

    /// Checks the flow's processes against their stored requirements. A second call for the same flow returns the
    /// current state (including a later accept or disable), so a repeated admission never changes the flow's fingerprint.
    public func assess(flowID: String, processToken: Data, processPath: String, helperToken: Data? = nil, helperPath: String? = nil) async -> Assessment {
        if let existing = flows[flowID] { return existing.assessment }
        var process = Observed(token: processToken, path: processPath)
        var helper = helperToken.flatMap { token in helperPath.map { Observed(token: token, path: $0) } }
        let checker = self.checker
        let state1 = await check(&process, role: .process, checker: checker)
        var state2: CodeRequirementState?
        if helper != nil {
            var copy = helper!
            state2 = await check(&copy, role: .helper, checker: checker)
            helper = copy
        }
        var subjects: [IdentitySubject] = []
        if process.unsatisfied, let subject = subject(.process, process) { subjects.append(subject) }
        if let helper, helper.unsatisfied, let subject = subject(.helper, helper) { subjects.append(subject) }
        let change =
            subjects.isEmpty
            ? nil : IdentityChange(severity: subjects.contains { $0.issues.contains(where: Self.suspicious) } ? .suspicious : .modified, subjects: subjects)
        let assessment = Assessment(process: state1, helper: state2, change: change)
        serial += 1
        flows[flowID] = FlowState(process: process, helper: helper, assessment: assessment, serial: serial)
        evictIfNeeded()
        if change != nil { Log.notice(.prompts, "Stored code requirement not satisfied", detail: subjects.map(\.path).joined(separator: ", ")) }
        return assessment
    }

    public func assessment(forFlow id: String) -> Assessment? { flows[id]?.assessment }
    public func forget(flowID: String) { flows.removeValue(forKey: flowID) }

    /// Inspects the flow's processes now, while they are alive, so that a rule reply can store their requirements later
    /// even if they exit first. Done for flows that ask (the only ones a person answers).
    public func capture(flowID: String) async {
        guard let state = flows[flowID] else { return }
        let checker = self.checker
        let process = state.process.report == nil ? await inspect(state.process.token, checker) : nil
        let helper = (state.helper != nil && state.helper?.report == nil) ? await inspect(state.helper!.token, checker) : nil
        guard var current = flows[flowID] else { return }
        if current.process.report == nil { current.process.report = process }
        if current.helper != nil, current.helper?.report == nil { current.helper?.report = helper }
        flows[flowID] = current
    }

    // MARK: storing

    /// The designated requirement of each process of the flow, for `remember` once the rule that answers it is saved. Unsigned and invalid code
    /// has none.
    /// - Parameter allowed: the paths that allow rules name. An app that macOS runs from a new folder at every start shares its record with every
    ///   app of the same name, and an allow follows whoever meets it. So there is none for one that such a rule names in another folder: the rule
    ///   may be meant for another app. The person is then asked again at the next start.
    func requirements(flowID: String, allowed: Set<String> = []) async -> [CodeRequirementRecord] {
        guard let state = flows[flowID] else { return [] }
        var found: [CodeRequirementRecord] = []
        for observed in [state.process] + (state.helper.map { [$0] } ?? []) {
            if allowed.contains(where: { $0 != observed.path && StablePathKey.isSameProgram($0, observed.path) }) { continue }
            var report = observed.report
            if report == nil { report = await inspect(observed.token, checker) }
            if let report, let record = makeRecord(path: observed.path, report: report) { found.append(record) }
        }
        return found
    }
    /// Stores the requirements of programs that have none yet. Returns the records that were added.
    func remember(_ requirements: [CodeRequirementRecord]) async throws -> [CodeRequirementRecord] {
        var added: [CodeRequirementRecord] = []
        for record in requirements where try await store.insertIfAbsent(record) { added.append(record) }
        if !added.isEmpty { Log.info(.config, "Stored \(added.count) code requirement(s)", detail: added.map(\.path).joined(separator: ", ")) }
        return added
    }

    /// "Accept Modification": the current designated requirement of each changed process replaces the stored one. Only
    /// code that passes dynamic validation and has a designated requirement is accepted. Marks the flow satisfied.
    public func acceptModification(flowID: String) async throws -> [CodeRequirementRecord] {
        guard var state = flows[flowID], state.assessment.change != nil else { throw ServiceError.invalidConfiguration("The flow has no identity change") }
        var updated: [CodeRequirementRecord] = []
        var staged: [(role: IdentityRole, record: CodeRequirementRecord)] = []
        for (role, observed) in changed(state) {
            var found = observed.report
            if found == nil { found = await inspect(observed.token, checker) }
            guard let report = found, report.runningValidity == .valid, report.runningMetadataValidated,
                var record = makeRecord(path: observed.path, report: report), let old = observed.record
            else {
                throw ServiceError.invalidConfiguration("The program cannot be checked, so its modification cannot be accepted")
            }
            record.createdAt = old.createdAt
            record.acceptedModifications = old.acceptedModifications + 1
            staged.append((role, record))
        }
        for item in staged {
            try await store.replace(item.record)
            updated.append(item.record)
        }
        resolve(&state, roles: staged.map(\.role), disabled: false)
        flows[flowID] = state
        Log.notice(.config, "Accepted a modified application", detail: updated.map(\.path).joined(separator: ", "))
        return updated
    }

    /// "Disable Identity Check": the stored requirements of the changed processes are removed.
    public func disableCheck(flowID: String) async throws -> [String] {
        guard var state = flows[flowID], state.assessment.change != nil else { throw ServiceError.invalidConfiguration("The flow has no identity change") }
        var removed: [String] = []
        let items = changed(state)
        for (_, observed) in items {
            if try await store.remove(key: ExecutableKey.key(forPath: observed.path)) { removed.append(ExecutableKey.key(forPath: observed.path)) }
        }
        resolve(&state, roles: items.map(\.role), disabled: true)
        flows[flowID] = state
        Log.notice(.config, "Identity check disabled for \(removed.count) executable(s)", detail: removed.joined(separator: ", "))
        return removed
    }

    /// Checks the processes of a flow with a change once more, against the requirements on record now. The answer to another connection of the same
    /// program may have settled it. nil while something is still wrong with one of them.
    func recheck(flowID: String) async -> Assessment? {
        guard var state = flows[flowID], state.assessment.change != nil else { return nil }
        state.process.unsatisfied = false
        state.assessment.process = await check(&state.process, role: .process, checker: checker)
        if var helper = state.helper {
            helper.unsatisfied = false
            state.assessment.helper = await check(&helper, role: .helper, checker: checker)
            state.helper = helper
        }
        guard changed(state).isEmpty, flows[flowID] != nil else { return nil }
        state.assessment.change = nil
        flows[flowID] = state
        return state.assessment
    }

    // MARK: internals

    private func changed(_ state: FlowState) -> [(role: IdentityRole, observed: Observed)] {
        var result: [(IdentityRole, Observed)] = []
        if state.process.unsatisfied { result.append((.process, state.process)) }
        if let helper = state.helper, helper.unsatisfied { result.append((.helper, helper)) }
        return result
    }
    private func resolve(_ state: inout FlowState, roles: [IdentityRole], disabled: Bool) {
        let result: CodeRequirementState? = disabled ? nil : .satisfied
        if roles.contains(.process) {
            state.process.unsatisfied = false
            state.assessment.process = result
        }
        if roles.contains(.helper) {
            state.helper?.unsatisfied = false
            state.assessment.helper = result
        }
        // Both roles are in `roles` when both changed, so nothing unsatisfied is left behind.
        state.assessment.change = nil
    }

    private func check(_ observed: inout Observed, role: IdentityRole, checker: CodeSignatureChecker) async -> CodeRequirementState? {
        let key = ExecutableKey.key(forPath: observed.path)
        guard let record = await store.record(forKey: key) else { return nil }
        observed.record = record
        let token = observed.token
        let passedKey = PassedKey(token: token, requirement: record.requirement)
        // Read before the full check: a change during it makes the next reading differ, never this answer look current.
        let standing = standing(of: token)
        let checkedAt = clock.now()
        if let standing, let hit = passed[passedKey], hit.standing == standing, isRecent(hit, checkedAt) {
            observed.report = hit.report
            return .satisfied
        }
        let (report, outcome) = await Task.detached(priority: .userInitiated) { () -> (CodeSignatureReport?, RequirementOutcome) in
            guard let report = try? checker.inspect(auditToken: token) else { return (nil, .indeterminate(status: errSecCSNoSuchCode)) }
            let outcome = (try? checker.evaluate(requirement: record.requirement, auditToken: token)) ?? .indeterminate(status: errSecCSNoSuchCode)
            return (report, outcome)
        }.value
        observed.report = report
        if outcome == .satisfied {
            if let standing, let report, report.runningValidity == .valid, report.runningMetadataValidated {
                remember(Passed(report: report, standing: standing, checkedAt: checkedAt), for: passedKey)
            }
            return .satisfied
        }
        passed[passedKey] = nil
        observed.unsatisfied = true
        return .unsatisfied
    }
    /// Nil when the process is gone, its code is no longer valid (the kernel clears `CS_VALID`, 0x1, when a page was modified) or its file
    /// cannot be seen: then nothing is remembered or reused. The file's inode and change time also give away a replaced or rewritten file.
    private func standing(of token: Data) -> Standing? {
        guard let status = codeSigning.kernelCodeStatus(auditToken: token), status & 0x1 != 0,
            let path = codeSigning.kernelExecutablePath(auditToken: token)
        else { return nil }
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        let file = [
            Int(info.st_dev), Int(truncatingIfNeeded: info.st_ino), Int(info.st_size), info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec,
            info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec
        ]
        return Standing(status: status, path: path, file: file)
    }
    /// A clock that was set back makes an answer old, not eternal.
    private func isRecent(_ entry: Passed, _ now: Date) -> Bool { (0..<Self.passedLifetime).contains(now.timeIntervalSince(entry.checkedAt)) }
    private func remember(_ entry: Passed, for key: PassedKey) {
        if passed.count >= Self.passedCapacity, passed[key] == nil {
            passed = passed.filter { isRecent($0.value, entry.checkedAt) }
            if passed.count >= Self.passedCapacity { passed.removeAll() }
        }
        passed[key] = entry
    }
    private func inspect(_ token: Data, _ checker: CodeSignatureChecker) async -> CodeSignatureReport? {
        await Task.detached(priority: .userInitiated) { try? checker.inspect(auditToken: token) }.value
    }

    private func subject(_ role: IdentityRole, _ observed: Observed) -> IdentitySubject? {
        guard let record = observed.record else { return nil }
        let stored = StoredIdentity(
            identifier: record.identifier, teamIdentifier: record.teamIdentifier, cdHash: record.cdHash, signatureKind: record.signatureKind,
            requirement: record.requirement, storedAt: record.updatedAt)
        var issues: [IdentityIssue] = [.requirementNotSatisfied]
        var current: CurrentIdentity?
        var acceptable = false
        if let report = observed.report, Self.isCheckable(report.running.kind) {
            let now = report.running
            current = CurrentIdentity(
                identifier: now.identifier, teamIdentifier: now.teamIdentifier, cdHash: now.cdHash, signatureKind: now.kind,
                designatedRequirement: now.designatedRequirement, validity: report.runningValidity)
            if report.runningValidity == .invalid { issues.append(.signatureInvalid) }
            if now.kind == .unsigned { issues.append(.becameUnsigned) }
            if now.kind == .adHoc && record.signatureKind != .adHoc { issues.append(.becameAdHoc) }
            if record.signatureKind == .apple && now.kind != .apple { issues.append(.leftAppleSigning) }
            if record.teamIdentifier != now.teamIdentifier { issues.append(.teamChanged) }
            if record.identifier != now.identifier { issues.append(.identifierChanged) }
            if record.cdHash != now.cdHash { issues.append(.codeHashChanged) }
            if report.onDiskMatchesRunning == false { issues.append(.fileChangedSinceLaunch) }
            acceptable =
                report.runningValidity == .valid && report.runningMetadataValidated && now.designatedRequirement != nil && now.kind != .unsigned
                && now.kind != .invalid
        } else {
            // No report, or Security could not classify the signature (`SignatureKind.unknown`): nothing is known, so fail closed.
            issues.append(.couldNotBeChecked)
        }
        return IdentitySubject(role: role, path: observed.path, stored: stored, current: current, issues: issues, acceptable: acceptable)
    }
    /// Whether a signature of this kind can be compared with a stored identity. `unknown` means Security answered with a status
    /// nobody classified, so the code is treated as "could not be checked" (BUG-IDN-01).
    static func isCheckable(_ kind: SignatureKind) -> Bool { kind != .unknown }
    /// Whether a requirement may be taken from code of this kind: not from unsigned, invalid or unclassified code.
    static func mayStoreRequirement(for kind: SignatureKind) -> Bool { kind != .unsigned && kind != .invalid && kind != .unknown }
    private static func suspicious(_ issue: IdentityIssue) -> Bool {
        switch issue {
        case .becameUnsigned, .becameAdHoc, .signatureInvalid, .leftAppleSigning, .teamChanged, .identifierChanged, .couldNotBeChecked: true
        default: false
        }
    }

    private func makeRecord(path: String, report: CodeSignatureReport) -> CodeRequirementRecord? {
        guard report.runningValidity == .valid, report.runningMetadataValidated, let requirement = report.running.designatedRequirement,
            Self.mayStoreRequirement(for: report.running.kind), codeSigning.isWellFormedRequirement(requirement)
        else { return nil }
        let executable = report.executablePath ?? path
        let now = clock.now()
        return CodeRequirementRecord(
            key: ExecutableKey.key(forPath: path), path: executable, requirement: requirement, identifier: report.running.identifier,
            teamIdentifier: report.running.teamIdentifier, cdHash: report.running.cdHash, signatureKind: report.running.kind,
            createdAt: now, updatedAt: now, acceptedModifications: 0)
    }
    private func evictIfNeeded() {
        guard flows.count > maximumFlows else { return }
        for (id, _) in flows.sorted(by: { $0.value.serial < $1.value.serial }).prefix(flows.count - maximumFlows) { flows.removeValue(forKey: id) }
    }
}
