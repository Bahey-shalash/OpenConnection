import Foundation
import XCTest
@testable import PolicyCore

/// The vendor's lifetime menu and stored values (`private research notes` section 1,
/// `private research notes`). Verdict on `.untilLogin`: a distinct stored value (3) that no menu offers.
final class LifetimeOptionTests: XCTestCase {
    func testStoredValuesMatchTheVendorTable() {
        let expected: [(LifetimeKind, Int?)] = [
            (.forever, 0), (.untilProcessExit, 1), (.untilDate, 2), (.untilLogin, 3), (.untilLogout, 4), (.untilRestart, 5), (.once, nil)
        ]
        for (kind, value) in expected {
            XCTAssertEqual(kind.vendorStoredValue, value, "\(kind)")
            if let value { XCTAssertEqual(LifetimeKind(vendorStoredValue: value), kind) }
        }
        XCTAssertNil(LifetimeKind(vendorStoredValue: 6))
        XCTAssertNil(LifetimeKind(vendorStoredValue: -1))
        XCTAssertEqual(Set(expected.compactMap(\.1)).count, 6, "six distinct stored values")
    }

    func testUntilLoginIsADistinctValueThatNoMenuOffers() {
        XCTAssertNotEqual(LifetimeKind.untilLogin.vendorStoredValue, LifetimeKind.untilLogout.vendorStoredValue)
        XCTAssertFalse(LifetimeKind.untilLogin.isOfferedByVendorMenus)
        XCTAssertFalse(LifetimeKind.once.isOfferedByVendorMenus)
        for kind in [LifetimeKind.forever, .untilProcessExit, .untilDate, .untilLogout, .untilRestart] { XCTAssertTrue(kind.isOfferedByVendorMenus) }
        for option in LifetimeOption.alertOptions { XCTAssertNotEqual(option.kind, .untilLogin) }
        XCTAssertFalse(LifetimeKind.selectableKinds.contains(.untilLogin))
        XCTAssertFalse(LifetimeKind.selectableKinds.contains(.once))
        XCTAssertNil(LifetimeOption(Lifetime(.untilLogin, token: "s")))
        // The menu entry "Until Logout" is stored as 4, never as 3.
        XCTAssertEqual(LifetimeOption.untilLogout.vendorStoredValue, 4)
        XCTAssertEqual(LifetimeOption.untilRestart.vendorStoredValue, 5)
        XCTAssertEqual(LifetimeOption.untilQuit.vendorStoredValue, 1)
        XCTAssertEqual(LifetimeOption.duration(60).vendorStoredValue, 2)
        XCTAssertEqual(LifetimeOption.forever.vendorStoredValue, 0)
        XCTAssertNil(LifetimeOption.once.vendorStoredValue)
    }

    func testRawStringsAndEngineBehaviourAreUnchanged() throws {
        XCTAssertEqual(try String(data: JSONEncoder().encode([LifetimeKind.untilLogin]), encoding: .utf8), "[\"untilLogin\"]")
        XCTAssertEqual(
            try JSONDecoder().decode(
                [LifetimeKind].self, from: Data("[\"untilLogout\",\"untilRestart\",\"untilDate\",\"untilProcessExit\",\"once\",\"forever\"]".utf8)),
            [.untilLogout, .untilRestart, .untilDate, .untilProcessExit, .once, .forever])
        // untilLogin still needs a token and is still collected when a client connects (spec row 19).
        var rule = Rule(id: "login", action: .allow)
        rule.lifetime = Lifetime(.untilLogin, token: "s")
        var engine = try PolicyEngine(policy: Policy(rules: [rule]))
        XCTAssertEqual(engine.apply(.clientConnected), ["login"])
        rule.lifetime = Lifetime(.untilLogin)
        XCTAssertThrowsError(try PolicyEngine(policy: Policy(rules: [rule])))
        for kind in [LifetimeKind.untilProcessExit, .untilLogout, .untilRestart, .untilLogin] { XCTAssertTrue(kind.requiresToken) }
        for kind in [LifetimeKind.forever, .untilDate, .once] { XCTAssertFalse(kind.requiresToken) }
    }

    func testPresetDurationConstants() {
        XCTAssertEqual(LifetimeDuration.oneMinute, 60)
        XCTAssertEqual(LifetimeDuration.tenMinutes, 600)
        XCTAssertEqual(LifetimeDuration.twoHours, 7_200)
        XCTAssertEqual(LifetimeDuration.oneDay, 86_400)
        XCTAssertEqual(LifetimeDuration.sevenDays, 604_800)
        XCTAssertEqual(LifetimeDuration.thirtyDays, 2_592_000)
        XCTAssertEqual(LifetimeDuration.presets, [60, 600, 7_200, 86_400, 604_800, 2_592_000])
        XCTAssertEqual(LifetimeDuration.presets, LifetimeDuration.presets.sorted())
    }

    func testAlertAndSettingsLists() {
        XCTAssertEqual(
            LifetimeOption.alertOptions.map(\.title),
            [
                "Forever", "Until Quit", "Until Logout", "Until Restart", "For 1 Minute", "For 10 Minutes", "For 2 Hours", "For 1 Day", "For 7 Days",
                "For 30 Days", "Once"
            ])
        XCTAssertEqual(LifetimeOption.settingsOptions, Array(LifetimeOption.alertOptions.dropLast()))
        XCTAssertFalse(LifetimeOption.settingsOptions.contains(.once))
        XCTAssertEqual(LifetimeOption.alertGroups.map(\.count), [1, 3, 6, 1])
        XCTAssertEqual(LifetimeOption.alertGroups.flatMap { $0 }, LifetimeOption.alertOptions)
        XCTAssertEqual(LifetimeOption.settingsGroups.flatMap { $0 }, LifetimeOption.settingsOptions)
        XCTAssertEqual(LifetimeOption.alertOptions.count, 11)
    }

    func testMenuTags() {
        XCTAssertEqual(LifetimeOption.alertOptions.map(\.menuTag), [0, 1, 2, 3, -1, -10, -120, -1440, -10080, -43200, 100])
        for option in LifetimeOption.alertOptions { XCTAssertEqual(LifetimeOption(menuTag: option.menuTag), option) }
        for tag in [4, 5, 99, 101, -2, -15, -43201, Int.min + 1] { XCTAssertNil(LifetimeOption(menuTag: tag), "tag \(tag)") }
    }

    func testBuildingALifetimeFromAnOption() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(LifetimeOption.duration(LifetimeDuration.twoHours).lifetime(now: now).deadline, now.addingTimeInterval(7_200))
        XCTAssertEqual(LifetimeOption.duration(LifetimeDuration.twoHours).lifetime(now: now).kind, .untilDate)
        XCTAssertEqual(LifetimeOption.untilLogout.lifetime(now: now, token: "session").kind, .untilLogout)
        XCTAssertEqual(LifetimeOption.untilLogout.lifetime(now: now, token: "session").token, "session")
        XCTAssertEqual(LifetimeOption.untilQuit.lifetime(now: now).kind, .untilProcessExit)
        XCTAssertEqual(LifetimeOption.forever.lifetime(now: now).kind, .forever)
        XCTAssertEqual(LifetimeOption.once.lifetime(now: now).kind, .once)
        XCTAssertFalse(LifetimeOption.once.createsStoredRule)
        XCTAssertTrue(LifetimeOption.untilQuit.createsStoredRule)
        XCTAssertEqual(LifetimeOption(Lifetime(.untilRestart, token: "b")), .untilRestart)
        XCTAssertNil(LifetimeOption(Lifetime(.untilDate, deadline: now)), "an absolute date does not name the preset that created it")
    }
}
