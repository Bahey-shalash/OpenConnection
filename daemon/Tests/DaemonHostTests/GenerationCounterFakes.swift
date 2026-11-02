import Foundation
import Synchronization

@testable import DaemonHost

/// A generation value kept in memory.
final class InMemoryGenerationBackend: GenerationValueBackend {
    private let value: Mutex<Data?>
    init(_ value: Data? = nil) { self.value = Mutex(value) }
    func read() throws -> Data? { value.withLock { $0 } }
    func write(_ data: Data) throws { value.withLock { $0 = data } }
}
