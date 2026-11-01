import OpenConnectionUpdater

// The only `@unchecked Sendable` conformance of this module (DIP-MDL-04, FR-24), and it has no `nonisolated(unsafe)` beside it. Everything else
// is checked by the compiler: state shared between threads sits behind a `Mutex` or on the main actor. A new entry needs the same as this
// one: a reason a reviewer can check.

/// The updater package's controller. It is not marked Sendable, so `PackageUpdater` holds it through this. Safe: every stored property of
/// `UpdateController` is a `let` set in `init`, it keeps its state in the store it was given, whose writes are atomic, and its only caller
/// is `UpdateModel` on the main actor.
struct UpdateControllerReference: @unchecked Sendable {
    let controller: UpdateController
}
