import CryptoKit
import Foundation
import XCTest
@testable import DaemonHost

/// Pins the byte output of the derived history and statistics keys (invariants.md D05) for a fixed master key. A changed
/// derivation makes the history archive and the statistics unreadable, so the expected values are constants, not recomputed.
final class DerivedKeyConstantsTests: XCTestCase {
    /// The fixed master key: 0x00 through 0x1f.
    private let master = SymmetricKey(data: Data(0..<32))

    private func bytes(_ key: SymmetricKey) -> String {
        key.withUnsafeBytes { raw in raw.map { String(format: "%02x", $0) }.joined() }
    }

    /// Pins invariants.md D05: history key = HKDF-SHA256(master, salt "OpenConnection.HistoryKey.v1", info = keyIdentifier, 32 bytes).
    func testHistoryKeyBytesForAFixedMasterKey() throws {
        let key = try HistoryKeyDerivation.derive(master: master, keyIdentifier: "configuration-v1")
        XCTAssertEqual(bytes(key), "ab45bbb085bd1b7beea3811908dea6ead24ae94cc44e01708ec282a0025013fa")
        let other = try HistoryKeyDerivation.derive(master: master, keyIdentifier: "configuration-v2")
        XCTAssertEqual(bytes(other), "0195c6869126eefb05d59d166e4aa09fcc830a4a5f7b829658ef113ab0cd9ca4")
    }

    /// Pins invariants.md D05: statistics key = HKDF-SHA256(master, salt "OpenConnection.TrafficKey.v1", info = keyIdentifier, 32 bytes).
    func testTrafficKeyBytesForAFixedMasterKey() throws {
        let key = try TrafficKeyDerivation.derive(master: master, keyIdentifier: "configuration-v1")
        XCTAssertEqual(bytes(key), "7df227749b6678ed814944a5340e611b7388cd55c3c60970f3648716abf362e1")
    }

    /// Pins invariants.md D05: the two derivations differ only in their salt, so they never share a key.
    func testTheHistoryAndTrafficKeysAreDomainSeparated() throws {
        let history = try HistoryKeyDerivation.derive(master: master, keyIdentifier: "configuration-v1")
        let traffic = try TrafficKeyDerivation.derive(master: master, keyIdentifier: "configuration-v1")
        XCTAssertNotEqual(bytes(history), bytes(traffic))
    }

    /// Pins invariants.md D05: the derivation refuses a master key that is not 256 bits and an identifier outside the token rule.
    func testWrongMasterLengthAndBadIdentifierAreRefused() {
        let short = SymmetricKey(data: Data(repeating: 1, count: 16))
        XCTAssertThrowsError(try HistoryKeyDerivation.derive(master: short, keyIdentifier: "configuration-v1"))
        XCTAssertThrowsError(try TrafficKeyDerivation.derive(master: short, keyIdentifier: "configuration-v1"))
        XCTAssertThrowsError(try HistoryKeyDerivation.derive(master: master, keyIdentifier: "bad identifier"))
        XCTAssertThrowsError(try TrafficKeyDerivation.derive(master: master, keyIdentifier: ""))
    }
}
