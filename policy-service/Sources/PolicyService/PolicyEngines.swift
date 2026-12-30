import Foundation
import PolicyCore
import PolicyWire

/// How the policy of each profile is worked out, for the people who have another one than the Mac.
struct PersonalPolicies: Sendable {
    let assignment: ProfileAssignment
    let compile: @Sendable (String?) throws -> CompiledPolicy
}

/// The policy in force, ready to be asked: one for the Mac, and one more for each other profile while a person's Focus asks for it. Those are
/// built with the first connection that needs one, so a Mac with one person never builds any.
struct PolicyEngines {
    struct Compiled {
        var engine: PolicyEngine
        let dnsBlocker: DNSBlockMatcher
        init(_ engine: PolicyEngine) {
            self.engine = engine
            dnsBlocker = DNSBlockMatcher(engine: engine)
        }
    }
    private var mac: Compiled
    private let personal: PersonalPolicies?
    private var others: [String?: Compiled] = [:]

    init(_ mac: PolicyEngine, personal: PersonalPolicies? = nil) {
        self.mac = Compiled(mac)
        self.personal = personal
    }

    mutating func evaluate(_ flow: Flow) -> Decision { with(userID: flow.userID) { $0.engine.evaluate(flow) } }
    /// What decides for the programs of `userID`; the Mac's when it is not known.
    mutating func compiled(for userID: UInt32?) -> Compiled { with(userID: userID) { $0 } }

    private mutating func with<Result>(userID: UInt32?, _ body: (inout Compiled) -> Result) -> Result {
        guard let personal, case let profile = personal.assignment.profile(for: userID), profile != personal.assignment.mac else { return body(&mac) }
        if others[profile] == nil {
            do { others[profile] = Compiled(PolicyEngine(compiled: try personal.compile(profile))) } catch {
                // Every profile was checked when it was saved, so this is not expected. The Mac's rules still decide.
                Log.error(.policy, "The policy of another person's profile could not be built", detail: "\(error)")
                others[profile] = mac
            }
        }
        let fallback = mac
        return body(&others[profile, default: fallback])
    }
}
