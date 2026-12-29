import Foundation
import PolicyCore
import Testing

@testable import OpenConnectionKit

/// The question of the alert in words: who, where to, how often, and until when the answer counts.
extension AlertPresentationTests {
    @Test("the program's further attempts are counted, one attempt is not", .shippedCatalogue())
    func programsFurtherAttemptsAreCountedOneAttemptIsNot() {
        var request = sampleRequest()
        #expect(AlertPresentation.attemptsText(for: request) == nil)
        request.attempts = 1
        #expect(AlertPresentation.attemptsText(for: request) == nil)
        request.attempts = 12
        #expect(AlertPresentation.attemptsText(for: request) == "Asked 12 times")
    }

    @Test("the server's line names the address, the port and the local network")
    func serversLineNamesTheAddressThePortAndTheLocalNetwork() {
        #expect(AlertPresentation.requestText(for: sampleRequest()) == "wants to connect to")
        #expect(AlertPresentation.destinationDetail(for: sampleRequest()) == "203.0.113.7 · port 443 TCP")
        #expect(AlertPresentation.destinationDetail(for: sampleRequest(host: nil, local: true)) == "port 443 TCP · local network", "the address stands above")
        let incoming = AlertRequest(flowID: "f", processPath: "/bin/x", remoteAddress: "198.51.100.1", remotePort: nil, transport: .icmp, direction: .incoming)
        #expect(AlertPresentation.requestText(for: incoming) == "wants to accept a connection from")
        #expect(AlertPresentation.destinationDetail(for: incoming) == "ICMP")
    }

    @Test("a bare address shows the name it was looked up by, unless it has too many or a confirmed one")
    func bareAddressShowsTheNameItWasLookedUpBy() {
        func detail(_ names: [String], host: String? = nil) -> String {
            var request = sampleRequest(host: host)
            request.suspectedHostnames = names
            return AlertPresentation.destinationDetail(for: request)
        }
        #expect(detail(["time.example.com"]) == "probably time.example.com · port 443 TCP")
        #expect(detail(["a.example", "b.example"]).hasPrefix("probably a.example or b.example · "))
        #expect(detail(["a.example", "b.example", "c.example", "d.example"]) == "port 443 TCP")
        #expect(detail(["other.example"], host: "files.example.org") == "203.0.113.7 · port 443 TCP")
    }

    private func expiry(_ lifetime: LifetimeOption, at time: String, language: String = "en_GB") throws -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Zurich"))
        let now = try Date(time, strategy: .iso8601)
        return AlertPresentation.expiryText(lifetime, processName: "curl", now: now, calendar: calendar, locale: Locale(identifier: language))
    }

    @Test("a duration says when it ends: a time today or tomorrow, else the day", .shippedCatalogue())
    func durationSaysWhenItEnds() throws {
        // 14:50 in Zurich.
        let afternoon = "2026-12-29T13:50:00Z"
        #expect(try expiry(.duration(LifetimeDuration.oneMinute), at: afternoon) == "Ends today at 14:51.")
        #expect(try expiry(.duration(LifetimeDuration.twoHours), at: afternoon) == "Ends today at 16:50.")
        #expect(try expiry(.duration(LifetimeDuration.oneDay), at: afternoon) == "Ends tomorrow at 14:50.")
        #expect(try expiry(.duration(LifetimeDuration.sevenDays), at: afternoon) == "Ends on 5 January 2027 at 14:50.", "another year is named")
        #expect(try expiry(.duration(LifetimeDuration.sevenDays), at: "2026-06-01T12:00:00Z") == "Ends on 8 June at 14:00.")
        #expect(try expiry(.duration(LifetimeDuration.tenMinutes), at: "2026-06-01T21:55:00Z") == "Ends tomorrow at 00:05.", "ten minutes over midnight")
    }

    @Test("the other lifetimes say what ends them", .shippedCatalogue())
    func otherLifetimesSayWhatEndsThem() throws {
        let now = "2026-12-29T13:50:00Z"
        #expect(try expiry(.untilQuit, at: now) == "Ends when curl quits.")
        #expect(try expiry(.untilLogout, at: now) == "Ends when you log out.")
        #expect(try expiry(.untilRestart, at: now) == "Ends when the Mac restarts.")
        #expect(try expiry(.forever, at: now) == "Does not expire. You can change it under Rules.")
        #expect(try expiry(.once, at: now) == "Only this time. No rule is saved, so the app asks again.")
    }

    @Test("the question reads as German", .shippedCatalogue("de"))
    func questionReadsAsGerman() throws {
        var request = sampleRequest()
        request.attempts = 3
        #expect(AlertPresentation.attemptsText(for: request) == "3-mal gefragt")
        #expect(try expiry(.duration(LifetimeDuration.sevenDays), at: "2026-06-01T12:00:00Z", language: "de_CH") == "Endet am 8. Juni um 14:00.")
    }
}
