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

    /// A backup with one profile read "1 profiles". The counts stand after their nouns, so every number fits.
    @Test("what a backup holds reads right for one of each", arguments: ["en", "de"])
    func whatABackupHoldsReadsRightForOneOfEach(language: String) throws {
        let lookup = try ShippedCatalogue.cached().lookup(language: language)
        let text = String(format: lookup.text("%lld of %lld rules can be restored. Profiles: %lld. Rule groups: %lld. Blocklists: %lld."), 1, 1, 1, 1, 1)
        #expect(
            text
                == (language == "en"
                    ? "Rules that can be restored: 1 of 1. Profiles: 1. Rule groups: 1. Blocklists: 1."
                    : "Wiederherstellbare Regeln: 1 von 1. Profile: 1. Regelgruppen: 1. Blocklisten: 1."))
    }

    @Test("without a catalogue the key is filled in")
    func withoutACatalogueTheKeyIsFilledIn() {
        #expect(tr("%lld things", count: 4) == "4 things")
        #expect(tr("Hello %@, %lld", "x", 2) == "Hello x, 2")
        #expect(tr("Plain") == "Plain")
    }
}
