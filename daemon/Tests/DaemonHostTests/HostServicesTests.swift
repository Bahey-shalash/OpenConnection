import Synchronization
import Testing

@testable import DaemonHost

struct HostServicesTests {
    private final class Journal: Sendable {
        private let lines = Mutex<[String]>([])
        func add(_ line: String) { lines.withLock { $0.append(line) } }
        var all: [String] { lines.withLock { $0 } }
    }

    private struct Recording: HostService {
        let name: String
        let journal: Journal
        func start() async { journal.add("start \(name)") }
        func stop() async { journal.add("stop \(name)") }
    }

    /// The services start and stop in the order they were registered, and parts are found by their type.
    @Test("services start and stop in registration order and parts are found by type")
    func servicesStartAndStopInRegistrationOrderAndPartsAreFoundByType() async {
        let journal = Journal()
        var services = HostServices()
        services.register(Recording(name: "ticker", journal: journal))
        services.provide(7)
        #expect(services.part(Int.self) == 7)
        #expect(services.part(String.self) == nil)
        #expect(services.part(Recording.self) != nil)
        await services.startAll()
        await services.stopAll()
        #expect(journal.all == ["start ticker", "stop ticker"])
    }
}
