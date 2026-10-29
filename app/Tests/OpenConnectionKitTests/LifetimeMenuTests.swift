import XCTest
import CryptoKit
import PolicyCore
import PolicyService
import ProcessIdentityBoundary
@testable import OpenConnectionKit
import PolicyWire

// MARK: lifetimes

@MainActor final class LifetimeMenuTests: XCTestCase {
    func testAlertAndSettingsListsFollowTheVendorOrder() {
        let alert = LifetimeOption.alertOptions
        XCTAssertEqual(alert.first, .forever)
        XCTAssertEqual(alert.last, .once)
        XCTAssertEqual(Array(alert[1...3]), [.untilQuit, .untilLogout, .untilRestart])
        XCTAssertEqual(Array(alert[4...9]), [60, 600, 7200, 86_400, 604_800, 2_592_000].map { .duration($0) })
        XCTAssertEqual(LifetimeOption.settingsOptions, Array(alert.dropLast()), "Settings has no Once")
        XCTAssertEqual(LifetimeOption.alertGroups.map(\.count), [1, 3, 6, 1])
        XCTAssertEqual(LifetimeOption.settingsGroups.count, 3)
    }
    func testTheAlertOffersOnlyOptionsThatHaveAToken() {
        let all = AlertRuleBuilder.lifetimes(for: sampleRequest())
        XCTAssertEqual(all, LifetimeOption.alertOptions)
        let none = AlertRuleBuilder.lifetimes(for: sampleRequest(instance: nil, session: nil, boot: nil))
        XCTAssertEqual(none, LifetimeOption.alertOptions.filter { ![.untilQuit, .untilLogout, .untilRestart].contains($0) })
        XCTAssertEqual(AlertRuleBuilder.lifetimeGroups(for: sampleRequest()).count, 4)
    }
    func testGreyedOptionsGiveAReason() {
        XCTAssertNotNil(AlertRuleBuilder.disabledReason(.forever, for: sampleRequest(), rulesEditable: false, sessionUserID: 501))
        XCTAssertNil(AlertRuleBuilder.disabledReason(.forever, for: sampleRequest(), rulesEditable: true, sessionUserID: 501))
        XCTAssertNil(AlertRuleBuilder.disabledReason(.duration(60), for: sampleRequest(), rulesEditable: false, sessionUserID: 501))
    }
    func testRuleEditorOffersNoUntilLoginForNewRules() {
        XCTAssertEqual(RuleDraft.offeredLifetimeKinds(current: .forever), [.forever, .untilProcessExit, .untilLogout, .untilRestart, .untilDate])
        XCTAssertFalse(RuleDraft.offeredLifetimeKinds(current: .untilDate).contains(.untilLogin))
        XCTAssertTrue(RuleDraft.offeredLifetimeKinds(current: .untilLogin).contains(.untilLogin), "an existing rule still shows its lifetime")
    }
    func testDefaultLifetimeRoundTripsAsTheVendorMenuTag() throws {
        for option in LifetimeOption.settingsOptions {
            var s = AppSettings.Alert()
            s.defaultLifetime = option
            let data = try JSONEncoder().encode(s)
            XCTAssertEqual(try JSONDecoder().decode(AppSettings.Alert.self, from: data).defaultLifetime, option)
        }
        let legacy = try JSONDecoder().decode(AppSettings.Alert.self, from: Data(#"{"defaultLifetime":"tenMinutes"}"#.utf8))
        XCTAssertEqual(legacy.defaultLifetime, .duration(600))
        let unknown = try JSONDecoder().decode(AppSettings.Alert.self, from: Data(#"{"defaultLifetime":"someday"}"#.utf8))
        XCTAssertEqual(unknown.defaultLifetime, AppSettings.Alert().defaultLifetime)
    }
    func testSettingsWithoutUpdateIntervalStillDecode() throws {
        let u = try JSONDecoder().decode(AppSettings.Update.self, from: Data(#"{"automaticChecks":false,"channel":"beta"}"#.utf8))
        XCTAssertFalse(u.automaticChecks)
        XCTAssertEqual(u.channel, .beta)
        XCTAssertEqual(u.interval, 86_400)
    }
}
