import PolicyCore
import Testing
@testable import OpenConnectionKit

/// Which lifetimes the alert offers and why one is greyed.
extension AlertRuleBuilderTests {
    @Test("the alert offers only options that have a token")
    func alertOffersOnlyOptionsThatHaveAToken() {
        let all = AlertRuleBuilder.lifetimes(for: sampleRequest())
        #expect(all == LifetimeOption.alertOptions)
        let none = AlertRuleBuilder.lifetimes(for: sampleRequest(instance: nil, session: nil, boot: nil))
        #expect(none == LifetimeOption.alertOptions.filter { ![.untilQuit, .untilLogout, .untilRestart].contains($0) })
        #expect(AlertRuleBuilder.lifetimeGroups(for: sampleRequest()).count == 4)
    }

    @Test("greyed options give a reason")
    func greyedOptionsGiveAReason() {
        #expect(AlertRuleBuilder.disabledReason(.forever, for: sampleRequest(), rulesEditable: false, sessionUserID: 501) != nil)
        #expect(AlertRuleBuilder.disabledReason(.forever, for: sampleRequest(), rulesEditable: true, sessionUserID: 501) == nil)
        #expect(AlertRuleBuilder.disabledReason(.duration(60), for: sampleRequest(), rulesEditable: false, sessionUserID: 501) == nil)
    }
}
