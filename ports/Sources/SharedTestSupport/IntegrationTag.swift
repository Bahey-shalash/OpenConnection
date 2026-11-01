import Testing

extension Tag {
    /// Marks a test or suite that needs the real machine: Security and code signing, kernel calls, Endpoint Security, real XPC,
    /// child processes, `swiftc`, or the real file system and clock behind a port. See docs/standards/testing.md.
    ///
    /// A suite that carries it is named `...IntegrationTests`, so `swift test --skip IntegrationTests` runs the unit suites alone
    /// and `--filter IntegrationTests` runs only these.
    @Tag public static var integration: Self
}
