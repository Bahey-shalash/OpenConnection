#if OPENCONNECTION_DEVELOPMENT
    import Foundation
    import PolicyCore
    import PolicyWire
    import Synchronization
    import AgentClient
    import Clocks

    /// Made-up locations and DNS activity for screenshots and exploration (OPENCONNECTION_DEMO=1). Nothing here is real data.
    enum DemoData {
        static let places: [(prefix: String, city: String, country: String, lat: Double, lon: Double)] = [
            ("203.0.113.1", "Frankfurt", "DE", 50.11, 8.68), ("203.0.113.2", "Ashburn", "US", 39.04, -77.49), ("203.0.113.3", "Dublin", "IE", 53.35, -6.26),
            ("203.0.113.4", "Tokyo", "JP", 35.68, 139.69), ("203.0.113.5", "Sydney", "AU", -33.87, 151.21), ("203.0.113.6", "São Paulo", "BR", -23.55, -46.63)
        ]
        static func location(for address: String) -> TrafficLocation? {
            guard address.hasPrefix("203.0.113.") else { return nil }
            let n = Int(address.split(separator: ".").last ?? "0") ?? 0
            let p = places[n % places.count]
            return TrafficLocation(kind: .located, countryCode: p.country, continentCode: nil, region: nil, city: p.city, latitude: p.lat, longitude: p.lon)
        }

        @MainActor static func installGeoAndDNS(in model: AppGraph) {
            model.monitor.feed.locate = { location(for: $0) }
            model.monitor.geo.source = DemoTrafficSource(clock: model.clock)
            model.dns.source = DemoDNSSource(clock: model.clock)
        }
    }

    struct DemoTrafficSource: TrafficSource {
        let clock: any WallClock
        init(clock: any WallClock = SystemClock()) { self.clock = clock }
        func overview() async throws -> TrafficOverview { throw StoreError.invalid("demonstration") }
        func connections(_ query: TrafficConnectionsQuery) async throws -> [TrafficConnectionRow] { [] }
        func series(_ query: TrafficSeriesQuery) async throws -> [TrafficSeriesPoint] { [] }
        func hide(flowIDs: [String]) async throws -> HideResult { throw StoreError.invalid("demonstration") }
        func geoSummary(_ query: TrafficGeoSummaryQuery) async throws -> TrafficGeoSummary {
            func group(_ key: String, _ loc: TrafficLocation, _ n: Int, _ denied: Int, _ bytes: UInt64) -> [String: Any] {
                var l: [String: Any] = ["kind": loc.kind.rawValue]
                if let c = loc.countryCode { l["countryCode"] = c }
                if let c = loc.city { l["city"] = c }
                if let v = loc.latitude { l["latitude"] = v }
                if let v = loc.longitude { l["longitude"] = v }
                return [
                    "key": key, "location": l, "connections": n, "activeConnections": n / 2, "allowed": n - denied, "denied": denied, "bytesIn": bytes,
                    "bytesOut": bytes / 9, "lastSeen": Int64(clock.now().timeIntervalSince1970) - 30
                ]
            }
            var groups: [[String: Any]] = []
            let sizes: [(Int, Int, UInt64)] = [(14, 0, 48_000_000), (9, 0, 22_000_000), (6, 2, 7_500_000), (4, 4, 40_000), (3, 0, 2_100_000), (2, 0, 400_000)]
            for (i, p) in DemoData.places.enumerated() {
                let loc = TrafficLocation(kind: .located, countryCode: p.country, city: p.city, latitude: p.lat, longitude: p.lon)
                groups.append(group("\(p.country)||\(p.city)", loc, sizes[i].0, sizes[i].1, sizes[i].2))
            }
            groups.append(group("local", .local, 11, 0, 3_000_000))
            groups.append(group("unknown", .unknown, 1, 1, 0))
            let json: [String: Any] = [
                "windowSeconds": query.windowSeconds ?? 3600, "groupBy": "location", "groups": groups, "totalConnections": 50, "truncated": false,
                "databaseAvailable": true,
                "attribution": GeoAttribution.text, "attributionURL": GeoAttribution.url.absoluteString
            ]
            return try WireCoding.decoder.decode(TrafficGeoSummary.self, from: JSONSerialization.data(withJSONObject: json))
        }
    }

    /// Reports the same numbers each time and adds a log entry every second or so while subscribed.
    final class DemoDNSSource: DNSSource {
        private struct State {
            var handler: (@Sendable (DNSPush) -> Void)?
            var task: Task<Void, Never>?
            var sequence: UInt64 = 0
            var log: [DNSLogEntry] = []
            var pushes: UInt64 = 0
        }
        private let state = Mutex(State())
        private let clock: any WallClock
        init(clock: any WallClock = SystemClock()) { self.clock = clock }
        private static let names = ["api.example.com", "cdn.example.org", "tracker.example.net", "mail.example.com", "updates.example.org", "www.example.net"]
        private func with<T>(_ body: (inout State) -> T) -> T { state.withLock { body(&$0) } }

        private func makeEntry(_ n: UInt64) -> DNSLogEntry {
            let name = Self.names[Int(n) % Self.names.count]
            let failed = n % 7 == 0
            let json: [String: Any] = [
                "sequence": n, "time": ISO8601DateFormatter().string(from: clock.now()), "name": name, "queryType": n % 3 == 0 ? "AAAA" : "A",
                "outcome": failed ? "timeout" : "answered",
                "resolverRole": failed ? "secondary" : "primary", "resolver": failed ? "dns.example.net" : "dns.example.org",
                "dnsProtocol": failed ? "tls" : "https", "channel": "udp", "route": failed ? "secondary" : "base",
                "answerSummary": failed ? "" : "203.0.113.\(n % 6 + 1)", "message": failed ? "Primary resolver took longer than 200 ms" : "",
                "latencyMilliseconds": failed ? 240.0 : Double(12 + n % 30), "usedSecondary": failed,
                "process": ["/usr/bin/curl", "/Applications/Example.app/Contents/MacOS/Example"][Int(n) % 2], "userID": 501
            ]
            return try! WireCoding.decoder.decode(DNSLogEntry.self, from: JSONSerialization.data(withJSONObject: json))
        }
        private func append() -> (entry: DNSLogEntry, previous: UInt64) {
            with { s in
                s.sequence += 1
                let e = makeEntry(s.sequence)
                let previous = s.log.last?.sequence ?? 0
                s.log.append(e)
                return (e, previous)
            }
        }
        private func ensureLog() { if with({ $0.log.isEmpty }) { for _ in 0..<40 { _ = append() } } }
        private func snapshot() -> DNSMetricsSnapshot {
            let now = clock.now()
            func resolver(_ proto: DNSResolverTransport, _ server: String, _ done: Int, _ ok: Int, _ avg: Double, _ max: Double, secondary: Int = 0)
                -> DNSResolverMetrics
            {
                DNSResolverMetrics(
                    creationDate: now.addingTimeInterval(-600), endpoint: server, dnsProtocol: proto, serverName: server, completionCount: done,
                    successCount: ok,
                    failureCount: done - ok, secondaryUsageCount: secondary,
                    lastCompletionDate: now, lastError: done == ok ? nil : "The request timed out.", averageResponseTime: avg, maximumResponseTime: max,
                    runningCount: 1)
            }
            let report = DNSMetricsReport(
                summaryMetrics: DNSSummaryMetrics(
                    creationDate: now.addingTimeInterval(-600), windowSeconds: 120, queryCount: 143, answeredCount: 133, failureCount: 7, refusedCount: 1,
                    droppedCount: 2, runningCount: 1, averageResponseTime: 0.026,
                    exceptionRouteCount: 9, profileRouteCount: 0, baseRouteCount: 134, queriesByProtocol: ["https": 118, "tls": 16, "udp": 9],
                    lastCompletionDate: now),
                primaryResolverMetrics: resolver(.https, "dns.example.org", 125, 118, 0.021, 0.24),
                secondaryResolverMetrics: resolver(.tls, "dns.example.net", 18, 16, 0.048, 0.19, secondary: 18),
                exceptionResolverMetrics: resolver(.udp, "192.0.2.53", 9, 9, 0.006, 0.015))
            let reportJSON = (try? WireCoding.encoder.encode(report)).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? [:]
            let json: [String: Any] = ["report": reportJSON, "receivedAt": ISO8601DateFormatter().string(from: now), "stale": false, "loggingActive": true]
            return try! WireCoding.decoder.decode(DNSMetricsSnapshot.self, from: JSONSerialization.data(withJSONObject: json))
        }
        private func json<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with: WireCoding.encoder.encode(value)) }

        func metrics() async throws -> DNSMetricsSnapshot { snapshot() }
        func log(filter: DNSLogFilter, limit: Int) async throws -> DNSLogResult {
            ensureLog()
            let (entries, last) = with { s in (Array(s.log.filter { $0.sequence > (filter.afterSequence ?? 0) }.suffix(limit)), s.log.last?.sequence ?? 0) }
            let object: [String: Any] = ["entries": try json(entries), "lastSequence": last, "missed": 0, "loggingActive": true, "capacity": 2000]
            return try WireCoding.decoder.decode(DNSLogResult.self, from: JSONSerialization.data(withJSONObject: object))
        }
        func subscribe(_ subscription: DNSSubscription) async throws -> DNSSubscriptionReply {
            ensureLog()
            let object: [String: Any] = ["metrics": try json(snapshot()), "lastLogSequence": with { $0.log.last?.sequence ?? 0 }, "capacity": 2000]
            let task = Task { [weak self, clock] in
                while !Task.isCancelled {
                    try? await clock.sleep(for: 1)
                    guard let self, !Task.isCancelled else { return }
                    self.pushOne()
                }
            }
            with {
                $0.task?.cancel()
                $0.task = task
            }
            return try WireCoding.decoder.decode(DNSSubscriptionReply.self, from: JSONSerialization.data(withJSONObject: object))
        }
        private func pushOne() {
            let (entry, previous) = append()
            let number = with { s -> UInt64 in
                s.pushes += 1
                return s.pushes
            }
            guard let e = try? json([entry]), let m = try? json(snapshot()) else { return }
            let object: [String: Any] = ["sequence": number, "metrics": m, "entries": e, "previousLogSequence": previous, "lastLogSequence": entry.sequence]
            guard let data = try? JSONSerialization.data(withJSONObject: object), let push = try? WireCoding.decoder.decode(DNSPush.self, from: data) else {
                return
            }
            with { $0.handler }?(push)
        }
        func unsubscribe() async throws {
            with {
                $0.task?.cancel()
                $0.task = nil
            }
        }
        func setUpdateHandler(_ handler: (@Sendable (DNSPush) -> Void)?) { with { $0.handler = handler } }
    }

    /// Optional synthetic content for screenshots and exploration, enabled with OPENCONNECTION_DEMO=1.
    @MainActor enum Demo {
        static func populate(_ model: AppGraph) async {
            if model.store.rules.isEmpty { try? SampleData.load(into: model.store.repository) }
            if model.profiles.profiles.isEmpty {
                _ = try? model.profiles.create(name: "Home", mode: .silentAllow, networks: [NetworkMatch(wifiSSID: "Example Wi-Fi")])
                _ = try? model.profiles.create(name: "Travel", mode: .interactive)
            }
            DemoData.installGeoAndDNS(in: model)
            await DemoHistory.install(in: model)
            model.verdicts.denyTemporarily(processPath: "/usr/bin/ssh")
            model.simulation.processPath = "/usr/bin/curl"
            model.simulation.hostname = "files.example.org"
            model.simulation.simulate()
        }
    }

    /// Fills a history in memory with made-up connections so the monitor can be explored without the service.
    @MainActor enum DemoHistory {
        static func install(in model: AppGraph) async {
            let now = model.clock.now()
            var history = HistorySnapshotBuilder(userID: 501)
            let apps = ["/Applications/Example.app/Contents/MacOS/Example", "/usr/bin/curl", "/System/Library/example-daemon"]
            let hosts = [["api.example.com", "cdn.example.com"], ["example.org"], ["tracker.example.net", "ads.example.net"]]
            var seq: UInt64 = 1
            for (i, app) in apps.enumerated() {
                for (j, host) in hosts[i].enumerated() {
                    let verdict: HistoricalVerdict = host.contains("tracker") || host.contains("ads") ? .denied : .allowed
                    var reports: [TrafficObservation] = []
                    if verdict == .allowed {
                        for step in 1...4 {
                            reports.append(
                                TrafficObservation(
                                    sequence: seq, observedAt: now.addingTimeInterval(-Double(270 - step * 60)), sent: UInt64(step * 4_000 * (i + 1)),
                                    received: UInt64(step * 90_000 * (j + 1))))
                            seq += 1
                        }
                    }
                    history.add(
                        ConnectionDescriptor(
                            flowID: UUID().uuidString, userID: 501, processInstanceID: "demo-\(i)", executablePath: app,
                            remoteAddress: "203.0.113.\(10 + i * 4 + j)",
                            remotePort: 443, verifiedHostnames: [host],
                            startedAt: now.addingTimeInterval(-Double(verdict == .denied ? 90 + j * 40 : 280 + j * 20)), historicalVerdict: verdict),
                        reports: reports)
                }
            }
            model.monitor.feed.source = SnapshotHistorySource(snapshot: history.snapshot(now: now), viewer: 501)
            await model.monitor.refresh()
        }
    }

    public enum SampleData {
        /// Synthetic rules for first-run exploration. Hostnames use reserved example domains.
        @MainActor public static func load(into store: RuleRepository) throws {
            var rules: [Rule] = []
            func rule(
                _ action: Action, process: IdentityPattern? = nil, dest: Destination? = nil, ports: [PortRange]? = nil, dir: Direction? = .outgoing,
                transport: Transport? = nil, note: String? = nil, group: String? = nil, lifetime: Lifetime? = nil
            ) -> Rule {
                var r = Rule(id: UUID().uuidString, action: action, destination: dest)
                r.process = process
                r.ports = ports
                r.direction = dir
                r.transport = transport
                r.notes = note
                r.groupID = group
                r.lifetime = lifetime
                return r
            }
            let services = try store.addGroup(name: "System Services", details: "Example rule group with synthetic entries.")
            rules.append(
                rule(
                    .allow, process: IdentityPattern(path: "/usr/libexec/example-daemon"), dest: Destination(.domain, "example.net"), ports: [PortRange(443)],
                    transport: .tcp, group: services.id))
            rules.append(rule(.allow, dest: Destination(.localNetwork), group: services.id))
            rules.append(
                rule(
                    .allow, process: IdentityPattern(path: "/Applications/Example.app/Contents/MacOS/Example"), dest: Destination(.domain, "example.com"),
                    ports: [PortRange(443)], transport: .tcp, note: "Example application update check."))
            rules.append(
                rule(
                    .deny, process: IdentityPattern(path: "/Applications/Example.app/Contents/MacOS/Example"),
                    dest: Destination(.domain, "tracker.example.org"),
                    note: "Example telemetry host."))
            rules.append(rule(.deny, dest: Destination(.host, "ads.example.org")))
            rules.append(rule(.ask, process: IdentityPattern(path: "/usr/bin/curl"), dest: nil))
            rules.append(
                rule(
                    .allow, process: IdentityPattern(path: "/usr/bin/ssh"), ports: [PortRange(22)], transport: .tcp,
                    note: "Temporary access for a maintenance window.", lifetime: Lifetime(.untilDate, deadline: store.now.addingTimeInterval(7200))))
            for r in rules { try store.add(r, approved: true) }
            let tracker = try store.importBlocklist(Data("tracker.example.org\nads.example.com\n# example\n".utf8), name: "Example Blocklist")
            _ = tracker
            if let first = rules.first { store.recordUse(ruleID: first.id) }
            if rules.count > 3 { try store.add(rule(.allow, dest: Destination(.domain, "new.example.com"), note: "Waiting for review."), approved: false) }
        }
    }
#endif
