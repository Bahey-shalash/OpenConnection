import Testing

@testable import OpenConnectionKit

/// Counted text in the shipped catalogue: English corrects "1 connections", German has its own forms, and without a catalogue the key is filled in.
extension CatalogueTests {
    @Test("English counted text corrects a one-connection style text", .shippedCatalogue())
    func englishCountedTextCorrectsAOneConnectionStyleText() {
        #expect(tr("%lld connections", count: 1) == "1 connection")
        #expect(tr("%lld connections", count: 0) == "0 connections")
        #expect(tr("%lld connections", count: 2) == "2 connections")
        #expect(tr("Cancelled %lld connection attempts by %@.", count: 3, "curl") == "Cancelled 3 connection attempts by curl.")
        #expect(tr(count: 1, one: "1 entry", other: "%@ entries") == "1 entry")
    }

    @Test("German counted text uses the German forms", .shippedCatalogue("de"))
    func germanCountedTextUsesTheGermanForms() {
        #expect(tr("%lld connections", count: 1) == "1 Verbindung")
        #expect(tr("%lld connections", count: 5) == "5 Verbindungen")
    }

    @Test("without a catalogue the key is filled in")
    func withoutACatalogueTheKeyIsFilledIn() {
        #expect(tr("%lld things", count: 4) == "4 things")
        #expect(tr("Hello %@, %lld", "x", 2) == "Hello x, 2")
        #expect(tr("Plain") == "Plain")
    }
}
