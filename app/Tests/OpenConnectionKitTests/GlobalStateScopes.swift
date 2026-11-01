import Testing
import TrafficStats
@testable import OpenConnectionKit

/// Runs a test, or every test of a suite, with the public suffix list installed for that test alone (or with none).
///
/// `RegistrableDomain` keeps one list for the process, and Swift Testing runs suites side by side. The list a test needs is therefore a
/// task-local value (`RegistrableDomain.scoped`): it follows the test and the tasks the test starts, and no other test sees it. A test that
/// asks for a registrable domain without one of these traits reads the process's list, which is none.
///
///     @Suite(.publicSuffixList) @MainActor struct AlertCoordinatorTests { ... }
struct PublicSuffixListTrait: TestTrait, SuiteTrait, TestScoping {
    let list: PublicSuffixList?
    var isRecursive: Bool { true }
    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        try await RegistrableDomain.$scoped.withValue(RegistrableDomain.Scope(list: list)) { try await function() }
    }
}
extension Trait where Self == PublicSuffixListTrait {
    /// The pinned Public Suffix List, as the app finds it, for the test.
    static var publicSuffixList: Self { Self(list: PublicSuffixList.bundled) }
    /// No list, whatever else is installed in the process, for the test.
    static var noPublicSuffixList: Self { Self(list: nil) }
}
