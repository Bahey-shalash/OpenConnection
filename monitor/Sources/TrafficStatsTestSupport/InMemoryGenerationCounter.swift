import Synchronization
import TrafficStats

/// A generation counter kept in memory, for tests that run the traffic store without a counter file.
public final class InMemoryGenerationCounter: GenerationCounterStore {
    private let value: Mutex<UInt64?>
    public init(_ initial: UInt64? = nil) { value = Mutex(initial) }
    public func load() throws -> UInt64? { value.withLock { $0 } }
    public func store(_ generation: UInt64) throws { value.withLock { $0 = generation } }
}
