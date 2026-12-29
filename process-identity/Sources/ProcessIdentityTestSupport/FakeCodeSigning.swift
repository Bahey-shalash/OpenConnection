import Foundation
import ProcessIdentityBoundary
import Security

/// What a scripted process or file says about its signature. The statuses are the raw `OSStatus` values Security would return, so a
/// test can feed the resolvers any status, including the ones a real process cannot be made to produce (another anchor, an invalid
/// signature, a process that exits between two checks).
public struct FakeCode: Sendable {
    /// Where the signature is anchored. `none` is unsigned or ad hoc code.
    public enum Anchor: Sendable { case none, apple, appleGeneric, other }

    public var identifier: String?
    public var teamIdentifier: String?
    public var cdHash: Data?
    /// Code directory flags; `SigningInformation.adHocFlag` marks an ad hoc signature.
    public var flags: UInt32?
    public var anchor: Anchor
    public var isPlatformBinary = false
    /// The kernel's dynamic code status flags of a running process.
    public var dynamicStatus: UInt32?
    /// The path Security reports (`kSecCodeInfoMainExecutable`). Nil as for a root daemon that cannot read a privacy-protected folder.
    public var executablePath: String?
    /// The path the kernel reports for the process. Defaults to `executablePath`.
    public var kernelPath: String?
    /// The status of each successive dynamic validity check; the last one repeats. Empty means every check succeeds.
    public var validity: [Int32] = []
    /// The status of reading the signing metadata.
    public var metadataStatus: Int32 = 0
    /// The status of the static check of the code on disk.
    public var diskValidity: Int32 = 0
    /// When set, the code on disk cannot be reached: `staticCode()` throws `guestLookupFailed` with this status.
    public var staticLookupStatus: Int32?

    public init(identifier: String?, anchor: Anchor, teamIdentifier: String? = nil, cdHash: Data? = Data(repeating: 0xAB, count: 20), flags: UInt32? = 0) {
        self.identifier = identifier
        self.anchor = anchor
        self.teamIdentifier = teamIdentifier
        self.cdHash = cdHash
        self.flags = flags
        executablePath = identifier.map { "/fake/" + $0 }
    }

    /// Operating-system code: anchored in the Apple root, no team identifier, a platform binary.
    public static func apple(identifier: String) -> FakeCode {
        var code = FakeCode(identifier: identifier, anchor: .apple)
        code.isPlatformBinary = true
        return code
    }
    /// Valid code anchored in Apple's developer chain.
    public static func developer(identifier: String, team: String) -> FakeCode { FakeCode(identifier: identifier, anchor: .appleGeneric, teamIdentifier: team) }
    /// Valid code anchored in a custom or self-signed certificate.
    public static func otherAnchor(identifier: String) -> FakeCode { FakeCode(identifier: identifier, anchor: .other) }
    /// Code signed without an identity.
    public static func adHoc(identifier: String) -> FakeCode { FakeCode(identifier: identifier, anchor: .none, flags: SigningInformation.adHocFlag) }
    /// Code with no signature at all: every check answers `errSecCSUnsigned`.
    public static func unsigned(path: String) -> FakeCode {
        var code = FakeCode(identifier: nil, anchor: .none, cdHash: nil, flags: nil)
        code.executablePath = path
        code.validity = [errSecCSUnsigned]
        code.diskValidity = errSecCSUnsigned
        return code
    }

    /// The same code, failing every check with `status`.
    public func failing(with status: Int32) -> FakeCode {
        var code = self
        code.validity = [status]
        code.diskValidity = status
        return code
    }
    /// The same code, valid for the first `checks` dynamic checks and then answering `status`, as when the process exits mid-check.
    public func failing(afterChecks checks: Int, with status: Int32) -> FakeCode {
        var code = self
        code.validity = Array(repeating: 0, count: checks) + [status]
        return code
    }

    var isAdHoc: Bool { (flags ?? 0) & SigningInformation.adHocFlag != 0 }

    func information(dynamic: Bool) -> SigningInformation {
        SigningInformation(
            mainExecutable: executablePath, identifier: identifier, teamIdentifier: teamIdentifier, uniqueHash: cdHash,
            cdHashes: dynamic ? [] : cdHash.map { [$0] } ?? [], dynamicStatus: dynamic ? dynamicStatus : nil, flags: flags, isPlatformBinary: isPlatformBinary)
    }

    /// The designated requirement text, as Security derives it: an ad hoc build designates its exact CDHash.
    var designatedRequirement: String? {
        guard let cdHash, let identifier else { return nil }
        if isAdHoc { return "cdhash H\"" + FakeRequirement.hex(cdHash) + "\"" }
        switch anchor {
        case .apple: return "identifier \"\(identifier)\" and anchor apple"
        case .appleGeneric:
            return "identifier \"\(identifier)\" and anchor apple generic" + (teamIdentifier.map { " and certificate leaf[subject.OU] = \"\($0)\"" } ?? "")
        case .none, .other: return "identifier \"\(identifier)\""
        }
    }

    /// `errSecSuccess` when the code satisfies `text`, else `errSecCSReqFailed`.
    func requirementStatus(_ text: String) -> Int32 {
        FakeRequirement.clauses(text)?.allSatisfy { holds($0) } == true ? errSecSuccess : errSecCSReqFailed
    }

    private func holds(_ clause: FakeRequirement.Clause) -> Bool {
        switch clause {
        case .anchorApple: anchor == .apple
        case .anchorAppleGeneric: anchor == .apple || anchor == .appleGeneric
        case .identifier(let value): identifier == value
        case .teamIdentifier(let value): teamIdentifier == value
        case .cdHash(let value): cdHash.map(FakeRequirement.hex) == value
        }
    }
}

/// The small requirement grammar the fake understands: clauses joined by ` and `. The live adapter accepts far more, so the contract suite
/// uses only these forms.
enum FakeRequirement {
    enum Clause: Equatable {
        case anchorApple, anchorAppleGeneric
        case identifier(String), teamIdentifier(String), cdHash(String)
    }

    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    /// The clauses of `text`, or nil when it is not well formed (empty, over 16 KiB, or a clause outside the grammar).
    static func clauses(_ text: String) -> [Clause]? {
        guard !text.isEmpty, text.utf8.count <= 16 * 1024 else { return nil }
        let parsed = text.components(separatedBy: " and ").map { clause($0) }
        return parsed.contains { $0 == nil } ? nil : parsed.compactMap { $0 }
    }

    private static func clause(_ text: String) -> Clause? {
        if text == "anchor apple" { return .anchorApple }
        if text == "anchor apple generic" { return .anchorAppleGeneric }
        if let value = quoted(text, prefix: "identifier \"", suffix: "\"") { return .identifier(value) }
        if let value = quoted(text, prefix: "certificate leaf[subject.OU] = \"", suffix: "\"") { return .teamIdentifier(value) }
        if let value = quoted(text, prefix: "cdhash H\"", suffix: "\"") { return .cdHash(value) }
        return nil
    }

    private static func quoted(_ text: String, prefix: String, suffix: String) -> String? {
        guard text.hasPrefix(prefix), text.hasSuffix(suffix), text.count >= prefix.count + suffix.count else { return nil }
        let value = String(text.dropFirst(prefix.count).dropLast(suffix.count))
        return value.isEmpty || value.contains("\"") ? nil : value
    }
}

/// A scripted `CodeSigningInspecting`: processes by audit token and files by path, each answering what its `FakeCode` says. A token or
/// path nobody registered fails the lookup as Security does for a process that is gone. It also counts what it was asked.
public final class FakeCodeSigning: CodeSigningInspecting, @unchecked Sendable {
    private let lock = NSLock()
    private var processes: [Data: FakeCode] = [:]
    private var lookupFailures: [Data: Int32] = [:]
    private var disks: [String: FakeCode] = [:]
    private var lookups: [Data] = []
    private var own: UInt32? = 0
    private var ownReads = 0

    /// `OSStatus` of a lookup for a process that is gone (`errSecCSNoSuchCode`).
    public static let noSuchCode = errSecCSNoSuchCode

    public init() {}

    /// Registers a running process. Its executable path also names the file on disk, unless the file was registered separately.
    public func register(_ code: FakeCode, auditToken: Data) {
        lock.withLock {
            processes[auditToken] = code
            if let path = code.executablePath, disks[path] == nil { disks[path] = code }
        }
    }
    /// The process ended: every question about it fails from now on.
    public func end(auditToken: Data) { lock.withLock { _ = processes.removeValue(forKey: auditToken) } }
    /// Registers code on disk by path.
    public func register(disk code: FakeCode, atPath path: String) { lock.withLock { disks[path] = code } }
    /// Makes the lookup of `auditToken` fail with `status`, as when Security cannot name the process.
    public func failLookup(auditToken: Data, with status: Int32) { lock.withLock { lookupFailures[auditToken] = status } }
    /// What the kernel says about the asking process: 0 as on a normal Mac, nil when it cannot be read.
    public func setOwnDynamicStatus(_ status: UInt32?) { lock.withLock { own = status } }
    /// How often the asking process's own status was read.
    public var ownStatusReads: Int { lock.withLock { ownReads } }
    public func ownDynamicStatus() -> UInt32? {
        lock.withLock {
            ownReads += 1
            return own
        }
    }
    /// Every token looked up so far, in order.
    public var lookedUpTokens: [Data] { lock.withLock { lookups } }

    public func runningCode(auditToken: Data) throws(IdentityResolutionError) -> any RunningCode {
        let found: (FakeCode?, Int32?) = lock.withLock {
            lookups.append(auditToken)
            return (processes[auditToken], lookupFailures[auditToken])
        }
        if let status = found.1 { throw IdentityResolutionError.guestLookupFailed(status) }
        guard let code = found.0 else { throw IdentityResolutionError.guestLookupFailed(Self.noSuchCode) }
        return FakeRunningCode(code: code)
    }

    public func staticCode(atPath path: String) throws(IdentityResolutionError) -> any StaticCode {
        guard let code = lock.withLock({ disks[path] }) else { throw IdentityResolutionError.guestLookupFailed(errSecCSNoSuchCode) }
        return FakeStaticCode(code: code, location: path)
    }

    public func isWellFormedRequirement(_ text: String) -> Bool { FakeRequirement.clauses(text) != nil }

    /// The scripted flags, with `CS_VALID` (0x1) while the first validity check succeeds.
    public func kernelCodeStatus(auditToken: Data) -> UInt32? {
        lock.withLock { processes[auditToken].map { ($0.dynamicStatus ?? 0) | (($0.validity.first ?? errSecSuccess) == errSecSuccess ? 1 : 0) } }
    }

    public func kernelExecutablePath(auditToken: Data) -> String? { lock.withLock { processes[auditToken].flatMap { $0.kernelPath ?? $0.executablePath } } }
}

private final class FakeRunningCode: RunningCode, @unchecked Sendable {
    private let lock = NSLock()
    private let code: FakeCode
    private var checks = 0

    init(code: FakeCode) { self.code = code }

    func validityStatus(requirement: String?) -> Int32 {
        let step: Int32 = lock.withLock {
            defer { checks += 1 }
            return code.validity.isEmpty ? errSecSuccess : code.validity[min(checks, code.validity.count - 1)]
        }
        guard step == errSecSuccess, let requirement else { return step }
        return code.requirementStatus(requirement)
    }

    func signingInformation() -> (information: SigningInformation, status: Int32) { (code.information(dynamic: true), code.metadataStatus) }

    func staticCode() throws(IdentityResolutionError) -> any StaticCode {
        if let status = code.staticLookupStatus { throw IdentityResolutionError.guestLookupFailed(status) }
        return FakeStaticCode(code: code, location: code.executablePath)
    }
}

private struct FakeStaticCode: StaticCode {
    let code: FakeCode
    let location: String?

    func path() -> String? { location }

    func validityStatus(depth: StaticCheckDepth, requirement: String?) -> Int32 {
        guard code.diskValidity == errSecSuccess, let requirement else { return code.diskValidity }
        return code.requirementStatus(requirement)
    }

    func signingInformation() -> SigningInformation { code.information(dynamic: false) }
    func designatedRequirement() -> String? { code.designatedRequirement }
}
