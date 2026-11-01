import PolicyCore
import XCTest
@testable import OpenConnectionKit

/// The menu bar item's symbol and flash: what is most urgent wins, and the traffic meters leave the symbol out while all is well.
final class MenuBarStatusTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private func status(
        filter: Bool = true, warning: Bool = true, pending: Bool = false, mode: OperationMode = .interactive, silentSymbol: Bool = true, flash: Bool = true,
        denied: TimeInterval? = nil
    ) -> MenuBarStatus {
        MenuBarStatus(
            filterEnabled: filter, inactivityWarning: warning, hasPendingAlert: pending, operationMode: mode, silentModeSymbol: silentSymbol,
            flashOnBlocked: flash, lastDeniedAt: denied.map { now.addingTimeInterval(-$0) }, now: now)
    }

    func testTheSymbolSaysTheMostUrgentThing() {
        XCTAssertEqual(status().symbol, "shield")
        XCTAssertEqual(status(filter: false).symbol, "exclamationmark.shield")
        XCTAssertEqual(status(filter: false, warning: false).symbol, "shield.slash")
        XCTAssertEqual(status(pending: true).symbol, "bell.badge")
        XCTAssertEqual(status(filter: false, pending: true).symbol, "exclamationmark.shield", "a filter that is off outranks a waiting alert")
        XCTAssertEqual(status(mode: .silentAllow).symbol, "shield.lefthalf.filled")
        XCTAssertEqual(status(mode: .silentDeny).symbol, "shield.checkered")
        XCTAssertEqual(status(mode: .silentDeny, silentSymbol: false).symbol, "shield", "the setting turns the silent-mode symbol off")
        XCTAssertEqual(status(pending: true, mode: .silentAllow).symbol, "bell.badge", "an alert outranks the silent-mode symbol")
    }
    func testADenialFlashesTheSymbolForTenSeconds() {
        XCTAssertFalse(status().flashing)
        XCTAssertTrue(status(denied: 0).flashing)
        XCTAssertTrue(status(denied: 9.9).flashing)
        XCTAssertFalse(status(denied: 10).flashing, "ten seconds is over")
        XCTAssertFalse(status(flash: false, denied: 1).flashing, "the setting turns the flash off")
        XCTAssertEqual(MenuBarStatus.flashSeconds, 10)
    }
    func testBesideTheTrafficMetersTheSymbolOnlyShowsWhenSomethingNeedsAttention() {
        XCTAssertFalse(status().showsSymbol(besideRates: true))
        XCTAssertFalse(status(mode: .silentAllow).showsSymbol(besideRates: true))
        XCTAssertFalse(status(mode: .silentDeny).showsSymbol(besideRates: true))
        XCTAssertTrue(status(filter: false).showsSymbol(besideRates: true))
        XCTAssertTrue(status(pending: true).showsSymbol(besideRates: true))
        XCTAssertTrue(status(denied: 2).showsSymbol(besideRates: true), "a denial shows the red symbol")
        XCTAssertTrue(status().showsSymbol(besideRates: false), "alone, the symbol always shows")
    }
    func testWhatAScreenReaderSays() {
        XCTAssertEqual(status(filter: false).accessibilityDescription, "OpenConnection, network filter off")
        XCTAssertEqual(status(pending: true).accessibilityDescription, "OpenConnection, connection alert pending")
        XCTAssertEqual(status(mode: .silentAllow).accessibilityDescription, "OpenConnection, Silent Allow")
        XCTAssertEqual(status().accessibilityDescription, "OpenConnection, Alert")
    }
}
