import CryptoKit
import Foundation
import XCTest
@testable import DaemonHost
import TrafficStats

/// Pins the stored form of the statistics anti-rollback counter (invariants.md D40): the Keychain service name, the magic, the
/// little-endian generation and the HMAC recipe. The live Keychain item is checked in the VM, not here.
final class GenerationCounterFormatTests: XCTestCase {
    /// The test key of the other fake-backend tests: 0x07 repeated.
    private let key = SymmetricKey(data: Data(repeating: 7, count: 32))

    private func hex(_ data: Data?) -> String {
        (data ?? Data()).map { String(format: "%02x", $0) }.joined()
    }

    /// Pins invariants.md D40: the Keychain generic-password service is `local.openconnection.daemon.traffic-generation`.
    func testKeychainServiceNameIsFixed() {
        XCTAssertEqual(KeychainGenerationBackend.service, "local.openconnection.daemon.traffic-generation")
    }

    /// Pins invariants.md D40: the value is 48 bytes, `OCGEN001`, the generation as 8 little-endian bytes, then HMAC-SHA256 over the
    /// first 16 bytes under HKDF(key, info `openconnection.daemon.traffic-generation`). The bytes are constants.
    func testStoredValueIsTheFortyEightByteRecipe() throws {
        XCTAssertEqual(ProtectedGenerationCounter.magic, Array("OCGEN001".utf8))
        let backend = InMemoryGenerationBackend()
        let counter = ProtectedGenerationCounter(backend: backend, key: key)
        try counter.store(41)
        XCTAssertEqual(
            hex(try backend.read()),
            "4f4347454e30303129000000000000007812a67067c7c876a85cf7c34c6fe9d7377ab74588c7bbbaad8d0414875ddfab")
        try counter.store(1_234_567)
        XCTAssertEqual(
            hex(try backend.read()),
            "4f4347454e30303187d6120000000000d3685ea6a7b5a73623c1c66cbe137fadd588de622eb274db2bbc8692d68aaa9e")
        XCTAssertEqual(try backend.read()?.count, 48)
        XCTAssertEqual(try counter.load(), 1_234_567)
    }

    /// Pins invariants.md D40: a value written with the recipe above is read back as its generation, and a value of another length or
    /// with another magic is refused as corrupt.
    func testReaderAcceptsTheRecipeAndRefusesOtherShapes() throws {
        let stored = "4f4347454e30303129000000000000007812a67067c7c876a85cf7c34c6fe9d7377ab74588c7bbbaad8d0414875ddfab"
        let backend = InMemoryGenerationBackend(try XCTUnwrap(Data(hexString: stored)))
        XCTAssertEqual(try ProtectedGenerationCounter(backend: backend, key: key).load(), 41)
        try backend.write(Data(repeating: 0, count: 47))
        XCTAssertThrowsError(try ProtectedGenerationCounter(backend: backend, key: key).load()) {
            XCTAssertEqual($0 as? TrafficStatsError, .corrupt("generation counter"))
        }
        try backend.write(Data("XCGEN001".utf8) + Data(repeating: 0, count: 40))
        XCTAssertThrowsError(try ProtectedGenerationCounter(backend: backend, key: key).load()) {
            XCTAssertEqual($0 as? TrafficStatsError, .corrupt("generation counter"))
        }
    }
}

private extension Data {
    /// Lower-case hexadecimal text to bytes; nil when the text is not an even number of hex digits.
    init?(hexString: String) {
        guard hexString.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        var index = hexString.startIndex
        while index < hexString.endIndex {
            let next = hexString.index(index, offsetBy: 2)
            guard let byte = UInt8(hexString[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }
}
