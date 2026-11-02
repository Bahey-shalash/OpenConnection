import Clocks
import CryptoKit
import Foundation
import PolicyCore
import PolicyWire
import ProcessIdentityBoundary
import ProcessIdentityTestSupport
import Security
import Testing

@testable import PolicyService

/// What the guard may check and store for each kind of signature.
struct ApplicationIdentityGuardTests {
    /// BUG-IDN-01 in the service: an unclassified signature (`SignatureKind.unknown`) is "could not be checked", never a basis for a
    /// stored requirement, and stored records keep decoding, old ones and ones that carry the new value.
    @Test("an unclassified signature could not be checked")
    func anUnclassifiedSignatureCouldNotBeChecked() throws {
        #expect(!(ApplicationIdentityGuard.isCheckable(.unknown)))
        for kind in [SignatureKind.unsigned, .adHoc, .apple, .developer, .otherAnchor, .invalid] {
            #expect(ApplicationIdentityGuard.isCheckable(kind), "\(kind.rawValue)")
        }
        #expect(!(ApplicationIdentityGuard.mayStoreRequirement(for: .unknown)))
        #expect(!(ApplicationIdentityGuard.mayStoreRequirement(for: .unsigned)))
        #expect(!(ApplicationIdentityGuard.mayStoreRequirement(for: .invalid)))
        for kind in [SignatureKind.adHoc, .apple, .developer, .otherAnchor] {
            #expect(ApplicationIdentityGuard.mayStoreRequirement(for: kind), "\(kind.rawValue)")
        }
        // invariants.md D08: the record's `signatureKind` is the raw string. Every value written before `unknown` existed still decodes.
        for raw in ["unsigned", "adHoc", "apple", "developer", "otherAnchor", "invalid", "unknown"] {
            let head = #"{"key":"k","path":"/p","requirement":"cdhash H\"00\"","signatureKind":""#
            let json = head + raw + #"","createdAt":"2027-01-15T08:00:00Z","updatedAt":"2027-01-15T08:00:00Z","acceptedModifications":0}"#
            let record = try WireCoding.decoder.decode(CodeRequirementRecord.self, from: Data(json.utf8))
            #expect(record.signatureKind.rawValue == raw)
        }
    }
}
