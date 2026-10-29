import Foundation
import Synchronization
import Network
import NetworkExtension
import DNSProxyCore

// The NetworkExtension side of the DNS flows: the two flow kinds the proxy accepts, behind DNSProxyCore's flow I/O ports.

/// Closes a flow once, however many paths ask.
private final class FlowCloser: Sendable {
    private let closed = Mutex(false)
    func once(_ body: () -> Void) {
        let first = closed.withLock { closed -> Bool in
            defer { closed = true }
            return !closed
        }
        if first { body() }
    }
}

@available(macOS 15.4, *)
final class NEUDPFlowIO: DNSDatagramIO {
    /// The SDK's nw_endpoint_t-based datagram calls are not imported into Swift (verified by compiling
    /// against the installed MacOSX SDK), so the endpoint objects of the older API are carried opaquely.
    /// `NWEndpoint` is ambiguous between NetworkExtension and Network here, hence the inferred cast.
    struct Peer: Sendable {
        let raw: NEObjectReference<AnyObject>
        /// Runs `body` with this peer as a one-element array of whatever endpoint class the SDK expects.
        func withEndpoints<T>(_ body: ([T]) -> Void) -> Bool {
            guard let typed = raw.object as? T else { return false }
            body([typed])
            return true
        }
    }
    private let reference: NEObjectReference<NEAppProxyUDPFlow>
    private let closer = FlowCloser()
    init(_ flow: NEAppProxyUDPFlow) { reference = NEObjectReference(flow) }
    private var flow: NEAppProxyUDPFlow { reference.object }
    func open() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            flow.open(withLocalFlowEndpoint: nil) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }
    @available(macOS, deprecated: 15.0, message: "Only the pre-15 datagram API is visible to Swift; see Peer.")
    func read() async throws -> [(Data, Peer)] {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[(Data, Peer)], Error>) in
            flow.readDatagrams { datagrams, endpoints, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let datagrams, let endpoints, datagrams.count == endpoints.count else {
                    continuation.resume(throwing: DNSProxyError.invalidBundleConfiguration)
                    return
                }
                continuation.resume(returning: Array(zip(datagrams, endpoints.map { Peer(raw: NEObjectReference($0)) })))
            }
        }
    }
    @available(macOS, deprecated: 15.0, message: "Only the pre-15 datagram API is visible to Swift; see Peer.")
    func write(_ data: Data, to peer: Peer) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let sent = peer.withEndpoints { endpoints in
                flow.writeDatagrams([data], sentBy: endpoints) { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
            if !sent { continuation.resume(throwing: DNSProxyError.invalidBundleConfiguration) }
        }
    }
    func close(_ error: Error?) {
        closer.once {
            flow.closeReadWithError(error)
            flow.closeWriteWithError(error)
        }
    }
}

@available(macOS 15.4, *)
final class NETCPFlowIO: DNSStreamIO {
    private let reference: NEObjectReference<NEAppProxyTCPFlow>
    private let closer = FlowCloser()
    init(_ flow: NEAppProxyTCPFlow) { reference = NEObjectReference(flow) }
    private var flow: NEAppProxyTCPFlow { reference.object }
    func open() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            flow.open(withLocalFlowEndpoint: nil) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }
    func read() async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            flow.readData { data, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: data ?? Data()) }
            }
        }
    }
    func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            flow.write(data) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }
    func close(_ error: Error?) {
        closer.once {
            flow.closeReadWithError(error)
            flow.closeWriteWithError(error)
        }
    }
}
