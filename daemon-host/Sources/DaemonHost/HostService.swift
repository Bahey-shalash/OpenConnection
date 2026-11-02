import Foundation

/// A background part of the host that runs from `start` to `stop`: a scheduler, a watcher, a ticker.
protocol HostService: Sendable {
    func start() async
    func stop() async
}

/// The host's services in the order they start and stop, and the typed parts features leave for the host to use or show. A feature
/// registers what it builds here; the host starts and stops the list and reads parts by type, and never names a feature.
struct HostServices: Sendable {
    private var ordered: [any HostService] = []
    private var parts: [ObjectIdentifier: any Sendable] = [:]

    /// Adds a service at the end of the order, and keeps it as a part of its own type.
    mutating func register<Service: HostService>(_ service: Service) {
        ordered.append(service)
        provide(service)
    }

    /// Keeps a part the host or another feature reads by type (a manager, a store, a provider). A second part of the same type replaces the first.
    mutating func provide<Part: Sendable>(_ part: Part) {
        parts[ObjectIdentifier(Part.self)] = part
    }

    /// The part of this type, nil when its feature is switched off.
    func part<Part: Sendable>(_ type: Part.Type) -> Part? {
        parts[ObjectIdentifier(type)] as? Part
    }

    func startAll() async {
        for service in ordered { await service.start() }
    }

    func stopAll() async {
        for service in ordered { await service.stop() }
    }
}
