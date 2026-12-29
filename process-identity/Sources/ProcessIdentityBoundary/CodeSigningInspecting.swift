import Foundation

// The code-signing port (DIP-IDN-01). The resolvers decide from these plain values; `SecurityCodeSigning` is the one place
// that calls Security.framework, and `FakeCodeSigning` (ProcessIdentityTestSupport) answers from a script. Statuses are the raw
// `OSStatus` Security returned, so the decision tables stay in the callers and can be fed every status, including the ones a
// real process cannot be made to produce.

/// Signing facts Security reports about one code object, running or on disk. A field is empty when Security supplied none.
public struct SigningInformation: Equatable, Sendable {
    /// `kSecCodeInfoMainExecutable`.
    public var mainExecutable: String?
    /// `kSecCodeInfoIdentifier`.
    public var identifier: String?
    /// `kSecCodeInfoTeamIdentifier`.
    public var teamIdentifier: String?
    /// `kSecCodeInfoUnique`, the CDHash.
    public var uniqueHash: Data?
    /// `kSecCodeInfoCdHashes`: every code directory hash on disk (static code only).
    public var cdHashes: [Data]
    /// `kSecCodeInfoStatus`: the kernel's dynamic code status flags (running code only).
    public var dynamicStatus: UInt32?
    /// `kSecCodeInfoFlags`: code directory flags, such as ad hoc 0x2.
    public var flags: UInt32?
    /// Whether `kSecCodeInfoPlatformIdentifier` is non-zero.
    public var isPlatformBinary: Bool

    public init(
        mainExecutable: String? = nil, identifier: String? = nil, teamIdentifier: String? = nil, uniqueHash: Data? = nil, cdHashes: [Data] = [],
        dynamicStatus: UInt32? = nil, flags: UInt32? = nil, isPlatformBinary: Bool = false
    ) {
        self.mainExecutable = mainExecutable
        self.identifier = identifier
        self.teamIdentifier = teamIdentifier
        self.uniqueHash = uniqueHash
        self.cdHashes = cdHashes
        self.dynamicStatus = dynamicStatus
        self.flags = flags
        self.isPlatformBinary = isPlatformBinary
    }

    /// The code directory flag of an ad hoc signature (`kSecCodeSignatureAdhoc`).
    public static let adHocFlag: UInt32 = 0x2
    public var isAdHoc: Bool { (flags ?? 0) & Self.adHocFlag != 0 }
}

/// The requirement texts the resolvers ask the inspector about themselves.
public enum CodeRequirementText {
    public static let anchorApple = "anchor apple"
    public static let anchorAppleGeneric = "anchor apple generic"
}

/// How much validation to run on code on disk. Resource validation hashes every file listed in the bundle's seal, which takes
/// seconds for a large application; the result is cached, but a flow should not wait for the first run.
public enum StaticCheckDepth: Sendable {
    /// Code directory, special slots (Info.plist, requirements, resource seal) and executable pages. Individual
    /// resource files are not hashed. Default.
    case executableOnly
    /// Also hashes the resource files (`SecStaticCodeCheckValidity` default).
    case full
}

/// The Security view of running code: the process the kernel selected with a full audit token. Every call reads the same code
/// object, never a new reference obtained from a path or a PID. Methods return statuses and never throw: a process that exits
/// between two calls shows up as a different status from the second call, not as an error.
public protocol RunningCode: Sendable {
    /// Dynamic validity of the code (`SecCodeCheckValidity`), against `requirement` when given. `errSecSuccess` means valid and, with a
    /// requirement, that the requirement holds.
    func validityStatus(requirement: String?) -> Int32
    /// Signing and dynamic information of the code, and the status of reading it. The information may be partial when the status is not zero.
    func signingInformation() -> (information: SigningInformation, status: Int32)
    /// The code on disk behind the running code (`SecCodeCopyStaticCode`). Throws `guestLookupFailed` with Security's status.
    func staticCode() throws(IdentityResolutionError) -> any StaticCode
}

/// The Security view of code on disk: an application bundle, or the executable of a bare tool.
public protocol StaticCode: Sendable {
    /// Bundle or executable path as Security reports it (`SecCodeCopyPath`).
    func path() -> String?
    /// Static validity (`SecStaticCodeCheckValidity`), against `requirement` when given.
    func validityStatus(depth: StaticCheckDepth, requirement: String?) -> Int32
    func signingInformation() -> SigningInformation
    /// Text of the designated requirement. Nil when Security could not produce one.
    func designatedRequirement() -> String?
}

/// The Security.framework boundary of the identity package. It owns every call into Security; the resolvers and the checker call
/// only this port, so a test can script any process and any status.
public protocol CodeSigningInspecting: Sendable {
    /// Looks the code up by the full audit token (pid and pid version, no pid fallback). Throws `guestLookupFailed` with Security's status.
    /// Provenance of the token is the caller's duty.
    func runningCode(auditToken: Data) throws(IdentityResolutionError) -> any RunningCode
    /// Creates the static code object for `path`. Throws `guestLookupFailed` with Security's status.
    func staticCode(atPath path: String) throws(IdentityResolutionError) -> any StaticCode
    /// Whether `text` is a well-formed code requirement. Empty text and text over 16 KiB are not.
    func isWellFormedRequirement(_ text: String) -> Bool
    /// The kernel's executable path for the process the full audit token names (not from Security, so it exists when Security cannot read
    /// the file). Nil when no such process exists. Bound to pid and pid version, so a reused PID cannot substitute another program.
    func kernelExecutablePath(auditToken: Data) -> String?
    /// The kernel's dynamic code status flags of the process the full audit token names. One system call, no file is read. Nil when no such
    /// process exists.
    func kernelCodeStatus(auditToken: Data) -> UInt32?
    /// The kernel's dynamic code status flags of the process asking, ourselves. Nil when they cannot be read.
    func ownDynamicStatus() -> UInt32?
}
