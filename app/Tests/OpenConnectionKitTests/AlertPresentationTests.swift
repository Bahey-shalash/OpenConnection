import PolicyCore
import TrafficStats
import XCTest
@testable import OpenConnectionKit

/// What the connection alert shows that depends on the request and the queue: the scope rows and their limits, the warnings, the countdown
/// sentence and the count of waiting alerts.
@MainActor final class AlertPresentationTests: XCTestCase {
    override func setUp() async throws { RegistrableDomain.use(PublicSuffixList.bundled) }
    override func tearDown() async throws { RegistrableDomain.use(nil) }

    func testTheScopeRowsStopAtFiveAndTheRevealedOnesAtEightAndHideTheAdvancedVariants() {
        let request = sampleRequest(host: "www.example.org", port: 80, local: true)
        let all = AlertRuleBuilder.tokens(for: request)
        XCTAssertEqual(all.count, 7)
        let shown = AlertPresentation.tokens(for: request, revealed: false)
        XCTAssertEqual(shown.count, AlertPresentation.tokenLimit)
        XCTAssertTrue(shown.allSatisfy { !$0.advanced })
        let revealed = AlertPresentation.tokens(for: request, revealed: true)
        XCTAssertEqual(revealed.count, 7, "the advanced variants show once D is pressed")
        XCTAssertEqual(revealed.filter(\.advanced).count, 1)
        XCTAssertEqual(all.filter { !$0.advanced }.count, 6, "six rows show without D, and the limit keeps five")
        XCTAssertLessThanOrEqual(revealed.count, AlertPresentation.revealedTokenLimit)
        XCTAssertEqual([AlertPresentation.tokenLimit, AlertPresentation.revealedTokenLimit], [5, 8])
    }

    func testTheCountOfWaitingAlertsReadsAsEnglishForOneAndMany() throws {
        try useShippedCatalogue()
        XCTAssertEqual(AlertPresentation.pendingSubtitle(count: 0), "No pending connections")
        XCTAssertEqual(AlertPresentation.pendingSubtitle(count: 1), "1 pending connection")
        XCTAssertEqual(AlertPresentation.pendingSubtitle(count: 3), "3 pending connections")
        XCTAssertEqual(AlertPresentation.pendingBadgeHelp(count: 1), "1 pending connection. Click to open.")
        XCTAssertEqual(AlertPresentation.pendingBadgeHelp(count: 2), "2 pending connections. Click to open.")
        XCTAssertEqual(AlertPresentation.pendingBadgeLabel(count: 1), "1 pending connection alert")
        XCTAssertEqual(AlertPresentation.pendingBadgeLabel(count: 4), "4 pending connection alerts")
    }
    func testTheCountOfWaitingAlertsReadsAsGermanForOneAndMany() throws {
        try useShippedCatalogue(language: "de")
        XCTAssertEqual(AlertPresentation.pendingBadgeLabel(count: 1), "1 wartende Verbindungsmeldung")
        XCTAssertEqual(AlertPresentation.pendingSubtitle(count: 2), "2 wartende Verbindungen")
    }

    func testTheCountdownSentenceNamesTheActionAndAgreesWithOneSecond() throws {
        try useShippedCatalogue()
        XCTAssertEqual(AlertPresentation.countdownText(.allow, seconds: 12), "Automatically allowed in 12 seconds")
        XCTAssertEqual(AlertPresentation.countdownText(.deny, seconds: 1), "Automatically denied in 1 second")
        XCTAssertEqual(AlertPresentation.countdownText(.cancel, seconds: 30), "Automatically cancelled in 30 seconds")
    }
    func testAProgramThatFailedItsIdentityCheckIsAlwaysDeniedByTheCountdown() {
        var request = sampleRequest()
        XCTAssertEqual(AlertPresentation.automaticAction(for: request, configured: .allow), .allow)
        XCTAssertEqual(AlertPresentation.automaticAction(for: request, configured: .cancel), .cancel)
        request = AlertRequest(
            flowID: "f", processPath: "/bin/x", remoteAddress: "198.51.100.1", remotePort: 1, signatureIssue: SignatureIssue(kind: .suspicious, detail: "bad"))
        XCTAssertEqual(AlertPresentation.automaticAction(for: request, configured: .allow), .deny)
    }

    func testTheWarningsNameEachUnusualThing() {
        let plain = sampleRequest()
        XCTAssertEqual(AlertPresentation.warnings(for: plain), [])
        XCTAssertEqual(AlertPresentation.warningsTitle(count: 0), "Warnings")
        XCTAssertEqual(AlertPresentation.warningsTitle(count: 2), "Warnings (2)")
        let unusual = AlertRequest(
            flowID: "f", processPath: "/bin/x", remoteAddress: "198.51.100.1", remotePort: 1, verifiedHostnames: ["xn--e1afmkfd.example"],
            evidenceUnresolved: true, limitations: ["A tied once-rule cannot be consumed without a unique selected rule"], askRuleID: "r1")
        let warnings = AlertPresentation.warnings(for: unusual)
        XCTAssertEqual(warnings.count, 3)
        XCTAssertEqual(
            warnings[0],
            "Rules disagree or evidence is incomplete for this connection, so the policy asks you. "
                + "A tied once-rule cannot be consumed without a unique selected rule"
        )
        XCTAssertEqual(warnings[1], "This alert is shown because an Ask rule matches the connection.")
        XCTAssertEqual(warnings[2], "xn--e1afmkfd.example is an internationalized name. Check the spelling carefully.")
        let claims = AlertRequest(flowID: "f", processPath: "/bin/x", remoteAddress: "198.51.100.1", remotePort: 1, assertedHostname: "evil.example")
        XCTAssertEqual(
            AlertPresentation.warnings(for: claims),
            ["The application claims the name evil.example, but no DNS lookup confirms it. The address is shown instead."])
        let noNote = AlertRequest(flowID: "f", processPath: "/bin/x", remoteAddress: "198.51.100.1", remotePort: 1, evidenceUnresolved: true)
        XCTAssertEqual(
            AlertPresentation.warnings(for: noNote),
            ["Rules disagree or evidence is incomplete for this connection, so the policy asks you. "], "the sentence keeps its trailing space without a note")
    }

    func testTheRowsOfTheDetailsTab() {
        let request = sampleRequest(local: true)
        XCTAssertEqual(AlertPresentation.addressText(for: request), "203.0.113.7 (local network)")
        XCTAssertEqual(AlertPresentation.addressText(for: sampleRequest()), "203.0.113.7")
        XCTAssertEqual(AlertPresentation.connectionText(for: sampleRequest()), "TCP · outgoing · port 443")
        XCTAssertEqual(AlertPresentation.connectionText(for: sampleRequest(port: nil)), "TCP · outgoing · port unknown")
        XCTAssertEqual(AlertPresentation.codeText(for: sampleRequest()), "Signed by team ABCDE12345, com.example.curl")
        let bare = AlertRequest(flowID: "f", processPath: "/bin/x", remoteAddress: "198.51.100.1", remotePort: 1)
        XCTAssertEqual(AlertPresentation.codeText(for: bare), "No code identity. A path rule will be made.")
        let noTeam = AlertRequest(flowID: "f", processPath: "/bin/x", processCodeID: "a.b", remoteAddress: "198.51.100.1", remotePort: 1)
        XCTAssertEqual(AlertPresentation.codeText(for: noTeam), "a.b, no developer team")
    }

    // MARK: the core's notes

    private var coreSources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("clone/Sources/PolicyCore", isDirectory: true)
    }
    /// The text of every string literal inside each `limitations.append(...)` call, the pieces of a `+` joined in one.
    private func limitationNotes(in file: String) throws -> [String] {
        let text = try String(contentsOf: coreSources.appendingPathComponent(file), encoding: .utf8)
        var notes: [String] = []
        var rest = text[...]
        while let call = rest.range(of: "limitations.append(") {
            rest = rest[call.upperBound...]
            var depth = 1
            var inString = false
            var literal = ""
            var literals: [String] = []
            var index = rest.startIndex
            while index < rest.endIndex, depth > 0 {
                let c = rest[index]
                if inString {
                    if c == "\"" {
                        inString = false
                        literals.append(literal)
                        literal = ""
                    } else {
                        literal.append(c)
                    }
                } else if c == "\"" {
                    inString = true
                } else if c == "(" {
                    depth += 1
                } else if c == ")" {
                    depth -= 1
                }
                index = rest.index(after: index)
            }
            // A conditional appends one of two notes: every literal that stands alone is a note, joined pieces make one.
            notes.append(contentsOf: Self.notes(from: literals))
            rest = rest[index...]
        }
        return notes
    }
    private static func notes(from literals: [String]) -> [String] {
        // `A ... " + "... B` came out as consecutive pieces: a piece that starts in lower case or with "(" continues the one before.
        var out: [String] = []
        for piece in literals {
            if let first = piece.first, (first.isLowercase || first == "("), !out.isEmpty { out[out.count - 1] += piece } else { out.append(piece) }
        }
        return out
    }
    func testEveryNoteThePolicyCoreCanAttachHasACatalogueEntry() throws {
        let catalogue = try ShippedCatalogue.load()
        let found = try limitationNotes(in: "Verdict.swift") + limitationNotes(in: "NameEvaluation.swift")
        XCTAssertGreaterThanOrEqual(found.count, 7)
        for note in found {
            XCTAssertTrue(DecisionLimitationText.known.contains { $0 == note || $0.hasPrefix(note) }, "the table lacks the core's note: \(note)")
        }
        for note in DecisionLimitationText.known {
            XCTAssertNotNil(catalogue.text(note, language: "de"), "no German for the note: \(note)")
        }
    }
    func testANoteTheTableDoesNotKnowIsShownAsTheEngineWroteIt() {
        XCTAssertEqual(DecisionLimitationText.text("something new"), "something new")
        XCTAssertEqual(DecisionLimitationText.text(DecisionLimitationText.known[2]), DecisionLimitationText.known[2], "no catalogue, so the key shows")
    }
}
