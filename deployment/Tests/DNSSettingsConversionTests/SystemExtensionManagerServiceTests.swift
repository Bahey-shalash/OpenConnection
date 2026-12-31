import Foundation
import SystemExtensions
import Testing

@testable import DNSSettingsConversion

/// How `SystemExtensionManagerService` (Sources/DeploymentPlatform.swift) hands the system's answers on. The requests go to the test instead of
/// `OSSystemExtensionManager`: nothing here calls the system.
@MainActor
struct SystemExtensionManagerServiceTests {
    /// macOS answers on the request's own queue, not on the main one: there its password prompt would block the whole app.
    @Test("answers from another queue reach the delegate on the main queue, in order")
    func answersFromAnotherQueueReachTheDelegate() async {
        var sent: [OSSystemExtensionRequest] = []
        let service = SystemExtensionManagerService { sent.append($0) }
        let listener = Listener()
        service.delegate = listener
        let request = SystemExtensionRequest(kind: .deactivation, identifier: "com.example.filter")
        service.submit(request)
        nonisolated(unsafe) let system = sent[0]
        DispatchQueue(label: "answers").async {
            system.delegate?.requestNeedsUserApproval(system)
            system.delegate?.request(system, didFailWithError: FakeFailure(message: "no"))
        }
        var heard: [String] = []
        for await entry in listener.entries.prefix(2) { heard.append(entry) }
        #expect(heard == ["approval \(request.id)", "failed \(request.id)"])
    }

    @Test("a lookup that fails on another queue answers nil")
    func failedLookupAnswersNil() async {
        let service = SystemExtensionManagerService { request in
            nonisolated(unsafe) let system = request
            DispatchQueue(label: "answers").async { system.delegate?.request(system, didFailWithError: FakeFailure(message: "no")) }
        }
        #expect(await service.installedStates(ofExtension: "com.example.filter") == nil)
    }
}

@MainActor private final class Listener: SystemExtensionServiceDelegate {
    let entries: AsyncStream<String>
    private let write: AsyncStream<String>.Continuation

    init() { (entries, write) = AsyncStream.makeStream(of: String.self) }

    func systemExtensionNeedsUserApproval(_ request: SystemExtensionRequest) { write.yield("approval \(request.id)") }
    func systemExtension(_ request: SystemExtensionRequest, didFailWithMessage message: String) { write.yield("failed \(request.id)") }
    func systemExtension(_ request: SystemExtensionRequest, didFinishWith outcome: SystemExtensionOutcome) { write.yield("finished \(request.id)") }
    func systemExtension(_ request: SystemExtensionRequest, replacing existing: String, with replacement: String) -> ReplacementDecision { .cancel }
}
