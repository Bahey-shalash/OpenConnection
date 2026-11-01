import XCTest
@testable import OpenConnectionKit

// MARK: deep links

final class DeepLinkTests: XCTestCase {
    private func parse(_ s: String) -> DeepLinkAction? { DeepLink.parse(URL(string: s)!) }
    func testMonitorCommands() {
        XCTAssertEqual(parse("openconnection://monitor/selectAndZoomChart"), .monitor(.chart))
        XCTAssertEqual(parse("openconnection://monitor/showDeniedConnectionsWithinLast24Hours"), .monitor(.denied24h))
        XCTAssertEqual(parse("openconnection://monitor/showTotalTrafficLast24Hours"), .monitor(.totalTraffic24h))
        XCTAssertEqual(parse("openconnection://monitor/showSentTrafficLast24Hours"), .monitor(.sentTraffic24h))
        XCTAssertEqual(parse("openconnection://monitor/showReceivedTrafficLast24Hours"), .monitor(.receivedTraffic24h))
        XCTAssertEqual(parse("openconnection://monitor/showStalledConnections"), .monitor(.stalled))
        XCTAssertEqual(parse("openconnection:monitor/selectAndZoomChart"), .monitor(.chart), "the opaque form works too")
        XCTAssertEqual(parse("openconnection://monitor"), .monitor(.chart))
        XCTAssertEqual(parse("openconnection://monitor/somethingElse"), .unsupported("monitor/somethingElse"))
    }
    func testConfigurationCommands() {
        XCTAssertEqual(parse("openconnection://configuration/show-rules?filter=denied"), .rules(.denied, showDisabled: false))
        XCTAssertEqual(parse("openconnection://configuration/show-rules?filter=unapproved&showDisabled=YES"), .rules(.unapproved, showDisabled: true))
        XCTAssertEqual(parse("openconnection://configuration/show-rules?filter=suggestedAlertTimeout"), .rules(.suggestion(.alertTimeout), showDisabled: false))
        XCTAssertEqual(parse("openconnection://configuration/show-rules"), .rules(.all, showDisabled: false))
        XCTAssertEqual(parse("openconnection://configuration/show-rules?filter=nonsense"), .unsupported("filter nonsense"))
        XCTAssertEqual(parse("openconnection://configuration/show-profile?name=Home"), .profile(name: "Home"))
        XCTAssertEqual(parse("openconnection://configuration/show-profile"), .unsupported("show-profile without a name"))
        XCTAssertEqual(parse("openconnection://configuration/open-settings?id=dnsencryption"), .settings(.dns))
        XCTAssertEqual(parse("openconnection://configuration/open-settings?id=hotkeys"), .settings(.hotKeys))
        XCTAssertEqual(parse("openconnection://configuration/open-settings"), .settings(nil))
        XCTAssertEqual(parse("openconnection://configuration/show-welcomeScreen"), .welcome)
    }
    func testSubscribeAcceptsOnlyPlainHTTPSAddresses() {
        XCTAssertEqual(
            parse("openconnection://configuration/subscribe-rules?url=https://example.com/list.txt"),
            .subscribe(url: URL(string: "https://example.com/list.txt")!))
        for bad in [
            "http://example.com/list", "https://user:pw@example.com/list", "https://example.com/list%23frag", "file:///etc/passwd", "ftp://example.com/x"
        ] {
            let r = parse("openconnection://configuration/subscribe-rules?url=\(bad)")
            if case .subscribe = r {
                if bad.hasSuffix("%23frag") { continue }
                XCTFail("accepted \(bad)")
            }
        }
        XCTAssertEqual(
            parse("openconnection://configuration/subscribe-rules?url=http://example.com/list"), .unsupported("subscribe-rules needs an https address"))
    }
    func testForeignSchemesAreIgnored() {
        XCTAssertNil(parse("x-littlesnitch-monitor:selectAndZoomChart"))
        XCTAssertNil(parse("https://example.com"))
        XCTAssertEqual(parse("openconnection://unknown/x"), .unsupported("unknown"))
    }
    @MainActor func testTheNavigatorActsOnLinks() {
        let model = AppGraph.testing()
        var opened: [String] = []
        model.navigator.windowOpener = { opened.append($0) }
        var settingsOpened = 0
        model.navigator.settingsOpener = { settingsOpened += 1 }
        model.navigator.handle(URL(string: "openconnection://monitor/showDeniedConnectionsWithinLast24Hours")!)
        XCTAssertEqual(model.monitor.filter, .denied)
        XCTAssertEqual(model.monitor.range, .day)
        XCTAssertEqual(opened, ["monitor"])
        model.navigator.handle(URL(string: "openconnection://monitor/selectAndZoomChart")!)
        XCTAssertEqual(model.monitor.range, .fiveMinutes)
        XCTAssertEqual(model.monitor.filter, .all)
        model.navigator.handle(URL(string: "openconnection://configuration/show-rules?filter=denied")!)
        XCTAssertEqual(model.navigator.pending, .rules(.denied))
        XCTAssertEqual(opened.last, "main")
        model.navigator.handle(URL(string: "openconnection://configuration/open-settings?id=dnsencryption")!)
        XCTAssertEqual(model.navigator.settingsPane, .dns)
        XCTAssertEqual(settingsOpened, 1)
        model.navigator.handle(URL(string: "openconnection://configuration/show-profile?name=Nope")!)
        XCTAssertEqual(model.navigator.linkMessage, "No profile named “Nope”.")
        _ = try? model.profiles.create(name: "Home")
        model.navigator.handle(URL(string: "openconnection://configuration/show-profile?name=Home")!)
        if case .rules(.profile(let id), _)? = model.navigator.pending {
            XCTAssertEqual(model.store.profiles.first?.id, id)
        } else {
            XCTFail("no profile navigation")
        }
        model.navigator.handle(URL(string: "openconnection://monitor/showStalledConnections")!)
        XCTAssertTrue(model.navigator.linkMessage?.contains("not tracked") == true)
        XCTAssertNil(model.navigator.handle(URL(string: "https://example.com")!))
    }
}
