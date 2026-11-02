import PolicyCore

// The only `@unchecked Sendable` conformance of this module (DIP-SUB-04, FR-24). Everything else is checked by the compiler: the
// store is immutable state behind a lock, the updater is an actor, and the rest are value types. A new entry needs a reason a
// reviewer can check.

/// `RuleImportStrategy` is owned by PolicyCore, which does not declare it `Sendable`. Safe: it is a `String` enum with three cases
/// and no payload, so every value is immutable and can cross any isolation boundary. The conformance goes away when PolicyCore
/// declares it (DIP-SUB-04).
extension RuleImportStrategy: @retroactive @unchecked Sendable {}
