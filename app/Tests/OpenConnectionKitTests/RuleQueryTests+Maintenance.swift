import PolicyCore
import PortsTestSupport
import Testing
@testable import OpenConnectionKit

/// The maintenance lists of the Rules page: invalid, without an identity check, redundant and unused.
extension RuleQueryTests {
    @Test("a rule is invalid, without identity check, redundant or unused by its own measure")
    func ruleIsInvalidWithoutIdentityCheckRedundantOrUnusedByItsOwnMeasure() throws {
        let clock = ManualClock()
        let store = makeStore(clock)
        var gone = domainRule(.allow, "a.example.com", process: "/Applications/Gone.app/Contents/MacOS/Gone", id: "gone")
        gone.ports = nil
        try store.add(gone)
        var signed = domainRule(.allow, "b.example.com", id: "signed")
        signed.process = IdentityPattern(codeIdentifier: "com.example.b", teamIdentifier: "ABCDE12345", requireTrustedSignature: true)
        try store.add(signed)
        try store.add(domainRule(.allow, "dup.example.com", id: "dup1"))
        clock.advance(by: 10)
        try store.add(domainRule(.allow, "dup.example.com", id: "dup2"))
        func ids(_ k: MaintenanceKind, period: UnusedPeriod = .week) -> [String] {
            RuleQuery.rules(in: store.repository, item: .maintenance(k), unusedPeriod: period, fileExists: { $0.contains("Present") }).map(\.id).sorted()
        }
        #expect(ids(.invalid) == ["gone"])
        #expect(ids(.noIdentityCheck) == ["gone"], "path-only rules")
        #expect(ids(.redundant) == ["dup2"], "the newer of two identical rules")
        #expect(ids(.unused) == [], "all created just now")
        clock.advance(by: 40 * 86_400)
        store.recordUse(ruleID: "signed")
        #expect(Set(ids(.unused, period: .month)) == ["gone", "dup1", "dup2"], "a month without use; the signed rule was just used")
        #expect(ids(.unused, period: .threeMonths) == [])
        #expect(RuleQuery.count(in: store.repository, item: .maintenance(.redundant), fileExists: { _ in true }) == 1)
    }

    @Test("a rule whose helper is gone is invalid, although its app is there")
    func aRuleWhoseHelperIsGoneIsInvalid() throws {
        let store = makeStore(ManualClock())
        var rule = domainRule(.allow, "a.example.com", process: "/Applications/Present.app/Contents/MacOS/Present", id: "helper")
        rule.helper = IdentityPattern(path: "/usr/local/bin/gone")
        try store.add(rule)
        rule.id = "whole"
        rule.helper = IdentityPattern(path: "/usr/local/bin/Present")
        try store.add(rule)
        let found = RuleQuery.rules(in: store.repository, item: .maintenance(.invalid), fileExists: { $0.contains("Present") })
        #expect(found.map(\.id) == ["helper"])
    }
}
