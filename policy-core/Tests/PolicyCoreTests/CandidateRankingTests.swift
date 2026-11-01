import Foundation
import Testing
@testable import PolicyCore

/// `CandidateRanking.credit`, the one credit walk the engine and `DNSBlockMatcher` share (BUG-CORE-02, SRP-CORE-01). Candidates
/// here are plain list positions, so each case states the ranking it assumes.
struct CandidateRankingTests {
    struct Hit {
        let position: Int
        let kind: DestinationKind
        let suffix: Int
    }

    private func credit(
        ordinary: [Int], hits: [Hit] = [], outranks: Set<[Int]> = [], replaces: Set<[Int]> = []
    ) -> (winners: [Int], outcomes: [Int]) {
        enum Candidate {
            case ordinary(Int)
            case hit(Hit)
            var position: Int {
                switch self {
                case .ordinary(let position): position
                case .hit(let hit): hit.position
                }
            }
        }
        let result = CandidateRanking.credit(
            ordinary: ordinary.map(Candidate.ordinary), blocklist: hits.map(Candidate.hit), position: \.position,
            strength: { candidate in
                guard case .hit(let hit) = candidate else { return CandidateRanking.HitStrength(.any, suffixLength: 0) }
                return CandidateRanking.HitStrength(hit.kind, suffixLength: hit.suffix)
            },
            outranks: { outranks.contains([$0.position, $1.position]) }, replaces: { replaces.contains([$0.position, $1.position]) })
        return (result.winners.map(\.position), result.outcomes.map(\.position))
    }

    @Test("an ordinary candidate outranked for certain is dropped and ties credit list order")
    func anOrdinaryCandidateOutrankedForCertainIsDroppedAndTiesCreditListOrder() {
        #expect(credit(ordinary: [3, 1, 2], outranks: [[1, 2]]).outcomes == [1, 3])
        #expect(credit(ordinary: [3, 1, 2], outranks: [[1, 2]]).winners == [3, 1])
    }

    @Test("address hits beat host hits beat domain hits and the longest suffix wins")
    func addressHitsBeatHostHitsBeatDomainHitsAndTheLongestSuffixWins() {
        let hits = [Hit(position: 0, kind: .domain, suffix: 7), Hit(position: 1, kind: .domain, suffix: 11), Hit(position: 2, kind: .host, suffix: 0)]
        #expect(credit(ordinary: [], hits: hits).outcomes == [2])
        #expect(credit(ordinary: [], hits: Array(hits.prefix(2))).outcomes == [1])
        #expect(credit(ordinary: [], hits: hits + [Hit(position: 3, kind: .cidr, suffix: 0), Hit(position: 4, kind: .ip, suffix: 0)]).outcomes == [3, 4])
    }

    @Test("the gateway decides whether a hit replaces each winner")
    func theGatewayDecidesWhetherAHitReplacesEachWinner() {
        let hit = [Hit(position: 9, kind: .domain, suffix: 5)]
        #expect(credit(ordinary: [4], hits: hit).outcomes == [4])
        #expect(credit(ordinary: [4], hits: hit, replaces: [[4, 9]]).outcomes == [9])
        // One hit replacing two winners is credited once.
        #expect(credit(ordinary: [4, 6], hits: hit, replaces: [[4, 9], [6, 9]]).outcomes == [9])
        #expect(credit(ordinary: [4, 6], hits: hit, replaces: [[6, 9]]).outcomes == [4, 9])
    }

    @Test("no candidates credit nothing")
    func noCandidatesCreditNothing() {
        #expect(credit(ordinary: []).outcomes == [])
    }

    @Test("the gateway answers by the hits kind")
    func theGatewayAnswersByTheHitsKind() throws {
        let compiled = try PolicyValidator.validate(Policy(rules: []))
        let ranking = CandidateRanking(compiled: compiled)
        // A name rule at priority 0 gives way to a blocklist hit; a higher priority or an address destination keeps its verdict (F23).
        let name = Rule(id: "n", action: .allow, destination: Destination(.domain, "example.com"))
        let raised = Rule(id: "p", action: .allow, priority: 5, destination: Destination(.domain, "example.com"))
        let address = Rule(id: "a", action: .allow, destination: Destination(.ip, "203.0.113.9"))
        #expect(try ranking.blocklistHitReplaces(name, hitKind: .domain))
        #expect(!(try ranking.blocklistHitReplaces(raised, hitKind: .domain)))
        #expect(!(try ranking.blocklistHitReplaces(address, hitKind: .host)))
    }
}
