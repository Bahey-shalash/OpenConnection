import Foundation
import PolicyWire
import Testing

@testable import PolicyService

/// The code-signing requirement every listener pins its peer to. Built from checked parts, never from a client string.
struct PeerCodePinTests {
    /// Pins invariants.md X03: every malformed team is refused.
    @Test(
        "a malformed team is refused",
        arguments: ["", "ABCDEFGHI", "ABCDEFGHIJK", "abcdefghij", "ABCDE-GHIJ", "ABCDEFGHI\"", "ÄBCDEFGHIJ", "ABCDEFGH J"])
    func malformedTeamIsRefused(team: String) {
        let error = #expect(throws: PeerPinError.self) { try PeerCodePin.developer(team: team, bundleIdentifier: "local.app") }
        guard case .invalidIdentifier? = error else {
            Issue.record("\(team): \(String(describing: error))")
            return
        }
    }

    /// Pins invariants.md X03: every malformed bundle identifier is refused.
    @Test("a malformed identifier is refused", arguments: ["", "local app", "local.app\"", "local_app", "local/app", "lócal.app", "local.app\n"])
    func malformedIdentifierIsRefused(identifier: String) {
        let error = #expect(throws: PeerPinError.self) { try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifier: identifier) }
        guard case .invalidIdentifier? = error else {
            Issue.record("\(identifier): \(String(describing: error))")
            return
        }
    }

    /// Pins invariants.md X03: an empty list of identifiers, or one with a malformed identifier, is refused.
    @Test("a list of identifiers that is empty or holds a malformed one is refused")
    func malformedIdentifierListIsRefused() {
        #expect(throws: (any Error).self) { try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifiers: []) }
        #expect(throws: (any Error).self) { try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifiers: ["local.app", "bad id"]) }
    }

    /// Pins invariants.md X03: every hash length except 20 bytes is refused.
    @Test("a code directory hash of the wrong length is refused", arguments: [0, 1, 19, 21, 32])
    func hashOfTheWrongLengthIsRefused(length: Int) {
        let error = #expect(throws: PeerPinError.self) { try PeerCodePin.codeDirectoryHash(Data(repeating: 0xAB, count: length)) }
        guard case .invalidHash? = error else {
            Issue.record("\(length): \(String(describing: error))")
            return
        }
    }

    /// Pins invariants.md X03: the exact requirement strings.
    @Test("the requirements are built as exact strings")
    func exactRequirementStrings() throws {
        let single = try PeerCodePin.developer(team: "0123456789", bundleIdentifier: "Local.Open-Connection.9").requirement
        #expect(single == #"anchor apple generic and certificate leaf[subject.OU] = "0123456789" and identifier "Local.Open-Connection.9""#)
        let several = try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifiers: ["a", "b", "c"]).requirement
        #expect(
            several == #"anchor apple generic and certificate leaf[subject.OU] = "ABCDEFGHIJ" and (identifier "a" or identifier "b" or identifier "c")"#)
        let hash = try PeerCodePin.codeDirectoryHash(Data((0..<20).map { UInt8($0 * 13) })).requirement
        #expect(hash == #"cdhash H"000d1a2734414e5b6875828f9ca9b6c3d0ddeaf7""#)
    }

    @Test("a pin refuses inputs that could change the requirement")
    func peerPinRejectsInvalidInputs() throws {
        #expect(throws: (any Error).self) { try PeerCodePin.developer(team: "bad\"or true", bundleIdentifier: "local.app") }
        #expect(throws: (any Error).self) { try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifier: "local.app\" or true") }
        #expect(throws: (any Error).self) { try PeerCodePin.codeDirectoryHash(Data([0])) }
        _ = try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifier: "local.openconnection.agent")
    }

    @Test("a pin for the app and its command line tool names exactly those identifiers")
    func pinForTheAppAndItsCommandLineToolMatchesExactlyThoseIdentifiers() throws {
        let app = try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifier: "local.openconnection.app").requirement
        #expect(app == "anchor apple generic and certificate leaf[subject.OU] = \"ABCDEFGHIJ\" and identifier \"local.openconnection.app\"")
        let both = try PeerCodePin.developer(
            team: "ABCDEFGHIJ", bundleIdentifiers: ["local.openconnection.app", "local.openconnection.cli"]
        ).requirement
        #expect(
            both
                == "anchor apple generic and certificate leaf[subject.OU] = \"ABCDEFGHIJ\" and "
                + "(identifier \"local.openconnection.app\" or identifier \"local.openconnection.cli\")")
        #expect(throws: (any Error).self) { try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifiers: []) }
        #expect(throws: (any Error).self) { try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifiers: ["local.openconnection.app", ""]) }
        #expect(throws: (any Error).self) { try PeerCodePin.developer(team: "ABCDEFGHIJ", bundleIdentifiers: ["local.openconnection.app", "x\" or true"]) }
    }
}
