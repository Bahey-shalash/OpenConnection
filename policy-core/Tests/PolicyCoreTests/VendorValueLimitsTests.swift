import Foundation
import Testing
@testable import PolicyCore

/// Spec rows 5, 16 and 17: the limits on values imported from the vendor formats.
struct VendorValueLimitsTests {
    @Test("imported values are held to the vendor limits")
    func importedValuesAreHeldToTheVendorLimits() throws {
        #expect(VendorValueLimits.priorityRange == 0...4)
        #expect(!VendorValueLimits.isVendorInternalPriority(1))
        #expect(VendorValueLimits.isVendorInternalPriority(2))
        #expect(VendorValueLimits.isVendorInternalPriority(4))
        var rule = Rule(id: "r", action: .allow, priority: 4)
        #expect(throws: Never.self) { try VendorValueLimits.validateImported(rule) }
        for priority in [-1, 5, 100] {
            rule.priority = priority
            #expect(throws: (any Error).self, "\(priority)") { try VendorValueLimits.validateImported(rule) }
        }
        #expect(try VendorValueLimits.direction(vendorValue: 0) == .incoming)
        #expect(try VendorValueLimits.direction(vendorValue: 1) == .outgoing)
        #expect(try VendorValueLimits.direction(vendorValue: 2) == nil, "Both maps to nil")
        #expect(throws: (any Error).self) { try VendorValueLimits.direction(vendorValue: 3) }
        #expect(VendorValueLimits.protocolNumber(vendorValue: 0) == nil)
        #expect(VendorValueLimits.protocolNumber(vendorValue: 256) == nil)
        #expect(VendorValueLimits.protocolNumber(vendorValue: 255) == 255)
        rule.priority = 0
        rule.protocolNumber = 300
        #expect(throws: (any Error).self) { try VendorValueLimits.validateImported(rule) }
        // Merging through the shared importer enforces the same limits.
        var imported = Rule(id: "p", action: .deny, priority: 7, destination: Destination(.domain, "example.com"))
        let base = Policy(rules: [], groups: [RuleGroup(id: "g")])
        #expect(throws: (any Error).self) { try RuleImporter.merge([imported], into: base, groupID: "g", strategy: .retainExisting) }
        imported.priority = 3
        #expect(try RuleImporter.merge([imported], into: base, groupID: "g", strategy: .retainExisting).rules.count == 1)
        #expect(throws: (any Error).self) { try LSRulesFixture.importText(LSRulesFixture.file(rule: #""process": "any", "remote": "any", "protocol": "256""#)) }
    }

    // MARK: Resolver endpoints (hostname-configured resolvers)
}
