import AppKit
import Foundation
import PolicyCore
import Testing
@testable import OpenConnectionKit

/// The menu bar item's symbol and flash: what is most urgent wins, and the traffic meters leave the symbol out while all is well.
struct MenuBarStatusTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private func status(
        filter: Bool = true, protection: ProtectionState? = nil, warning: Bool = true, pending: Bool = false, mode: OperationMode = .interactive,
        silentSymbol: Bool = true, flash: Bool = true,
        denied: TimeInterval? = nil
    ) -> MenuBarStatus {
        MenuBarStatus(
            protection: protection ?? (filter ? .protected : .off), inactivityWarning: warning, hasPendingAlert: pending, operationMode: mode,
            silentModeSymbol: silentSymbol,
            flashOnBlocked: flash, lastDeniedAt: denied.map { now.addingTimeInterval(-$0) }, now: now)
    }

    @Test("the symbol says the most urgent thing")
    func symbolSaysTheMostUrgentThing() {
        #expect(status().symbol == "shield")
        #expect(status(filter: false).symbol == "exclamationmark.shield")
        #expect(status(filter: false, warning: false).symbol == "shield.slash")
        #expect(status(pending: true).symbol == "bell.badge")
        for broken in [ProtectionState.noService, .filterMissing] {
            #expect(status(protection: broken, warning: false, pending: true).symbol == "exclamationmark.shield", "nothing is filtered: that comes first")
            #expect(status(protection: broken).accessibilityDescription.contains(broken.title))
        }
        #expect(status(filter: false, pending: true).symbol == "exclamationmark.shield", "a filter that is off outranks a waiting alert")
        #expect(status(mode: .silentAllow).symbol == "shield.lefthalf.filled")
        #expect(status(mode: .silentDeny).symbol == "shield.checkered")
        #expect(status(mode: .silentDeny, silentSymbol: false).symbol == "shield", "the setting turns the silent-mode symbol off")
        #expect(status(pending: true, mode: .silentAllow).symbol == "bell.badge", "an alert outranks the silent-mode symbol")
    }

    @Test("everything blocked shows a raised hand, also over a waiting question and a filter that is off, but not over a broken one")
    func everythingBlockedShowsARaisedHand() {
        func blocked(_ protection: ProtectionState, pending: Bool = false) -> MenuBarStatus {
            MenuBarStatus(
                protection: protection, inactivityWarning: true, hasPendingAlert: pending, operationMode: .interactive, silentModeSymbol: true,
                flashOnBlocked: false, lastDeniedAt: nil, now: now, everythingBlocked: true)
        }
        #expect(blocked(.protected).symbol == "hand.raised.fill")
        #expect(blocked(.protected, pending: true).symbol == "hand.raised.fill")
        #expect(blocked(.protected).showsSymbol(besideRates: true))
        #expect(blocked(.off).symbol == "hand.raised.fill", "the service blocks everything whether the filter is on or off")
        #expect(blocked(.noService).symbol == "exclamationmark.shield")
    }

    @Test("a denial flashes the symbol for ten seconds")
    func denialFlashesTheSymbolForTenSeconds() {
        #expect(!status().flashing)
        #expect(status(denied: 0).flashing)
        #expect(status(denied: 9.9).flashing)
        #expect(!status(denied: 10).flashing, "ten seconds is over")
        #expect(!status(flash: false, denied: 1).flashing, "the setting turns the flash off")
        #expect(MenuBarStatus.flashSeconds == 10)
    }

    @Test("beside the traffic meters the symbol only shows when something needs attention")
    func besideTheTrafficMetersTheSymbolOnlyShowsWhenSomethingNeedsAttention() {
        #expect(!status().showsSymbol(besideRates: true))
        #expect(!status(mode: .silentAllow).showsSymbol(besideRates: true))
        #expect(!status(mode: .silentDeny).showsSymbol(besideRates: true))
        #expect(status(filter: false).showsSymbol(besideRates: true))
        #expect(status(pending: true).showsSymbol(besideRates: true))
        #expect(status(denied: 2).showsSymbol(besideRates: true), "a denial shows the red symbol")
        #expect(status().showsSymbol(besideRates: false), "alone, the symbol always shows")
    }

    @Test("a screen reader hears what the item says")
    func screenReaderHearsWhatTheItemSays() {
        #expect(status(filter: false).accessibilityDescription == "OpenConnection, network filter off")
        #expect(status(pending: true).accessibilityDescription == "OpenConnection, a question is waiting")
        #expect(status(mode: .silentAllow).accessibilityDescription == "OpenConnection, Allow New Apps")
        #expect(status().accessibilityDescription == "OpenConnection, Ask About New Apps")
    }

    @Test("a flash changes the shape of the symbol, whatever it shows")
    func flashChangesTheShape() {
        #expect(status().drawnSymbol == "shield")
        #expect(status(denied: 1).drawnSymbol == "xmark.shield.fill")
        for flashing in [status(denied: 1), status(filter: false, denied: 1), status(pending: true, denied: 1), status(mode: .silentDeny, denied: 1)] {
            #expect(flashing.drawnSymbol != flashing.symbol)
            #expect(NSImage(systemSymbolName: flashing.drawnSymbol, accessibilityDescription: nil) != nil)
        }
    }
}
