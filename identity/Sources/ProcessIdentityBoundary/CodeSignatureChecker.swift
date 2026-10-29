import Clocks
import Foundation
import Security

// Code-signature checker (27 October 2026). Original design on public Security.framework API.
//
// The vendor ships this as a separate executable (private research notes, `ODCodeSignatureChecker`). This library is the
// in-process equivalent: it takes an audit token (or a path), looks the code up with SecCode / SecStaticCode, and
// reports the facts the service needs for application change protection (private research notes,
// rows 6 and 21): signing identifier, team identifier, CDHash, designated requirement, and whether a stored
// requirement is satisfied. It never decides trust. A result describes one moment in time.

/// How the signature presents itself, for the alert text ("Signed by", "Untrusted signature by", "Invalid signature",
/// "Not signed", "Ad-hoc" in private research notes section 4.1).
public enum SignatureKind: String, Codable, Sendable {
    /// No code signature at all.
    case unsigned
    /// Signed without an identity (the linker's signature on a locally built binary). Anyone can produce one.
    case adHoc
    /// Valid and anchored in the Apple root (`anchor apple`): operating-system and Apple-shipped code.
    case apple
    /// Valid and anchored in Apple's developer chain (`anchor apple generic`) with a team identifier.
    case developer
    /// Valid, but anchored somewhere else (custom or self-signed certificate).
    case otherAnchor
    /// A signature is present but the code fails validation (modified, resources changed, ...).
    case invalid
    /// Security answered with a status this module does not classify (for example the process exited between the lookup and the check).
    /// Nothing is known about the signature: not "unsigned", not valid. Callers treat it as "could not be checked".
    case unknown
}

/// Identity facts of one code object, dynamic (a running process) or static (on disk).
public struct CodeIdentityFacts: Codable, Equatable, Sendable {
    public var identifier: String?
    public var teamIdentifier: String?
    /// `kSecCodeInfoUnique`. 20 bytes for the usual SHA-1 / truncated SHA-256 code directory.
    public var cdHash: Data?
    /// Text of the designated requirement. Present only when Security could produce one.
    public var designatedRequirement: String?
    public var kind: SignatureKind
    public var isPlatformBinary: Bool
    /// `kSecCodeInfoFlags` (code directory flags such as ad hoc 0x2).
    public var signingFlags: UInt32?
}

/// What SecStaticCode says about the code on disk (the application bundle, or the executable of a bare tool).
public struct StaticCodeFacts: Codable, Equatable, Sendable {
    /// Bundle or executable path as Security reports it (`SecCodeCopyPath`).
    public var path: String
    public var facts: CodeIdentityFacts
    /// Every code directory hash on disk (`kSecCodeInfoCdHashes`), for universal binaries and several digest algorithms.
    public var cdHashes: [Data]
    public var validity: DynamicSignatureValidity
    public var validationStatus: Int32
    /// False when resource files were deliberately not hashed (`StaticCheckDepth.executableOnly`).
    public var resourcesValidated: Bool
}

public struct CodeSignatureReport: Sendable {
    /// The process's main executable path from Security (never from a pid lookup).
    public var executablePath: String?
    /// Facts of the running code. Signing metadata of code that failed validation is partial, see `runningMetadataValidated`.
    public var running: CodeIdentityFacts
    public var runningValidity: DynamicSignatureValidity
    public var runningValidationStatus: Int32
    /// True only when dynamic validity held before and after the metadata was read.
    public var runningMetadataValidated: Bool
    /// The bundle (or tool) on disk, checked with SecStaticCode. nil when Security produced no static code.
    public var onDisk: StaticCodeFacts?
    /// Whether the running CDHash is one of the CDHashes on disk. A false value means the file was replaced after
    /// the process started (or this is another architecture slice). nil when either side is unknown.
    public var onDiskMatchesRunning: Bool?
    public var limitations: [String]
}

/// Outcome of evaluating a stored `SecRequirement` text against code.
public enum RequirementOutcome: Equatable, Sendable {
    case satisfied
    /// The code is unsigned, invalid, or valid but does not match. `status` is the Security error.
    case unsatisfied(status: Int32)
    /// The check could not be made (the process is gone, Security failed). Never reported as satisfied.
    case indeterminate(status: Int32)
    /// The requirement text does not parse.
    case malformedRequirement(status: Int32)

    public var isSatisfied: Bool { self == .satisfied }
}

extension DynamicSignatureValidity {
    /// Classification used for dynamic and static validity alike.
    init(securityStatus status: OSStatus) {
        switch status {
        case errSecSuccess: self = .valid
        case errSecCSUnsigned: self = .unsigned
        case errSecCSSignatureFailed, errSecCSBadResource, errSecCSResourcesInvalid, errSecCSReqFailed,
            errSecCSStaticCodeChanged, errSecCSSignatureInvalid, errSecCSResourceRulesInvalid, errSecCSBadObjectFormat:
            self = .invalid
        default: self = .unknown
        }
    }
}

/// Reads and checks code signatures. Thread safe. Static facts (designated requirement, on-disk validity) and
/// requirement outcomes are cached by (executable path, CDHash); dynamic validity of a process is never cached,
/// because two processes started from the same file can differ (one may have been modified in memory).
public final class CodeSignatureChecker: @unchecked Sendable {
    public struct CacheStatistics: Equatable, Sendable {
        public var hits = 0, misses = 0, entries = 0, requirementEntries = 0
    }

    private struct FileStamp: Equatable {
        var size: UInt64, modified: Date?, inode: UInt64
    }
    private struct StaticEntry {
        var designatedRequirement: String?
        var onDisk: StaticCodeFacts?
        var stamp: FileStamp?
        var computedAt: Date
    }
    private struct OutcomeEntry {
        var outcome: RequirementOutcome
        var stamp: FileStamp?
        var computedAt: Date
    }

    private let inspector: any CodeSigningInspecting
    private let depth: StaticCheckDepth
    private let capacity: Int
    private let timeToLive: TimeInterval
    private let clock: any WallClock
    private let lock = NSLock()
    private var staticEntries: [String: StaticEntry] = [:]
    private var outcomes: [String: OutcomeEntry] = [:]
    private var order: [String] = []
    private var outcomeOrder: [String] = []
    private var counters = CacheStatistics()

    /// - Parameters:
    ///   - inspector: the Security boundary. The default is the live adapter; a test passes `FakeCodeSigning`.
    ///   - timeToLive: an entry older than this is recomputed even when the file looks unchanged (certificate expiry,
    ///     revocation and so on can change an outcome without touching the file).
    ///   - clock: the cache's time. The default system clock is for the service's `CodeSignatureChecker()`; tests pass a `ManualClock`.
    public init(
        inspector: any CodeSigningInspecting = SecurityCodeSigning.shared, depth: StaticCheckDepth = .executableOnly, cacheCapacity: Int = 1024,
        timeToLive: TimeInterval = 300, clock: any WallClock = SystemClock()
    ) {
        self.inspector = inspector
        self.depth = depth
        capacity = max(1, cacheCapacity)
        self.timeToLive = timeToLive
        self.clock = clock
    }

    public var cacheStatistics: CacheStatistics {
        lock.lock()
        defer { lock.unlock() }
        var copy = counters
        copy.entries = staticEntries.count
        copy.requirementEntries = outcomes.count
        return copy
    }
    public func clearCache() {
        lock.lock()
        staticEntries.removeAll()
        outcomes.removeAll()
        order.removeAll()
        outcomeOrder.removeAll()
        lock.unlock()
    }

    // MARK: parsing

    /// Whether `text` is a well-formed code requirement. Stored text is checked with this before it is used or saved.
    public static func isWellFormedRequirement(_ text: String) -> Bool { SecurityCodeSigning.shared.isWellFormedRequirement(text) }

    // MARK: running process

    /// Looks the process up with the full audit token (pid and pid version, no pid fallback), validates it dynamically,
    /// reads its signing metadata and checks its bundle on disk. Provenance of the token is the caller's duty, as for
    /// `AuditProcessIdentity.resolveTrustedAuditToken`.
    public func inspect(auditToken: Data) throws -> CodeSignatureReport {
        _ = try AuditProcessIdentity.inspectToken(auditToken)
        let code = try inspector.runningCode(auditToken: auditToken)
        let initial = code.validityStatus(requirement: nil)
        let (info, metadataStatus) = code.signingInformation()
        let final = code.validityStatus(requirement: nil)
        let status = initial == errSecSuccess ? final : initial
        let validated = initial == errSecSuccess && final == errSecSuccess && metadataStatus == errSecSuccess
        let path = info.mainExecutable
        var staticCode: (any StaticCode)?
        var staticStatus = errSecSuccess
        do { staticCode = try code.staticCode() } catch { if case .guestLookupFailed(let failed) = error { staticStatus = failed } }
        var limitations = [
            "A snapshot: the process or its file can change after this check.",
            "Signature validity is not developer trust; policy decides trust."
        ]
        var requirementText: String?
        var disk: StaticCodeFacts?
        var matches: Bool?
        let cdHash = info.uniqueHash
        if let staticCode, staticStatus == errSecSuccess {
            let entry = staticEntry(path: path, cdHash: cdHash, staticCode: staticCode)
            requirementText = entry.designatedRequirement
            disk = entry.onDisk
            if let cdHash, let hashes = disk?.cdHashes, !hashes.isEmpty { matches = hashes.contains(cdHash) }
        } else {
            limitations.append("No static code object was available for the running code (OSStatus \(staticStatus)).")
        }
        if !validated { limitations.append("Dynamic validation failed or metadata was partial; the metadata must not satisfy a signature-based allow rule.") }
        if path == nil { limitations.append("Security did not supply the executable path; no pid-based path lookup was substituted.") }
        let kind = SignatureKind.classify(info: info, status: status) { code.validityStatus(requirement: $0) == errSecSuccess }
        let facts = Self.identityFacts(info, requirement: requirementText, kind: kind)
        return CodeSignatureReport(
            executablePath: path, running: facts, runningValidity: DynamicSignatureValidity(securityStatus: status), runningValidationStatus: status,
            runningMetadataValidated: validated, onDisk: disk, onDiskMatchesRunning: matches, limitations: limitations)
    }

    /// Evaluates `requirement` against the running process behind `auditToken`.
    /// The process must first pass dynamic validation; a modified process satisfies nothing.
    public func evaluate(requirement text: String, auditToken: Data) throws -> RequirementOutcome {
        guard inspector.isWellFormedRequirement(text) else { return .malformedRequirement(status: errSecCSReqInvalid) }
        _ = try AuditProcessIdentity.inspectToken(auditToken)
        let code = try inspector.runningCode(auditToken: auditToken)
        let validity = code.validityStatus(requirement: nil)
        guard validity == errSecSuccess else { return Self.outcome(validity) }
        let (info, _) = code.signingInformation()
        guard let cdHash = info.uniqueHash, let path = info.mainExecutable else { return .indeterminate(status: errSecCSInfoPlistFailed) }
        let key = Self.key(path: path, cdHash: cdHash) + "\u{0}" + text
        let stamp = Self.stamp(path)
        if let cached = cachedOutcome(key, stamp: stamp) { return cached }
        let result = Self.outcome(code.validityStatus(requirement: text))
        store(outcome: result, key: key, stamp: stamp)
        return result
    }

    /// Whether the running code behind `auditToken` is Apple's: it passes dynamic validation, and either satisfies `anchor apple` or the
    /// kernel marks it a platform binary (`CS_PLATFORM_BINARY` in the dynamic code status, set by the kernel, not by the file). Any failure
    /// to look the code up, validate it or read its status answers false, so an unknown program is never taken for Apple's. A modified
    /// process fails validation and answers false. The path is never consulted. Provenance of the token is the caller's duty.
    public func isAppleProgram(auditToken: Data) -> Bool {
        guard (try? AuditProcessIdentity.inspectToken(auditToken)) != nil, let code = try? inspector.runningCode(auditToken: auditToken),
            code.validityStatus(requirement: nil) == errSecSuccess
        else { return false }
        if code.validityStatus(requirement: CodeRequirementText.anchorApple) == errSecSuccess {
            return code.validityStatus(requirement: nil) == errSecSuccess
        }
        let (info, status) = code.signingInformation()
        let flags = info.dynamicStatus ?? 0
        return status == errSecSuccess && flags & Self.platformBinaryFlag != 0 && code.validityStatus(requirement: nil) == errSecSuccess
    }
    /// `CS_PLATFORM_BINARY` (kern/cs_blobs.h).
    private static let platformBinaryFlag: UInt32 = 0x0400_0000

    // MARK: files

    /// Static check of a bundle or tool on disk, without a process.
    public func inspect(path: String) throws -> StaticCodeFacts {
        let staticCode = try inspector.staticCode(atPath: path)
        let info = staticCode.signingInformation()
        let cdHash = info.uniqueHash
        let executable = info.mainExecutable ?? path
        return staticEntry(path: executable, cdHash: cdHash, staticCode: staticCode).onDisk ?? disk(staticCode, path: path, depth: depth)
    }

    /// Evaluates `requirement` against the code at `path` on disk.
    public func evaluate(requirement text: String, path: String) -> RequirementOutcome {
        guard inspector.isWellFormedRequirement(text) else { return .malformedRequirement(status: errSecCSReqInvalid) }
        let staticCode: any StaticCode
        do { staticCode = try inspector.staticCode(atPath: path) } catch {
            if case .guestLookupFailed(let created) = error { return .indeterminate(status: created) }
            return .indeterminate(status: errSecCSNoSuchCode)
        }
        let info = staticCode.signingInformation()
        let executable = info.mainExecutable ?? path
        guard let cdHash = info.uniqueHash else { return Self.outcome(staticCode.validityStatus(depth: depth, requirement: text)) }
        let key = Self.key(path: executable, cdHash: cdHash) + "\u{0}static\u{0}" + text
        let stamp = Self.stamp(executable)
        if let cached = cachedOutcome(key, stamp: stamp) { return cached }
        let result = Self.outcome(staticCode.validityStatus(depth: depth, requirement: text))
        store(outcome: result, key: key, stamp: stamp)
        return result
    }

    // MARK: cache

    private static func key(path: String, cdHash: Data) -> String { path + "\u{0}" + cdHash.map { String(format: "%02x", $0) }.joined() }
    private static func stamp(_ path: String?) -> FileStamp? {
        guard let path, let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        return FileStamp(
            size: (attributes[.size] as? NSNumber)?.uint64Value ?? 0, modified: attributes[.modificationDate] as? Date,
            inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0)
    }
    private func fresh(_ computedAt: Date) -> Bool { clock.now().timeIntervalSince(computedAt) < timeToLive }

    private func staticEntry(path: String?, cdHash: Data?, staticCode: any StaticCode) -> StaticEntry {
        guard let path, let cdHash else { return computeStatic(staticCode, path: path, stamp: nil) }
        let key = Self.key(path: path, cdHash: cdHash)
        let stamp = Self.stamp(path)
        lock.lock()
        if let hit = staticEntries[key], hit.stamp == stamp, fresh(hit.computedAt) {
            counters.hits += 1
            touch(key)
            lock.unlock()
            return hit
        }
        counters.misses += 1
        lock.unlock()
        let entry = computeStatic(staticCode, path: path, stamp: stamp)
        lock.lock()
        staticEntries[key] = entry
        touch(key)
        while order.count > capacity { staticEntries.removeValue(forKey: order.removeFirst()) }
        lock.unlock()
        return entry
    }
    private func computeStatic(_ staticCode: any StaticCode, path: String?, stamp: FileStamp?) -> StaticEntry {
        let designated = staticCode.designatedRequirement()
        var bundle = staticCode.path() ?? path ?? ""
        if bundle.isEmpty { bundle = path ?? "" }
        var onDisk = disk(staticCode, path: bundle, depth: depth)
        if onDisk.facts.designatedRequirement == nil { onDisk.facts.designatedRequirement = designated }
        return StaticEntry(designatedRequirement: designated, onDisk: onDisk, stamp: stamp, computedAt: clock.now())
    }
    private func touch(_ key: String) {
        order.removeAll { $0 == key }
        order.append(key)
    }

    private func cachedOutcome(_ key: String, stamp: FileStamp?) -> RequirementOutcome? {
        lock.lock()
        defer { lock.unlock() }
        guard let hit = outcomes[key], hit.stamp == stamp, fresh(hit.computedAt) else {
            counters.misses += 1
            return nil
        }
        counters.hits += 1
        outcomeOrder.removeAll { $0 == key }
        outcomeOrder.append(key)
        return hit.outcome
    }
    private func store(outcome: RequirementOutcome, key: String, stamp: FileStamp?) {
        // An indeterminate answer says nothing durable about the code, so it is not remembered.
        if case .indeterminate = outcome { return }
        lock.lock()
        defer { lock.unlock() }
        outcomes[key] = OutcomeEntry(outcome: outcome, stamp: stamp, computedAt: clock.now())
        outcomeOrder.removeAll { $0 == key }
        outcomeOrder.append(key)
        while outcomeOrder.count > capacity { outcomes.removeValue(forKey: outcomeOrder.removeFirst()) }
    }

    // MARK: status tables

    private static func outcome(_ status: OSStatus) -> RequirementOutcome {
        switch status {
        case errSecSuccess: return .satisfied
        case errSecCSReqFailed, errSecCSUnsigned, errSecCSSignatureFailed, errSecCSBadResource, errSecCSResourcesInvalid,
            errSecCSStaticCodeChanged, errSecCSSignatureInvalid, errSecCSResourceRulesInvalid, errSecCSBadObjectFormat:
            return .unsatisfied(status: status)
        default: return .indeterminate(status: status)
        }
    }
    private static func identityFacts(_ info: SigningInformation, requirement: String?, kind: SignatureKind) -> CodeIdentityFacts {
        CodeIdentityFacts(
            identifier: info.identifier, teamIdentifier: info.teamIdentifier, cdHash: info.uniqueHash, designatedRequirement: requirement, kind: kind,
            isPlatformBinary: info.isPlatformBinary, signingFlags: info.flags)
    }
    private func disk(_ staticCode: any StaticCode, path: String, depth: StaticCheckDepth) -> StaticCodeFacts {
        let status = staticCode.validityStatus(depth: depth, requirement: nil)
        let info = staticCode.signingInformation()
        let designated = staticCode.designatedRequirement()
        let kind = SignatureKind.classify(info: info, status: status) { staticCode.validityStatus(depth: depth, requirement: $0) == errSecSuccess }
        var hashes = info.cdHashes
        if let unique = info.uniqueHash, !hashes.contains(unique) { hashes.append(unique) }
        return StaticCodeFacts(
            path: path, facts: Self.identityFacts(info, requirement: designated, kind: kind), cdHashes: hashes,
            validity: DynamicSignatureValidity(securityStatus: status), validationStatus: status, resourcesValidated: depth == .full)
    }
}

extension SignatureKind {
    /// The kind from signing information and a validity status. `anchored` answers whether the code satisfies a requirement text.
    static func classify(info: SigningInformation, status: OSStatus, anchored: (String) -> Bool) -> SignatureKind {
        if status == errSecCSUnsigned { return .unsigned }
        if info.isAdHoc { return status == errSecSuccess ? .adHoc : .invalid }
        guard status == errSecSuccess else {
            // A status the table does not name says nothing about the signature: never report it as unsigned.
            return DynamicSignatureValidity(securityStatus: status) == .invalid ? .invalid : .unknown
        }
        if anchored(CodeRequirementText.anchorApple) { return .apple }
        if anchored(CodeRequirementText.anchorAppleGeneric) { return .developer }
        return .otherAnchor
    }
}
