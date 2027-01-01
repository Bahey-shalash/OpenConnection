import Testing

@testable import OpenConnectionCLI

/// What people paste is refused with the words that would work.
@Suite struct PastedAddressTests {
    @Test(
        "a web address and a wildcard are answered with the name to write",
        arguments: [
            (["rule", "add", "deny", "https://Example.com/path?q=1"], "write the name alone: example.com"),
            (["rule", "add", "deny", "*.example.com"], "write example.com --subdomains"),
            (["propose-rule", "deny", "*.example.com"], "write example.com --subdomains"),
            (["explain", "https://example.com/"], "write the name alone: example.com"), (["explain", "*.example.com"], "write example.com")
        ])
    func saysWhatToWrite(arguments: [String], hint: String) async {
        let service = FakeService(configuration: sampleConfiguration())
        let run = await invoke(arguments, service: service)
        #expect(run.status == 2 && run.err.contains(hint), "\(run.err)")
    }
}
