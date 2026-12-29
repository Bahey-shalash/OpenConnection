import PolicyCore
import TrafficStats
@testable import OpenConnectionKit
import Foundation
import Testing

/// What the connection alert shows that depends on the request and the queue: the scope rows and their limits, the warnings, the countdown
/// sentence and the count of waiting alerts.
@Suite(.publicSuffixList)
@MainActor struct AlertPresentationTests {
    @Test("the scope rows stop at five, the revealed ones at eight, and the advanced variants stay hidden")
    func scopeRowsStopAtFiveAndRevealedOnesAtEightAndHideTheAdvancedVariants() {
        let request = sampleRequest(host: "www.example.org", port: 80, local: true)
        let all = AlertRuleBuilder.tokens(for: request)
        #expect(all.count == 7)
        let shown = AlertPresentation.tokens(for: request, revealed: false)
        #expect(shown.count == AlertPresentation.tokenLimit)
        #expect(shown.allSatisfy { !$0.advanced })
        let revealed = AlertPresentation.tokens(for: request, revealed: true)
        #expect(revealed.count == 7, "the advanced variants show once D is pressed")
        #expect(revealed.filter(\.advanced).count == 1)
        #expect(all.filter { !$0.advanced }.count == 6, "six rows show without D, and the limit keeps five")
        #expect(revealed.count <= AlertPresentation.revealedTokenLimit)
        let limits = [AlertPresentation.tokenLimit, AlertPresentation.revealedTokenLimit]
        #expect(limits == [5, 8])
    }

    @Test("the count of waiting alerts reads as English for one and many", .shippedCatalogue())
    func countOfWaitingAlertsReadsAsEnglishForOneAndMany() {
        #expect(AlertPresentation.pendingSubtitle(count: 0) == "No pending connections")
        #expect(AlertPresentation.pendingSubtitle(count: 1) == "1 pending connection")
        #expect(AlertPresentation.pendingSubtitle(count: 3) == "3 pending connections")
        #expect(AlertPresentation.pendingBadgeHelp(count: 1) == "1 pending connection. Click to open.")
        #expect(AlertPresentation.pendingBadgeHelp(count: 2) == "2 pending connections. Click to open.")
        #expect(AlertPresentation.pendingBadgeLabel(count: 1) == "1 pending connection alert")
        #expect(AlertPresentation.pendingBadgeLabel(count: 4) == "4 pending connection alerts")
    }

    @Test("the count of waiting alerts reads as German for one and many", .shippedCatalogue("de"))
    func countOfWaitingAlertsReadsAsGermanForOneAndMany() {
        #expect(AlertPresentation.pendingBadgeLabel(count: 1) == "1 wartende Verbindungsmeldung")
        #expect(AlertPresentation.pendingSubtitle(count: 2) == "2 wartende Verbindungen")
    }

    @Test("the countdown sentence names the action and agrees with one second", .shippedCatalogue())
    func countdownSentenceNamesTheActionAndAgreesWithOneSecond() {
        #expect(AlertPresentation.countdownText(.allow, seconds: 12) == "Automatically allowed in 12 seconds")
        #expect(AlertPresentation.countdownText(.deny, seconds: 1) == "Automatically blocked in 1 second")
        #expect(AlertPresentation.countdownText(.cancel, seconds: 30) == "Automatically cancelled in 30 seconds")
    }

    @Test("a program that failed its identity check is always denied by the countdown")
    func programThatFailedItsIdentityCheckIsAlwaysDeniedByTheCountdown() {
        var request = sampleRequest()
        #expect(AlertPresentation.automaticAction(for: request, configured: .allow) == .allow)
        #expect(AlertPresentation.automaticAction(for: request, configured: .cancel) == .cancel)
        request = AlertRequest(
            flowID: "f", processPath: "/bin/x", remoteAddress: "198.51.100.1", remotePort: 1, signatureIssue: SignatureIssue(kind: .suspicious, detail: "bad"))
        #expect(AlertPresentation.automaticAction(for: request, configured: .allow) == .deny)
    }

    @Test("the warnings name each unusual thing")
    func warningsNameEachUnusualThing() {
        let plain = sampleRequest()
        #expect(AlertPresentation.warnings(for: plain) == [])
        #expect(AlertPresentation.warningsTitle(count: 0) == "Warnings")
        #expect(AlertPresentation.warningsTitle(count: 2) == "Warnings (2)")
        let unusual = AlertRequest(
            flowID: "f", processPath: "/bin/x", remoteAddress: "198.51.100.1", remotePort: 1, verifiedHostnames: ["xn--e1afmkfd.example"],
            evidenceUnresolved: true, limitations: ["A tied once-rule cannot be consumed without a unique selected rule"], askRuleID: "r1")
        let warnings = AlertPresentation.warnings(for: unusual)
        #expect(warnings.count == 3)
        #expect(
            warnings[0] == "Rules disagree or evidence is incomplete for this connection, so the policy asks you. "
                + "A tied once-rule cannot be consumed without a unique selected rule")
        #expect(warnings[1] == "This alert is shown because an Ask rule matches the connection.")
        #expect(warnings[2] == "xn--e1afmkfd.example is an internationalized name. Check the spelling carefully.")
        let claims = AlertRequest(flowID: "f", processPath: "/bin/x", remoteAddress: "198.51.100.1", remotePort: 1, assertedHostname: "evil.example")
        #expect(
            AlertPresentation.warnings(for: claims) == [
                "The application claims the name evil.example, but no DNS lookup confirms it. The address is shown instead."
            ])
        let noNote = AlertRequest(flowID: "f", processPath: "/bin/x", remoteAddress: "198.51.100.1", remotePort: 1, evidenceUnresolved: true)
        #expect(
            AlertPresentation.warnings(for: noNote) == ["Rules disagree or evidence is incomplete for this connection, so the policy asks you. "],
            "the sentence keeps its trailing space without a note")
    }

    @Test("the rows of the details tab describe the connection")
    func detailsTabRowsDescribeTheConnection() {
        let request = sampleRequest(local: true)
        #expect(AlertPresentation.addressText(for: request) == "203.0.113.7 (local network)")
        #expect(AlertPresentation.addressText(for: sampleRequest()) == "203.0.113.7")
        #expect(AlertPresentation.connectionText(for: sampleRequest()) == "TCP · outgoing · port 443")
        #expect(AlertPresentation.connectionText(for: sampleRequest(port: nil)) == "TCP · outgoing · port unknown")
        #expect(AlertPresentation.codeText(for: sampleRequest()) == "Signed by team ABCDE12345, com.example.curl")
        let bare = AlertRequest(flowID: "f", processPath: "/bin/x", remoteAddress: "198.51.100.1", remotePort: 1)
        #expect(AlertPresentation.codeText(for: bare) == "No code identity. A path rule will be made.")
        let noTeam = AlertRequest(flowID: "f", processPath: "/bin/x", processCodeID: "a.b", remoteAddress: "198.51.100.1", remotePort: 1)
        #expect(AlertPresentation.codeText(for: noTeam) == "a.b, no developer team")
    }
}
