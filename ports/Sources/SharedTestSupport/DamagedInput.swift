import Foundation

/// Garbage and damaged copies of real messages, for the readers of data that strangers send. A reader may refuse any of it, but it must not
/// crash: a trap in the filter or the service cuts the connections of the whole Mac.
///
/// The numbers follow from the seed, so a failing round fails again. `OPENCONNECTION_FUZZ_ROUNDS` runs more rounds than the tests ask for.
public struct DamagedInput: RandomNumberGenerator {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }

    /// SplitMix64.
    public mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }

    /// Calls `body` with one input per round: every eighth is pure garbage, the others are damaged copies of `samples`.
    public static func forEach(_ samples: [Data], rounds: Int, seed: UInt64 = 1, _ body: (Data, inout DamagedInput) throws -> Void) rethrows {
        for round in 0..<count(rounds) {
            var input = DamagedInput(seed: seed &+ UInt64(round))
            try body(input.make(from: samples, garbage: round % 8 == 0), &input)
        }
    }
    public static func count(_ rounds: Int) -> Int { ProcessInfo.processInfo.environment["OPENCONNECTION_FUZZ_ROUNDS"].flatMap { Int($0) } ?? rounds }

    public mutating func make(from samples: [Data], garbage: Bool) -> Data {
        guard !garbage, let sample = samples.randomElement(using: &self), !sample.isEmpty else {
            return Data((0..<Int.random(in: 0...300, using: &self)).map { _ in UInt8.random(in: 0...255, using: &self) })
        }
        var bytes = [UInt8](sample)
        for _ in 0..<Int.random(in: 1...4, using: &self) { damage(&bytes, samples) }
        return Data(bytes)
    }
    private mutating func damage(_ bytes: inout [UInt8], _ samples: [Data]) {
        guard !bytes.isEmpty else { return }
        let place = Int.random(in: 0..<bytes.count, using: &self)
        switch Int.random(in: 0..<7, using: &self) {
        case 0: bytes[place] = UInt8.random(in: 0...255, using: &self)
        case 1: bytes[place] ^= 1 << UInt8.random(in: 0..<8, using: &self)
        // The values at which lengths, counts and offsets overflow.
        case 2: bytes[place] = [0, 1, 0x3f, 0x40, 0x7f, 0x80, 0xc0, 0xff].randomElement(using: &self)!
        case 3: bytes.removeSubrange(place...)
        case 4: bytes.removeSubrange(place..<min(bytes.count, place + Int.random(in: 1...8, using: &self)))
        case 5:
            let part = Array(bytes[place..<min(bytes.count, place + Int.random(in: 1...32, using: &self))])
            bytes.insert(contentsOf: part, at: Int.random(in: 0...bytes.count, using: &self))
        default: bytes.insert(UInt8.random(in: 0...255, using: &self), at: place)
        }
    }
    /// The same bytes in pieces of random size, as a network delivers them.
    public mutating func pieces(of data: Data) -> [Data] {
        var pieces: [Data] = []
        var rest = data[...]
        while !rest.isEmpty {
            let size = Int.random(in: 1...rest.count, using: &self)
            pieces.append(Data(rest.prefix(size)))
            rest = rest.dropFirst(size)
        }
        return pieces
    }
}
