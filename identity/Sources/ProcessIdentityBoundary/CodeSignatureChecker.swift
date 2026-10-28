import Foundation
import Security
import AuditTokenSupport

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

/// How much SecStaticCode validation to run on the bundle. Resource validation hashes every file listed in the bundle's
/// seal, which takes seconds for a large application; the result is cached, but a flow should not wait for the first run.
public enum StaticCheckDepth: Sendable {
    /// Code directory, special slots (Info.plist, requirements, resource seal) and executable pages. Individual
    /// resource files are not hashed. Default.
    case executableOnly
    /// Also hashes the resource files (`SecStaticCodeCheckValidity` default).
    case full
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

    private let depth: StaticCheckDepth
    private let capacity: Int
    private let timeToLive: TimeInterval
    private let clock: @Sendable () -> Date
    private let lock = NSLock()
    private var staticEntries: [String: StaticEntry] = [:]
    private var outcomes: [String: OutcomeEntry] = [:]
    private var order: [String] = []
    private var outcomeOrder: [String] = []
    private var counters = CacheStatistics()
    private let anchorApple: SecRequirement?
    private let anchorAppleGeneric: SecRequirement?

    /// - Parameters:
    ///   - timeToLive: an entry older than this is recomputed even when the file looks unchanged (certificate expiry,
    ///     revocation and so on can change an outcome without touching the file).
    public init(
        depth: StaticCheckDepth = .executableOnly, cacheCapacity: Int = 1024, timeToLive: TimeInterval = 300,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.depth = depth
        capacity = max(1, cacheCapacity)
        self.timeToLive = timeToLive
        self.clock = clock
        anchorApple = Self.requirement("anchor apple")
        anchorAppleGeneric = Self.requirement("anchor apple generic")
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
    public static func isWellFormedRequirement(_ text: String) -> Bool { requirement(text) != nil }
    private static func requirement(_ text: String) -> SecRequirement? {
        var parsed: SecRequirement?
        guard !text.isEmpty, text.utf8.count <= 16 * 1024, SecRequirementCreateWithString(text as CFString, SecCSFlags(), &parsed) == errSecSuccess else {
            return nil
        }
        return parsed
    }

    // MARK: running process

    /// Looks the process up with the full audit token (pid and pid version, no pid fallback), validates it dynamically,
    /// reads its signing metadata and checks its bundle on disk. Provenance of the token is the caller's duty, as for
    /// `AuditProcessIdentity.resolveTrustedAuditToken`.
    public func inspect(auditToken: Data) throws -> CodeSignatureReport {
        _ = try AuditProcessIdentity.inspectToken(auditToken)
        let code = try Self.guest(auditToken)
        let initial = SecCodeCheckValidity(code, SecCSFlags(), nil)
        let (info, metadataStatus) = Self.dynamicInformation(code)
        let final = SecCodeCheckValidity(code, SecCSFlags(), nil)
        let status = initial == errSecSuccess ? final : initial
        let validated = initial == errSecSuccess && final == errSecSuccess && metadataStatus == errSecSuccess
        let path = (info[kSecCodeInfoMainExecutable as String] as? URL)?.path
        var staticCode: SecStaticCode?
        let staticStatus = SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode)
        var limitations = [
            "A snapshot: the process or its file can change after this check.",
            "Signature validity is not developer trust; policy decides trust."
        ]
        var requirementText: String?
        var disk: StaticCodeFacts?
        var matches: Bool?
        let cdHash = info[kSecCodeInfoUnique as String] as? Data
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
        let facts = Self.identityFacts(info, requirement: requirementText, kind: kind(info: info, status: status) { Self.satisfies(code, $0) })
        return CodeSignatureReport(
            executablePath: path, running: facts, runningValidity: DynamicSignatureValidity(securityStatus: status), runningValidationStatus: status,
            runningMetadataValidated: validated, onDisk: disk, onDiskMatchesRunning: matches, limitations: limitations)
    }

    /// Evaluates `requirement` against the running process behind `auditToken`.
    /// The process must first pass dynamic validation; a modified process satisfies nothing.
    public func evaluate(requirement text: String, auditToken: Data) throws -> RequirementOutcome {
        guard let parsed = Self.requirement(text) else { return .malformedRequirement(status: errSecCSReqInvalid) }
        _ = try AuditProcessIdentity.inspectToken(auditToken)
        let code = try Self.guest(auditToken)
        let validity = SecCodeCheckValidity(code, SecCSFlags(), nil)
        guard validity == errSecSuccess else { return Self.outcome(validity) }
        let (info, _) = Self.dynamicInformation(code)
        let path = (info[kSecCodeInfoMainExecutable as String] as? URL)?.path
        guard let cdHash = info[kSecCodeInfoUnique as String] as? Data, let path else { return .indeterminate(status: errSecCSInfoPlistFailed) }
        let key = Self.key(path: path, cdHash: cdHash) + "\u{0}" + text
        let stamp = Self.stamp(path)
        if let cached = cachedOutcome(key, stamp: stamp) { return cached }
        let result = Self.outcome(SecCodeCheckValidity(code, SecCSFlags(), parsed))
        store(outcome: result, key: key, stamp: stamp)
        return result
    }

    /// Whether the running code behind `auditToken` is Apple's: it passes dynamic validation, and either satisfies `anchor apple` or the
    /// kernel marks it a platform binary (`CS_PLATFORM_BINARY` in the dynamic code status, set by the kernel, not by the file). Any failure
    /// to look the code up, validate it or read its status answers false, so an unknown program is never taken for Apple's. A modified
    /// process fails validation and answers false. The path is never consulted. Provenance of the token is the caller's duty.
    public func isAppleProgram(auditToken: Data) -> Bool {
        guard (try? AuditProcessIdentity.inspectToken(auditToken)) != nil, let code = try? Self.guest(auditToken),
            SecCodeCheckValidity(code, SecCSFlags(), nil) == errSecSuccess
        else { return false }
        if Self.satisfies(code, anchorApple) { return SecCodeCheckValidity(code, SecCSFlags(), nil) == errSecSuccess }
        let (info, status) = Self.dynamicInformation(code)
        let flags = (info[kSecCodeInfoStatus as String] as? NSNumber)?.uint32Value ?? 0
        return status == errSecSuccess && flags & Self.platformBinaryFlag != 0 && SecCodeCheckValidity(code, SecCSFlags(), nil) == errSecSuccess
    }
    /// `CS_PLATFORM_BINARY` (kern/cs_blobs.h).
    private static let platformBinaryFlag: UInt32 = 0x0400_0000

    // MARK: files

    /// Static check of a bundle or tool on disk, without a process.
    public func inspect(path: String) throws -> StaticCodeFacts {
        var staticCode: SecStaticCode?
        let status = SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, SecCSFlags(), &staticCode)
        guard status == errSecSuccess, let staticCode else { throw IdentityResolutionError.guestLookupFailed(status) }
        let info = Self.staticInformation(staticCode)
        let cdHash = info[kSecCodeInfoUnique as String] as? Data
        let executable = (info[kSecCodeInfoMainExecutable as String] as? URL)?.path ?? path
        return staticEntry(path: executable, cdHash: cdHash, staticCode: staticCode).onDisk ?? disk(staticCode, path: path, depth: depth)
    }

    /// Evaluates `requirement` against the code at `path` on disk.
    public func evaluate(requirement text: String, path: String) -> RequirementOutcome {
        guard let parsed = Self.requirement(text) else { return .malformedRequirement(status: errSecCSReqInvalid) }
        var staticCode: SecStaticCode?
        let created = SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, SecCSFlags(), &staticCode)
        guard created == errSecSuccess, let staticCode else { return .indeterminate(status: created) }
        let info = Self.staticInformation(staticCode)
        let executable = (info[kSecCodeInfoMainExecutable as String] as? URL)?.path ?? path
        guard let cdHash = info[kSecCodeInfoUnique as String] as? Data else { return Self.outcome(SecStaticCodeCheckValidity(staticCode, depth.flags, parsed)) }
        let key = Self.key(path: executable, cdHash: cdHash) + "\u{0}static\u{0}" + text
        let stamp = Self.stamp(executable)
        if let cached = cachedOutcome(key, stamp: stamp) { return cached }
        let result = Self.outcome(SecStaticCodeCheckValidity(staticCode, depth.flags, parsed))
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
    private func fresh(_ computedAt: Date) -> Bool { clock().timeIntervalSince(computedAt) < timeToLive }

    private func staticEntry(path: String?, cdHash: Data?, staticCode: SecStaticCode) -> StaticEntry {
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
    private func computeStatic(_ staticCode: SecStaticCode, path: String?, stamp: FileStamp?) -> StaticEntry {
        var requirement: SecRequirement?
        var text: CFString?
        var designated: String?
        if SecCodeCopyDesignatedRequirement(staticCode, SecCSFlags(), &requirement) == errSecSuccess, let requirement,
            SecRequirementCopyString(requirement, SecCSFlags(), &text) == errSecSuccess
        {
            designated = text as String?
        }
        var bundle = SecCodeCopyPathString(staticCode) ?? path ?? ""
        if bundle.isEmpty { bundle = path ?? "" }
        var onDisk = disk(staticCode, path: bundle, depth: depth)
        if onDisk.facts.designatedRequirement == nil { onDisk.facts.designatedRequirement = designated }
        return StaticEntry(designatedRequirement: designated, onDisk: onDisk, stamp: stamp, computedAt: clock())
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
        outcomes[key] = OutcomeEntry(outcome: outcome, stamp: stamp, computedAt: clock())
        outcomeOrder.removeAll { $0 == key }
        outcomeOrder.append(key)
        while outcomeOrder.count > capacity { outcomes.removeValue(forKey: outcomeOrder.removeFirst()) }
    }

    // MARK: Security plumbing

    private static func guest(_ token: Data) throws -> SecCode {
        var code: SecCode?
        let status = SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit as String: token] as CFDictionary, SecCSFlags(), &code)
        guard status == errSecSuccess, let code else { throw IdentityResolutionError.guestLookupFailed(status) }
        return code
    }
    private static func dynamicInformation(_ code: SecCode) -> ([String: Any], OSStatus) {
        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSDynamicInformation)
        let status = oc_copy_dynamic_signing_information(code, flags, &information)
        return (information as? [String: Any] ?? [:], status)
    }
    private static func staticInformation(_ code: SecStaticCode) -> [String: Any] {
        var information: CFDictionary?
        _ = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
        return information as? [String: Any] ?? [:]
    }
    private static func satisfies(_ code: SecCode, _ requirement: SecRequirement?) -> Bool {
        guard let requirement else { return false }
        return SecCodeCheckValidity(code, SecCSFlags(), requirement) == errSecSuccess
    }
    private static func staticSatisfies(_ code: SecStaticCode, _ requirement: SecRequirement?, _ flags: SecCSFlags) -> Bool {
        guard let requirement else { return false }
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
    private static func outcome(_ status: OSStatus) -> RequirementOutcome {
        switch status {
        case errSecSuccess: return .satisfied
        case errSecCSReqFailed, errSecCSUnsigned, errSecCSSignatureFailed, errSecCSBadResource, errSecCSResourcesInvalid,
            errSecCSStaticCodeChanged, errSecCSSignatureInvalid, errSecCSResourceRulesInvalid, errSecCSBadObjectFormat:
            return .unsatisfied(status: status)
        default: return .indeterminate(status: status)
        }
    }
    func kind(info: [String: Any], status: OSStatus, anchored: (SecRequirement?) -> Bool) -> SignatureKind {
        if status == errSecCSUnsigned { return .unsigned }
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        if SecCodeSignatureFlags(rawValue: flags).contains(.adhoc) { return status == errSecSuccess ? .adHoc : .invalid }
        guard status == errSecSuccess else {
            // A status the table does not name says nothing about the signature: never report it as unsigned.
            return DynamicSignatureValidity(securityStatus: status) == .invalid ? .invalid : .unknown
        }
        if anchored(anchorApple) { return .apple }
        if anchored(anchorAppleGeneric) { return .developer }
        return .otherAnchor
    }
    private static func identityFacts(_ info: [String: Any], requirement: String?, kind: SignatureKind) -> CodeIdentityFacts {
        CodeIdentityFacts(
            identifier: info[kSecCodeInfoIdentifier as String] as? String, teamIdentifier: info[kSecCodeInfoTeamIdentifier as String] as? String,
            cdHash: info[kSecCodeInfoUnique as String] as? Data, designatedRequirement: requirement, kind: kind,
            isPlatformBinary: ((info[kSecCodeInfoPlatformIdentifier as String] as? NSNumber)?.intValue ?? 0) != 0,
            signingFlags: (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value)
    }
    private func disk(_ staticCode: SecStaticCode, path: String, depth: StaticCheckDepth) -> StaticCodeFacts {
        let status = SecStaticCodeCheckValidity(staticCode, depth.flags, nil)
        let info = Self.staticInformation(staticCode)
        var requirement: SecRequirement?
        var text: CFString?
        var designated: String?
        if SecCodeCopyDesignatedRequirement(staticCode, SecCSFlags(), &requirement) == errSecSuccess, let requirement,
            SecRequirementCopyString(requirement, SecCSFlags(), &text) == errSecSuccess
        {
            designated = text as String?
        }
        let kind = kind(info: info, status: status) { Self.staticSatisfies(staticCode, $0, depth.flags) }
        var hashes = (info[kSecCodeInfoCdHashes as String] as? [Data]) ?? []
        if let unique = info[kSecCodeInfoUnique as String] as? Data, !hashes.contains(unique) { hashes.append(unique) }
        return StaticCodeFacts(
            path: path, facts: Self.identityFacts(info, requirement: designated, kind: kind), cdHashes: hashes,
            validity: DynamicSignatureValidity(securityStatus: status), validationStatus: status, resourcesValidated: depth == .full)
    }
}

extension StaticCheckDepth {
    fileprivate var flags: SecCSFlags {
        switch self {
        case .executableOnly: SecCSFlags(rawValue: kSecCSDoNotValidateResources | kSecCSCheckAllArchitectures)
        case .full: SecCSFlags(rawValue: kSecCSCheckAllArchitectures)
        }
    }
}

private func SecCodeCopyPathString(_ code: SecStaticCode) -> String? {
    var url: CFURL?
    guard SecCodeCopyPath(code, SecCSFlags(), &url) == errSecSuccess else { return nil }
    return (url as URL?)?.path
}
