import Testing
@testable import OpenConnectionKit

/// The order in which the Destinations screen ranks its rows.
@Suite(.publicSuffixList)
struct DestinationRowTests {
    @Test(
        "a blocked row ranks first, an allowed one second and every other row last",
        arguments: [
            (DestinationStatus.Kind.blocked as DestinationStatus.Kind?, 0), (.allowed, 1), (.unknown, 2), (nil, 2)
        ])
    func rowsRankBlockedAllowedThenTheRest(kind: DestinationStatus.Kind?, rank: Int) {
        let status = kind.map(DestinationsScreenFakes.status)
        #expect(DestinationRow(record: DestinationsScreenFakes.record(), status: status).statusRank == rank)
    }
}
