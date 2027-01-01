import Foundation
import PolicyCore
import Testing

/// What the lists the app ships (`blocklists/`) cover: each must reach the hosts its service sends to today.
struct BuiltInListsTests {
    private var listsFolder: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("blocklists")
    }

    private func blocks(_ host: String, list: String) throws -> Bool {
        let names = Set(try BlocklistParser.parse(Data(contentsOf: listsFolder.appendingPathComponent(list + ".txt"))).domains)
        let labels = host.split(separator: ".")
        return labels.indices.contains { names.contains(labels[$0...].joined(separator: ".")) }
    }

    @Test(
        "a shipped list reaches the hosts its service sends to",
        arguments: [
            ("crash-reporting", "o4500.ingest.sentry.io"), ("crash-reporting", "o4500.ingest.us.sentry.io"),
            ("crash-reporting", "o4500.ingest.de.sentry.io"), ("microsoft", "dc.applicationinsights.azure.com"),
            ("microsoft", "westeurope-1.in.applicationinsights.azure.com")
        ])
    func shippedListReachesTheHost(list: String, host: String) throws {
        #expect(try blocks(host, list: list))
    }
}
