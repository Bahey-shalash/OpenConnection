import Foundation
import HTTPTransport
import PortsTestSupport
import Testing

@testable import OpenConnectionUpdater

/// A cancelled check is not a failed one: recording it as failed would bring the next one forward to the retry interval.
extension UpdateControllerTests {
    private func expectNothingRecorded() {
        #expect(store.load().lastCheck == nil)
        #expect(!store.load().lastCheckFailed)
    }

    @Test("a cancelled feed request is not recorded as a failed check")
    func cancelledRequestIsNotRecorded() async throws {
        net.set(feedURL, .failure(.cancelled))
        let c = try controller()
        #expect(await thrown { try await c.checkForUpdate() } is CancellationError)
        expectNothingRecorded()
    }

    @Test("a check whose task was cancelled is not recorded as failed, whatever the request reported")
    func cancelledTaskIsNotRecorded() async throws {
        net.respond { _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return .failure(.transport("connection lost"))
        }
        let c = try controller()
        let task = Task { () -> Bool in await thrown { try await c.checkForUpdate() } != nil }
        #expect(await task.value)
        expectNothingRecorded()
    }
}
