import CryptoKit
import Foundation
import Testing
import TrafficStats

@testable import DaemonHost

/// Pins the stored form of the statistics anti-rollback counter (invariants.md D40): the magic, the little-endian generation and the
/// HMAC recipe, over an in-memory backend. The live Keychain item is checked in the VM, not here.
struct ProtectedGenerationCounterTests {
    /// The test key of the other fake-backend tests: 0x07 repeated.
    private let key = SymmetricKey(data: Data(repeating: 7, count: 32))

    private func hex(_ data: Data?) -> String {
        (data ?? Data()).map { String(format: "%02x", $0) }.joined()
    }

    /// Pins invariants.md D40: the value is 48 bytes, `OCGEN001`, the generation as 8 little-endian bytes, then HMAC-SHA256 over the
    /// first 16 bytes under HKDF(key, info `openconnection.daemon.traffic-generation`). The bytes are constants.
    @Test("a stored generation is the forty-eight byte recipe")
    func storedGenerationIsTheFortyEightByteRecipe() throws {
        #expect(ProtectedGenerationCounter.magic == Array("OCGEN001".utf8))
        let backend = InMemoryGenerationBackend()
        let counter = ProtectedGenerationCounter(backend: backend, key: key)
        try counter.store(41)
        #expect(
            try hex(backend.read())
                == "4f4347454e30303129000000000000007812a67067c7c876a85cf7c34c6fe9d7377ab74588c7bbbaad8d0414875ddfab")
        try counter.store(1_234_567)
        #expect(
            try hex(backend.read())
                == "4f4347454e30303187d6120000000000d3685ea6a7b5a73623c1c66cbe137fadd588de622eb274db2bbc8692d68aaa9e")
        #expect(try backend.read()?.count == 48)
        #expect(try counter.load() == 1_234_567)
    }

    /// Pins invariants.md D40: a value written with the recipe above is read back as its generation, and a value of another length or
    /// with another magic is refused as corrupt.
    @Test("the reader accepts the recipe and refuses other shapes")
    func readerAcceptsTheRecipeAndRefusesOtherShapes() throws {
        let stored = "4f4347454e30303129000000000000007812a67067c7c876a85cf7c34c6fe9d7377ab74588c7bbbaad8d0414875ddfab"
        let seeded = try #require(Data(hexDigits: stored))
        let backend = InMemoryGenerationBackend(seeded)
        #expect(try ProtectedGenerationCounter(backend: backend, key: key).load() == 41)
        try backend.write(Data(repeating: 0, count: 47))
        #expect(throws: TrafficStatsError.corrupt("generation counter")) { try ProtectedGenerationCounter(backend: backend, key: key).load() }
        try backend.write(Data("XCGEN001".utf8) + Data(repeating: 0, count: 40))
        #expect(throws: TrafficStatsError.corrupt("generation counter")) { try ProtectedGenerationCounter(backend: backend, key: key).load() }
    }

    @Test("damage, a flipped bit and another installation's key are all noticed")
    func damageAndTamperingAreDetected() throws {
        let backend = InMemoryGenerationBackend()
        let counter = ProtectedGenerationCounter(backend: backend, key: key)
        #expect(try counter.load() == nil)
        try counter.store(41)
        try counter.store(42)
        #expect(try counter.load() == 42)
        // Another key (a different installation) cannot read it; a flipped bit is noticed.
        #expect(throws: (any Error).self) {
            try ProtectedGenerationCounter(backend: backend, key: SymmetricKey(data: Data(repeating: 8, count: 32))).load()
        }
        var bytes = try #require(try backend.read())
        bytes[9] ^= 1
        try backend.write(bytes)
        #expect(throws: TrafficStatsError.corrupt("generation counter authentication")) { try counter.load() }
        try backend.write(Data([1, 2, 3]))
        #expect(throws: (any Error).self) { try counter.load() }
    }
}

private extension Data {
    /// Lower-case hexadecimal text to bytes; nil when the text is not an even number of hex digits.
    init?(hexDigits: String) {
        guard hexDigits.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        var index = hexDigits.startIndex
        while index < hexDigits.endIndex {
            let next = hexDigits.index(index, offsetBy: 2)
            guard let byte = UInt8(hexDigits[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }
}
