import Foundation
import PolicyCore
import PolicyWire

/// The agent call that explains a decision. A read for the caller's own user; the rules come from the coordinator, which enforces them.
struct AgentExplainCalls: Sendable {
    let authority: AgentAuthority
    let coordinator: PolicyCoordinator

    func explain(_ payload: Data) async throws -> Data {
        let request = try AgentPayload.decode(ExplainRequest.self, payload)
        let configuration = try available(authority.configuration)
        guard (request.host ?? "").utf8.count <= 254, (request.address ?? "").utf8.count <= 64, (request.process?.path ?? "").utf8.count <= 4096 else {
            throw ServiceReplyError.invalid("Name, address or path too long")
        }
        if let address = request.address, !PolicyValidator.isValid(Destination(.ip, address)) { throw ServiceReplyError.invalid("Not an IP address") }
        var flow = Flow(
            id: "explain", process: request.process ?? ProcessIdentity(path: ""), userID: authority.principal.userID, direction: request.direction ?? .outgoing,
            transport: request.transport, remoteAddress: request.address ?? "", remotePort: request.port, verifiedHostnames: request.host.map { [$0] },
            timestamp: coordinator.currentTime)
        if flow.direction == .incoming { flow.localPort = request.port }
        // No process runs, but the stages that let macOS's programs through judge a process instance.
        flow.process.instanceID = "explain"
        flow.loginSessionID = authority.principal.sessionID
        flow.bootID = BootIdentity.current()
        // The state before the answer names the revision; a change in between makes the answer newer than it says, never older.
        let state = await configuration.explainedState()
        let answer = await coordinator.explain(flow, isAppleProgram: request.isAppleProgram ?? false, dnsBlockingEnabled: state.blocksNames)
        return try AgentPayload.encode(
            ExplainReply(
                revision: state.revision, activeProfileID: state.activeProfileID, mode: state.mode, lookup: answer.lookup, connection: answer.connection,
                connectionOtherwise: answer.connectionOtherwise, matching: answer.matching, exceptions: answer.exceptions,
                addressRulesChecked: request.address != nil))
    }
}
