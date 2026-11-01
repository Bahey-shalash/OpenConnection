import Security
import Testing

@testable import ProcessIdentityBoundary

/// The table that turns a Security status into the outcome of a requirement check.
struct RequirementOutcomeTests {
    @Test("success satisfies the requirement")
    func successSatisfies() { #expect(RequirementOutcome(securityStatus: errSecSuccess) == .satisfied) }

    @Test(
        "a status that says the code does not meet it is unsatisfied",
        arguments: [errSecCSReqFailed, errSecCSUnsigned, errSecCSSignatureFailed, errSecCSBadResource, errSecCSBadObjectFormat])
    func unsatisfiedStatuses(status: OSStatus) {
        #expect(RequirementOutcome(securityStatus: status) == .unsatisfied(status: status))
    }

    @Test("a status that says nothing about the code is indeterminate", arguments: [errSecCSNoSuchCode, errSecCSInfoPlistFailed, 123_456])
    func indeterminateStatuses(status: OSStatus) {
        #expect(RequirementOutcome(securityStatus: status) == .indeterminate(status: status))
    }
}
