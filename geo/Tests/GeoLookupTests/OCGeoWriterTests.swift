import Foundation
import Testing

@testable import GeoLookup

struct OCGeoWriterTests {
    @Test("first of month is midnight UTC and anything else is zero")
    func firstOfMonthIsMidnightUTCAndAnythingElseIsZero() {
        #expect(OCGeoWriter.firstOfMonth("2026-10") == 1_790_812_800)
        #expect(OCGeoWriter.firstOfMonth("2026") == 0)
        #expect(OCGeoWriter.firstOfMonth("x-y") == 0)
    }
}
