import Foundation
import PolicyService
import PolicyWire
import ProcessIdentityBoundary
import SharedTestSupport
import Testing

@testable import DaemonHost

/// The started host (`DaemonRuntime.start` to `stop`) with real XPC, over anonymous listeners that admit the test process through the
/// live code-signing adapter. The topics are in the extensions: `+Lifecycle`, `+NetworkDiscovery`, `+Subscriptions`, `+Statistics`,
/// `+Liveness`, `+Geolocation` and `+DNSTelemetry`. What `prepare` alone does is in `DaemonRuntimeTests`.
@Suite(.tags(.integration))
struct DaemonRuntimeIntegrationTests {
    let scratch = ScratchFolder("daemon-runtime-integration")

    /// Anonymous listeners for both roles, pinned to the code directory hash of this test process.
    func overrideListeners() throws -> ListenerOverride {
        let token = try AuditProcessIdentity.currentProcessAuditToken()
        let pin = try PeerCodePin.codeDirectoryHash(#require(AuditProcessIdentity.resolveTrustedAuditToken(token).codeDirectoryHash))
        return ListenerOverride(agent: NSXPCListener.anonymous(), provider: NSXPCListener.anonymous(), agentPin: pin, providerPin: pin)
    }

    func connection(
        _ endpoint: NSXPCListenerEndpoint, _ pin: PeerCodePin, _ type: Protocol, receiver: (any AgentChangeReceiver)? = nil
    ) -> NSXPCConnection {
        let connection = NSXPCConnection(listenerEndpoint: endpoint)
        connection.setCodeSigningRequirement(pin.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: type)
        if let receiver {
            connection.exportedInterface = NSXPCInterface(with: AgentChangeReceiver.self)
            connection.exportedObject = receiver
        }
        connection.resume()
        return connection
    }

    func agentCall<T: Decodable>(
        _ type: T.Type, _ connection: NSXPCConnection, _ send: (any AgentRPC, @escaping @Sendable (Data?, String?) -> Void) -> Void
    ) async throws -> T {
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ continuation.resume(throwing: $0) }) as? AgentRPC else {
                return continuation.resume(throwing: ServiceReplyError.unavailable)
            }
            send(proxy) { data, error in
                if let data { continuation.resume(returning: data) } else { continuation.resume(throwing: ServiceReplyError(wire: error ?? "none")) }
            }
        }
        return try WireCoding.decoder.decode(type, from: data)
    }
}
