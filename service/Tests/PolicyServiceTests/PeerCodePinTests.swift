import XCTest
import Foundation
@testable import PolicyService
import PolicyWire

/// The code-signing requirement every listener pins its peer to. Built from checked parts, never from a client string.
final class PeerCodePinTests: XCTestCase {
    /// Pins invariants.md X03: every malformed team, identifier and hash length is refused.
    func testMalformedPartsAreRefused() {
        let teams = ["", "ABCDEFGHI", "ABCDEFGHIJK", "abcdefghij", "ABCDE-GHIJ", "ABCDEFGHI\"", "ÄBCDEFGHIJ", "ABCDEFGH J"]
        for team in teams {
            XCTAssertThrowsError(try PeerCodePin.developer(team: team, bundleIdentifier: "local.app"), team) {
                guard case PeerPinError.invalidIdentifier = $0 else { return XCTFail("\(team): \($0)") }
            }
        }
        let identifiers = ["", "local app", "local.app\"", "local_app", "local/app", "lócal.app", "local.app\n"]
        for identifier in identifiers {
            XCTAssertThrowsError(try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifier: identifier), identifier) {
                guard case PeerPinError.invalidIdentifier = $0 else { return XCTFail("\(identifier): \($0)") }
            }
        }
        XCTAssertThrowsError(try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifiers: []))
        XCTAssertThrowsError(try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifiers: ["local.app", "bad id"]))
        for length in [0, 1, 19, 21, 32] {
            XCTAssertThrowsError(try PeerCodePin.codeDirectoryHash(Data(repeating: 0xAB, count: length)), "\(length)") {
                guard case PeerPinError.invalidHash = $0 else { return XCTFail("\(length): \($0)") }
            }
        }
    }

    /// Pins invariants.md X03: the exact requirement strings.
    func testExactRequirementStrings() throws {
        XCTAssertEqual(
            try PeerCodePin.developer(team: "0123456789", bundleIdentifier: "Local.Open-Connection.9").requirement,
            #"anchor apple generic and certificate leaf[subject.OU] = "0123456789" and identifier "Local.Open-Connection.9""#)
        XCTAssertEqual(
            try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifiers: ["a", "b", "c"]).requirement,
            #"anchor apple generic and certificate leaf[subject.OU] = "ABCDEFGHIJ" and (identifier "a" or identifier "b" or identifier "c")"#)
        XCTAssertEqual(
            try PeerCodePin.codeDirectoryHash(Data((0..<20).map { UInt8($0 * 13) })).requirement,
            #"cdhash H"000d1a2734414e5b6875828f9ca9b6c3d0ddeaf7""#)
    }
}
