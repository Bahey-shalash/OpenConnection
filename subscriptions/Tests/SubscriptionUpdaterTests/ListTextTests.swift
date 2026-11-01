import Testing

@testable import SubscriptionUpdater

/// How list text is split into lines (BUG-SUB-02).
struct ListTextTests {
    @Test("lines are split on LF, CRLF and CR and empty lines are kept")
    func splitLinesOnEverySeparator() {
        #expect(ListText.splitLines("a\r\nb\r\n\r\nc") == ["a", "b", "", "c"])
        #expect(ListText.splitLines("a\n\rb") == ["a", "", "b"])
    }
}
