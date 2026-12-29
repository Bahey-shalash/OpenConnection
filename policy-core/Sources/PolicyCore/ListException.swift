import Foundation

/// A name one blocklist does not block, although an entry of it names the name or a parent of it. It only takes that list's match away: it
/// allows nothing, so another list, a deny rule or the mode still decides the connection. Address entries of the list keep blocking.
public struct ListException: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    /// Whether names below `name` are excepted too. Nil and false except that one name.
    public var includesSubdomains: Bool?
    /// The profiles the exception holds in; nil holds in every profile and in none. `Configuration.policy(forProfile:)` resolves it.
    public var profiles: [String]?
    /// The moment the exception ends: at that time it no longer holds. Nil never ends.
    public var expiresAt: Date?
    public init(id: String, name: String, includesSubdomains: Bool? = nil, profiles: [String]? = nil, expiresAt: Date? = nil) {
        self.id = id
        self.name = name
        self.includesSubdomains = includesSubdomains
        self.profiles = profiles
        self.expiresAt = expiresAt
    }

    /// Whether the exception holds while `profileID` is in force, whatever the time.
    public func holds(inProfile profileID: String?) -> Bool { profiles.map { list in profileID.map(list.contains) ?? false } ?? true }
    public func hasExpired(at now: Date) -> Bool { expiresAt.map { $0 <= now } ?? false }

    /// An ID for an exception of `name`: the name itself, or the name with the first free number behind it.
    public static func freeID(for name: String, in exceptions: [ListException]) -> String {
        let taken = Set(exceptions.map(\.id))
        guard taken.contains(name) else { return name }
        return (2...).lazy.map { "\(name)-\($0)" }.first { !taken.contains($0) } ?? name
    }
}

/// The exceptions of every blocklist by name, so a lookup costs one probe per label and nothing when there are none.
struct ListExceptionIndex: Sendable {
    /// An exception and the blocklist group it belongs to.
    struct Entry: Equatable, Sendable {
        let groupID: String
        let exception: ListException
    }
    private var byName: [String: [Entry]] = [:]

    /// Exceptions still bound to a profile are left out: a policy is evaluated for one profile, which resolves them first.
    init(_ groups: [RuleGroup], options: PolicyEngine.Options) throws {
        for group in groups {
            guard let exceptions = group.exceptions, !exceptions.isEmpty else { continue }
            guard group.isBlocklist else { throw PolicyError.invalid("List exceptions on non-blocklist group \(group.id)") }
            guard Set(exceptions.map(\.id)).count == exceptions.count else { throw PolicyError.invalid("Duplicate list exception ID in \(group.id)") }
            for exception in exceptions {
                guard !exception.id.isEmpty, let name = HostnameNormalizer.aceName(exception.name, trailingDot: options.trailingDot),
                    exception.profiles?.isEmpty != true
                else { throw PolicyError.invalid("Invalid list exception \(exception.id) in \(group.id)") }
                if exception.profiles == nil { byName[name, default: []].append(Entry(groupID: group.id, exception: exception)) }
            }
        }
    }

    /// The exceptions that hold for `name` (normalized) at `now`.
    func entries(for name: String, at now: Date) -> [Entry] {
        guard !byName.isEmpty else { return [] }
        return DNSBlockMatcher.suffixes(of: name).flatMap { suffix in
            (byName[suffix] ?? []).filter { (suffix == name || $0.exception.includesSubdomains == true) && !$0.exception.hasExpired(at: now) }
        }
    }
    /// The blocklist groups whose name entries do not count for `name` at `now`.
    func groups(excepting name: String?, at now: Date) -> Set<String> { name.map { Set(entries(for: $0, at: now).map(\.groupID)) } ?? [] }
}
