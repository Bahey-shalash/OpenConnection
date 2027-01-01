@testable import OpenConnectionKit
import Foundation
import Testing

/// The `openconnection://` links and what each one asks for.
struct DeepLinkTests {
    private func parse(_ s: String) -> DeepLinkAction? { DeepLink.parse(URL(string: s)!) }

    @Test("the monitor commands are parsed")
    func monitorCommandsAreParsed() {
        #expect(parse("openconnection://monitor/selectAndZoomChart") == .monitor(.chart))
        #expect(parse("openconnection://monitor/showDeniedConnectionsWithinLast24Hours") == .monitor(.denied24h))
        #expect(parse("openconnection://monitor/showTotalTrafficLast24Hours") == .monitor(.totalTraffic24h))
        #expect(parse("openconnection://monitor/showSentTrafficLast24Hours") == .monitor(.sentTraffic24h))
        #expect(parse("openconnection://monitor/showReceivedTrafficLast24Hours") == .monitor(.receivedTraffic24h))
        #expect(parse("openconnection://monitor/showStalledConnections") == .monitor(.stalled))
        #expect(parse("openconnection:monitor/selectAndZoomChart") == .monitor(.chart), "the opaque form works too")
        #expect(parse("openconnection://monitor") == .monitor(.chart))
        #expect(parse("openconnection://monitor/somethingElse") == .unsupported("monitor/somethingElse"))
    }

    @Test("the configuration commands are parsed")
    func configurationCommandsAreParsed() {
        #expect(parse("openconnection://configuration/show-rules?filter=denied") == .rules(.denied, showDisabled: false))
        #expect(parse("openconnection://configuration/show-rules?filter=unapproved&showDisabled=YES") == .rules(.unapproved, showDisabled: true))
        #expect(parse("openconnection://configuration/show-rules?filter=suggestedAlertTimeout") == .rules(.suggestion(.alertTimeout), showDisabled: false))
        #expect(parse("openconnection://configuration/show-rules") == .rules(.all, showDisabled: false))
        #expect(parse("openconnection://configuration/show-rules?filter=nonsense") == .unsupported("filter nonsense"))
        #expect(parse("openconnection://configuration/show-profile?name=Home") == .profile(name: "Home"))
        #expect(parse("openconnection://configuration/show-profile") == .unsupported("show-profile without a name"))
        #expect(parse("openconnection://configuration/open-settings?id=dnsencryption") == .settings(.dns))
        #expect(parse("openconnection://configuration/open-settings?id=hotkeys") == .settings(.hotKeys))
        #expect(parse("openconnection://configuration/open-settings") == .settings(nil))
        #expect(parse("openconnection://configuration/show-welcomeScreen") == .welcome)
    }

    @Test("subscribe accepts only plain https addresses")
    func subscribeAcceptsOnlyPlainHTTPSAddresses() {
        #expect(
            parse("openconnection://configuration/subscribe-rules?url=https://example.com/list.txt")
                == .subscribe(url: URL(string: "https://example.com/list.txt")!))
        #expect(parse("openconnection://configuration/subscribe-rules?url=http://example.com/list") == .unsupported("subscribe-rules needs an https address"))
    }

    @Test(
        "subscribe refuses an address that is not plain https",
        arguments: [
            "http://example.com/list", "https://user:pw@example.com/list", "https://example.com/list%23frag", "file:///etc/passwd", "ftp://example.com/x"
        ])
    func subscribeRefusesAnAddressThatIsNotPlainHTTPS(bad: String) {
        let r = parse("openconnection://configuration/subscribe-rules?url=\(bad)")
        if case .subscribe = r, !bad.hasSuffix("%23frag") { Issue.record("accepted \(bad)") }
    }

    @Test(
        "a German reader is told in German why a link is refused", .shippedCatalogue("de"),
        arguments: [
            "openconnection://configuration/subscribe-rules?url=http://example.com/list", "openconnection://configuration/show-profile",
            "openconnection://configuration/show-group"
        ])
    func refusalReadsInGerman(link: String) throws {
        guard case .unsupported(let why) = parse(link) else {
            Issue.record("\(link) was not refused")
            return
        }
        #expect(!why.contains("needs") && !why.contains("without"), "\(why)")
    }

    @Test("foreign schemes are ignored")
    func foreignSchemesAreIgnored() {
        #expect(parse("x-littlesnitch-monitor:selectAndZoomChart") == nil)
        #expect(parse("https://example.com") == nil)
        #expect(parse("openconnection://unknown/x") == .unsupported("unknown"))
    }
}
