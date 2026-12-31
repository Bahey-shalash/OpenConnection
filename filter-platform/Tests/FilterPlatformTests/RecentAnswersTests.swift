import Foundation
import PolicyWire
import Testing

@testable import FilterPlatform

/// The lookups kept for a service that starts anew: how many, in which order, and how old they say they are.
struct RecentAnswersTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func answer(_ host: String, id: UInt8 = 1, by program: UInt8 = 7, address: UInt8 = 9, padding: Int = 0) -> DNSObservationEnvelope {
        var query = DNS.query(host)
        query[query.startIndex + 1] = id
        return DNSObservationEnvelope(
            appAuditToken: Data(repeating: program, count: 32), query: query,
            response: DNS.response(to: query, answers: [DNS.a(host, address)]) + Data(count: padding),
            resolverHost: "192.0.2.53", resolverPort: 53, resolverTransport: .udp)
    }

    @Test("each answer says how old it is, and never less than nothing")
    func ages() {
        let answers = RecentAnswers()
        answers.keep(answer("a.example"), at: start)
        answers.keep(answer("b.example"), at: start.addingTimeInterval(40))
        #expect(answers.all(at: start.addingTimeInterval(60)).map(\.secondsAgo) == [60, 20])
        #expect(answers.all(at: start).map(\.secondsAgo) == [0, 0], "the clock was set back")
    }

    @Test("a repeated lookup takes the place of the one before, and another program's does not")
    func repeats() {
        let answers = RecentAnswers()
        answers.keep(answer("a.example", id: 1), at: start)
        answers.keep(answer("b.example"), at: start)
        answers.keep(answer("a.example", id: 2, address: 10), at: start)
        answers.keep(answer("a.example", id: 3, by: 8), at: start)
        let kept = answers.all(at: start)
        #expect(kept.map(\.response) == [answer("b.example"), answer("a.example", id: 2, address: 10), answer("a.example", id: 3, by: 8)].map(\.response))
    }

    @Test("the oldest go when there are too many or they are too long")
    func limits() {
        let answers = RecentAnswers()
        for i in 0..<(RecentAnswers.maximumCount + 5) { answers.keep(answer("s\(i).example"), at: start) }
        #expect(answers.all(at: start).map(\.query) == (5..<(RecentAnswers.maximumCount + 5)).map { answer("s\($0).example").query })
        answers.keep(answer("huge.example", padding: RecentAnswers.maximumBytes), at: start)
        #expect(answers.all(at: start).count == RecentAnswers.maximumCount, "one that would push out all others is not kept")
        for i in 0..<4 { answers.keep(answer("l\(i).example", padding: RecentAnswers.maximumBytes / 3), at: start) }
        #expect(answers.all(at: start).map(\.query) == [2, 3].map { answer("l\($0).example").query })
    }
}
