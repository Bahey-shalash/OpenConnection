import Foundation
import Observation

/// A value worked out from observed properties, kept until one of them changes.
///
/// A computed property of a model runs again for every view that reads it and every time that view is laid out. For a list made from a
/// thousand connections that was most of what an open window cost. This works the value out once per change. A view that reads a kept value is
/// told when it changes, as if it had read the properties itself. `Key` holds what the work depends on that nobody observes.
@MainActor final class Kept<Key: Equatable, Value> {
    /// Readers observe this, because on a second read none of the properties behind the value are touched.
    @Observable final class Changes { var count = 0 }

    private let changes = Changes()
    private var key: Key?
    private var value: Value?
    private var isStale = true
    /// How often the value was worked out. For tests.
    private(set) var timesWorkedOut = 0

    func value(for key: Key, _ work: () -> Value) -> Value {
        _ = changes.count
        if !isStale, self.key == key, let value { return value }
        timesWorkedOut += 1
        self.key = key
        isStale = false
        let new = withObservationTracking(work) { [weak self] in
            // The models are written on the main actor only, and this is called while the property is being written.
            MainActor.assumeIsolated { self?.forget() }
        }
        value = new
        return new
    }
    /// Lets go of the value, which is worked out again for the next reader. An outdated value goes at once: no page may ask for a long time.
    func forget() {
        guard !isStale else { return }
        isStale = true
        value = nil
        changes.count += 1
    }
}

extension Kept where Key == Bool {
    /// For work that depends on observed properties alone.
    func value(_ work: () -> Value) -> Value { value(for: true, work) }
}
