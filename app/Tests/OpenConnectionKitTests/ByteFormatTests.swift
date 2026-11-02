import Testing
import TrafficStats
@testable import OpenConnectionKit

/// How byte counts are written.
struct ByteFormatTests {
    @Test("a byte count is written in bytes or in bits")
    func byteCountIsWrittenInBytesOrInBits() {
        #expect(ByteFormat.string(1500) == "1.5 KB")
        #expect(ByteFormat.string(10, bits: true) == "80 b")
    }
}
