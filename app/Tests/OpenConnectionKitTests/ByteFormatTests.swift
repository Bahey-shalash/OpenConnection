import Foundation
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

    @Test("amounts follow the region's number format, and a unit ends where its number would round to 1000")
    func followsTheRegionAndRoundsUpToTheNextUnit() {
        #expect(ByteFormat.string(1500, locale: Locale(identifier: "de_DE")) == "1,5 KB")
        #expect(ByteFormat.string(999_949, locale: Locale(identifier: "en_US")) == "999.9 KB")
        #expect(ByteFormat.string(999_950, locale: Locale(identifier: "en_US")) == "1.0 MB")
        #expect(ByteFormat.string(999, locale: Locale(identifier: "en_US")) == "999 B")
    }
}
