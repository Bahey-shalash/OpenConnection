import Foundation
import Observation

/// The "Run Test" button of the DNS settings: which name it asks for, and the last result.
@MainActor @Observable public final class DNSTestRunner {
    public private(set) var result: DNSTestResult?
    private let store: RuleStore
    private let tester: any DNSLookupTesting

    public init(store: RuleStore, tester: any DNSLookupTesting) {
        self.store = store
        self.tester = tester
    }
    /// False while the DNS test is the placeholder that only says no resolver is connected: Settings should not offer "Run Test".
    public var canRun: Bool { !(tester is UnavailableDNSLookupTester) }
    public func run() async {
        let dns = store.settings.dns
        let domain = dns.testDomainIsCustom ? dns.testDomain : "random-\(Int.random(in: 100_000...999_999)).example.com"
        result = await tester.test(domain: domain, settings: dns)
    }
}
